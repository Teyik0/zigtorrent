const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const public_key_bytes = 256;
pub const signing_key_bytes = 128;
pub const certificate_header_bytes = 3;
pub const destination_bytes_min = public_key_bytes + signing_key_bytes + certificate_header_bytes;
pub const destination_bytes_max = 1024;
pub const destination_text_bytes_max = (destination_bytes_max + 2) / 3 * 4;
pub const hash_bytes = 32;
pub const b32_text_bytes = 52;
pub const b32_suffix = ".b32.i2p";
pub const b32_address_bytes = b32_text_bytes + b32_suffix.len;
pub const signature_type_ed25519: u16 = 7;
pub const crypto_type_elgamal: u16 = 0;

const certificate_type_null: u8 = 0;
const certificate_type_key: u8 = 5;
const base64_alphabet =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-~".*;
const base32_alphabet = "abcdefghijklmnopqrstuvwxyz234567";
const base64_encoder = std.base64.Base64Encoder.init(base64_alphabet, '=');
const base64_decoder = std.base64.Base64Decoder.init(base64_alphabet, '=');

pub const Error = error{
    I2pDestinationTooShort,
    I2pDestinationTooLarge,
    I2pDestinationLengthMismatch,
    I2pDestinationCertificateUnsupported,
    I2pDestinationSignatureTypeUnsupported,
    I2pDestinationCryptoTypeUnsupported,
    I2pInvalidBase64,
    I2pInvalidBase32,
    I2pInvalidAddress,
    I2pCompactPeersInvalid,
    BufferTooSmall,
};

pub const Destination = struct {
    bytes: []const u8,
    signature_type: u16,
    crypto_type: u16,

    pub fn hash(self: Destination) [hash_bytes]u8 {
        var result: [hash_bytes]u8 = undefined;
        Sha256.hash(self.bytes, &result, .{});
        return result;
    }

    pub fn encode_base64(self: Destination, output: []u8) Error![]const u8 {
        return encode_i2p_base64(self.bytes, output);
    }

    pub fn encode_b32_address(self: Destination, output: []u8) Error![]const u8 {
        return encode_b32_address_from_hash(self.hash(), output);
    }
};

pub fn parse(bytes: []const u8) Error!Destination {
    if (bytes.len < destination_bytes_min) return error.I2pDestinationTooShort;
    if (bytes.len > destination_bytes_max) return error.I2pDestinationTooLarge;
    const header = bytes[public_key_bytes + signing_key_bytes ..][0..certificate_header_bytes];
    const payload_len = std.mem.readInt(u16, header[1..3], .big);
    if (bytes.len != destination_bytes_min + @as(usize, payload_len)) {
        return error.I2pDestinationLengthMismatch;
    }
    const payload = bytes[destination_bytes_min..];
    switch (header[0]) {
        certificate_type_null => {
            if (payload_len != 0) return error.I2pDestinationLengthMismatch;
            return .{ .bytes = bytes, .signature_type = 0, .crypto_type = crypto_type_elgamal };
        },
        certificate_type_key => return parse_key_certificate(bytes, payload),
        else => return error.I2pDestinationCertificateUnsupported,
    }
}

fn parse_key_certificate(bytes: []const u8, payload: []const u8) Error!Destination {
    if (payload.len < 4) return error.I2pDestinationLengthMismatch;
    const signature_type = std.mem.readInt(u16, payload[0..2], .big);
    const crypto_type = std.mem.readInt(u16, payload[2..4], .big);
    const signing_key_len = try signing_key_length(signature_type);
    if (crypto_type != crypto_type_elgamal and crypto_type != 4) {
        return error.I2pDestinationCryptoTypeUnsupported;
    }
    const excess_len = signing_key_len -| signing_key_bytes;
    if (payload.len != 4 + excess_len) return error.I2pDestinationLengthMismatch;
    return .{ .bytes = bytes, .signature_type = signature_type, .crypto_type = crypto_type };
}

fn signing_key_length(signature_type: u16) Error!usize {
    return switch (signature_type) {
        0 => 128,
        1 => 64,
        2 => 96,
        3 => 132,
        4 => 256,
        5 => 384,
        6 => 512,
        7, 8, 11 => 32,
        else => error.I2pDestinationSignatureTypeUnsupported,
    };
}

pub fn decode_base64(text: []const u8, output: []u8) Error!Destination {
    const bytes = try decode_i2p_base64(text, output);
    return parse(bytes);
}

pub fn decode_i2p_base64(text: []const u8, output: []u8) Error![]const u8 {
    if (text.len == 0 or text.len % 4 != 0) return error.I2pInvalidBase64;
    if (text.len > destination_text_bytes_max) return error.I2pDestinationTooLarge;
    const length = base64_decoder.calcSizeForSlice(text) catch return error.I2pInvalidBase64;
    if (length > output.len) return error.BufferTooSmall;
    base64_decoder.decode(output[0..length], text) catch return error.I2pInvalidBase64;
    return output[0..length];
}

pub fn encode_i2p_base64(bytes: []const u8, output: []u8) Error![]const u8 {
    const length = base64_encoder.calcSize(bytes.len);
    if (length > output.len) return error.BufferTooSmall;
    return base64_encoder.encode(output[0..length], bytes);
}

pub fn encode_b32_address_from_hash(hash: [hash_bytes]u8, output: []u8) Error![]const u8 {
    if (output.len < b32_address_bytes) return error.BufferTooSmall;
    var accumulator: u16 = 0;
    var bits: u4 = 0;
    var written: usize = 0;
    for (hash) |byte| {
        accumulator = (accumulator << 8) | byte;
        bits += 8;
        while (bits >= 5) {
            bits -= 5;
            output[written] = base32_alphabet[(accumulator >> bits) & 31];
            written += 1;
        }
        accumulator &= (@as(u16, 1) << bits) - 1;
    }
    output[written] = base32_alphabet[(accumulator << (5 - bits)) & 31];
    written += 1;
    std.debug.assert(written == b32_text_bytes);
    @memcpy(output[written..][0..b32_suffix.len], b32_suffix);
    return output[0..b32_address_bytes];
}

pub fn parse_b32_address(address: []const u8) Error![hash_bytes]u8 {
    if (address.len != b32_address_bytes) return error.I2pInvalidAddress;
    if (!std.ascii.endsWithIgnoreCase(address, b32_suffix)) return error.I2pInvalidAddress;
    var result: [hash_bytes]u8 = undefined;
    var accumulator: u16 = 0;
    var bits: u4 = 0;
    var written: usize = 0;
    for (address[0..b32_text_bytes]) |character| {
        const value = base32_value(character) orelse return error.I2pInvalidBase32;
        accumulator = (accumulator << 5) | value;
        bits += 5;
        if (bits >= 8) {
            bits -= 8;
            if (written == hash_bytes) return error.I2pInvalidBase32;
            result[written] = @truncate(accumulator >> bits);
            written += 1;
            accumulator &= (@as(u16, 1) << bits) - 1;
        }
    }
    if (written != hash_bytes or accumulator != 0) return error.I2pInvalidBase32;
    return result;
}

fn base32_value(character: u8) ?u16 {
    const lower = std.ascii.toLower(character);
    if (lower >= 'a' and lower <= 'z') return lower - 'a';
    if (lower >= '2' and lower <= '7') return lower - '2' + 26;
    return null;
}

pub fn is_i2p_host(host: []const u8) bool {
    return host.len > 4 and std.ascii.endsWithIgnoreCase(host, ".i2p");
}

pub const CompactPeers = struct {
    bytes: []const u8,
    offset: usize = 0,

    pub fn init(bytes: []const u8) Error!CompactPeers {
        if (bytes.len % hash_bytes != 0) return error.I2pCompactPeersInvalid;
        return .{ .bytes = bytes };
    }

    pub fn count(self: CompactPeers) usize {
        return self.bytes.len / hash_bytes;
    }

    pub fn next(self: *CompactPeers) ?[hash_bytes]u8 {
        if (self.offset == self.bytes.len) return null;
        const result = self.bytes[self.offset..][0..hash_bytes].*;
        self.offset += hash_bytes;
        return result;
    }
};

pub fn encode_compact_peers(hashes: []const [hash_bytes]u8, output: []u8) Error![]const u8 {
    const length = hashes.len * hash_bytes;
    if (length > output.len) return error.BufferTooSmall;
    for (hashes, 0..) |value, index| @memcpy(output[index * hash_bytes ..][0..hash_bytes], &value);
    return output[0..length];
}

pub const MixedPolicy = struct {
    torrent_is_i2p: bool,
    allow_i2p_mixed: bool,
    torrent_is_private: bool = false,

    pub fn allows_peer(self: MixedPolicy, peer_is_i2p: bool) bool {
        if (self.torrent_is_i2p == peer_is_i2p) return true;
        return self.allow_i2p_mixed;
    }

    pub fn allows_pex(self: MixedPolicy) bool {
        if (self.torrent_is_private) return false;
        return !self.torrent_is_i2p or self.allow_i2p_mixed;
    }
};

pub fn test_destination(seed: u8, output: *[destination_bytes_min + 4]u8) Error!Destination {
    for (output[0 .. public_key_bytes + signing_key_bytes], 0..) |*byte, index| {
        byte.* = seed +% @as(u8, @truncate(index *% 31));
    }
    const tail = output[public_key_bytes + signing_key_bytes ..];
    tail[0..7].* = .{ certificate_type_key, 0, 4, 0, signature_type_ed25519, 0, 0 };
    return parse(output);
}

test "I2P destination: key certificate parse hash and base64 round trip" {
    var bytes: [destination_bytes_min + 4]u8 = undefined;
    const value = try test_destination(9, &bytes);
    try std.testing.expectEqual(signature_type_ed25519, value.signature_type);
    var text: [destination_text_bytes_max]u8 = undefined;
    const encoded = try value.encode_base64(&text);
    try std.testing.expectEqual(@as(usize, 524), encoded.len);
    for (encoded) |character| {
        try std.testing.expect(character != '+' and character != '/');
    }
    var decoded_bytes: [destination_bytes_max]u8 = undefined;
    const decoded = try decode_base64(encoded, &decoded_bytes);
    try std.testing.expectEqualSlices(u8, value.bytes, decoded.bytes);
    try std.testing.expectEqualSlices(u8, &value.hash(), &decoded.hash());
}

test "I2P destination: alphabet uses dash and tilde and rejects standard symbols" {
    var output: [8]u8 = undefined;
    const encoded = try encode_i2p_base64(&.{ 0xfb, 0xff, 0xbf }, &output);
    try std.testing.expectEqualStrings("-~-~", encoded);
    var decoded: [8]u8 = undefined;
    try std.testing.expectError(error.I2pInvalidBase64, decode_i2p_base64("+/+/", &decoded));
    try std.testing.expectError(error.I2pInvalidBase64, decode_i2p_base64("abc", &decoded));
    try std.testing.expectError(error.BufferTooSmall, decode_i2p_base64("AAAAAAAAAAAA", &decoded));
}

test "I2P destination: hostile certificates lengths and signature types reject" {
    var bytes: [destination_bytes_min + 4]u8 = undefined;
    _ = try test_destination(1, &bytes);
    try std.testing.expectError(error.I2pDestinationTooShort, parse(bytes[0..386]));
    try std.testing.expectError(error.I2pDestinationLengthMismatch, parse(bytes[0..390]));
    bytes[384] = 3;
    try std.testing.expectError(error.I2pDestinationCertificateUnsupported, parse(&bytes));
    bytes[384] = 5;
    bytes[388] = 0x7f;
    try std.testing.expectError(error.I2pDestinationSignatureTypeUnsupported, parse(&bytes));
    bytes[388] = 0;
    bytes[390] = 9;
    try std.testing.expectError(error.I2pDestinationCryptoTypeUnsupported, parse(&bytes));
    bytes[390] = 0;
    bytes[388] = 3;
    try std.testing.expectError(error.I2pDestinationLengthMismatch, parse(&bytes));
    var null_certificate: [destination_bytes_min]u8 = @splat(0);
    const parsed = try parse(&null_certificate);
    try std.testing.expectEqual(@as(u16, 0), parsed.signature_type);
    var large: [destination_bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(error.I2pDestinationTooLarge, parse(&large));
}

test "I2P destination: b32 address is base32 sha256 with suffix and parses back" {
    var hash: [hash_bytes]u8 = undefined;
    Sha256.hash("", &hash, .{});
    var output: [b32_address_bytes]u8 = undefined;
    const address = try encode_b32_address_from_hash(hash, &output);
    try std.testing.expectEqualStrings(
        "4oymiquy7qobjgx36tejs35zeqt24qpemsnzgtfeswmrw6csxbkq.b32.i2p",
        address,
    );
    try std.testing.expectEqualSlices(u8, &hash, &try parse_b32_address(address));
    var upper: [b32_address_bytes]u8 = undefined;
    _ = std.ascii.upperString(&upper, address);
    try std.testing.expectEqualSlices(u8, &hash, &try parse_b32_address(&upper));
    var changed = output;
    changed[51] = 'b';
    try std.testing.expectError(error.I2pInvalidBase32, parse_b32_address(&changed));
    changed[51] = '1';
    try std.testing.expectError(error.I2pInvalidBase32, parse_b32_address(&changed));
    try std.testing.expectError(error.I2pInvalidAddress, parse_b32_address(address[0..59]));
    const short = encode_b32_address_from_hash(hash, output[0..10]);
    try std.testing.expectError(error.BufferTooSmall, short);
    try std.testing.expect(is_i2p_host("tracker2.postman.i2p"));
    try std.testing.expect(!is_i2p_host("tracker.example"));
}

test "I2P destination: compact tracker peers are 32 byte hashes" {
    const hashes = [_][hash_bytes]u8{ @splat(1), @splat(2) };
    var output: [2 * hash_bytes]u8 = undefined;
    const encoded = try encode_compact_peers(&hashes, &output);
    var peers = try CompactPeers.init(encoded);
    try std.testing.expectEqual(@as(usize, 2), peers.count());
    try std.testing.expectEqualSlices(u8, &hashes[0], &peers.next().?);
    try std.testing.expectEqualSlices(u8, &hashes[1], &peers.next().?);
    try std.testing.expect(peers.next() == null);
    try std.testing.expectError(error.I2pCompactPeersInvalid, CompactPeers.init(encoded[0..33]));
    try std.testing.expectError(error.BufferTooSmall, encode_compact_peers(&hashes, output[0..10]));
}

test "I2P destination: mixed policy gates peers and PEX like allow_i2p_mixed" {
    const strict: MixedPolicy = .{ .torrent_is_i2p = true, .allow_i2p_mixed = false };
    try std.testing.expect(strict.allows_peer(true));
    try std.testing.expect(!strict.allows_peer(false));
    try std.testing.expect(!strict.allows_pex());
    const mixed: MixedPolicy = .{ .torrent_is_i2p = true, .allow_i2p_mixed = true };
    try std.testing.expect(mixed.allows_peer(false));
    try std.testing.expect(mixed.allows_pex());
    const clear: MixedPolicy = .{ .torrent_is_i2p = false, .allow_i2p_mixed = false };
    try std.testing.expect(!clear.allows_peer(true));
    try std.testing.expect(clear.allows_pex());
    const private: MixedPolicy = .{
        .torrent_is_i2p = false,
        .allow_i2p_mixed = true,
        .torrent_is_private = true,
    };
    try std.testing.expect(!private.allows_pex());
}
