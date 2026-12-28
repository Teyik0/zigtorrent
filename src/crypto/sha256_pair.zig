const std = @import("std");
const builtin = @import("builtin");
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const hardware_enabled = builtin.cpu.arch == .aarch64 and
    builtin.zig_backend == .stage2_llvm and builtin.cpu.has(.aarch64, .sha2);

pub const Digest = [Sha256.digest_length]u8;
const block_bytes = Sha256.block_length;
const State = [8]u32;
const length_bytes = @sizeOf(u64);

pub fn hash(first: []const u8, second: []const u8, output: *[2]Digest) void {
    if (!hardware_enabled or first.len != second.len) {
        Sha256.hash(first, &output[0], .{});
        Sha256.hash(second, &output[1], .{});
        return;
    }
    var states: [2]State = @splat(initial_state);
    const whole_bytes = first.len / block_bytes * block_bytes;
    if (whole_bytes != 0)
        rounds(&states, first[0..whole_bytes], second[0..whole_bytes]);
    var tails: [2][2 * block_bytes]u8 = undefined;
    const tail_bytes = pad(&tails[0], first, whole_bytes);
    _ = pad(&tails[1], second, whole_bytes);
    rounds(&states, tails[0][0..tail_bytes], tails[1][0..tail_bytes]);
    for (output, states) |*digest, state| {
        for (state, 0..) |word, index|
            std.mem.writeInt(u32, digest[index * 4 ..][0..4], word, .big);
    }
}

fn pad(tail: *[2 * block_bytes]u8, bytes: []const u8, whole_bytes: usize) usize {
    const rest = bytes[whole_bytes..];
    const tail_bytes: usize = if (rest.len + 1 + length_bytes > block_bytes)
        2 * block_bytes
    else
        block_bytes;
    @memset(tail, 0);
    @memcpy(tail[0..rest.len], rest);
    tail[rest.len] = 0x80;
    const length_field = tail[tail_bytes - length_bytes ..][0..length_bytes];
    std.mem.writeInt(u64, length_field, @as(u64, bytes.len) * 8, .big);
    return tail_bytes;
}

fn rounds(states: *[2]State, first: []const u8, second: []const u8) void {
    std.debug.assert(first.len == second.len);
    std.debug.assert(first.len != 0 and first.len % block_bytes == 0);
    var first_source = first.ptr;
    var second_source = second.ptr;
    var blocks_left = first.len / block_bytes;
    var constants: [*]const u32 = &round_constants;
    asm volatile (rounds_text
        : [first] "+r" (first_source),
          [second] "+r" (second_source),
          [blocks] "+r" (blocks_left),
          [constants] "+r" (constants),
        : [first_state] "r" (&states[0]),
          [second_state] "r" (&states[1]),
        : rounds_clobbers);
}

const Lane = struct {
    source: []const u8,
    state: []const u8,
    low: u8,
    high: u8,
    saved: u8,
    words: u8,
    scheduled: u8,
    previous: u8,
};

const lanes = [2]Lane{ .{
    .source = "first",
    .state = "first_state",
    .low = 0,
    .high = 1,
    .saved = 24,
    .words = 4,
    .scheduled = 21,
    .previous = 22,
}, .{
    .source = "second",
    .state = "second_state",
    .low = 2,
    .high = 3,
    .saved = 26,
    .words = 16,
    .scheduled = 23,
    .previous = 28,
} };

const rounds_text = text: {
    @setEvalBranchQuota(1_000_000);
    var text: []const u8 = "";
    for (lanes) |lane| text = text ++ move_state("ldp", lane);
    text = text ++ "1:\n";
    for (lanes) |lane| text = text ++ load_words(lane);
    for (0..16) |group| {
        text = text ++ "ldr q20, [%[constants]], #16\n";
        for (lanes) |lane| text = text ++ four_rounds(lane, group);
    }
    for (lanes) |lane| text = text ++ std.fmt.comptimePrint(
        "add v{d}.4s, v{d}.4s, v{d}.4s\nadd v{d}.4s, v{d}.4s, v{d}.4s\n",
        .{ lane.low, lane.low, lane.saved, lane.high, lane.high, lane.saved + 1 },
    );
    text = text ++ "sub %[constants], %[constants], #256\n";
    text = text ++ "subs %[blocks], %[blocks], #1\nb.ne 1b\n";
    for (lanes) |lane| text = text ++ move_state("stp", lane);
    break :text text;
};

fn move_state(comptime operation: []const u8, comptime lane: Lane) []const u8 {
    return std.fmt.comptimePrint(
        "{s} q{d}, q{d}, [%[{s}]]\n",
        .{ operation, lane.low, lane.high, lane.state },
    );
}

fn load_words(comptime lane: Lane) []const u8 {
    comptime var text: []const u8 = std.fmt.comptimePrint(
        "ld1 {{v{d}.16b, v{d}.16b, v{d}.16b, v{d}.16b}}, [%[{s}]], #64\n",
        .{ lane.words, lane.words + 1, lane.words + 2, lane.words + 3, lane.source },
    );
    text = text ++ std.fmt.comptimePrint(
        "mov v{d}.16b, v{d}.16b\nmov v{d}.16b, v{d}.16b\n",
        .{ lane.saved, lane.low, lane.saved + 1, lane.high },
    );
    for (lane.words..lane.words + 4) |word| text = text ++ std.fmt.comptimePrint(
        "rev32 v{d}.16b, v{d}.16b\n",
        .{ word, word },
    );
    return text;
}

fn four_rounds(comptime lane: Lane, comptime group: usize) []const u8 {
    const words = [4]usize{
        lane.words + group % 4,
        lane.words + (group + 1) % 4,
        lane.words + (group + 2) % 4,
        lane.words + (group + 3) % 4,
    };
    const scheduled = group < 12;
    comptime var text: []const u8 = std.fmt.comptimePrint(
        "add v{d}.4s, v{d}.4s, v20.4s\nmov v{d}.16b, v{d}.16b\n",
        .{ lane.scheduled, words[0], lane.previous, lane.low },
    );
    if (scheduled) text = text ++ std.fmt.comptimePrint(
        "sha256su0 v{d}.4s, v{d}.4s\n",
        .{ words[0], words[1] },
    );
    text = text ++ std.fmt.comptimePrint(
        "sha256h q{d}, q{d}, v{d}.4s\nsha256h2 q{d}, q{d}, v{d}.4s\n",
        .{ lane.low, lane.high, lane.scheduled, lane.high, lane.previous, lane.scheduled },
    );
    if (scheduled) text = text ++ std.fmt.comptimePrint(
        "sha256su1 v{d}.4s, v{d}.4s, v{d}.4s\n",
        .{ words[0], words[2], words[3] },
    );
    return text;
}

const rounds_clobbers: std.builtin.assembly.Clobbers = .{
    .memory = true,
    .nzcv = true,
    .v0 = true,
    .v1 = true,
    .v2 = true,
    .v3 = true,
    .v4 = true,
    .v5 = true,
    .v6 = true,
    .v7 = true,
    .v16 = true,
    .v17 = true,
    .v18 = true,
    .v19 = true,
    .v20 = true,
    .v21 = true,
    .v22 = true,
    .v23 = true,
    .v24 = true,
    .v25 = true,
    .v26 = true,
    .v27 = true,
    .v28 = true,
};

const initial_state: State = .{
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
};

const round_constants = [64]u32{
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

test "SHA256 pair: unaligned messages at padding boundaries match standard digests" {
    var bytes: [2 * 4112]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @truncate(index * 17 + index / 31);
    for (0..16) |offset| {
        for ([_]usize{ 0, 1, 55, 56, 63, 64, 65, 119, 120, 127, 128, 129, 4096 }) |length| {
            const first = bytes[offset..][0..length];
            try check_pair(first, bytes[4112 + 15 - offset ..][0..length]);
        }
    }
}

test "SHA256 pair: messages of different lengths match standard digests" {
    const bytes: [200]u8 = @splat('a');
    try check_pair("abc", "");
    try check_pair(bytes[0..64], &bytes);
}

test "SHA256 pair: bounded messages match standard digests fuzz" {
    try std.testing.fuzz({}, fuzz_pair, .{});
}

fn fuzz_pair(_: void, smith: *std.testing.Smith) !void {
    var bytes: [32768]u8 = undefined;
    const input = bytes[0..smith.slice(&bytes)];
    const middle = smith.index(input.len / 2 + 1);
    try check_pair(input[0..middle], input[input.len - middle ..]);
}

fn check_pair(first: []const u8, second: []const u8) !void {
    var expected: [2]Digest = undefined;
    var actual: [2]Digest = undefined;
    Sha256.hash(first, &expected[0], .{});
    Sha256.hash(second, &expected[1], .{});
    hash(first, second, &actual);
    try std.testing.expectEqual(expected, actual);
}
