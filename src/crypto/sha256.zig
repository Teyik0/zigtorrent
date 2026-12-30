const std = @import("std");
const builtin = @import("builtin");
const sha_instructions = @import("sha_instructions.zig");
const sha_x86 = @import("sha_x86.zig");
const Standard = std.crypto.hash.sha2.Sha256;

const accelerated = sha_instructions.supported and builtin.cpu.arch == .x86_64;
const length_bytes = @sizeOf(u64);

pub const Sha256 = struct {
    pub const block_length = Standard.block_length;
    pub const digest_length = Standard.digest_length;
    pub const Options = Standard.Options;

    state: Standard,

    pub fn init(options: Options) Sha256 {
        return .{ .state = Standard.init(options) };
    }

    pub fn hash(bytes: []const u8, output: *[digest_length]u8, options: Options) void {
        var value = Sha256.init(options);
        value.update(bytes);
        value.final(output);
    }

    pub fn update(self: *Sha256, bytes: []const u8) void {
        if (!accelerated or !sha_instructions.available()) return self.state.update(bytes);
        var offset: usize = 0;
        if (self.state.buf_len != 0) {
            offset = @min(bytes.len, block_length - @as(usize, self.state.buf_len));
            @memcpy(self.state.buf[self.state.buf_len..][0..offset], bytes[0..offset]);
            self.state.buf_len += @intCast(offset);
            if (self.state.buf_len == block_length) {
                sha_x86.sha256_rounds(&self.state.s, &self.state.buf);
                self.state.buf_len = 0;
            }
        }
        const whole_bytes = (bytes.len - offset) / block_length * block_length;
        if (whole_bytes != 0)
            sha_x86.sha256_rounds(&self.state.s, bytes[offset..][0..whole_bytes]);
        const tail = bytes[offset + whole_bytes ..];
        @memcpy(self.state.buf[self.state.buf_len..][0..tail.len], tail);
        self.state.buf_len += @intCast(tail.len);
        self.state.total_len += bytes.len;
    }

    pub fn final(self: *Sha256, output: *[digest_length]u8) void {
        if (!accelerated or !sha_instructions.available()) return self.state.final(output);
        var tail: [2 * block_length]u8 = undefined;
        const rest = self.state.buf[0..self.state.buf_len];
        const tail_bytes = pad(&tail, rest, self.state.total_len);
        sha_x86.sha256_rounds(&self.state.s, tail[0..tail_bytes]);
        write_digest(self.state.s, output);
    }
};

pub fn pad(tail: *[2 * Sha256.block_length]u8, rest: []const u8, message_bytes: u64) usize {
    std.debug.assert(rest.len < Sha256.block_length);
    const tail_bytes: usize = if (rest.len + 1 + length_bytes > Sha256.block_length)
        2 * Sha256.block_length
    else
        Sha256.block_length;
    @memset(tail, 0);
    @memcpy(tail[0..rest.len], rest);
    tail[rest.len] = 0x80;
    const length_field = tail[tail_bytes - length_bytes ..][0..length_bytes];
    std.mem.writeInt(u64, length_field, message_bytes * 8, .big);
    return tail_bytes;
}

pub fn write_digest(state: [8]u32, output: *[Sha256.digest_length]u8) void {
    for (state, 0..) |word, index|
        std.mem.writeInt(u32, output[index * 4 ..][0..4], word, .big);
}

pub const round_constants: [64]u32 align(16) = .{
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

test "SHA256: vectors match standard digests" {
    try check_digest("");
    try check_digest("abc");
    const bytes = try std.testing.allocator.alloc(u8, 1000000);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 'a');
    try check_digest(bytes);
}

test "SHA256: fragmented unaligned inputs at padding boundaries match standard digests" {
    var bytes: [4112]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @truncate(index * 17 + index / 31);
    for (0..16) |offset| {
        for ([_]usize{ 0, 1, 55, 56, 63, 64, 65, 119, 120, 127, 128, 129, 4096 }) |length| {
            const input = bytes[offset..][0..length];
            try check_digest(input);
            var value: Sha256 = .init(.{});
            var cursor: usize = 0;
            while (cursor < input.len) {
                const count = @min(input.len - cursor, 17);
                value.update(input[cursor..][0..count]);
                value.update("");
                cursor += count;
            }
            var expected: [Sha256.digest_length]u8 = undefined;
            var actual: [Sha256.digest_length]u8 = undefined;
            Standard.hash(input, &expected, .{});
            value.final(&actual);
            try std.testing.expectEqual(expected, actual);
        }
    }
}

test "SHA256: digests computed while compiling match standard digests" {
    const digest = comptime digest: {
        @setEvalBranchQuota(100_000);
        var output: [Sha256.digest_length]u8 = undefined;
        Sha256.hash("abc", &output, .{});
        break :digest output;
    };
    var expected: [Sha256.digest_length]u8 = undefined;
    Standard.hash("abc", &expected, .{});
    try std.testing.expectEqual(expected, digest);
}

fn check_digest(bytes: []const u8) !void {
    var expected: [Sha256.digest_length]u8 = undefined;
    var actual: [Sha256.digest_length]u8 = undefined;
    Standard.hash(bytes, &expected, .{});
    Sha256.hash(bytes, &actual, .{});
    try std.testing.expectEqual(expected, actual);
}
