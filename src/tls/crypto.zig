const std = @import("std");
const Hkdf = std.crypto.kdf.hkdf.HkdfSha256;
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Secret = [32]u8;
pub const Handshake = struct { client: Secret, server: Secret, master: Secret };
pub const Application = struct { client: Secret, server: Secret };
pub const Material = struct { key: [16]u8, iv: [12]u8 };
const zeros: Secret = @splat(0);

pub fn handshake(shared: Secret, transcript_hash: Secret) Handshake {
    const early = Hkdf.extract(&zeros, &zeros);
    const derived = derive(early, "derived", empty_hash());
    const extracted = Hkdf.extract(&derived, &shared);
    const master_salt = derive(extracted, "derived", empty_hash());
    return .{
        .client = derive(extracted, "c hs traffic", transcript_hash),
        .server = derive(extracted, "s hs traffic", transcript_hash),
        .master = Hkdf.extract(&master_salt, &zeros),
    };
}

pub fn application(master: Secret, transcript_hash: Secret) Application {
    return .{
        .client = derive(master, "c ap traffic", transcript_hash),
        .server = derive(master, "s ap traffic", transcript_hash),
    };
}

pub fn finished(secret: Secret, transcript_hash: Secret) Secret {
    var key: Secret = undefined;
    expand(secret, "finished", &.{}, &key);
    var result: Secret = undefined;
    Hmac.create(&result, &transcript_hash, &key);
    std.crypto.secureZero(u8, &key);
    return result;
}

pub fn update(secret: Secret) Secret {
    var result: Secret = undefined;
    expand(secret, "traffic upd", &.{}, &result);
    return result;
}

pub fn material(secret: Secret) Material {
    var result: Material = undefined;
    expand(secret, "key", &.{}, &result.key);
    expand(secret, "iv", &.{}, &result.iv);
    return result;
}

pub fn expand_label(
    secret: Secret,
    comptime label: []const u8,
    context: []const u8,
    output: []u8,
) !void {
    if (label.len > 249 or context.len > 255 or output.len > 8160) {
        return error.TlsInvalidKdfLength;
    }
    expand(secret, label, context, output);
}

fn empty_hash() Secret {
    var result: Secret = undefined;
    Sha256.hash("", &result, .{});
    return result;
}

fn derive(secret: Secret, comptime label: []const u8, hash: Secret) Secret {
    var result: Secret = undefined;
    expand(secret, label, &hash, &result);
    return result;
}

fn expand(secret: Secret, comptime label: []const u8, context: []const u8, output: []u8) void {
    var encoded: [514]u8 = undefined;
    std.mem.writeInt(u16, encoded[0..2], @intCast(output.len), .big);
    encoded[2] = @intCast(6 + label.len);
    @memcpy(encoded[3..9], "tls13 ");
    @memcpy(encoded[9..][0..label.len], label);
    encoded[9 + label.len] = @intCast(context.len);
    @memcpy(encoded[10 + label.len ..][0..context.len], context);
    Hkdf.expand(output, encoded[0 .. 10 + label.len + context.len], secret);
}

fn hex(comptime encoded: []const u8) [encoded.len / 2]u8 {
    return comptime value: {
        var result: [encoded.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&result, encoded) catch @compileError("Invalid TLS test vector");
        break :value result;
    };
}

test "TLS crypto: RFC 8448 handshake secrets keys and master" {
    const shared = hex("8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d");
    const hash = hex("860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8");
    const result = handshake(shared, hash);
    try std.testing.expectEqualSlices(
        u8,
        &hex("b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21"),
        &result.client,
    );
    try std.testing.expectEqualSlices(
        u8,
        &hex("b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38"),
        &result.server,
    );
    try std.testing.expectEqualSlices(
        u8,
        &hex("18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919"),
        &result.master,
    );
    const keys = material(result.server);
    try std.testing.expectEqualSlices(u8, &hex("3fce516009c21727d0f2e4e86ee403bc"), &keys.key);
    try std.testing.expectEqualSlices(u8, &hex("5d313eb2671276ee13000b30"), &keys.iv);
}

test "TLS crypto: RFC 8448 application secrets and finished key" {
    const master = hex("18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919");
    const hash = hex("9608102a0f1ccc6db6250b7b7e417b1a000eaada3daae4777a7686c9ff83df13");
    const result = application(master, hash);
    try std.testing.expectEqualSlices(
        u8,
        &hex("9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5"),
        &result.client,
    );
    try std.testing.expectEqualSlices(
        u8,
        &hex("a11af9f05531f856ad47116b45a950328204b4f44bfb6b3a4b4f1f3fcb631643"),
        &result.server,
    );
    const server = hex("b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38");
    var key: Secret = undefined;
    try expand_label(server, "finished", &.{}, &key);
    try std.testing.expectEqualSlices(
        u8,
        &hex("008d3b66f816ea559f96b537e885c31fc068bf492c652f01f288a1d8cdc19fc8"),
        &key,
    );
}

test "TLS crypto: hostile KDF lengths reject before output mutation" {
    var output: [8161]u8 = @splat(0xa5);
    var context: [256]u8 = @splat(0);
    try std.testing.expectError(
        error.TlsInvalidKdfLength,
        expand_label(zeros, "key", &context, output[0..16]),
    );
    try std.testing.expectError(
        error.TlsInvalidKdfLength,
        expand_label(zeros, "key", &.{}, &output),
    );
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    try std.testing.expect(!std.mem.eql(u8, &zeros, &update(zeros)));
}

test "TLS crypto: RFC 8448 client Finished HMAC includes the full server transcript" {
    const client = hex("b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21");
    const hash = hex("9608102a0f1ccc6db6250b7b7e417b1a000eaada3daae4777a7686c9ff83df13");
    const expected = hex("a8ec436d677634ae525ac1fcebe11a039ec17694fac6e98527b642f2edd5ce61");
    try std.testing.expectEqualSlices(u8, &expected, &finished(client, hash));
}
