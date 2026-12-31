const std = @import("std");
const builtin = @import("builtin");
const sha_instructions = @import("sha_instructions.zig");
const sha_x86 = @import("sha_x86.zig");
const Standard = std.crypto.hash.Sha1;

pub const hardware_enabled = sha_instructions.available;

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
        if (!sha_instructions.supported or !hardware_enabled()) return self.state.update(bytes);
        var offset: usize = 0;
        if (self.state.buf_len != 0) {
            const count = @min(bytes.len, block_length - @as(usize, self.state.buf_len));
            @memcpy(self.state.buf[self.state.buf_len..][0..count], bytes[0..count]);
            self.state.buf_len += @intCast(count);
            offset = count;
            if (self.state.buf_len == block_length) {
                rounds_hardware(&self.state.s, &self.state.buf);
                self.state.buf_len = 0;
            }
        }
        const whole_len = (bytes.len - offset) / block_length * block_length;
        if (whole_len != 0) rounds_hardware(&self.state.s, bytes[offset..][0..whole_len]);
        offset += whole_len;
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

fn rounds_hardware(state: *[5]u32, bytes: []const u8) void {
    switch (builtin.cpu.arch) {
        .x86_64 => sha_x86.sha1_rounds(state, bytes),
        .aarch64 => rounds_aarch64(state, bytes),
        else => comptime unreachable,
    }
}

fn rounds_aarch64(state: *[5]u32, bytes: []const u8) void {
    std.debug.assert(bytes.len != 0 and bytes.len % Standard.block_length == 0);
    const constants = [4]u32{ 0x5a827999, 0x6ed9eba1, 0x8f1bbcdc, 0xca62c1d6 };
    var source = bytes.ptr;
    var blocks_left = bytes.len / Standard.block_length;
    asm volatile (rounds_enter ++ rounds_body ++ rounds_leave
        : [source] "+r" (source),
          [blocks] "+r" (blocks_left),
        : [state] "r" (state),
          [constants] "r" (&constants),
        : rounds_clobbers);
}

const rounds_clobbers: std.builtin.assembly.Clobbers = .{
    .memory = true,
    .nzcv = true,
    .v0 = true,
    .v1 = true,
    .v2 = true,
    .v4 = true,
    .v5 = true,
    .v6 = true,
    .v7 = true,
    .v16 = true,
    .v17 = true,
    .v18 = true,
    .v19 = true,
    .v20 = true,
    .v22 = true,
    .v23 = true,
};

const rounds_enter =
    \\.arch_extension sha2
    \\ldr q0, [%[state]]
    \\ldr s1, [%[state], #16]
    \\ld4r {v16.4s, v17.4s, v18.4s, v19.4s}, [%[constants]]
    \\1:
    \\ld1 {v4.16b, v5.16b, v6.16b, v7.16b}, [%[source]], #64
    \\mov v22.16b, v0.16b
    \\mov v23.16b, v1.16b
    \\rev32 v4.16b, v4.16b
    \\rev32 v5.16b, v5.16b
    \\rev32 v6.16b, v6.16b
    \\rev32 v7.16b, v7.16b
    \\
;

const rounds_leave =
    \\add v0.4s, v0.4s, v22.4s
    \\add v1.4s, v1.4s, v23.4s
    \\subs %[blocks], %[blocks], #1
    \\b.ne 1b
    \\str q0, [%[state]]
    \\str s1, [%[state], #16]
;

const rounds_body = body: {
    @setEvalBranchQuota(1_000_000);
    var text: []const u8 = "";
    for (0..20) |group| {
        const operation = if (group < 5) "sha1c" else if (group < 10 or group >= 15)
            "sha1p"
        else
            "sha1m";
        text = text ++ std.fmt.comptimePrint(
            "add v20.4s, v{d}.4s, v{d}.4s\nsha1h s{d}, s0\n{s} q0, s{d}, v20.4s\n",
            .{ 4 + group % 4, 16 + group / 5, 2 - group % 2, operation, 1 + group % 2 },
        );
        if (group >= 16) continue;
        text = text ++ std.fmt.comptimePrint(
            "sha1su0 v{d}.4s, v{d}.4s, v{d}.4s\nsha1su1 v{d}.4s, v{d}.4s\n",
            .{
                4 + group % 4,
                4 + (group + 1) % 4,
                4 + (group + 2) % 4,
                4 + group % 4,
                4 + (group + 3) % 4,
            },
        );
    }
    break :body text;
};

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
        for ([_]usize{ 0, 1, 55, 56, 63, 64, 65, 119, 120, 127, 128, 129, 4096 }) |length| {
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
