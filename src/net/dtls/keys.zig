const std = @import("std");
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;

pub const Master = [48]u8;
pub const Hash = [32]u8;
pub const Side = enum { client, server };
pub const Material = struct { key: [16]u8, iv: [4]u8 };
pub const Traffic = struct { client: Material, server: Material };

pub const Prf = struct {
    secret: []const u8,
    label: []const u8,
    seed: []const u8,
};

pub fn prf(options: Prf, output: []u8) !void {
    if (options.secret.len == 0 or options.secret.len > 256 or options.label.len > 64 or
        options.seed.len > 128 or output.len > 256) return error.DtlsKdfLimit;
    if (overlap(output, options.secret) or overlap(output, options.label) or
        overlap(output, options.seed)) return error.DtlsAliasedBuffer;
    expand(options, output);
}

pub fn extended_master(options: struct { shared: [32]u8, session_hash: Hash }) Master {
    var result: Master = undefined;
    expand(.{
        .secret = &options.shared,
        .label = "extended master secret",
        .seed = &options.session_hash,
    }, &result);
    return result;
}

pub fn material(master: Master, randoms: struct { client: Hash, server: Hash }) Traffic {
    var seed: [64]u8 = undefined;
    @memcpy(seed[0..32], &randoms.server);
    @memcpy(seed[32..64], &randoms.client);
    var block: [40]u8 = undefined;
    defer std.crypto.secureZero(u8, &block);
    expand(.{ .secret = &master, .label = "key expansion", .seed = &seed }, &block);
    return .{
        .client = .{ .key = block[0..16].*, .iv = block[32..36].* },
        .server = .{ .key = block[16..32].*, .iv = block[36..40].* },
    };
}

pub fn finished(master: Master, side: Side, transcript_hash: Hash) [12]u8 {
    var result: [12]u8 = undefined;
    expand(.{
        .secret = &master,
        .label = if (side == .client) "client finished" else "server finished",
        .seed = &transcript_hash,
    }, &result);
    return result;
}

fn expand(options: Prf, output: []u8) void {
    var seed: [192]u8 = undefined;
    const length = options.label.len + options.seed.len;
    @memcpy(seed[0..options.label.len], options.label);
    @memcpy(seed[options.label.len..][0..options.seed.len], options.seed);
    var a: Hash = undefined;
    var block: Hash = undefined;
    defer std.crypto.secureZero(u8, &a);
    defer std.crypto.secureZero(u8, &block);
    Hmac.create(&a, seed[0..length], options.secret);
    var offset: usize = 0;
    while (offset < output.len) {
        var hmac = Hmac.init(options.secret);
        hmac.update(&a);
        hmac.update(seed[0..length]);
        hmac.final(&block);
        const count = @min(block.len, output.len - offset);
        @memcpy(output[offset..][0..count], block[0..count]);
        offset += count;
        Hmac.create(&a, &a, options.secret);
    }
}

pub fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

test "DTLS keys: independent Node EMS traffic keys and both Finished values" {
    var shared: [32]u8 = undefined;
    for (&shared, 0..) |*byte, index| byte.* = @intCast(index);
    const master = extended_master(.{ .shared = shared, .session_hash = @splat(0x44) });
    try std.testing.expectEqualSlices(u8, @embedFile("testing/master.bin"), &master);
    const traffic = material(master, .{ .client = @splat(0x11), .server = @splat(0x22) });
    const expected = @embedFile("testing/key-block.bin");
    try std.testing.expectEqualSlices(u8, expected[0..16], &traffic.client.key);
    try std.testing.expectEqualSlices(u8, expected[16..32], &traffic.server.key);
    try std.testing.expectEqualSlices(u8, expected[32..36], &traffic.client.iv);
    try std.testing.expectEqualSlices(u8, expected[36..40], &traffic.server.iv);
    try std.testing.expectEqualSlices(
        u8,
        @embedFile("testing/client-finished.bin"),
        &finished(master, .client, @splat(0x55)),
    );
    try std.testing.expectEqualSlices(
        u8,
        @embedFile("testing/server-finished.bin"),
        &finished(master, .server, @splat(0x55)),
    );
}

test "DTLS keys: PRF validates lengths and aliasing before mutating output" {
    var output: [257]u8 = @splat(0xa5);
    const oversized: [257]u8 = @splat(1);
    const invalid = [_]Prf{
        .{ .secret = "", .label = "label", .seed = "seed" },
        .{ .secret = &oversized, .label = "label", .seed = "seed" },
        .{ .secret = "secret", .label = oversized[0..65], .seed = "seed" },
        .{ .secret = "secret", .label = "label", .seed = oversized[0..129] },
    };
    for (invalid) |options| {
        try std.testing.expectError(error.DtlsKdfLimit, prf(options, output[0..32]));
    }
    const valid: Prf = .{ .secret = "secret", .label = "label", .seed = "seed" };
    try std.testing.expectError(error.DtlsKdfLimit, prf(valid, &output));
    try std.testing.expectError(error.DtlsAliasedBuffer, prf(.{
        .secret = output[0..32],
        .label = "label",
        .seed = "seed",
    }, output[16..48]));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
    try prf(valid, output[0..0]);
    try prf(valid, output[0..256]);
    try std.testing.expect(!std.mem.allEqual(u8, output[0..256], 0xa5));
}
