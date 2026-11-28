const std = @import("std");
const crypto = @import("crypto.zig");
const Aead = std.crypto.aead.aes_gcm.Aes128Gcm;

pub const plaintext_bytes_max = 16384;
pub const ciphertext_bytes_max = 16640;
pub const header_bytes = 5;
pub const record_bytes_max = header_bytes + ciphertext_bytes_max;
pub const records_per_key_max: u64 = 1 << 24;
const inner_bytes_max = ciphertext_bytes_max - Aead.tag_length;
pub const Inner = struct { kind: u8, bytes: []const u8 };

pub const Cipher = struct {
    key: [16]u8,
    iv: [12]u8,
    sequence: u64 = 0,

    pub fn init(secret: crypto.Secret) Cipher {
        const material = crypto.material(secret);
        return .{ .key = material.key, .iv = material.iv };
    }

    pub fn seal(self: *Cipher, kind: u8, plaintext: []const u8, output: []u8) ![]const u8 {
        if (!valid_kind(kind)) return error.TlsInvalidContentType;
        if (plaintext.len > plaintext_bytes_max) return error.TlsRecordTooLarge;
        const length = plaintext.len + 1 + Aead.tag_length;
        if (output.len < header_bytes + length) return error.BufferTooSmall;
        if (self.sequence >= records_per_key_max) return error.TlsSequenceExhausted;
        var inner: [plaintext_bytes_max + 1]u8 = undefined;
        @memcpy(inner[0..plaintext.len], plaintext);
        inner[plaintext.len] = kind;
        const header = output[0..header_bytes];
        header[0..3].* = .{ 23, 3, 3 };
        std.mem.writeInt(u16, header[3..5], @intCast(length), .big);
        var tag: [Aead.tag_length]u8 = undefined;
        Aead.encrypt(
            output[header_bytes..][0 .. plaintext.len + 1],
            &tag,
            inner[0 .. plaintext.len + 1],
            header,
            self.nonce(),
            self.key,
        );
        @memcpy(output[header_bytes + plaintext.len + 1 ..][0..tag.len], &tag);
        self.sequence += 1;
        std.crypto.secureZero(u8, &inner);
        return output[0 .. header_bytes + length];
    }

    pub fn open(self: *Cipher, source: []const u8, output: []u8) !Inner {
        if (source.len < header_bytes) return error.TlsTruncatedRecord;
        if (!std.mem.eql(u8, source[0..3], &.{ 23, 3, 3 })) return error.TlsInvalidRecord;
        const length = std.mem.readInt(u16, source[3..5], .big);
        if (length > ciphertext_bytes_max) return error.TlsRecordTooLarge;
        if (length < Aead.tag_length + 1 or source.len != header_bytes + length) {
            return error.TlsInvalidRecord;
        }
        const inner_len = length - Aead.tag_length;
        if (output.len < inner_len) return error.BufferTooSmall;
        if (self.sequence >= records_per_key_max) return error.TlsSequenceExhausted;
        var inner: [inner_bytes_max]u8 = undefined;
        defer std.crypto.secureZero(u8, &inner);
        const encrypted = source[header_bytes..][0..inner_len];
        const tag = source[header_bytes + inner_len ..][0..Aead.tag_length].*;
        Aead.decrypt(
            inner[0..inner_len],
            encrypted,
            tag,
            source[0..header_bytes],
            self.nonce(),
            self.key,
        ) catch return error.TlsAuthenticationFailed;
        var end: usize = inner_len;
        while (end != 0 and inner[end - 1] == 0) end -= 1;
        if (end == 0) return error.TlsInvalidContentType;
        const kind = inner[end - 1];
        if (!valid_kind(kind)) return error.TlsInvalidContentType;
        if (end - 1 > plaintext_bytes_max) return error.TlsRecordTooLarge;
        @memcpy(output[0 .. end - 1], inner[0 .. end - 1]);
        self.sequence += 1;
        return .{ .kind = kind, .bytes = output[0 .. end - 1] };
    }

    fn nonce(self: *const Cipher) [12]u8 {
        var result = self.iv;
        var sequence: [8]u8 = undefined;
        std.mem.writeInt(u64, &sequence, self.sequence, .big);
        for (result[4..], sequence) |*byte, counter| byte.* ^= counter;
        return result;
    }

    pub fn clear(self: *Cipher) void {
        std.crypto.secureZero(u8, &self.key);
        std.crypto.secureZero(u8, &self.iv);
        self.sequence = std.math.maxInt(u64);
    }
};

fn valid_kind(kind: u8) bool {
    return kind >= 20 and kind <= 23;
}

fn padded_record(cipher: Cipher, content: []const u8, output: []u8) ![]const u8 {
    const length = content.len + Aead.tag_length;
    if (length > ciphertext_bytes_max or output.len < header_bytes + length) {
        return error.BufferTooSmall;
    }
    output[0..3].* = .{ 23, 3, 3 };
    std.mem.writeInt(u16, output[3..5], @intCast(length), .big);
    var tag: [Aead.tag_length]u8 = undefined;
    Aead.encrypt(
        output[header_bytes..][0..content.len],
        &tag,
        content,
        output[0..header_bytes],
        cipher.nonce(),
        cipher.key,
    );
    @memcpy(output[header_bytes + content.len ..][0..tag.len], &tag);
    return output[0 .. header_bytes + length];
}

test "TLS record: AES GCM authenticates content header sequence and padding" {
    var sender = Cipher.init(@splat(0x42));
    var receiver = sender;
    var wire: [record_bytes_max]u8 = undefined;
    var output: [inner_bytes_max]u8 = undefined;
    const encoded = try sender.seal(22, "handshake", &wire);
    const result = try receiver.open(encoded, &output);
    try std.testing.expectEqual(@as(u8, 22), result.kind);
    try std.testing.expectEqualStrings("handshake", result.bytes);
    try std.testing.expectEqual(@as(u64, 1), sender.sequence);
    try std.testing.expectEqualDeep(sender, receiver);
    const padded = try padded_record(sender, "data\x17\x00\x00\x00", &wire);
    const received = try receiver.open(padded, &output);
    try std.testing.expectEqual(@as(u8, 23), received.kind);
    try std.testing.expectEqualStrings("data", received.bytes);
}

test "TLS record: failed authentication and capacity leave output and sequence unchanged" {
    var sender = Cipher.init(@splat(7));
    var receiver = sender;
    var wire: [256]u8 = undefined;
    var output: [256]u8 = @splat(0xa5);
    const encoded = try sender.seal(23, "private", &wire);
    const before = receiver;
    try std.testing.expectError(error.BufferTooSmall, receiver.open(encoded, output[0..7]));
    try std.testing.expectEqualDeep(before, receiver);
    wire[encoded.len - 1] ^= 1;
    try std.testing.expectError(error.TlsAuthenticationFailed, receiver.open(encoded, &output));
    try std.testing.expectEqualDeep(before, receiver);
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    wire[encoded.len - 1] ^= 1;
    _ = try receiver.open(encoded, &output);
    @memset(&output, 0xa5);
    try std.testing.expectError(error.TlsAuthenticationFailed, receiver.open(encoded, &output));
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
}

test "TLS record: malformed types lengths exhaustion and large plaintext reject atomically" {
    var cipher = Cipher.init(@splat(9));
    const before = cipher;
    var output: [record_bytes_max]u8 = @splat(0xa5);
    var oversized: [plaintext_bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(error.TlsInvalidContentType, cipher.seal(0, "", &output));
    try std.testing.expectError(error.TlsRecordTooLarge, cipher.seal(23, &oversized, &output));
    try std.testing.expectError(error.BufferTooSmall, cipher.seal(23, "", output[0..21]));
    try std.testing.expectError(error.TlsTruncatedRecord, cipher.open("", &output));
    try std.testing.expectError(
        error.TlsInvalidRecord,
        cipher.open("\x17\x03\x03\x00\x01x", &output),
    );
    try std.testing.expectEqualDeep(before, cipher);
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    cipher.sequence = std.math.maxInt(u64);
    try std.testing.expectError(error.TlsSequenceExhausted, cipher.seal(23, "", &output));
    cipher.clear();
    try std.testing.expectEqualSlices(u8, &@as([16]u8, @splat(0)), &cipher.key);
}

test "TLS record: invalid authenticated padding or content never mutates caller output" {
    const sender = Cipher.init(@splat(0x21));
    var wire: [128]u8 = undefined;
    var output: [128]u8 = @splat(0xa5);
    for ([_][]const u8{ "\x00\x00", "x\x19\x00" }) |inner| {
        var receiver = sender;
        const before = receiver;
        const encoded = try padded_record(sender, inner, &wire);
        try std.testing.expectError(error.TlsInvalidContentType, receiver.open(encoded, &output));
        try std.testing.expectEqualDeep(before, receiver);
        for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    }
}

test "TLS record: bounded hostile record fuzz preserves failed state and output" {
    try std.testing.fuzz({}, fuzz_record, .{});
}

fn fuzz_record(_: void, smith: *std.testing.Smith) !void {
    var source: [512]u8 = undefined;
    for (&source) |*byte| byte.* = smith.value(u8);
    var output: [512]u8 = @splat(0xa5);
    var cipher = Cipher.init(@splat(3));
    const before = cipher;
    var length = smith.index(source.len + 1);
    const valid = smith.value(bool);
    var expected: [256]u8 = undefined;
    var expected_len: usize = 0;
    const kind: u8 = 20 + @as(u8, @intCast(smith.index(4)));
    if (valid) {
        expected_len = smith.index(expected.len + 1);
        for (expected[0..expected_len]) |*byte| byte.* = smith.value(u8);
        var sender = cipher;
        length = (try sender.seal(kind, expected[0..expected_len], &source)).len;
        if (smith.value(bool)) {
            source[smith.index(length)] ^= @as(u8, 1) << @as(u3, @intCast(smith.index(8)));
        }
    }
    const received = cipher.open(source[0..length], &output) catch {
        try std.testing.expectEqualDeep(before, cipher);
        for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
        return;
    };
    try std.testing.expectEqual(@as(u64, 1), cipher.sequence);
    if (valid) {
        try std.testing.expectEqual(kind, received.kind);
        try std.testing.expectEqualSlices(u8, expected[0..expected_len], received.bytes);
    }
}

fn hex(comptime encoded: []const u8) [encoded.len / 2]u8 {
    return comptime value: {
        var result: [encoded.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&result, encoded) catch @compileError("Invalid TLS test vector");
        break :value result;
    };
}

test "TLS record: RFC 8448 client Finished ciphertext authenticates exact transcript" {
    const secret = hex("b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21");
    const payload = hex("14000020a8ec436d677634ae525ac1fcebe11a039ec17694fac6e98527b642f2edd5ce61");
    const expected = hex("170303003575ec4dc238cce60b298044a71e219c56cc77b0517fe9b93c" ++
        "7a4bfc44d87f38f80338ac98fc46deb384bd1caeacab6867d726c40546");
    var sender = Cipher.init(secret);
    var wire: [128]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &expected, try sender.seal(22, &payload, &wire));
    var receiver = Cipher.init(secret);
    var output: [128]u8 = undefined;
    const decoded = try receiver.open(&expected, &output);
    try std.testing.expectEqualSlices(u8, &payload, decoded.bytes);
}

test "TLS record: RFC 8448 application and close alert advance independent record sequence" {
    const secret = hex("9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5");
    const expected = hex("1703030043a23f7054b62c94d0affafe8228ba55cbefacea42f914aa66" ++
        "bcab3f2b9819a8a5b46b395bd54a9a20441e2b62974e1f5a6292a2977014bd1e3d" ++
        "eae63aeebb21694915e4");
    const closed = hex("1703030013c9872760655666b74d7ff1153efd6db6d0b0e3");
    var payload: [50]u8 = undefined;
    for (&payload, 0..) |*byte, index| byte.* = @intCast(index);
    var sender = Cipher.init(secret);
    var receiver = sender;
    var wire: [128]u8 = undefined;
    var output: [128]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &expected, try sender.seal(23, &payload, &wire));
    try std.testing.expectEqualSlices(u8, &payload, (try receiver.open(&expected, &output)).bytes);
    try std.testing.expectEqualSlices(u8, &closed, try sender.seal(21, &.{ 1, 0 }, &wire));
    try std.testing.expectEqualSlices(u8, &.{ 1, 0 }, (try receiver.open(&closed, &output)).bytes);
}

test "TLS record: maximum payload padding and zero application data stay within bounds" {
    var sender = Cipher.init(@splat(0x31));
    var receiver = sender;
    var wire: [record_bytes_max]u8 = undefined;
    var output: [inner_bytes_max]u8 = undefined;
    var payload: [plaintext_bytes_max]u8 = @splat(0x7f);
    const encoded = try sender.seal(23, &payload, &wire);
    try std.testing.expectEqualSlices(u8, &payload, (try receiver.open(encoded, &output)).bytes);
    const empty = try sender.seal(23, "", &wire);
    try std.testing.expectEqual(@as(usize, 0), (try receiver.open(empty, &output)).bytes.len);
    var padded: [inner_bytes_max]u8 = @splat(0);
    @memcpy(padded[0..payload.len], &payload);
    padded[payload.len] = 23;
    const frame = try padded_record(sender, &padded, &wire);
    const result = try receiver.open(frame, &output);
    try std.testing.expectEqualSlices(u8, &payload, result.bytes);
}

test "TLS record: per key AES GCM budget cannot be exceeded or wrapped" {
    var sender = Cipher.init(@splat(0x21));
    sender.sequence = records_per_key_max - 1;
    var receiver = sender;
    var wire: [128]u8 = undefined;
    var output: [128]u8 = undefined;
    const encoded = try sender.seal(23, "last", &wire);
    _ = try receiver.open(encoded, &output);
    try std.testing.expectEqual(records_per_key_max, sender.sequence);
    try std.testing.expectEqualDeep(sender, receiver);
    @memset(&wire, 0xa5);
    try std.testing.expectError(error.TlsSequenceExhausted, sender.seal(23, "", &wire));
    for (wire) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    const next = crypto.update(@splat(0x21));
    sender = Cipher.init(next);
    try std.testing.expectEqual(@as(u64, 0), sender.sequence);
}

test "TLS record: authenticated overlong plaintext never reaches the caller" {
    const sender = Cipher.init(@splat(0x11));
    var receiver = sender;
    var wire: [record_bytes_max]u8 = undefined;
    var output: [inner_bytes_max]u8 = @splat(0xa5);
    var inner: [plaintext_bytes_max + 2]u8 = @splat(0x41);
    inner[inner.len - 1] = 23;
    const encoded = try padded_record(sender, &inner, &wire);
    try std.testing.expectError(error.TlsRecordTooLarge, receiver.open(encoded, &output));
    try std.testing.expectEqualDeep(sender, receiver);
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
}
