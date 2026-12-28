const std = @import("std");
const in_place = @import("../io/in_place.zig");

pub const workers_max = 2;
pub const pieces_max = 65536;
pub const bitmap_bytes_max = pieces_max / 8;

pub const Bitmap = [bitmap_bytes_max]u8;
const zero_bitmap: Bitmap = @splat(0);

pub const Capacity = struct { workers_max: usize, inline_max: usize };

pub fn WorkspaceFor(comptime capacity: Capacity) type {
    comptime std.debug.assert(capacity.inline_max <= capacity.workers_max);
    comptime std.debug.assert(capacity.workers_max <= std.math.maxInt(u8));
    return struct {
        const Self = @This();
        const workers_capacity = capacity.workers_max;

        counts: [pieces_max]u8 = undefined,
        inline_peers: [capacity.inline_max]Bitmap = undefined,
        peers: []Bitmap = &.{},
        peers_ready: usize = 0,
        piece_count: u32 = 0,
        active: [workers_capacity]bool = @splat(false),
        generation: u64 = 0,
        owned_counts: [workers_capacity]u32 = @splat(0),
        shared_count: u32 = 0,
        summaries: [workers_capacity]Summary = @splat(.{}),

        const Summary = struct { generation: u64 = std.math.maxInt(u64), uniform: bool = false };

        pub fn reset(self: *Self, piece_count: u32) !void {
            return self.reset_with(piece_count, &self.inline_peers);
        }

        pub fn reset_with(self: *Self, piece_count: u32, bitmaps: []Bitmap) !void {
            if (piece_count > pieces_max) return error.TooManyPieces;
            if (bitmaps.len > workers_capacity) return error.InvalidWorkerIndex;
            @memset(self.counts[0..piece_count], 0);
            self.peers = bitmaps;
            self.peers_ready = 0;
            self.piece_count = piece_count;
            self.active = @splat(false);
            self.generation = 0;
            self.owned_counts = @splat(0);
            self.shared_count = 0;
            self.summaries = @splat(.{});
        }

        pub fn workers_count(self: *const Self) usize {
            return self.peers.len;
        }

        fn view(self: *const Self, worker: u8) ![]const u8 {
            if (worker >= self.peers.len) return error.InvalidWorkerIndex;
            if (worker >= self.peers_ready) return &zero_bitmap;
            return &self.peers[worker];
        }

        fn ready(self: *Self, worker: u8) []u8 {
            std.debug.assert(worker < self.peers.len);
            if (worker >= self.peers_ready) {
                for (self.peers[self.peers_ready .. @as(usize, worker) + 1]) |*bits|
                    @memset(bits, 0);
                self.peers_ready = @as(usize, worker) + 1;
            }
            return &self.peers[worker];
        }

        pub fn bitfield(self: *Self, worker: u8, bits: []const u8) !void {
            const previous_bits = try self.view(worker);
            const length = self.bitmap_length();
            if (bits.len < length) return error.BufferTooSmall;
            if (bits.len != length) return error.InvalidBitfield;
            if (self.piece_count % 8 != 0) {
                const unused: u3 = @intCast(8 - self.piece_count % 8);
                if (bits[length - 1] & ((@as(u8, 1) << unused) - 1) != 0) {
                    return error.InvalidBitfield;
                }
            }
            const changed = !std.mem.eql(u8, previous_bits[0..length], bits);
            const generation = if (changed) try self.changed_generation() else self.generation;
            const limit = self.peers.len;
            for (0..self.piece_count) |index| {
                const previous = present(previous_bits, index);
                const next = present(bits, index);
                if (previous == next) continue;
                if ((next and self.counts[index] >= limit) or
                    (!next and self.counts[index] == 0)) return error.InvalidAvailability;
            }
            for (0..self.piece_count) |index| {
                const previous = present(previous_bits, index);
                const next = present(bits, index);
                if (previous == next) continue;
                if (next) self.count_added(worker, index) else self.count_removed(worker, index);
            }
            @memmove(self.ready(worker)[0..length], bits);
            self.active[worker] = true;
            self.generation = generation;
        }

        fn count_added(self: *Self, worker: u8, index: usize) void {
            self.counts[index] += 1;
            self.owned_counts[worker] += 1;
            if (self.counts[index] == 2) self.shared_count += 1;
        }

        fn count_removed(self: *Self, worker: u8, index: usize) void {
            if (self.counts[index] == 2) self.shared_count -= 1;
            self.counts[index] -= 1;
            self.owned_counts[worker] -= 1;
        }

        pub fn have(self: *Self, worker: u8, index: u32) !void {
            const bits = try self.view(worker);
            if (index >= self.piece_count) return error.InvalidPieceIndex;
            if (present(bits, index)) return;
            if (self.counts[index] >= self.peers.len) return error.InvalidAvailability;
            const generation = try self.changed_generation();
            const shared = self.counts[index] == 1;
            self.ready(worker)[index / 8] |= mask(index);
            self.counts[index] += 1;
            self.owned_counts[worker] += 1;
            if (shared) self.shared_count += 1;
            self.active[worker] = true;
            self.generation = generation;
        }

        pub fn dont_have(self: *Self, worker: u8, index: u32) !void {
            const bits = try self.view(worker);
            if (index >= self.piece_count) return error.InvalidPieceIndex;
            if (!present(bits, index)) return;
            if (self.counts[index] == 0 or self.owned_counts[worker] == 0) {
                return error.InvalidAvailability;
            }
            const shared = self.counts[index] == 2;
            if (shared and self.shared_count == 0) return error.InvalidAvailability;
            const generation = try self.changed_generation();
            self.ready(worker)[index / 8] &= ~mask(index);
            self.counts[index] -= 1;
            self.owned_counts[worker] -= 1;
            if (shared) self.shared_count -= 1;
            self.generation = generation;
        }

        pub fn remove(self: *Self, worker: u8) !void {
            if (worker >= self.peers.len) return error.InvalidWorkerIndex;
            if (!self.active[worker]) return;
            const bits = try self.view(worker);
            const changed = self.owned_counts[worker] != 0;
            const generation = if (changed) try self.changed_generation() else self.generation;
            for (0..self.piece_count) |index| {
                if (present(bits, index) and self.counts[index] == 0) {
                    return error.InvalidAvailability;
                }
            }
            for (0..self.piece_count) |index| {
                if (present(bits, index)) self.count_removed(worker, index);
            }
            @memset(self.ready(worker), 0);
            self.active[worker] = false;
            self.generation = generation;
        }

        pub fn uniform(self: *Self, worker: u8) !bool {
            if (worker >= self.peers.len) return error.InvalidWorkerIndex;
            const summary = &self.summaries[worker];
            if (summary.generation == self.generation) return summary.uniform;
            summary.* = .{ .generation = self.generation, .uniform = try self.measure(worker) };
            return summary.uniform;
        }

        fn measure(self: *const Self, worker: u8) !bool {
            if (self.owned_counts[worker] == 0 or self.shared_count == 0) return true;
            const bits = try self.view(worker);
            var expected: ?u8 = null;
            for (0..self.piece_count) |index| {
                if (!present(bits, index)) continue;
                const count = self.counts[index];
                if (expected) |value| {
                    if (value != count) return false;
                } else expected = count;
            }
            return true;
        }

        pub fn rarity(self: *const Self) []const u8 {
            return self.counts[0..self.piece_count];
        }

        fn changed_generation(self: *const Self) !u64 {
            return std.math.add(u64, self.generation, 1) catch error.CounterExhausted;
        }

        fn bitmap_length(self: *const Self) usize {
            return self.piece_count / 8 + @intFromBool(self.piece_count % 8 != 0);
        }
    };
}

pub const Workspace = WorkspaceFor(.{ .workers_max = workers_max, .inline_max = workers_max });
pub const swarm_workers_max = 255;
pub const swarm_inline_max = 8;
pub const SwarmWorkspace = WorkspaceFor(.{
    .workers_max = swarm_workers_max,
    .inline_max = swarm_inline_max,
});

fn present(bits: []const u8, index: usize) bool {
    return bits[index / 8] & mask(index) != 0;
}

fn mask(index: usize) u8 {
    return @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

test "availability: two peer snapshots count overlaps and retain copied data" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.reset(9);
    var first: [2]u8 = .{ 0xa0, 0x80 };
    try workspace.bitfield(0, &first);
    first = .{ 0, 0 };
    try workspace.bitfield(1, &.{ 0xc0, 0 });
    try std.testing.expectEqualSlices(u8, &.{ 2, 1, 1, 0, 0, 0, 0, 0, 1 }, workspace.rarity());
    try workspace.bitfield(1, &.{ 0xc0, 0 });
    try std.testing.expectEqualSlices(u8, &.{ 2, 1, 1, 0, 0, 0, 0, 0, 1 }, workspace.rarity());
    try workspace.bitfield(0, &.{ 0x40, 0 });
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 0, 0, 0, 0, 0, 0, 0 }, workspace.rarity());
    try std.testing.expectEqual([workers_max]bool{ true, true }, workspace.active);
}

test "availability: duplicate HAVE and reused slots do not retain stale counts" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.reset(3);
    try workspace.have(0, 2);
    try workspace.have(0, 2);
    try workspace.have(1, 2);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 2 }, workspace.rarity());
    try workspace.remove(0);
    try workspace.remove(0);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 1 }, workspace.rarity());
    try std.testing.expect(!workspace.active[0]);
    try workspace.bitfield(0, &.{0xc0});
    try std.testing.expectEqualSlices(u8, &.{ 1, 1, 1 }, workspace.rarity());
    try workspace.remove(1);
    try std.testing.expectEqualSlices(u8, &.{ 1, 1, 0 }, workspace.rarity());
    try workspace.remove(0);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, workspace.rarity());
}

test "availability: hostile lengths padding indices and capacity reject without mutation" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.reset(9);
    try workspace.bitfield(0, &.{ 0x80, 0x80 });
    const previous = workspace;
    try std.testing.expectError(error.InvalidWorkerIndex, workspace.bitfield(2, &.{ 0, 0 }));
    try std.testing.expectError(error.BufferTooSmall, workspace.bitfield(0, &.{0}));
    try std.testing.expectError(error.InvalidBitfield, workspace.bitfield(0, &.{ 0, 0, 0 }));
    try std.testing.expectError(error.InvalidBitfield, workspace.bitfield(0, &.{ 0, 1 }));
    try std.testing.expectError(error.InvalidWorkerIndex, workspace.have(255, 0));
    try std.testing.expectError(error.InvalidPieceIndex, workspace.have(0, 9));
    try std.testing.expectError(error.InvalidWorkerIndex, workspace.remove(2));
    try std.testing.expectError(error.TooManyPieces, workspace.reset(pieces_max + 1));
    try std.testing.expectEqualDeep(previous, workspace);
}

test "availability: empty torrents and maximum capacity reset every stored counter" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try workspace.reset(pieces_max);
    const all: [bitmap_bytes_max]u8 = @splat(0xff);
    try workspace.bitfield(0, &all);
    try workspace.bitfield(1, &all);
    for (workspace.rarity()) |count| try std.testing.expectEqual(@as(u8, 2), count);
    try workspace.remove(0);
    for (workspace.rarity()) |count| try std.testing.expectEqual(@as(u8, 1), count);
    try workspace.reset(0);
    try std.testing.expectEqual(@as(usize, 0), workspace.rarity().len);
    try workspace.bitfield(0, &.{});
    try workspace.remove(0);
    try std.testing.expectError(error.InvalidPieceIndex, workspace.have(1, 0));
    try std.testing.expectError(error.InvalidBitfield, workspace.bitfield(1, &.{0}));
    for (workspace.rarity()) |count| try std.testing.expectEqual(@as(u8, 0), count);
    for (workspace.peers[0..workspace.peers_ready]) |peer| {
        for (peer) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    }
    try workspace.reset(1);
    try workspace.have(1, 0);
    try std.testing.expectEqualSlices(u8, &.{1}, workspace.rarity());
}

test "availability: internal counter failures leave records unchanged" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.reset(2);
    workspace.counts[0] = workers_max;
    const full = workspace;
    try std.testing.expectError(error.InvalidAvailability, workspace.have(0, 0));
    try std.testing.expectError(error.InvalidAvailability, workspace.bitfield(0, &.{0x80}));
    try std.testing.expectEqualDeep(full, workspace);
    try workspace.reset(2);
    try workspace.have(0, 0);
    workspace.counts[0] = 0;
    const missing = workspace;
    try std.testing.expectError(error.InvalidAvailability, workspace.remove(0));
    try std.testing.expectError(error.InvalidAvailability, workspace.bitfield(0, &.{0}));
    try std.testing.expectEqualDeep(missing, workspace);
}

test "availability: seeded state fuzz agrees with independent peer set model" {
    try std.testing.fuzz({}, fuzz_availability, .{});
}

test "availability: generation and uniform summaries follow effective peer changes" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.reset(4);
    try std.testing.expect(try workspace.uniform(0));
    try std.testing.expect(try workspace.uniform(1));
    try workspace.bitfield(0, &.{0xf0});
    try std.testing.expectEqual(@as(u64, 1), workspace.generation);
    try std.testing.expectEqual([workers_max]u32{ 4, 0 }, workspace.owned_counts);
    try std.testing.expect(try workspace.uniform(0));
    try workspace.bitfield(1, &.{0xc0});
    try std.testing.expectEqual(@as(u32, 2), workspace.shared_count);
    try std.testing.expect(!try workspace.uniform(0));
    try std.testing.expect(try workspace.uniform(1));
    try workspace.have(1, 1);
    try workspace.bitfield(1, &.{0xc0});
    try std.testing.expectEqual(@as(u64, 2), workspace.generation);
    try workspace.have(1, 2);
    try std.testing.expectEqual([workers_max]u32{ 4, 3 }, workspace.owned_counts);
    try std.testing.expectEqual(@as(u32, 3), workspace.shared_count);
    try workspace.bitfield(0, &.{0xa0});
    try std.testing.expectEqual(@as(u64, 4), workspace.generation);
    try std.testing.expect(try workspace.uniform(0));
    try std.testing.expect(!try workspace.uniform(1));
    try workspace.remove(0);
    try std.testing.expectEqual(@as(u64, 5), workspace.generation);
    try std.testing.expectEqual(@as(u32, 0), workspace.shared_count);
    try std.testing.expect(try workspace.uniform(1));
    try workspace.have(0, 3);
    try std.testing.expect(try workspace.uniform(0));
    try workspace.have(0, 0);
    try std.testing.expect(!try workspace.uniform(0));
    try std.testing.expect(!try workspace.uniform(1));
    try std.testing.expectError(error.InvalidWorkerIndex, workspace.uniform(2));
    try workspace.reset(4);
    try std.testing.expectEqual(@as(u64, 0), workspace.generation);
    try std.testing.expectEqual([workers_max]u32{ 0, 0 }, workspace.owned_counts);
}

test "availability: generation saturation rolls back changes but permits duplicate updates" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.reset(3);
    try workspace.have(0, 0);
    workspace.generation = std.math.maxInt(u64);
    try workspace.have(0, 0);
    try workspace.bitfield(0, &.{0x80});
    try workspace.remove(1);
    try workspace.bitfield(1, &.{0});
    try workspace.remove(1);
    const previous = workspace;
    try std.testing.expectError(error.CounterExhausted, workspace.have(1, 1));
    try std.testing.expectError(error.CounterExhausted, workspace.bitfield(0, &.{0xc0}));
    try std.testing.expectError(error.CounterExhausted, workspace.bitfield(1, &.{0x40}));
    try std.testing.expectError(error.CounterExhausted, workspace.remove(0));
    try std.testing.expectEqualDeep(previous, workspace);
    try workspace.reset(3);
    try std.testing.expectEqual(@as(u64, 0), workspace.generation);
    try workspace.have(1, 1);
    try std.testing.expectEqual(@as(u64, 1), workspace.generation);
}

fn fuzz_availability(_: void, smith: *std.testing.Smith) !void {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const count: u32 = @intCast(smith.index(129));
    try workspace.reset(count);
    var model: [workers_max][128]bool = @splat(@splat(false));
    var active: [workers_max]bool = @splat(false);
    var generation: u64 = 0;
    for (0..256) |_| {
        const worker: u8 = @intCast(smith.index(workers_max));
        switch (smith.index(6)) {
            0 => {
                var bits: [16]u8 = @splat(0);
                var changed = false;
                for (0..count) |index| {
                    const has = smith.value(bool);
                    changed = changed or model[worker][index] != has;
                    model[worker][index] = has;
                    if (has) bits[index / 8] |= mask(index);
                }
                try workspace.bitfield(worker, bits[0 .. count / 8 + @intFromBool(count % 8 != 0)]);
                if (changed) generation += 1;
                active[worker] = true;
            },
            1 => if (count != 0) {
                const index = smith.index(count);
                try workspace.have(worker, @intCast(index));
                if (!model[worker][index]) generation += 1;
                model[worker][index] = true;
                active[worker] = true;
            },
            2 => {
                try workspace.remove(worker);
                if (std.mem.indexOfScalar(bool, &model[worker], true) != null) generation += 1;
                model[worker] = @splat(false);
                active[worker] = false;
            },
            3 => {
                try workspace.reset(count);
                model = @splat(@splat(false));
                active = @splat(false);
                generation = 0;
            },
            4 => if (count != 0) {
                const index = smith.index(count);
                try workspace.dont_have(worker, @intCast(index));
                if (model[worker][index]) generation += 1;
                model[worker][index] = false;
            },
            else => try fuzz_overflow(workspace, &model[worker], worker),
        }
        try std.testing.expectEqual(active, workspace.active);
        try std.testing.expectEqual(generation, workspace.generation);
        try test_model(workspace, model);
    }
}

fn fuzz_overflow(workspace: *Workspace, model: []const bool, worker: u8) !void {
    if (workspace.piece_count == 0) return;
    const generation = workspace.generation;
    workspace.generation = std.math.maxInt(u64);
    if (std.mem.indexOfScalar(bool, model[0..workspace.piece_count], false)) |index| {
        try std.testing.expectError(
            error.CounterExhausted,
            workspace.have(worker, @intCast(index)),
        );
    } else {
        try std.testing.expectError(error.CounterExhausted, workspace.remove(worker));
    }
    try std.testing.expectEqual(std.math.maxInt(u64), workspace.generation);
    workspace.generation = generation;
}

fn test_model(workspace: *Workspace, model: [workers_max][128]bool) !void {
    var owned: [workers_max]u32 = @splat(0);
    var shared: u32 = 0;
    for (workspace.rarity(), 0..) |actual, index| {
        var expected: u8 = 0;
        for (model, 0..) |peer, worker| {
            const stored = worker < workspace.peers_ready and
                present(&workspace.peers[worker], index);
            try std.testing.expectEqual(peer[index], stored);
            if (!peer[index]) continue;
            expected += 1;
            owned[worker] += 1;
        }
        if (expected == workers_max) shared += 1;
        try std.testing.expectEqual(expected, actual);
        try std.testing.expect(actual <= workers_max);
    }
    try std.testing.expectEqual(owned, workspace.owned_counts);
    try std.testing.expectEqual(shared, workspace.shared_count);
    for (0..workers_max) |worker| {
        var minimum: u8 = workers_max;
        var maximum: u8 = 0;
        for (0..workspace.piece_count) |index| {
            if (!model[worker][index]) continue;
            const copies = @intFromBool(model[0][index]) + @as(u8, @intFromBool(model[1][index]));
            minimum = @min(minimum, copies);
            maximum = @max(maximum, copies);
        }
        try std.testing.expectEqual(
            maximum == 0 or minimum == maximum,
            try workspace.uniform(@intCast(worker)),
        );
    }
}

test "availability: DontHave updates rarity summaries and generation idempotently" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.reset(4);
    try workspace.bitfield(0, &.{0xf0});
    try workspace.bitfield(1, &.{0xc0});
    try workspace.dont_have(0, 0);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 1, 1 }, workspace.rarity());
    try std.testing.expectEqual([workers_max]u32{ 3, 2 }, workspace.owned_counts);
    try std.testing.expectEqual(@as(u32, 1), workspace.shared_count);
    const before = workspace;
    try workspace.dont_have(0, 0);
    try std.testing.expectError(error.InvalidWorkerIndex, workspace.dont_have(2, 0));
    try std.testing.expectError(error.InvalidPieceIndex, workspace.dont_have(0, 4));
    try std.testing.expectEqualDeep(before, workspace);
    try workspace.dont_have(1, 1);
    try std.testing.expectEqual(@as(u32, 0), workspace.shared_count);
    try std.testing.expect(try workspace.uniform(0));
    try workspace.have(0, 0);
    try std.testing.expectEqual(@as(u32, 1), workspace.shared_count);
    try workspace.remove(1);
    try std.testing.expectEqualSlices(u8, &.{ 1, 1, 1, 1 }, workspace.rarity());
}

test "availability: DontHave saturation and invalid counters leave state unchanged" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.reset(2);
    try workspace.have(0, 0);
    workspace.generation = std.math.maxInt(u64);
    const before = workspace;
    try std.testing.expectError(error.CounterExhausted, workspace.dont_have(0, 0));
    try workspace.dont_have(0, 1);
    try std.testing.expectEqualDeep(before, workspace);
    workspace.generation = 1;
    workspace.counts[0] = 0;
    const invalid = workspace;
    try std.testing.expectError(error.InvalidAvailability, workspace.dont_have(0, 0));
    try std.testing.expectEqualDeep(invalid, workspace);
    try workspace.reset(2);
    try workspace.dont_have(1, 0);
    try std.testing.expect(!workspace.active[1]);
}
