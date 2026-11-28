const std = @import("std");
const keys = @import("keys.zig");
const Aead = std.crypto.aead.aes_gcm.Aes128Gcm;

pub const header_bytes = 13;
pub const plaintext_bytes_max = 16384;
pub const expansion_bytes = 8 + Aead.tag_length;
pub const record_bytes_max = header_bytes + expansion_bytes + plaintext_bytes_max;
pub const records_per_key_max: u64 = 1 << 24;
pub const Material = keys.Material;

pub const Header = struct {
    kind: u8,
    version: u16 = 0xfefd,
    epoch: u16,
    sequence: u48,
};

pub const Parsed = struct {
    header: Header,
    bytes: []const u8,
    payload: []const u8,
    consumed: u32,
};

pub fn parse(source: []const u8) !Parsed {
    if (source.len < header_bytes) return error.DtlsTruncatedRecord;
    if (!valid_kind(source[0])) return error.DtlsInvalidContentType;
    const version = std.mem.readInt(u16, source[1..3], .big);
    const epoch = std.mem.readInt(u16, source[3..5], .big);
    if (version != 0xfefd and !(version == 0xfeff and epoch == 0))
        return error.DtlsUnsupportedVersion;
    const length: usize = std.mem.readInt(u16, source[11..13], .big);
    const maximum: usize = plaintext_bytes_max + if (epoch == 0) @as(usize, 0) else expansion_bytes;
    if (length > maximum) return error.DtlsRecordTooLarge;
    if (length > source.len - header_bytes) return error.DtlsTruncatedRecord;
    return .{
        .header = .{
            .kind = source[0],
            .version = version,
            .epoch = epoch,
            .sequence = std.mem.readInt(u48, source[5..11], .big),
        },
        .bytes = source[0 .. header_bytes + length],
        .payload = source[header_bytes..][0..length],
        .consumed = @intCast(header_bytes + length),
    };
}

pub fn plaintext(header: Header, payload: []const u8, output: []u8) ![]const u8 {
    if (header.epoch != 0) return error.DtlsWrongEpoch;
    if (header.kind == 23) return error.DtlsUnencryptedApplication;
    if (!valid_kind(header.kind)) return error.DtlsInvalidContentType;
    if (header.version != 0xfefd and header.version != 0xfeff)
        return error.DtlsUnsupportedVersion;
    if (payload.len > plaintext_bytes_max) return error.DtlsRecordTooLarge;
    const length = header_bytes + payload.len;
    if (output.len < length) return error.BufferTooSmall;
    if (keys.overlap(payload, output[0..length])) return error.DtlsAliasedBuffer;
    encode_header(header, @intCast(payload.len), output[0..header_bytes]);
    @memcpy(output[header_bytes..][0..payload.len], payload);
    return output[0..length];
}

pub const Replay = struct {
    highest: u48 = 0,
    seen: u64 = 0,

    fn check(self: Replay, sequence: u48) !void {
        if (self.seen == 0 or sequence > self.highest) return;
        const distance = self.highest - sequence;
        if (distance >= 64) return error.DtlsReplayTooOld;
        if (self.seen & (@as(u64, 1) << @as(u6, @intCast(distance))) != 0)
            return error.DtlsReplayDuplicate;
    }

    fn accept(self: *Replay, sequence: u48) void {
        if (self.seen == 0) {
            self.highest = sequence;
            self.seen = 1;
        } else if (sequence > self.highest) {
            const distance = sequence - self.highest;
            self.seen = if (distance >= 64) 1 else (self.seen << @as(u6, @intCast(distance))) | 1;
            self.highest = sequence;
        } else {
            self.seen |= @as(u64, 1) << @as(u6, @intCast(self.highest - sequence));
        }
    }
};

pub const Sender = struct {
    material: Material,
    epoch: u16,
    sequence: u64 = 0,
    closed: bool = false,

    pub fn init(material: Material, epoch: u16) !Sender {
        if (epoch == 0) return error.DtlsWrongEpoch;
        return .{ .material = material, .epoch = epoch };
    }

    pub fn seal(self: *Sender, kind: u8, content: []const u8, output: []u8) ![]const u8 {
        if (self.closed) return error.DtlsClosed;
        if (!valid_kind(kind)) return error.DtlsInvalidContentType;
        if (content.len > plaintext_bytes_max) return error.DtlsRecordTooLarge;
        if (self.sequence >= records_per_key_max) return error.DtlsSequenceExhausted;
        const length = header_bytes + expansion_bytes + content.len;
        if (output.len < length) return error.BufferTooSmall;
        if (keys.overlap(output[0..length], std.mem.asBytes(self)) or
            keys.overlap(content, std.mem.asBytes(self)) or
            keys.overlap(output[0..length], content)) return error.DtlsAliasedBuffer;
        const header: Header = .{
            .kind = kind,
            .epoch = self.epoch,
            .sequence = @intCast(self.sequence),
        };
        encode_header(header, @intCast(expansion_bytes + content.len), output[0..header_bytes]);
        @memcpy(output[header_bytes..][0..8], output[3..11]);
        const nonce = nonce_for(self.material.iv, output[header_bytes..][0..8].*);
        const aad = additional_data(header, @intCast(content.len));
        var tag: [Aead.tag_length]u8 = undefined;
        Aead.encrypt(
            output[header_bytes + 8 ..][0..content.len],
            &tag,
            content,
            &aad,
            nonce,
            self.material.key,
        );
        @memcpy(output[header_bytes + 8 + content.len ..][0..tag.len], &tag);
        self.sequence += 1;
        return output[0..length];
    }

    pub fn clear(self: *Sender) void {
        std.crypto.secureZero(u8, std.mem.asBytes(&self.material));
        self.closed = true;
    }
};

pub const Opened = struct { header: Header, bytes: []const u8 };
pub const Receiver = struct {
    material: Material,
    epoch: u16,
    replay: Replay = .{},
    accepted: u64 = 0,
    closed: bool = false,

    pub fn init(material: Material, epoch: u16) !Receiver {
        if (epoch == 0) return error.DtlsWrongEpoch;
        return .{ .material = material, .epoch = epoch };
    }

    pub fn open(self: *Receiver, source: []const u8, output: []u8) !Opened {
        if (self.closed) return error.DtlsClosed;
        if (keys.overlap(source, std.mem.asBytes(self)) or
            keys.overlap(output, std.mem.asBytes(self)) or keys.overlap(source, output))
            return error.DtlsAliasedBuffer;
        const parsed = try parse(source);
        if (parsed.consumed != source.len) return error.DtlsTrailingRecord;
        if (parsed.header.epoch != self.epoch) return error.DtlsWrongEpoch;
        if (parsed.payload.len < expansion_bytes) return error.DtlsInvalidRecord;
        if (self.accepted >= records_per_key_max) return error.DtlsSequenceExhausted;
        try self.replay.check(parsed.header.sequence);
        const length = parsed.payload.len - expansion_bytes;
        if (output.len < length) return error.BufferTooSmall;
        const nonce = nonce_for(self.material.iv, parsed.payload[0..8].*);
        const aad = additional_data(parsed.header, @intCast(length));
        var decrypted: [plaintext_bytes_max]u8 = undefined;
        defer std.crypto.secureZero(u8, &decrypted);
        const encrypted = parsed.payload[8..][0..length];
        const tag = parsed.payload[8 + length ..][0..Aead.tag_length].*;
        Aead.decrypt(decrypted[0..length], encrypted, tag, &aad, nonce, self.material.key) catch
            return error.DtlsAuthenticationFailed;
        @memcpy(output[0..length], decrypted[0..length]);
        self.replay.accept(parsed.header.sequence);
        self.accepted += 1;
        return .{ .header = parsed.header, .bytes = output[0..length] };
    }

    pub fn clear(self: *Receiver) void {
        std.crypto.secureZero(u8, std.mem.asBytes(&self.material));
        self.closed = true;
    }
};

fn encode_header(header: Header, length: u16, output: *[header_bytes]u8) void {
    output[0] = header.kind;
    std.mem.writeInt(u16, output[1..3], header.version, .big);
    std.mem.writeInt(u16, output[3..5], header.epoch, .big);
    std.mem.writeInt(u48, output[5..11], header.sequence, .big);
    std.mem.writeInt(u16, output[11..13], length, .big);
}

fn additional_data(header: Header, length: u16) [13]u8 {
    var result: [13]u8 = undefined;
    std.mem.writeInt(u16, result[0..2], header.epoch, .big);
    std.mem.writeInt(u48, result[2..8], header.sequence, .big);
    result[8] = header.kind;
    std.mem.writeInt(u16, result[9..11], header.version, .big);
    std.mem.writeInt(u16, result[11..13], length, .big);
    return result;
}

fn nonce_for(iv: [4]u8, explicit: [8]u8) [12]u8 {
    var result: [12]u8 = undefined;
    @memcpy(result[0..4], &iv);
    @memcpy(result[4..12], &explicit);
    return result;
}

fn valid_kind(kind: u8) bool {
    return kind >= 20 and kind <= 23;
}

fn test_material() Material {
    const block = @embedFile("testing/key-block.bin");
    return .{ .key = block[0..16].*, .iv = block[32..36].* };
}

test "DTLS records: independent OpenSSL ciphertext nonce epoch sequence and exact payload" {
    const expected = @embedFile("testing/record-first.bin");
    var sender = try Sender.init(test_material(), 1);
    var receiver = try Receiver.init(test_material(), 1);
    var wire: [128]u8 = undefined;
    var output: [128]u8 = undefined;
    const encoded = try sender.seal(23, "verified channel bytes", &wire);
    try std.testing.expectEqualSlices(u8, expected, encoded);
    const opened = try receiver.open(expected, &output);
    try std.testing.expectEqualStrings("verified channel bytes", opened.bytes);
    try std.testing.expectEqual(@as(u48, 0), opened.header.sequence);
    try std.testing.expectEqual(@as(u16, 1), opened.header.epoch);
    try std.testing.expectEqual(@as(u64, 1), sender.sequence);
    try std.testing.expectEqual(@as(u64, 1), receiver.accepted);
}

test "DTLS records: replay window accepts reordering and external explicit nonce then rejects old" {
    var receiver = try Receiver.init(test_material(), 1);
    var output: [128]u8 = undefined;
    _ = try receiver.open(@embedFile("testing/record-first.bin"), &output);
    _ = try receiver.open(@embedFile("testing/record-later.bin"), &output);
    const reordered = try receiver.open(@embedFile("testing/record-reordered.bin"), &output);
    try std.testing.expectEqual(@as(usize, 0), reordered.bytes.len);
    const external = try receiver.open(@embedFile("testing/record-explicit.bin"), &output);
    try std.testing.expectEqualStrings("external nonce", external.bytes);
    const before = receiver;
    try std.testing.expectError(
        error.DtlsReplayDuplicate,
        receiver.open(@embedFile("testing/record-reordered.bin"), &output),
    );
    try std.testing.expectError(
        error.DtlsReplayTooOld,
        receiver.open(@embedFile("testing/record-first.bin"), &output),
    );
    try std.testing.expectEqualDeep(before, receiver);
    _ = try receiver.open(@embedFile("testing/record-highest.bin"), &output);
    try std.testing.expectEqual(std.math.maxInt(u48), receiver.replay.highest);
}

test "DTLS records: every truncated prefix rejects without advancing replay or exposing plaintext" {
    const encoded = @embedFile("testing/record-first.bin");
    var receiver = try Receiver.init(test_material(), 1);
    const before = receiver;
    var output: [128]u8 = @splat(0xa5);
    for (0..encoded.len) |length| {
        if (receiver.open(encoded[0..length], &output)) |_| {
            return error.TestExpectedError;
        } else |_| {}
        try std.testing.expectEqualDeep(before, receiver);
        try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
    }
    for (0..encoded.len) |offset| {
        var damaged = encoded.*;
        damaged[offset] ^= 1;
        if (receiver.open(&damaged, &output)) |_| return error.TestExpectedError else |_| {}
        try std.testing.expectEqualDeep(before, receiver);
        try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
    }
    _ = try receiver.open(encoded, &output);
}

test "DTLS records: failed high sequence authentication cannot slide the replay window" {
    var receiver = try Receiver.init(test_material(), 1);
    var damaged = @embedFile("testing/record-highest.bin").*;
    damaged[damaged.len - 1] ^= 1;
    var output: [128]u8 = @splat(0xa5);
    const before = receiver;
    try std.testing.expectError(error.DtlsAuthenticationFailed, receiver.open(&damaged, &output));
    try std.testing.expectEqualDeep(before, receiver);
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
    try std.testing.expectError(
        error.BufferTooSmall,
        receiver.open(@embedFile("testing/record-first.bin"), output[0..1]),
    );
    try std.testing.expectEqualDeep(before, receiver);
    _ = try receiver.open(@embedFile("testing/record-first.bin"), &output);
}

test "DTLS records: plaintext framing permits coalescing and preserves datagram boundaries" {
    var output: [128]u8 = undefined;
    const first = try plaintext(.{
        .kind = 22,
        .epoch = 0,
        .sequence = 0,
        .version = 0xfeff,
    }, "hello", &output);
    const length = first.len;
    const second = try plaintext(.{
        .kind = 20,
        .epoch = 0,
        .sequence = 1,
    }, "\x01", output[length..]);
    const parsed = try parse(output[0 .. length + second.len]);
    try std.testing.expectEqualStrings("hello", parsed.payload);
    const rest = try parse(output[parsed.consumed .. length + second.len]);
    try std.testing.expectEqualStrings("\x01", rest.payload);
    try std.testing.expectError(error.DtlsTruncatedRecord, parse(output[0 .. length - 1]));
    try std.testing.expectError(error.DtlsUnencryptedApplication, plaintext(.{
        .kind = 23,
        .epoch = 0,
        .sequence = 0,
    }, "data", &output));
}

test "DTLS records: key budget capacity aliasing and cleared state cannot reuse a nonce" {
    var sender = try Sender.init(test_material(), 1);
    var receiver = try Receiver.init(test_material(), 1);
    sender.sequence = records_per_key_max - 1;
    var wire: [record_bytes_max]u8 = undefined;
    var output: [plaintext_bytes_max]u8 = undefined;
    const last = try sender.seal(23, "last", &wire);
    _ = try receiver.open(last, &output);
    @memset(&wire, 0xa5);
    try std.testing.expectError(error.DtlsSequenceExhausted, sender.seal(23, "", &wire));
    try std.testing.expect(std.mem.allEqual(u8, &wire, 0xa5));
    sender = try Sender.init(test_material(), 1);
    try std.testing.expectError(error.BufferTooSmall, sender.seal(23, "x", wire[0..37]));
    try std.testing.expectEqual(@as(u64, 0), sender.sequence);
    try std.testing.expectError(error.DtlsAliasedBuffer, sender.seal(23, wire[0..1], &wire));
    sender.clear();
    receiver.clear();
    try std.testing.expect(std.mem.allEqual(u8, &sender.material.key, 0));
    try std.testing.expect(std.mem.allEqual(u8, &receiver.material.key, 0));
    try std.testing.expectError(error.DtlsClosed, sender.seal(23, "", &wire));
    try std.testing.expectError(error.DtlsClosed, receiver.open(&.{}, &output));
    try std.testing.expectError(error.DtlsWrongEpoch, Sender.init(test_material(), 0));
    try std.testing.expectError(error.DtlsWrongEpoch, Receiver.init(test_material(), 0));
}

test "DTLS records: maximum and empty payloads stay within caller buffers" {
    var sender = try Sender.init(test_material(), 2);
    var receiver = try Receiver.init(test_material(), 2);
    var wire: [record_bytes_max]u8 = undefined;
    var output: [plaintext_bytes_max]u8 = undefined;
    var payload: [plaintext_bytes_max + 1]u8 = @splat(0x5a);
    try std.testing.expectError(error.DtlsRecordTooLarge, sender.seal(23, &payload, &wire));
    const encoded = try sender.seal(23, payload[0..plaintext_bytes_max], &wire);
    try std.testing.expectEqual(record_bytes_max, encoded.len);
    try std.testing.expectEqualSlices(
        u8,
        payload[0..plaintext_bytes_max],
        (try receiver.open(encoded, &output)).bytes,
    );
    const empty = try sender.seal(23, "", &wire);
    try std.testing.expectEqual(@as(usize, 0), (try receiver.open(empty, &output)).bytes.len);
}

test "DTLS records: fuzz datagrams never expose unauthenticated plaintext or advance replay" {
    try std.testing.fuzz({}, fuzz_records, .{});
}

fn fuzz_records(_: void, smith: *std.testing.Smith) !void {
    var source: [512]u8 = undefined;
    for (&source) |*byte| byte.* = smith.value(u8);
    var expected: [256]u8 = undefined;
    const valid = smith.value(bool);
    var length = smith.index(source.len + 1);
    var expected_length: usize = 0;
    if (valid) {
        expected_length = smith.index(expected.len + 1);
        for (expected[0..expected_length]) |*byte| byte.* = smith.value(u8);
        var sender = try Sender.init(test_material(), 1);
        sender.sequence = smith.value(u16);
        length = (try sender.seal(23, expected[0..expected_length], &source)).len;
        if (smith.value(bool)) source[smith.index(length)] ^= smith.value(u8);
    }
    var receiver = try Receiver.init(test_material(), 1);
    const before = receiver;
    var output: [plaintext_bytes_max]u8 = @splat(0xa5);
    const opened = receiver.open(source[0..length], &output) catch {
        try std.testing.expectEqualDeep(before, receiver);
        try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
        return;
    };
    try std.testing.expectEqual(@as(u64, 1), receiver.accepted);
    if (valid) try std.testing.expectEqualSlices(u8, expected[0..expected_length], opened.bytes);
}
