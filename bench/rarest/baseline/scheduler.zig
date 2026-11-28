const std = @import("std");

pub const workers_max = 2;
pub const pieces_max = 65536;

pub const Scheduler = struct {
    piece_count: u32,
    verified: []u8,
    completed_count: u32,
    leases: [workers_max]?u32 = @splat(null),
    normal_cursor: [workers_max]u32 = @splat(0),

    pub fn init(piece_count: u32, verified: []u8) !Scheduler {
        if (piece_count > pieces_max) return error.TooManyPieces;
        const length = try validate_bitmap(piece_count, verified);
        var count: u32 = 0;
        for (verified[0..length]) |byte| count += @popCount(byte);
        return .{
            .piece_count = piece_count,
            .verified = verified[0..length],
            .completed_count = count,
        };
    }

    pub fn claim(
        self: *Scheduler,
        worker: u8,
        available: []const u8,
        window: u64,
    ) !?u32 {
        if (worker >= workers_max) return error.InvalidWorkerIndex;
        _ = try validate_bitmap(self.piece_count, available);
        const first: u32 = @intCast(window >> 32);
        const end: u32 = @truncate(window);
        if (first > end or end > self.piece_count) return error.InvalidPriorityWindow;
        if (self.leases[worker] != null) return error.WorkerBusy;
        if (self.complete()) return null;
        if (self.find(available, first, end)) |index| {
            self.leases[worker] = index;
            return index;
        }
        const cursor = @min(self.normal_cursor[worker], self.piece_count);
        const selected = self.find(available, cursor, self.piece_count) orelse
            self.find(available, 0, cursor) orelse return null;
        self.normal_cursor[worker] = if (selected + 1 == self.piece_count) 0 else selected + 1;
        self.leases[worker] = selected;
        return selected;
    }

    pub fn claim_rarest(
        self: *Scheduler,
        worker: u8,
        available: []const u8,
        window: u64,
        rarity: []const u8,
    ) !?u32 {
        if (worker >= workers_max) return error.InvalidWorkerIndex;
        _ = try validate_bitmap(self.piece_count, available);
        try validate_rarity(self.piece_count, available, rarity);
        const first: u32 = @intCast(window >> 32);
        const end: u32 = @truncate(window);
        if (first > end or end > self.piece_count) return error.InvalidPriorityWindow;
        if (self.leases[worker] != null) return error.WorkerBusy;
        if (self.complete()) return null;
        if (self.find(available, first, end)) |index| {
            self.leases[worker] = index;
            return index;
        }
        const cursor = @min(self.normal_cursor[worker], self.piece_count);
        const after_cursor = self.rarest_range(available, rarity, .{
            .first = cursor,
            .end = self.piece_count,
        }, null);
        const selected = self.rarest_range(available, rarity, .{
            .first = 0,
            .end = cursor,
        }, after_cursor) orelse return null;
        self.normal_cursor[worker] = if (selected + 1 == self.piece_count) 0 else selected + 1;
        self.leases[worker] = selected;
        return selected;
    }

    pub fn commit(self: *Scheduler, worker: u8, index: u32) !bool {
        if (worker >= workers_max) return error.InvalidWorkerIndex;
        if (index >= self.piece_count) return error.InvalidPieceIndex;
        if (self.leases[worker] != index) return error.InvalidPieceLease;
        if (has_piece(self.verified, index)) return error.PieceAlreadyVerified;
        if (self.completed_count >= self.piece_count) return error.InvalidPieceLease;
        mark(self.verified, index);
        self.completed_count += 1;
        self.leases[worker] = null;
        return self.complete();
    }

    pub fn release(self: *Scheduler, worker: u8) !void {
        if (worker >= workers_max) return error.InvalidWorkerIndex;
        self.leases[worker] = null;
    }

    pub fn complete(self: *const Scheduler) bool {
        return self.completed_count == self.piece_count;
    }

    fn find(self: *const Scheduler, available: []const u8, first: u32, end: u32) ?u32 {
        var byte_index = first / 8;
        const bytes_end = (end + 7) / 8;
        while (byte_index < bytes_end) : (byte_index += 1) {
            const eligible = self.eligible_byte(available, byte_index, .{
                .first = first,
                .end = end,
            });
            if (eligible != 0) return byte_index * 8 + @as(u32, @clz(eligible));
        }
        return null;
    }

    const Range = struct { first: u32, end: u32 };

    fn rarest_range(
        self: *const Scheduler,
        available: []const u8,
        rarity: []const u8,
        range: Range,
        previous: ?u32,
    ) ?u32 {
        var selected = previous;
        if (selected) |index| if (rarity[index] == 1) return index;
        var byte_index = range.first / 8;
        const bytes_end = (range.end + 7) / 8;
        while (byte_index < bytes_end) : (byte_index += 1) {
            var eligible = self.eligible_byte(available, byte_index, range);
            while (eligible != 0) {
                const index = byte_index * 8 + @as(u32, @clz(eligible));
                if (selected == null or rarity[index] < rarity[selected.?]) selected = index;
                if (rarity[index] == 1) return index;
                eligible &= ~piece_mask(index);
            }
        }
        return selected;
    }

    fn eligible_byte(
        self: *const Scheduler,
        available: []const u8,
        byte_index: u32,
        range: Range,
    ) u8 {
        var eligible = available[byte_index] & ~self.verified[byte_index];
        if (eligible == 0 or range.first == range.end) return 0;
        if (byte_index == range.first / 8) {
            eligible &= @as(u8, 0xff) >> @as(u3, @intCast(range.first % 8));
        }
        if (range.end - byte_index * 8 < 8) {
            const unused: u3 = @intCast(8 - (range.end - byte_index * 8));
            eligible &= @as(u8, 0xff) << unused;
        }
        for (self.leases) |lease| {
            if (lease) |index| {
                if (index / 8 == byte_index) eligible &= ~piece_mask(index);
            }
        }
        return eligible;
    }
};

fn validate_rarity(piece_count: u32, available: []const u8, rarity: []const u8) !void {
    if (rarity.len < piece_count) return error.BufferTooSmall;
    for (rarity[0..piece_count], 0..) |count, index| {
        if (count > workers_max or (count == 0 and has_piece(available, @intCast(index)))) {
            return error.InvalidAvailabilityCount;
        }
    }
}

fn validate_bitmap(piece_count: u32, bits: []const u8) !usize {
    const length = piece_count / 8 + @intFromBool(piece_count % 8 != 0);
    if (bits.len < length) return error.BufferTooSmall;
    if (piece_count % 8 != 0) {
        const unused: u3 = @intCast(8 - piece_count % 8);
        const mask = (@as(u8, 1) << unused) - 1;
        if (bits[length - 1] & mask != 0) return error.InvalidBitfield;
    }
    return length;
}

fn piece_mask(index: u32) u8 {
    return @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

fn has_piece(bits: []const u8, index: u32) bool {
    return bits[index / 8] & piece_mask(index) != 0;
}

fn mark(bits: []u8, index: u32) void {
    bits[index / 8] |= piece_mask(index);
}

test "scheduler: complementary peers own disjoint leases and complete exact pieces" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &bits);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0xa0}, 0));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(1, &.{0x50}, 0));
    try std.testing.expectError(error.WorkerBusy, scheduler.claim(0, &.{0xa0}, 0));
    try std.testing.expect(!try scheduler.commit(0, 0));
    try std.testing.expect(!try scheduler.commit(1, 1));
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xa0}, 0));
    try std.testing.expectEqual(@as(?u32, 3), try scheduler.claim(1, &.{0x50}, 0));
    try std.testing.expect(!try scheduler.commit(1, 3));
    try std.testing.expect(try scheduler.commit(0, 2));
    try std.testing.expectEqual(@as(u8, 0xf0), bits[0]);
    try std.testing.expectEqual(@as(?u32, null), try scheduler.claim(1, &.{0xf0}, 0));
}

test "scheduler: unavailable and leased pieces are skipped without losing released work" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0x80}, 0));
    try std.testing.expectEqual(@as(?u32, null), try scheduler.claim(1, &.{0x80}, 0));
    try scheduler.release(0);
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(1, &.{0x80}, 0));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(0, &.{0xe0}, 0));
    try scheduler.release(0);
    try std.testing.expect(!try scheduler.commit(1, 0));
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expect(!try scheduler.commit(0, 2));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expect(try scheduler.commit(0, 1));
}

test "scheduler: changed priorities precede normal order and preserve active leases" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(8, &bits);
    const window = (@as(u64, 2) << 32) | 5;
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xff}, window));
    try std.testing.expectEqual(@as(?u32, 3), try scheduler.claim(1, &.{0xff}, window));
    try scheduler.release(0);
    const changed = (@as(u64, 6) << 32) | 8;
    try std.testing.expectEqual(@as(?u32, 6), try scheduler.claim(0, &.{0xff}, changed));
    try std.testing.expect(!try scheduler.commit(1, 3));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(1, &.{0xff}, 0));
    try std.testing.expect(!try scheduler.commit(0, 6));
    try std.testing.expectEqual(@as(?u32, 7), try scheduler.claim(0, &.{0xff}, changed));
}

test "scheduler: resumed bitmap padding empty torrents and maximum capacity are checked" {
    var bits: [2]u8 = .{ 0xff, 0x80 };
    var scheduler = try Scheduler.init(9, &bits);
    try std.testing.expect(scheduler.complete());
    try std.testing.expectEqual(@as(u32, 9), scheduler.completed_count);
    bits[1] = 1;
    try std.testing.expectError(error.InvalidBitfield, Scheduler.init(9, &bits));
    try std.testing.expectError(error.BufferTooSmall, Scheduler.init(9, bits[0..1]));
    try std.testing.expectError(error.TooManyPieces, Scheduler.init(pieces_max + 1, &bits));
    var empty: [0]u8 = .{};
    var none = try Scheduler.init(0, &empty);
    try std.testing.expect(none.complete());
    try std.testing.expectEqual(@as(?u32, null), try none.claim(0, &.{}, 0));
    var maximum: [pieces_max / 8]u8 = @splat(0xff);
    const full = try Scheduler.init(pieces_max, &maximum);
    try std.testing.expect(full.complete());
    try std.testing.expectEqual(@as(u32, pieces_max), full.completed_count);
}

test "scheduler: hostile workers leases bitmaps and windows fail before mutation" {
    var bits: [2]u8 = .{ 0, 0 };
    var scheduler = try Scheduler.init(9, &bits);
    try std.testing.expectError(error.InvalidWorkerIndex, scheduler.claim(2, &bits, 0));
    try std.testing.expectError(error.InvalidWorkerIndex, scheduler.release(255));
    try std.testing.expectError(error.InvalidWorkerIndex, scheduler.commit(2, 0));
    try std.testing.expectError(error.InvalidPieceLease, scheduler.commit(0, 0));
    try std.testing.expectError(error.InvalidPieceIndex, scheduler.commit(0, 9));
    try std.testing.expectError(error.BufferTooSmall, scheduler.claim(0, &.{0xff}, 0));
    try std.testing.expectError(error.InvalidBitfield, scheduler.claim(0, &.{ 0xff, 1 }, 0));
    try std.testing.expectError(error.InvalidPriorityWindow, scheduler.claim(0, &bits, 10));
    try std.testing.expectError(
        error.InvalidPriorityWindow,
        scheduler.claim(0, &bits, (@as(u64, 8) << 32) | 7),
    );
    try std.testing.expectEqual(@as(u32, 0), scheduler.completed_count);
    try std.testing.expectEqual([workers_max]?u32{ null, null }, scheduler.leases);
}

test "scheduler: bounded fuzz preserves leases failures and changing priorities" {
    try std.testing.fuzz({}, fuzz_scheduler, .{});
}

fn fuzz_scheduler(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(129));
    var bits: [16]u8 = @splat(0);
    var available: [workers_max][16]u8 = @splat(@splat(0));
    var seen: [128]bool = @splat(false);
    for (0..count) |index| {
        for (&available) |*peer| if (smith.value(bool)) {
            mark(peer, @intCast(index));
        };
        if (smith.value(bool)) {
            mark(&bits, @intCast(index));
            seen[index] = true;
        }
    }
    var scheduler = try Scheduler.init(count, &bits);
    for (0..256) |_| {
        const worker: u8 = @intCast(smith.index(workers_max));
        if (scheduler.leases[worker]) |index| {
            if (smith.value(bool)) {
                try std.testing.expect(!seen[index]);
                _ = try scheduler.commit(worker, index);
                seen[index] = true;
            } else try scheduler.release(worker);
        } else {
            const first: u32 = @intCast(smith.index(count + 1));
            const end = first + @as(u32, @intCast(smith.index(count - first + 1)));
            const selected = try scheduler.claim(
                worker,
                &available[worker],
                (@as(u64, first) << 32) | end,
            );
            if (selected) |index| {
                try std.testing.expect(index < count and !seen[index]);
                try std.testing.expect(has_piece(&available[worker], index));
                try std.testing.expect(scheduler.leases[1 - worker] != index);
            }
        }
    }
    for (0..workers_max) |worker| try scheduler.release(@intCast(worker));
    for (0..count) |index| mark(&available[0], @intCast(index));
    for (0..count) |_| {
        const index = (try scheduler.claim(0, &available[0], 0)) orelse break;
        try std.testing.expect(!seen[index]);
        _ = try scheduler.commit(0, index);
        seen[index] = true;
    }
    try std.testing.expect(scheduler.complete());
    for (seen[0..count]) |verified| try std.testing.expect(verified);
}

test "scheduler: priority boundaries clip bytes and the final partial byte" {
    var bits: [3]u8 = .{ 0, 0, 0 };
    var scheduler = try Scheduler.init(17, &bits);
    const available = [_]u8{ 0xff, 0xff, 0x80 };
    const crossing = (@as(u64, 7) << 32) | 10;
    try std.testing.expectEqual(@as(?u32, 7), try scheduler.claim(0, &available, crossing));
    try std.testing.expectEqual(@as(?u32, 8), try scheduler.claim(1, &available, crossing));
    try std.testing.expect(!try scheduler.commit(0, 7));
    try scheduler.release(1);
    const tail = (@as(u64, 16) << 32) | 17;
    try std.testing.expectEqual(@as(?u32, 16), try scheduler.claim(0, &available, tail));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(1, &available, tail));
    try std.testing.expect(!try scheduler.commit(0, 16));
    try std.testing.expect(!try scheduler.commit(1, 0));
    try std.testing.expectEqual(@as(?u32, 8), try scheduler.claim(1, &available, crossing));
}

test "rarest scheduler: minimum rarity precedes cursor and ties rotate with exclusive leases" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &bits);
    const rarity = [_]u8{ 2, 2, 1, 1 };
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim_rarest(0, &.{0xf0}, 0, &rarity));
    try std.testing.expectEqual(@as(?u32, 3), try scheduler.claim_rarest(1, &.{0xf0}, 0, &rarity));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim_rarest(0, &.{0xf0}, 0, &rarity));
    try std.testing.expect(!try scheduler.commit(1, 3));
    try std.testing.expect(!try scheduler.commit(0, 2));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_rarest(0, &.{0xf0}, 0, &rarity));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim_rarest(0, &.{0xf0}, 0, &rarity));
}

test "rarest scheduler: sequential stream window overrides rarity without revoking active leases" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(8, &bits);
    const rarity = [_]u8{ 1, 1, 1, 2, 2, 2, 1, 1 };
    const first_window = (@as(u64, 3) << 32) | 6;
    try std.testing.expectEqual(
        @as(?u32, 3),
        try scheduler.claim_rarest(0, &.{0xff}, first_window, &rarity),
    );
    const next_window = (@as(u64, 4) << 32) | 7;
    try std.testing.expectEqual(
        @as(?u32, 4),
        try scheduler.claim_rarest(1, &.{0xff}, next_window, &rarity),
    );
    try std.testing.expectEqual(@as(?u32, 3), scheduler.leases[0]);
    try scheduler.release(1);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_rarest(1, &.{0xff}, 0, &rarity));
    try std.testing.expect(!try scheduler.commit(0, 3));
    try std.testing.expect(!try scheduler.commit(1, 0));
}

test "rarest scheduler: resumed unavailable and leased pieces cannot become rare candidates" {
    var bits: [2]u8 = .{ 0x80, 0 };
    var scheduler = try Scheduler.init(9, &bits);
    const rarity = [_]u8{ 1, 2, 1, 2, 1, 2, 1, 2, 1 };
    try std.testing.expectEqual(
        @as(?u32, 8),
        try scheduler.claim_rarest(0, &.{ 0xc0, 0x80 }, 0, &rarity),
    );
    try std.testing.expectEqual(
        @as(?u32, 1),
        try scheduler.claim_rarest(1, &.{ 0xc0, 0x80 }, 0, &rarity),
    );
    try std.testing.expect(!try scheduler.commit(0, 8));
    try scheduler.release(1);
    const tail = (@as(u64, 8) << 32) | 9;
    try std.testing.expectEqual(
        @as(?u32, 1),
        try scheduler.claim_rarest(0, &.{ 0xc0, 0x80 }, tail, &rarity),
    );
    try std.testing.expectEqual(
        @as(?u32, null),
        try scheduler.claim_rarest(1, &.{ 0xc0, 0x80 }, 0, &rarity),
    );
}

test "rarest scheduler: hostile rarity vectors fail atomically even with a stream candidate" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    const before = scheduler;
    const window = (@as(u64, 1) << 32) | 2;
    try std.testing.expectError(
        error.InvalidWorkerIndex,
        scheduler.claim_rarest(2, &.{0xe0}, window, &.{ 1, 1, 1 }),
    );
    try std.testing.expectError(
        error.InvalidPriorityWindow,
        scheduler.claim_rarest(0, &.{0xe0}, 4, &.{ 1, 1, 1 }),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        scheduler.claim_rarest(0, &.{0xe0}, window, &.{ 1, 1 }),
    );
    try std.testing.expectError(
        error.InvalidAvailabilityCount,
        scheduler.claim_rarest(0, &.{0xe0}, window, &.{ 1, 1, 3 }),
    );
    try std.testing.expectError(
        error.InvalidAvailabilityCount,
        scheduler.claim_rarest(0, &.{0xe0}, window, &.{ 1, 1, 0 }),
    );
    try std.testing.expectError(
        error.InvalidAvailabilityCount,
        scheduler.claim_rarest(0, &.{0x40}, window, &.{ 1, 1, 255 }),
    );
    try std.testing.expectError(
        error.InvalidBitfield,
        scheduler.claim_rarest(0, &.{0xe1}, window, &.{ 1, 1, 1 }),
    );
    try std.testing.expectEqualDeep(before, scheduler);
    try std.testing.expectEqual(@as(u8, 0), bits[0]);
}

test "rarest scheduler: empty and maximum capacities remain caller bounded" {
    var empty: [0]u8 = .{};
    var none = try Scheduler.init(0, &empty);
    try std.testing.expect((try none.claim_rarest(0, &.{}, 0, &.{})) == null);
    var bits: [pieces_max / 8]u8 = @splat(0xff);
    bits[bits.len - 1] = 0xfe;
    const rarity: [pieces_max]u8 = @splat(1);
    var available: [pieces_max / 8]u8 = @splat(0);
    available[available.len - 1] = 1;
    var scheduler = try Scheduler.init(pieces_max, &bits);
    try std.testing.expectEqual(
        @as(?u32, pieces_max - 1),
        try scheduler.claim_rarest(0, &available, 0, &rarity),
    );
}

test "rarest scheduler: seeded rarity changes match independent selection" {
    try std.testing.fuzz({}, fuzz_rarest_scheduler, .{});
}

fn model_rarest(
    scheduler: Scheduler,
    worker: u8,
    available: []const u8,
    rarity: []const u8,
    window: u64,
) ?u32 {
    const first: u32 = @intCast(window >> 32);
    const end: u32 = @truncate(window);
    for (first..end) |offset| {
        const index: u32 = @intCast(offset);
        if (model_eligible(scheduler, available, index)) return index;
    }
    var selected: ?u32 = null;
    for (0..scheduler.piece_count) |offset| {
        const index: u32 = @intCast((scheduler.normal_cursor[worker] + offset) %
            scheduler.piece_count);
        if (!model_eligible(scheduler, available, index)) continue;
        if (selected == null or rarity[index] < rarity[selected.?]) selected = index;
    }
    return selected;
}

fn model_eligible(scheduler: Scheduler, available: []const u8, index: u32) bool {
    if (!has_piece(available, index) or has_piece(scheduler.verified, index)) return false;
    for (scheduler.leases) |lease| if (lease == index) return false;
    return true;
}

fn fuzz_rarest_scheduler(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(129));
    var bits: [16]u8 = @splat(0);
    var available: [16]u8 = @splat(0);
    var rarity: [128]u8 = @splat(0);
    var scheduler = try Scheduler.init(count, &bits);
    for (0..256) |_| {
        for (0..count) |index| {
            rarity[index] = @intCast(smith.index(workers_max + 1));
            const mask = piece_mask(@intCast(index));
            if (rarity[index] != 0 and smith.value(bool)) {
                available[index / 8] |= mask;
            } else available[index / 8] &= ~mask;
        }
        const worker: u8 = @intCast(smith.index(workers_max));
        if (scheduler.leases[worker]) |index| {
            if (smith.value(bool)) {
                _ = try scheduler.commit(worker, index);
            } else try scheduler.release(worker);
        } else {
            const first: u32 = @intCast(smith.index(count + 1));
            const end = first + @as(u32, @intCast(smith.index(count - first + 1)));
            const window = (@as(u64, first) << 32) | end;
            const expected = model_rarest(scheduler, worker, &available, &rarity, window);
            const selected = try scheduler.claim_rarest(worker, &available, window, &rarity);
            try std.testing.expectEqual(expected, selected);
            if (selected) |index| {
                try std.testing.expect(!has_piece(&bits, index));
                try std.testing.expect(scheduler.leases[1 - worker] != index);
            }
        }
    }
}
