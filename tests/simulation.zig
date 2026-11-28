const std = @import("std");
const torrent = @import("zigtorrent");
const wire = torrent.peer_message;
const state = torrent.peer_state;
const piece = torrent.piece;
const configured_seed = @import("simulation_options").seed;
const bytes_len = 32771;
const layout = wire.Layout{
    .piece_count = 1,
    .piece_length_bytes = bytes_len,
    .last_piece_length_bytes = bytes_len,
};

const Outcome = struct {
    trace: u64,
    fragments: u32,
    ignored: u32,
    expired: u32,
    corruptions: u32,
    verified_hash: [20]u8,
};

const Simulation = struct {
    source: [bytes_len]u8,
    destination: [bytes_len]u8,
    received: [3]bool,
    available: [1]u8,
    pending: [3]?state.Pending,
    frame: [16397]u8,
    encoded: [16397]u8,
    peer: state.Peer,
    receiver: wire.Receiver,
    assembler: piece.Assembler,
    now_ms: u64 = 0,
    random_state: u64,
    trace: std.hash.Wyhash,
    fragments: u32 = 0,
    ignored: u32 = 0,
    expired: u32 = 0,
    corruptions: u32 = 0,

    fn init(self: *Simulation, seed: u64) !void {
        for (&self.source, 0..) |*byte, index| byte.* = @truncate(index *% 37);
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(&self.source, &hash, .{});
        self.random_state = seed;
        self.trace = std.hash.Wyhash.init(0);
        self.now_ms = 0;
        self.fragments = 0;
        self.ignored = 0;
        self.expired = 0;
        self.corruptions = 0;
        self.assembler = try piece.Assembler.init(.{
            .index = 0,
            .length_bytes = bytes_len,
            .hash = hash,
        }, &self.destination, &self.received);
        try self.reconnect();
    }

    fn random(self: *Simulation) u64 {
        self.random_state +%= 0x9e3779b97f4a7c15;
        var value = self.random_state;
        value = (value ^ (value >> 30)) *% 0xbf58476d1ce4e5b9;
        value = (value ^ (value >> 27)) *% 0x94d049bb133111eb;
        return value ^ (value >> 31);
    }

    fn record(self: *Simulation, kind: u8, value: u64) void {
        var bytes: [9]u8 = undefined;
        bytes[0] = kind;
        std.mem.writeInt(u64, bytes[1..9], value, .little);
        self.trace.update(&bytes);
    }

    fn reconnect(self: *Simulation) !void {
        self.peer = try state.Peer.init(layout, &self.available, &self.pending);
        self.receiver = try wire.Receiver.init(&self.frame, layout);
        self.record(1, self.now_ms);
        try self.deliver(.{ .bitfield = "\x80" });
        try self.deliver(.unchoke);
        self.peer.local_interested = true;
    }

    fn request(self: *Simulation, index: u32) !void {
        self.record(2, index);
        try self.peer.start_request(try self.assembler.request(index), .{
            .now_ms = self.now_ms,
            .timeout_ms = 20,
        });
    }

    fn deliver(self: *Simulation, message: wire.Message) !void {
        const bytes = try wire.encode(message, layout, &self.encoded);
        var offset: usize = 0;
        while (offset < bytes.len) {
            const length = @min(bytes.len - offset, 1 + self.random() % 1024);
            self.record(3, length);
            const result = try self.receiver.feed(bytes[offset..][0..length]);
            if (result.consumed_bytes == 0) return error.NoSimulationProgress;
            self.fragments += 1;
            offset += result.consumed_bytes;
            if (result.message) |decoded| {
                defer self.receiver.release();
                try self.receive(decoded);
            }
        }
    }

    fn receive(self: *Simulation, message: wire.Message) !void {
        const event = try self.peer.receive(message);
        switch (event) {
            .block => |received_block| {
                _ = self.assembler.accept(received_block) catch |err| switch (err) {
                    error.HashMismatch => {
                        self.corruptions += 1;
                        self.record(4, self.now_ms);
                        try std.testing.expect(self.assembler.verified_bytes() == null);
                        return;
                    },
                    else => return err,
                };
            },
            .ignored_block => self.ignored += 1,
            else => {},
        }
    }

    fn block(self: *Simulation, index: u32, corrupt: bool) !void {
        const request_value = try self.assembler.request(index);
        var bytes: [16384]u8 = undefined;
        const length = request_value.length_bytes;
        @memcpy(bytes[0..length], self.source[request_value.begin_bytes..][0..length]);
        if (corrupt) bytes[0] ^= 1;
        self.record(if (corrupt) 5 else 6, index);
        try self.deliver(.{ .piece = .{
            .piece_index = 0,
            .begin_bytes = request_value.begin_bytes,
            .block = bytes[0..length],
        } });
    }

    fn advance(self: *Simulation, milliseconds: u64) !void {
        self.now_ms += milliseconds;
        self.record(7, self.now_ms);
        const expired = try self.peer.expire(self.now_ms);
        self.expired += @intCast(expired);
    }

    fn pending_count(self: *const Simulation) usize {
        var count: usize = 0;
        for (self.pending) |entry| count += @intFromBool(entry != null);
        return count;
    }

    fn loss_and_reset(self: *Simulation) !void {
        const fault_order = self.order();
        for (fault_order) |index| try self.request(index);
        self.record(8, fault_order[0]);
        try self.block(fault_order[1], false);
        try std.testing.expect(self.assembler.verified_bytes() == null);
        try self.advance(21 + self.random() % 40);
        try std.testing.expectEqual(@as(u32, 2), self.expired);
        try self.block(fault_order[2], false);
        try std.testing.expectEqual(@as(u32, 1), self.ignored);
        try self.request(fault_order[0]);
        try self.deliver(.choke);
        try std.testing.expectEqual(@as(usize, 0), self.pending_count());
        try self.block(fault_order[0], false);
        try std.testing.expectEqual(@as(u32, 2), self.ignored);
        try self.deliver(.unchoke);
        try self.request(fault_order[0]);
        const bytes = try wire.encode(.{ .piece = .{
            .piece_index = 0,
            .begin_bytes = 0,
            .block = self.source[0..16384],
        } }, layout, &self.encoded);
        _ = try self.receiver.feed(bytes[0..7]);
        try std.testing.expect(self.receiver.buffered_bytes != 0);
        self.record(9, self.receiver.buffered_bytes);
        try self.reconnect();
        try std.testing.expectEqual(@as(usize, 0), self.pending_count());
        try std.testing.expectEqual(@as(usize, 0), self.receiver.buffered_bytes);
    }

    fn order(self: *Simulation) [3]u32 {
        var indices = [3]u32{ 0, 1, 2 };
        for (0..2) |index| {
            const other = index + self.random() % (3 - index);
            std.mem.swap(u32, &indices[index], &indices[other]);
        }
        for (indices) |index| self.record(10, index);
        return indices;
    }

    fn corruption_and_recovery(self: *Simulation) !void {
        var missing: [2]u32 = undefined;
        var count: usize = 0;
        for (self.received, 0..) |received, index| {
            if (!received) {
                missing[count] = @intCast(index);
                count += 1;
            }
        }
        try std.testing.expectEqual(@as(usize, 2), count);
        if (self.random() & 1 != 0) std.mem.swap(u32, &missing[0], &missing[1]);
        for (missing) |index| try self.request(index);
        try self.block(missing[1], true);
        try self.block(missing[0], false);
        try std.testing.expectEqual(@as(u32, 1), self.corruptions);
        try std.testing.expectEqual(@as(u32, 0), self.assembler.received_count);
        try std.testing.expectEqual(@as(usize, 0), self.pending_count());
        const healthy_order = self.order();
        for (healthy_order) |index| try self.request(index);
        for (healthy_order) |index| try self.block(index, false);
        try std.testing.expectEqualSlices(u8, &self.source, self.assembler.verified_bytes().?);
        try std.testing.expectEqual(@as(usize, 0), self.pending_count());
    }
};

fn simulate(seed: u64) !Outcome {
    var simulation: Simulation = undefined;
    try simulation.init(seed);
    try simulation.loss_and_reset();
    try simulation.corruption_and_recovery();
    return .{
        .trace = simulation.trace.final(),
        .fragments = simulation.fragments,
        .ignored = simulation.ignored,
        .expired = simulation.expired,
        .corruptions = simulation.corruptions,
        .verified_hash = simulation.assembler.piece_info.hash,
    };
}

fn replay(seed: u64) !Outcome {
    errdefer std.debug.print("simulation failed; replay: zig build test-simulation " ++
        "-Dsimulation-seed={d}\n", .{seed});
    const first = try simulate(seed);
    const second = try simulate(seed);
    try std.testing.expectEqualDeep(first, second);
    return first;
}

test "simulation: configured seed replays fragmented fault schedule and recovery" {
    _ = try replay(configured_seed);
}

test "simulation: pinned seeds vary schedule while preserving verified output" {
    const seeds = [_]u64{ 0, 1, 42, 0xffffffffffffffff };
    var previous: ?Outcome = null;
    for (seeds) |seed| {
        const outcome = try replay(seed);
        try std.testing.expect(outcome.fragments > 10);
        try std.testing.expectEqual(@as(u32, 2), outcome.expired);
        try std.testing.expectEqual(@as(u32, 2), outcome.ignored);
        try std.testing.expectEqual(@as(u32, 1), outcome.corruptions);
        if (previous) |last| {
            try std.testing.expect(outcome.trace != last.trace);
            try std.testing.expectEqualSlices(u8, &last.verified_hash, &outcome.verified_hash);
        }
        previous = outcome;
    }
}
