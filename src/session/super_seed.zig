const std = @import("std");
const Io = std.Io;
const availability = @import("seed_availability.zig");

pub const peers_max = @import("seed_monitor.zig").peers_capacity_max;
pub const Lease = struct { index: u8, generation: u64 };
const Peer = struct {
    active: bool = false,
    generation: u64 = 0,
    peer_id: [20]u8 = @splat(0),
    available: [availability.bytes_max]u8 = @splat(0),
    offered: ?u32 = null,
    uploaded: bool = false,
    complete: bool = false,
    propagation_observed: bool = false,
    withdrawn: ?u32 = null,
};

pub const Mode = struct {
    mutex: Io.Mutex = .init,
    revision: std.atomic.Value(u64) = .init(0),

    pub fn init(enabled_value: bool) Mode {
        return .{ .revision = .init(2 + @as(u64, @intFromBool(enabled_value))) };
    }

    pub fn current(self: *const Mode) u64 {
        return self.revision.load(.acquire);
    }

    pub fn enabled(self: *const Mode, fallback: bool) bool {
        const value = self.current();
        return if (value == 0) fallback else value & 1 != 0;
    }

    pub fn set(self: *Mode, io: Io, enabled_value: bool) !bool {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const previous = self.current();
        if (previous != 0 and (previous & 1 != 0) == enabled_value) return enabled_value;
        if (previous >= std.math.maxInt(u64) - 1) return error.GenerationExhausted;
        const next = (previous & ~@as(u64, 1)) + 2 + @intFromBool(enabled_value);
        self.revision.store(next, .release);
        return enabled_value;
    }
};

const PeerSet = std.bit_set.Static(peers_max);

pub const Begin = struct {
    enabled: bool,
    piece_count: u32,
    available: ?[]const u8,
};

pub const Start = struct {
    mutex: Io.Mutex = .init,
    piece_count: u32 = 0,
    ready: std.atomic.Value(bool) = .init(false),

    pub fn begin(self: *Start, target: *Controller, request: Begin) !void {
        if (request.piece_count > availability.pieces_max) return error.TooManyPieces;
        self.mutex = .init;
        self.piece_count = request.piece_count;
        self.ready.store(false, .release);
        if (!request.enabled) return;
        try target.prepare(request.piece_count, request.available);
        self.ready.store(true, .release);
    }

    pub fn controller(self: *Start, io: Io, target: *Controller) !*Controller {
        if (self.ready.load(.acquire)) return target;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.ready.load(.acquire)) return target;
        try target.init(self.piece_count);
        self.ready.store(true, .release);
        return target;
    }
};

const head_alignment = 64;

pub const Controller = struct {
    mutex: Io.Mutex align(head_alignment) = .init,
    piece_count: u32 align(head_alignment) = 0,
    known: PeerSet align(head_alignment) = .empty,
    live: PeerSet align(head_alignment) = .empty,
    issued: [availability.bytes_max]u8 align(head_alignment) = @splat(0),
    peers: [peers_max]Peer = @splat(.{}),
    holders: [availability.pieces_max]u8 = @splat(0),
    offered_bits: [availability.bytes_max]u8 = @splat(0),
    uploaded_bits: [availability.bytes_max]u8 = @splat(0),

    pub fn init(self: *Controller, piece_count: u32) !void {
        if (piece_count > availability.pieces_max) return error.TooManyPieces;
        self.mutex = .init;
        self.piece_count = piece_count;
        self.known = .empty;
        self.live = .empty;
        @memset(self.issued[0 .. (piece_count + 7) / 8], 0);
        @memset(self.holders[0..piece_count], 0);
    }

    fn slot(self: *Controller, index: u8) *Peer {
        if (!self.known.isSet(index)) {
            self.peers[index] = .{};
            self.known.set(index);
        }
        return &self.peers[index];
    }

    pub fn prepare(self: *Controller, piece_count: u32, bits: ?[]const u8) !void {
        if (piece_count == 0) return error.SuperSeedingRequiresComplete;
        if (bits) |available| {
            try availability.validate(piece_count, available);
            for (0..piece_count) |index| {
                if (!availability.has(available, @intCast(index)))
                    return error.SuperSeedingRequiresComplete;
            }
        }
        try self.init(piece_count);
    }

    pub fn register(self: *Controller, io: Io, options: struct {
        index: u8,
        peer_id: [20]u8,
    }) !Lease {
        if (options.index >= peers_max) return error.InvalidPeer;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const peer = self.slot(options.index);
        if (peer.active) return error.PeerBusy;
        if (peer.generation == std.math.maxInt(u64)) return error.GenerationExhausted;
        peer.* = .{
            .active = true,
            .generation = peer.generation + 1,
            .peer_id = options.peer_id,
        };
        self.live.set(options.index);
        return .{ .index = options.index, .generation = peer.generation };
    }

    pub fn unregister(self: *Controller, io: Io, lease: Lease) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const peer = self.get(lease) catch return;
        self.count_holders(peer.available[0 .. (self.piece_count + 7) / 8], &.{});
        peer.active = false;
        self.live.unset(lease.index);
        peer.offered = null;
        peer.uploaded = false;
    }

    pub fn observe(self: *Controller, io: Io, lease: Lease, bits: []const u8) !void {
        try availability.validate(self.piece_count, bits);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const peer = try self.get(lease);
        const length = (self.piece_count + 7) / 8;
        self.count_holders(peer.available[0..length], bits[0..length]);
        @memcpy(peer.available[0..length], bits[0..length]);
        const full_bytes = self.piece_count / 8;
        peer.complete = std.mem.allEqual(u8, peer.available[0..full_bytes], 0xff);
        if (peer.complete and self.piece_count % 8 != 0) {
            const shift: u3 = @intCast(self.piece_count % 8);
            peer.complete = peer.available[full_bytes] == ~(@as(u8, 0xff) >> shift);
        }
        var others = self.live.iterator(.{});
        while (others.next()) |other_index| {
            const other = &self.peers[other_index];
            if (!other.active or std.mem.eql(u8, &peer.peer_id, &other.peer_id)) continue;
            if (other.offered) |index| {
                if (availability.has(&peer.available, index)) other.propagation_observed = true;
            }
        }
    }

    pub fn next(self: *Controller, io: Io, lease: Lease) !?u32 {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const peer = try self.get(lease);
        if (peer.complete) {
            peer.offered = null;
            peer.uploaded = false;
            peer.propagation_observed = false;
            return null;
        }
        if (peer.offered) |index| {
            if (peer.uploaded) {
                if (!self.propagated(peer, index)) return null;
            } else if (!availability.has(&peer.available, index) and
                !self.propagated(peer, index)) return null;
            peer.offered = null;
            peer.uploaded = false;
            peer.propagation_observed = false;
        }
        self.collect_offers();
        var selected: ?u32 = null;
        var selected_rank: u8 = std.math.maxInt(u8);
        for (0..2) |pass| {
            for (0..self.piece_count) |raw_index| {
                const index: u32 = @intCast(raw_index);
                if (availability.has(&peer.available, index)) continue;
                if (availability.has(&self.offered_bits, index) and
                    (pass == 0 or !availability.has(&self.uploaded_bits, index))) continue;
                const candidate_rank = self.rank(index);
                if (candidate_rank >= selected_rank) continue;
                selected = index;
                selected_rank = candidate_rank;
                if (candidate_rank == 0) break;
            }
            if (selected != null) break;
        }
        if (selected) |index| {
            self.issued[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
            peer.offered = index;
        }
        return selected;
    }

    pub fn mark_uploaded(self: *Controller, io: Io, lease: Lease, index: u32) !void {
        if (index >= self.piece_count) return error.InvalidPieceIndex;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const peer = try self.get(lease);
        if (peer.offered == index) peer.uploaded = true;
    }

    pub fn publish(self: *Controller, io: Io, lease: Lease, channel: anytype, options: struct {
        available: []const u8,
        advertised: []u8,
        dont_have_id: u8 = 0,
        withdrawn_piece: ?*?u32 = null,
    }) !void {
        if (options.advertised.len != (self.piece_count + 7) / 8)
            return error.InvalidBitfield;
        try self.observe(io, lease, options.available);
        if (options.dont_have_id != 0) {
            if (try self.claim_retraction(io, lease, options.advertised)) |index| {
                var payload: [4]u8 = undefined;
                std.mem.writeInt(u32, &payload, index, .big);
                try channel.send(.{ .extended = .{
                    .id = options.dont_have_id,
                    .payload = &payload,
                } });
                if (options.withdrawn_piece) |withdrawn| withdrawn.* = index;
            }
        }
        const index = try self.next(io, lease) orelse return;
        if (availability.has(options.advertised, index)) return;
        try channel.send(.{ .have = index });
        options.advertised[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
    }

    fn claim_retraction(self: *Controller, io: Io, lease: Lease, advertised: []const u8) !?u32 {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const peer = try self.get(lease);
        if (peer.withdrawn != null) return null;
        for (advertised, 0..) |byte, byte_index| {
            const candidates = byte & peer.available[byte_index];
            if (candidates == 0) continue;
            const index: u32 = @intCast(byte_index * 8 + @clz(candidates));
            peer.withdrawn = index;
            return index;
        }
        return null;
    }

    fn get(self: *Controller, lease: Lease) !*Peer {
        if (lease.index >= peers_max) return error.InvalidPeer;
        if (!self.known.isSet(lease.index)) return error.StalePeer;
        const peer = &self.peers[lease.index];
        if (!peer.active or peer.generation != lease.generation) return error.StalePeer;
        return peer;
    }

    fn propagated(self: *const Controller, peer: *const Peer, index: u32) bool {
        if (peer.propagation_observed) return true;
        var others = self.live.iterator(.{});
        while (others.next()) |other_index| {
            const other = &self.peers[other_index];
            if (!other.active or std.mem.eql(u8, &peer.peer_id, &other.peer_id)) continue;
            if (availability.has(&other.available, index)) return true;
        }
        return false;
    }

    fn collect_offers(self: *Controller) void {
        const length = (self.piece_count + 7) / 8;
        @memset(self.offered_bits[0..length], 0);
        @memset(self.uploaded_bits[0..length], 0);
        var peers = self.live.iterator(.{});
        while (peers.next()) |peer_index| {
            const peer = &self.peers[peer_index];
            if (!peer.active) continue;
            const index = peer.offered orelse continue;
            const mask = @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
            self.offered_bits[index / 8] |= mask;
            if (peer.uploaded) self.uploaded_bits[index / 8] |= mask;
        }
    }

    fn count_holders(self: *Controller, previous: []const u8, next_bits: []const u8) void {
        for (previous, 0..) |old_byte, byte_index| {
            const new_byte = if (byte_index < next_bits.len) next_bits[byte_index] else 0;
            var changed = old_byte ^ new_byte;
            while (changed != 0) {
                const bit: u3 = @intCast(@clz(changed));
                const mask = @as(u8, 0x80) >> bit;
                changed &= ~mask;
                const holder = &self.holders[byte_index * 8 + bit];
                if (new_byte & mask != 0) holder.* +|= 1 else holder.* -|= 1;
            }
        }
    }

    fn rank(self: *const Controller, index: u32) u8 {
        if (!availability.has(&self.issued, index)) return 0;
        return 1 +| self.holders[index];
    }
};

test "super seed: a disabled start leaves the controller untouched until first use" {
    const io = std.testing.io;
    var controller: Controller = .{};
    controller.piece_count = 99;
    var start: Start = .{};
    try start.begin(&controller, .{ .enabled = false, .piece_count = 4, .available = null });
    try std.testing.expectEqual(@as(u32, 99), controller.piece_count);
    try std.testing.expect(!start.ready.load(.acquire));
    const first = try start.controller(io, &controller);
    try std.testing.expectEqual(@as(u32, 4), first.piece_count);
    first.piece_count = 7;
    _ = try start.controller(io, &controller);
    try std.testing.expectEqual(@as(u32, 7), controller.piece_count);
    try start.begin(&controller, .{ .enabled = true, .piece_count = 1, .available = &.{0x80} });
    try std.testing.expect(start.ready.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), controller.piece_count);
    try std.testing.expectError(error.TooManyPieces, start.begin(&controller, .{
        .enabled = false,
        .piece_count = availability.pieces_max + 1,
        .available = null,
    }));
}

test "super seed: one unique offer waits for evidence from a different peer" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(4);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, second));
    try std.testing.expectEqual(null, try controller.next(io, first));
    try controller.mark_uploaded(io, first, 0);
    try controller.observe(io, first, &.{0x80});
    try std.testing.expectEqual(null, try controller.next(io, first));
    try controller.observe(io, second, &.{0x80});
    try std.testing.expectEqual(@as(?u32, 2), try controller.next(io, first));
    try std.testing.expectEqual(null, try controller.next(io, second));
}

test "super seed: holder counts follow observed bits and disconnects without scanning peers" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(10);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try controller.observe(io, first, &.{ 0xc0, 0x40 });
    try controller.observe(io, second, &.{ 0x80, 0x00 });
    try std.testing.expectEqual(@as(u8, 2), controller.holders[0]);
    try std.testing.expectEqual(@as(u8, 1), controller.holders[1]);
    try std.testing.expectEqual(@as(u8, 1), controller.holders[9]);
    try controller.observe(io, first, &.{ 0x40, 0x00 });
    try std.testing.expectEqual(@as(u8, 1), controller.holders[0]);
    try std.testing.expectEqual(@as(u8, 0), controller.holders[9]);
    controller.unregister(io, second);
    try std.testing.expectEqual(@as(u8, 0), controller.holders[0]);
    try std.testing.expectEqual(@as(u8, 1), controller.holders[1]);
    controller.issued[0] = 0xc0;
    try std.testing.expectEqual(@as(u8, 1), controller.rank(0));
    try std.testing.expectEqual(@as(u8, 2), controller.rank(1));
    controller.holders[1] = std.math.maxInt(u8);
    try std.testing.expectEqual(std.math.maxInt(u8), controller.rank(1));
}

test "super seed: propagation advances when the recipient suppresses its redundant HAVE" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(3);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, second));
    try controller.mark_uploaded(io, first, 0);
    try std.testing.expectEqual(null, try controller.next(io, first));
    try controller.observe(io, second, &.{0x80});
    try std.testing.expectEqual(@as(?u32, 2), try controller.next(io, first));
}

test "super seed: a completed peer releases the last offer for an incomplete peer" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(3);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, second));
    try controller.mark_uploaded(io, first, 0);
    try controller.mark_uploaded(io, second, 1);
    try controller.observe(io, first, &.{0xc0});
    try controller.observe(io, second, &.{0xc0});
    try std.testing.expectEqual(@as(?u32, 2), try controller.next(io, first));
    try std.testing.expectEqual(null, try controller.next(io, second));
    try controller.mark_uploaded(io, first, 2);
    try controller.observe(io, first, &.{0xe0});
    try std.testing.expectEqual(null, try controller.next(io, first));
    try std.testing.expectEqual(@as(?u32, 2), try controller.next(io, second));
}

test "super seed: an unuploaded offer already present elsewhere need not block" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(3);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, second));
    try controller.observe(io, second, &.{0x80});
    try std.testing.expectEqual(@as(?u32, 2), try controller.next(io, first));
}

test "super seed: observed propagation survives the witness disconnecting" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(2);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try controller.mark_uploaded(io, first, 0);
    try controller.observe(io, second, &.{0x80});
    controller.unregister(io, second);
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, first));
}

test "super seed: already advertised offers do not repeat HAVE on each poll" {
    const Channel = struct {
        count: u32 = 0,

        pub fn send(self: *@This(), message: @import("../peer/message.zig").Message) !void {
            if (message != .have or message.have >= 2) return error.InvalidPieceIndex;
            self.count += 1;
        }
    };
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(2);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try controller.observe(io, second, &.{0xc0});
    var advertised: [1]u8 = .{0};
    var channel: Channel = .{};
    for (0..4) |_| try controller.publish(io, first, &channel, .{
        .available = &.{0},
        .advertised = &advertised,
    });
    try std.testing.expectEqual(@as(u32, 2), channel.count);
    try std.testing.expectEqual(@as(u8, 0xc0), advertised[0]);
}

test "super seed: issued uploaded offers cannot starve the remaining incomplete peer" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(3);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, second));
    try controller.mark_uploaded(io, first, 0);
    try controller.mark_uploaded(io, second, 1);
    try controller.observe(io, first, &.{0x80});
    try controller.observe(io, second, &.{0xc0});
    try std.testing.expectEqual(@as(?u32, 2), try controller.next(io, first));
    try controller.mark_uploaded(io, first, 2);
    try controller.observe(io, first, &.{0xc0});
    try std.testing.expectEqual(@as(?u32, 2), try controller.next(io, second));
    try std.testing.expectEqual(null, try controller.next(io, first));
}

test "super seed: duplicate offers remain forbidden before any actual upload" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(1);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try std.testing.expectEqual(null, try controller.next(io, second));
    try controller.mark_uploaded(io, first, 0);
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, second));
    try std.testing.expectEqual(null, try controller.next(io, first));
}

test "super seed: negotiated withdrawal keeps later offers from exposing a full seed" {
    const Channel = struct {
        bits: u8 = 0,
        haves: u32 = 0,
        withdrawals: u32 = 0,

        pub fn send(self: *@This(), message: @import("../peer/message.zig").Message) !void {
            switch (message) {
                .have => |index| {
                    try std.testing.expect(index < 2);
                    self.bits |= @as(u8, 0x80) >> @as(u3, @intCast(index));
                    self.haves += 1;
                    if (self.bits == 0xc0) return error.ExposedCompleteSeed;
                },
                .extended => |extended| {
                    try std.testing.expectEqual(@as(u8, 7), extended.id);
                    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, extended.payload);
                    self.bits &= 0x7f;
                    self.withdrawals += 1;
                },
                else => return error.InvalidMessage,
            }
        }
    };
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(2);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try controller.observe(io, second, &.{0xc0});
    var advertised: [1]u8 = .{0};
    var channel: Channel = .{};
    var withdrawn: ?u32 = null;
    try controller.publish(io, first, &channel, .{
        .available = &.{0},
        .advertised = &advertised,
        .dont_have_id = 7,
        .withdrawn_piece = &withdrawn,
    });
    for (0..3) |_| try controller.publish(io, first, &channel, .{
        .available = &.{0x80},
        .advertised = &advertised,
        .dont_have_id = 7,
        .withdrawn_piece = &withdrawn,
    });
    try std.testing.expectEqual(@as(?u32, 0), withdrawn);
    try std.testing.expectEqual(@as(u32, 2), channel.haves);
    try std.testing.expectEqual(@as(u32, 1), channel.withdrawals);
    try std.testing.expectEqual(@as(u8, 0xc0), advertised[0]);
}

test "super seed: reconnect cannot use stale work or its own identity as propagation" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(3);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(1) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try controller.mark_uploaded(io, first, 0);
    try controller.observe(io, first, &.{0x80});
    try controller.observe(io, second, &.{0x80});
    try std.testing.expectEqual(null, try controller.next(io, first));
    controller.unregister(io, second);
    const replacement = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectError(error.StalePeer, controller.observe(io, second, &.{0x80}));
    controller.unregister(io, second);
    try controller.observe(io, replacement, &.{0x80});
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, first));
}

test "super seed: validation and generation exhaustion preserve live state" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try std.testing.expectError(error.TooManyPieces, controller.init(65537));
    try controller.init(9);
    try std.testing.expectError(error.InvalidPeer, controller.register(io, .{
        .index = peers_max,
        .peer_id = @splat(0),
    }));
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    try std.testing.expectError(error.BufferTooSmall, controller.observe(io, first, &.{0}));
    try std.testing.expectError(error.InvalidBitfield, controller.observe(io, first, &.{ 0, 1 }));
    try std.testing.expectError(error.PeerBusy, controller.register(io, .{
        .index = 0,
        .peer_id = @splat(2),
    }));
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    controller.slot(1).generation = std.math.maxInt(u64);
    try std.testing.expectError(error.GenerationExhausted, controller.register(io, .{
        .index = 1,
        .peer_id = @splat(2),
    }));
}

test "super seed: preparation rejects partial availability before replacing state" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.prepare(9, &.{ 0xff, 0x80 });
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    try std.testing.expectError(error.SuperSeedingRequiresComplete, controller.prepare(0, null));
    try std.testing.expectError(error.SuperSeedingRequiresComplete, controller.prepare(9, &.{
        0xff, 0,
    }));
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
}

test "super seed: disconnected assignments can be redistributed in rarity order" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.init(3);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    const second = try controller.register(io, .{ .index = 1, .peer_id = @splat(2) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, second));
    controller.unregister(io, first);
    const third = try controller.register(io, .{ .index = 0, .peer_id = @splat(3) });
    try controller.observe(io, third, &.{0x60});
    try controller.observe(io, second, &.{0x40});
    try std.testing.expectEqual(@as(?u32, 2), try controller.next(io, second));
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, third));
}

test "super seed: the maximum piece index remains bounded and representable" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.prepare(availability.pieces_max, null);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    var bits: [availability.bytes_max]u8 = @splat(0xff);
    bits[bits.len - 1] = 0xfe;
    try controller.observe(io, first, &bits);
    try std.testing.expectEqual(@as(?u32, 65535), try controller.next(io, first));
    try std.testing.expectEqual(null, try controller.next(io, first));
}

test "super seed: a peer already owning an unuploaded offer can receive a missing piece" {
    const io = std.testing.io;
    var controller: Controller = .{};
    try controller.prepare(3, null);
    const first = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) });
    try std.testing.expectEqual(@as(?u32, 0), try controller.next(io, first));
    try controller.observe(io, first, &.{0x80});
    try std.testing.expectEqual(@as(?u32, 1), try controller.next(io, first));
    try controller.mark_uploaded(io, first, 1);
    try controller.observe(io, first, &.{0xc0});
    try std.testing.expectEqual(null, try controller.next(io, first));
}

test "super seed mode: only effective changes advance the bounded connection revision" {
    var mode: Mode = .{};
    try std.testing.expect(!mode.enabled(false));
    try std.testing.expect(mode.enabled(true));
    try std.testing.expect(!try mode.set(std.testing.io, false));
    const disabled_revision = mode.current();
    try std.testing.expect(disabled_revision != 0);
    try std.testing.expect(!mode.enabled(true));
    try std.testing.expect(!try mode.set(std.testing.io, false));
    try std.testing.expectEqual(disabled_revision, mode.current());
    try std.testing.expect(try mode.set(std.testing.io, true));
    try std.testing.expect(mode.enabled(false));
    try std.testing.expect(mode.current() > disabled_revision);
    const enabled_revision = mode.current();
    try std.testing.expect(try mode.set(std.testing.io, true));
    try std.testing.expectEqual(enabled_revision, mode.current());
    try std.testing.expect(!try mode.set(std.testing.io, false));
    try std.testing.expect(mode.current() > enabled_revision);
}

test "super seed mode: revision exhaustion preserves mode and old connection identity" {
    var mode = Mode.init(true);
    mode.revision.store(std.math.maxInt(u64), .release);
    try std.testing.expectError(error.GenerationExhausted, mode.set(std.testing.io, false));
    try std.testing.expect(mode.enabled(false));
    try std.testing.expectEqual(std.math.maxInt(u64), mode.current());
    try std.testing.expect(try mode.set(std.testing.io, true));
}
