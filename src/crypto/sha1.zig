const std = @import("std");
const builtin = @import("builtin");
const Standard = std.crypto.hash.Sha1;
const Words = @Vector(4, u32);
const Working = struct { abcd: Words, e: Words };

pub const hardware_enabled = builtin.cpu.arch == .aarch64 and
    builtin.zig_backend == .stage2_llvm and builtin.cpu.has(.aarch64, .sha2);

pub const Sha1 = struct {
    pub const block_length = Standard.block_length;
    pub const digest_length = Standard.digest_length;
    pub const Options = Standard.Options;

    state: Standard,

    pub fn init(options: Options) Sha1 {
        return .{ .state = Standard.init(options) };
    }

    pub fn hash(bytes: []const u8, output: *[digest_length]u8, options: Options) void {
        var value = Sha1.init(options);
        value.update(bytes);
        value.final(output);
    }

    pub fn update(self: *Sha1, bytes: []const u8) void {
        if (!hardware_enabled or @inComptime()) return self.state.update(bytes);
        var offset: usize = 0;
        if (self.state.buf_len != 0) {
            const count = @min(bytes.len, block_length - @as(usize, self.state.buf_len));
            @memcpy(self.state.buf[self.state.buf_len..][0..count], bytes[0..count]);
            self.state.buf_len += @intCast(count);
            offset = count;
            if (self.state.buf_len == block_length) {
                round_hardware(&self.state.s, &self.state.buf);
                self.state.buf_len = 0;
            }
        }
        while (bytes.len - offset >= block_length) : (offset += block_length) {
            round_hardware(&self.state.s, bytes[offset..][0..block_length]);
        }
        const tail = bytes[offset..];
        @memcpy(self.state.buf[self.state.buf_len..][0..tail.len], tail);
        self.state.buf_len += @intCast(tail.len);
        self.state.total_len += bytes.len;
    }

    pub fn final(self: *Sha1, output: *[digest_length]u8) void {
        self.state.final(output);
    }

    pub fn final_result(self: *Sha1) [digest_length]u8 {
        var output: [digest_length]u8 = undefined;
        self.final(&output);
        return output;
    }

    pub fn peek(self: Sha1) [digest_length]u8 {
        var copy = self;
        return copy.final_result();
    }
};

fn round_hardware(state: *[5]u32, block: *const [64]u8) void {
    var words: [4]Words = undefined;
    inline for (0..16) |index| {
        words[index / 4][index % 4] = std.mem.readInt(u32, block[index * 4 ..][0..4], .big);
    }
    var working = Working{ .abcd = state[0..4].*, .e = .{ state[4], 0, 0, 0 } };
    inline for (0..20) |group| {
        const index = group % 4;
        if (group >= 4) {
            words[index] = asm (
                \\sha1su0.4s %[result], %[next], %[middle]
                \\sha1su1.4s %[result], %[last]
                : [result] "=&w" (-> Words),
                : [_] "0" (words[index]),
                  [next] "w" (words[(index + 1) % 4]),
                  [middle] "w" (words[(index + 2) % 4]),
                  [last] "w" (words[(index + 3) % 4]),
            );
        }
        const constants = [_]u32{ 0x5a827999, 0x6ed9eba1, 0x8f1bbcdc, 0xca62c1d6 };
        const constant = constants[group / 5];
        const operation = if (group < 5) "sha1c" else if (group < 10 or group >= 15)
            "sha1p"
        else
            "sha1m";
        update_four(operation, group, &working, words[index] +% @as(Words, @splat(constant)));
    }
    state[0..4].* = working.abcd +% @as(Words, state[0..4].*);
    state[4] +%= working.e[0];
}

fn update_four(
    comptime operation: []const u8,
    comptime group: usize,
    working: *Working,
    words: Words,
) void {
    var abcd = working.abcd;
    var e = working.e;
    if (group % 2 == 0) {
        asm volatile ("mov.16b v0, v1\n" ++ operation ++
                ".4s v1, s2, %[words]\nsha1h s0, s0"
            : [abcd] "=&{v1}" (abcd),
              [e] "=&{v0}" (e),
            : [_] "0" (abcd),
              [old_e] "{v2}" (e),
              [words] "w" (words),
        );
    } else {
        asm volatile ("mov.16b v2, v1\n" ++ operation ++
                ".4s v1, s0, %[words]\nsha1h s2, s2"
            : [abcd] "=&{v1}" (abcd),
              [e] "=&{v2}" (e),
            : [_] "0" (abcd),
              [old_e] "{v0}" (e),
              [words] "w" (words),
        );
    }
    working.* = .{ .abcd = abcd, .e = e };
}

test "SHA1: empty abc and million-byte vectors match standard digests" {
    try check_digest("");
    try check_digest("abc");
    const bytes = try std.testing.allocator.alloc(u8, 1000000);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 'a');
    try check_digest(bytes);
}

test "SHA1: unaligned inputs padding boundaries empty updates and peek retain exact state" {
    var bytes: [4112]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @truncate(index * 17 + index / 31);
    for (0..16) |offset| {
        for ([_]usize{ 0, 1, 55, 56, 63, 64, 65, 127, 128, 129, 4096 }) |length| {
            const input = bytes[offset..][0..length];
            try check_digest(input);
            var value = Sha1.init(.{});
            var cursor: usize = 0;
            while (cursor < input.len) {
                const count = @min(input.len - cursor, 17);
                value.update(input[cursor..][0..count]);
                value.update("");
                cursor += count;
                var expected: [20]u8 = undefined;
                Standard.hash(input[0..cursor], &expected, .{});
                try std.testing.expectEqual(expected, value.peek());
            }
            var expected: [20]u8 = undefined;
            Standard.hash(input, &expected, .{});
            try std.testing.expectEqual(expected, value.final_result());
        }
    }
}

fn check_digest(bytes: []const u8) !void {
    var expected: [20]u8 = undefined;
    var actual: [20]u8 = undefined;
    Standard.hash(bytes, &expected, .{});
    Sha1.hash(bytes, &actual, .{});
    try std.testing.expectEqual(expected, actual);
}

test "SHA1: bounded fragmented messages retain standard digest fuzz" {
    try std.testing.fuzz({}, fuzz_digest, .{});
}

fn fuzz_digest(_: void, smith: *std.testing.Smith) !void {
    var bytes: [32784]u8 = undefined;
    const offset = smith.index(16);
    const length = smith.slice(bytes[offset..][0..32768]);
    const input = bytes[offset..][0..length];
    var expected: [20]u8 = undefined;
    Standard.hash(input, &expected, .{});
    var value = Sha1.init(.{});
    var cursor: usize = 0;
    while (cursor < input.len) {
        const count = @min(input.len - cursor, 1 + smith.index(1024));
        value.update(input[cursor..][0..count]);
        cursor += count;
        if (smith.value(bool)) value.update("");
    }
    try std.testing.expectEqual(expected, value.peek());
    try std.testing.expectEqual(expected, value.final_result());
}
