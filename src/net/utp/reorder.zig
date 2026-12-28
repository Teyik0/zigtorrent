const std = @import("std");

pub fn Slots(comptime slots_max: u16) type {
    comptime std.debug.assert(std.math.isPowerOfTwo(slots_max) and slots_max % 64 == 0);
    comptime std.debug.assert(slots_max >= 128);
    return struct {
        const Self = @This();
        const words_max = slots_max / 64;
        pub const sack_bytes_max: u16 = @min(248, slots_max / 8 - 8);
        pub const Index = std.math.IntFittingRange(0, slots_max - 1);

        words: [words_max]u64 = @splat(0),
        count: u16 = 0,

        pub fn active(self: *const Self, slot: Index) bool {
            return self.words[slot / 64] & bit_of(slot) != 0;
        }

        pub fn insert(self: *Self, slot: Index) void {
            std.debug.assert(!self.active(slot));
            self.words[slot / 64] |= bit_of(slot);
            self.count += 1;
        }

        pub fn remove(self: *Self, slot: Index) void {
            std.debug.assert(self.active(slot) and self.count != 0);
            self.words[slot / 64] &= ~bit_of(slot);
            self.count -= 1;
        }

        pub fn selective_ack(self: *const Self, first: Index, output: []u8) []const u8 {
            std.debug.assert(output.len % 8 == 0 and output.len <= sack_bytes_max);
            if (self.count == 0) return &.{};
            var length: usize = 0;
            for (0..output.len / 8) |index| {
                const word = self.word_at(first +% @as(Index, @intCast(index * 64)));
                std.mem.writeInt(u64, output[index * 8 ..][0..8], word, .little);
                if (word != 0) length = (index + 1) * 8;
            }
            return output[0..length];
        }

        fn word_at(self: *const Self, first: Index) u64 {
            const shift: u6 = @truncate(first);
            const low = self.words[first / 64] >> shift;
            if (shift == 0) return low;
            const high = self.words[(first / 64 + 1) % words_max];
            return low | high << @intCast(64 - @as(u7, shift));
        }

        fn bit_of(slot: Index) u64 {
            return @as(u64, 1) << @as(u6, @truncate(slot));
        }
    };
}

test "uTP reorder: selective acknowledgements match a per slot model at every rotation" {
    const Bank = Slots(1024);
    var random = std.Random.DefaultPrng.init(0x5ac);
    for (0..1024) |rotation| {
        const first: Bank.Index = @intCast(rotation);
        var bank: Bank = .{};
        var expected: [Bank.sack_bytes_max]u8 = @splat(0);
        var length: usize = 0;
        for (0..random.random().uintLessThan(usize, 12)) |_| {
            const distance = random.random().uintLessThan(u16, Bank.sack_bytes_max * 8);
            const slot = first +% @as(Bank.Index, @intCast(distance));
            if (bank.active(slot)) continue;
            bank.insert(slot);
            expected[distance / 8] |= @as(u8, 1) << @intCast(distance % 8);
            length = @max(length, (distance / 64 + 1) * 8);
        }
        var output: [Bank.sack_bytes_max]u8 = undefined;
        try std.testing.expectEqualSlices(
            u8,
            expected[0..length],
            bank.selective_ack(first, &output),
        );
        for (0..1024) |slot| {
            if (bank.active(@intCast(slot))) bank.remove(@intCast(slot));
        }
        try std.testing.expectEqual(@as(usize, 0), bank.selective_ack(first, &output).len);
    }
}
