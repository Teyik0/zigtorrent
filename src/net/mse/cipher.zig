const std = @import("std");

const word_bytes = 8;

pub const Cipher = struct {
    permutation: [256]u8,
    i: u8 = 0,
    j: u8 = 0,

    pub fn init(key: [20]u8) Cipher {
        var result: Cipher = .{ .permutation = undefined };
        for (&result.permutation, 0..) |*value, index| value.* = @intCast(index);
        var j: u8 = 0;
        for (0..256) |index| {
            j +%= result.permutation[index] +% key[index % key.len];
            std.mem.swap(u8, &result.permutation[index], &result.permutation[j]);
        }
        var discard: [1024]u8 = @splat(0);
        result.apply(&discard);
        return result;
    }

    pub fn apply(self: *Cipher, bytes: []u8) void {
        var state = self.permutation;
        defer std.crypto.secureZero(u8, &state);
        var i = self.i;
        var j = self.j;
        var cursor: usize = 0;
        while (cursor + word_bytes <= bytes.len) : (cursor += word_bytes) {
            var keystream: [word_bytes]u8 = undefined;
            inline for (&keystream) |*key| key.* = next_key(&state, &i, &j);
            const word = bytes[cursor..][0..word_bytes];
            const mixed = std.mem.readInt(u64, word, .little) ^
                std.mem.readInt(u64, &keystream, .little);
            std.mem.writeInt(u64, word, mixed, .little);
        }
        for (bytes[cursor..]) |*byte| byte.* ^= next_key(&state, &i, &j);
        self.permutation = state;
        self.i = i;
        self.j = j;
    }

    inline fn next_key(state: *[256]u8, i: *u8, j: *u8) u8 {
        i.* +%= 1;
        const at_i = state[i.*];
        j.* +%= at_i;
        const at_j = state[j.*];
        state[i.*] = at_j;
        state[j.*] = at_i;
        return state[at_i +% at_j];
    }

    pub fn clear(self: *Cipher) void {
        std.crypto.secureZero(u8, &self.permutation);
        self.i = 0;
        self.j = 0;
    }
};

pub fn hash(label: []const u8, first: []const u8, second: []const u8) [20]u8 {
    var state = std.crypto.hash.Sha1.init(.{});
    state.update(label);
    state.update(first);
    state.update(second);
    return state.finalResult();
}

pub const Pair = struct {
    send: Cipher,
    receive: Cipher,

    pub fn init(secret: [96]u8, infohash: [20]u8, initiator: bool) Pair {
        const a = hash("keyA", &secret, &infohash);
        const b = hash("keyB", &secret, &infohash);
        return .{
            .send = Cipher.init(if (initiator) a else b),
            .receive = Cipher.init(if (initiator) b else a),
        };
    }

    pub fn clear(self: *Pair) void {
        self.send.clear();
        self.receive.clear();
    }
};

test "directional ciphers preserve fragmented byte stream" {
    var a = Pair.init(@splat(9), @splat(7), true);
    var b = Pair.init(@splat(9), @splat(7), false);
    var bytes = "peer wire data".*;
    a.send.apply(bytes[0..3]);
    a.send.apply(bytes[3..]);
    b.receive.apply(&bytes);
    try std.testing.expectEqualStrings("peer wire data", &bytes);
}

test "RFC6229 offset1024 with equivalent repeated key schedule" {
    const key: [20]u8 = .{ 1, 2, 3, 4, 5, 1, 2, 3, 4, 5, 1, 2, 3, 4, 5, 1, 2, 3, 4, 5 };
    var cipher = Cipher.init(key);
    defer cipher.clear();
    var bytes: [16]u8 = @splat(0);
    cipher.apply(&bytes);
    const expected = [_]u8{
        0x30, 0xab, 0xbc, 0xc7, 0xc2, 0x0b, 0x01, 0x60,
        0x9f, 0x23, 0xee, 0x2d, 0x5f, 0x6b, 0xb7, 0xdf,
    };
    try std.testing.expectEqualSlices(u8, &expected, &bytes);
}

test "word batched keystream matches byte by byte keystream across odd splits" {
    var whole = Cipher.init(@splat(3));
    var split = Cipher.init(@splat(3));
    var expected: [77]u8 = undefined;
    for (&expected, 0..) |*byte, index| byte.* = @truncate(index * 31);
    var actual = expected;
    whole.apply(&expected);
    var cursor: usize = 0;
    var step: usize = 1;
    while (cursor < actual.len) : (step += 2) {
        const end = @min(actual.len, cursor + step);
        split.apply(actual[cursor..end]);
        cursor = end;
    }
    try std.testing.expectEqualSlices(u8, &expected, &actual);
    for (&actual) |*byte| byte.* = 0;
    var single = Cipher.init(@splat(3));
    var reference: [77]u8 = @splat(0);
    for (&reference) |*byte| single.apply(byte[0..1]);
    whole = Cipher.init(@splat(3));
    whole.apply(&actual);
    try std.testing.expectEqualSlices(u8, &reference, &actual);
}
