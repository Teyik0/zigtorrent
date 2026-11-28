const std = @import("std");
const Crc32c = std.hash.crc.@"CRC-32/ISCSI";

pub const packet_bytes_max = 16384;
pub const header_bytes = 12;
pub const chunks_max = 32;
pub const parameters_max = 32;
pub const Header = struct { source_port: u16, destination_port: u16, verification_tag: u32 };
pub const Chunk = struct { start: u32, end: u32, kind: u8, flags: u8 };
pub const Parameter = struct { start: u32, end: u32, kind: u16 };
pub const Input = struct { value: []const u8, kind: u8, flags: u8 = 0 };
pub const ParameterInput = struct { value: []const u8, kind: u16 };
pub const UnknownAction = enum(u2) { stop, stop_report, skip, skip_report };
pub const Encoding = struct { header: Header, chunks: []const Input };

pub const Message = struct {
    bytes: []const u8,
    header: Header,
    chunks: []const Chunk,

    pub fn value(self: Message, chunk: Chunk) Input {
        return .{
            .value = self.bytes[chunk.start..chunk.end],
            .kind = chunk.kind,
            .flags = chunk.flags,
        };
    }
};

pub const Parameters = struct {
    bytes: []const u8,
    items: []const Parameter,

    pub fn value(self: Parameters, parameter: Parameter) []const u8 {
        return self.bytes[parameter.start..parameter.end];
    }
};

pub fn parse(bytes: []const u8, chunks: []Chunk) !Message {
    if (bytes.len > packet_bytes_max) return error.SctpPacketTooLarge;
    if (bytes.len < header_bytes + 4) return error.SctpTruncated;
    if (bytes.len % 4 != 0) return error.SctpInvalidLength;
    const header = Header{
        .source_port = std.mem.readInt(u16, bytes[0..2], .big),
        .destination_port = std.mem.readInt(u16, bytes[2..4], .big),
        .verification_tag = std.mem.readInt(u32, bytes[4..8], .big),
    };
    try check_ports(header);
    if (std.mem.readInt(u32, bytes[8..12], .little) != checksum(bytes))
        return error.SctpInvalidChecksum;
    if (overlap(bytes, std.mem.sliceAsBytes(chunks))) return error.SctpAliasedBuffer;
    var offset: usize = header_bytes;
    var count: usize = 0;
    while (offset < bytes.len) {
        if (count == chunks_max or count == chunks.len) return error.SctpChunksFull;
        if (bytes.len - offset < 4) return error.SctpTruncated;
        const length = std.mem.readInt(u16, bytes[offset + 2 ..][0..2], .big);
        if (length < 4) return error.SctpInvalidLength;
        if (padded(length) > bytes.len - offset) return error.SctpTruncated;
        chunks[count] = .{
            .start = @intCast(offset + 4),
            .end = @intCast(offset + length),
            .kind = bytes[offset],
            .flags = bytes[offset + 1],
        };
        offset += padded(length);
        count += 1;
    }
    return .{ .bytes = bytes, .header = header, .chunks = chunks[0..count] };
}

pub fn encode(options: Encoding, output: []u8) ![]const u8 {
    try check_ports(options.header);
    if (options.chunks.len == 0) return error.SctpEmptyPacket;
    if (options.chunks.len > chunks_max) return error.SctpChunksFull;
    var length: usize = header_bytes;
    for (options.chunks) |chunk| {
        if (chunk.value.len > packet_bytes_max - 4) return error.SctpPacketTooLarge;
        const size = padded(4 + chunk.value.len);
        if (size > packet_bytes_max - length) return error.SctpPacketTooLarge;
        length += size;
    }
    if (output.len < length) return error.BufferTooSmall;
    if (overlap(output[0..length], std.mem.sliceAsBytes(options.chunks)))
        return error.SctpAliasedBuffer;
    for (options.chunks) |chunk| {
        if (overlap(output[0..length], chunk.value)) return error.SctpAliasedBuffer;
    }
    @memset(output[0..length], 0);
    std.mem.writeInt(u16, output[0..2], options.header.source_port, .big);
    std.mem.writeInt(u16, output[2..4], options.header.destination_port, .big);
    std.mem.writeInt(u32, output[4..8], options.header.verification_tag, .big);
    var offset: usize = header_bytes;
    for (options.chunks) |chunk| {
        output[offset] = chunk.kind;
        output[offset + 1] = chunk.flags;
        std.mem.writeInt(u16, output[offset + 2 ..][0..2], @intCast(4 + chunk.value.len), .big);
        @memcpy(output[offset + 4 ..][0..chunk.value.len], chunk.value);
        offset += padded(4 + chunk.value.len);
    }
    std.mem.writeInt(u32, output[8..12], checksum(output[0..length]), .little);
    return output[0..length];
}

pub fn parse_parameters(bytes: []const u8, parameters: []Parameter) !Parameters {
    if (bytes.len > packet_bytes_max) return error.SctpParametersTooLarge;
    if (overlap(bytes, std.mem.sliceAsBytes(parameters))) return error.SctpAliasedBuffer;
    var offset: usize = 0;
    var count: usize = 0;
    while (offset < bytes.len) {
        if (count == parameters_max or count == parameters.len) return error.SctpParametersFull;
        if (bytes.len - offset < 4) return error.SctpTruncated;
        const length = std.mem.readInt(u16, bytes[offset + 2 ..][0..2], .big);
        if (length < 4) return error.SctpInvalidLength;
        if (length > bytes.len - offset) return error.SctpTruncated;
        parameters[count] = .{
            .start = @intCast(offset + 4),
            .end = @intCast(offset + length),
            .kind = std.mem.readInt(u16, bytes[offset..][0..2], .big),
        };
        count += 1;
        if (length == bytes.len - offset) break;
        if (padded(length) > bytes.len - offset) return error.SctpTruncated;
        offset += padded(length);
    }
    return .{ .bytes = bytes, .items = parameters[0..count] };
}

pub fn encode_parameters(parameters: []const ParameterInput, output: []u8) ![]const u8 {
    const length = try parameter_bytes(parameters);
    if (output.len < length) return error.BufferTooSmall;
    if (overlap(output[0..length], std.mem.sliceAsBytes(parameters)))
        return error.SctpAliasedBuffer;
    for (parameters) |parameter| {
        if (overlap(output[0..length], parameter.value)) return error.SctpAliasedBuffer;
    }
    var offset: usize = 0;
    for (parameters) |parameter| {
        const size = 4 + parameter.value.len;
        std.mem.writeInt(u16, output[offset..][0..2], parameter.kind, .big);
        std.mem.writeInt(u16, output[offset + 2 ..][0..2], @intCast(size), .big);
        @memcpy(output[offset + 4 ..][0..parameter.value.len], parameter.value);
        @memset(output[offset + size .. offset + padded(size)], 0);
        offset += padded(size);
    }
    return output[0..length];
}

pub fn parameter_bytes(parameters: []const ParameterInput) !usize {
    if (parameters.len > parameters_max) return error.SctpParametersFull;
    var length: usize = 0;
    for (parameters) |parameter| {
        if (parameter.value.len > packet_bytes_max - 4) return error.SctpParametersTooLarge;
        const size = padded(4 + parameter.value.len);
        if (size > packet_bytes_max - length) return error.SctpParametersTooLarge;
        length += size;
    }
    return length;
}

pub fn chunk_action(kind: u8) UnknownAction {
    return @fromBackingInt(@intCast(kind >> 6));
}

pub fn parameter_action(kind: u16) UnknownAction {
    return @fromBackingInt(@intCast(kind >> 14));
}

fn checksum(bytes: []const u8) u32 {
    if (bytes.len < header_bytes) return 0;
    var crc = Crc32c.init();
    crc.update(bytes[0..8]);
    crc.update(&.{ 0, 0, 0, 0 });
    crc.update(bytes[12..]);
    return crc.final();
}

pub fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const first_start = @intFromPtr(first.ptr);
    const second_start = @intFromPtr(second.ptr);
    return if (first_start <= second_start)
        second_start - first_start < first.len
    else
        first_start - second_start < second.len;
}

fn padded(length: usize) usize {
    return (length + 3) & ~@as(usize, 3);
}

fn check_ports(header: Header) !void {
    if (header.source_port == 0 or header.destination_port == 0) return error.SctpInvalidPort;
}

const fixtures = [_][]const u8{
    @embedFile("testing/init.bin"),
    @embedFile("testing/init-ack.bin"),
    @embedFile("testing/data-open.bin"),
    @embedFile("testing/data-binary.bin"),
    @embedFile("testing/data-empty.bin"),
    @embedFile("testing/sack.bin"),
    @embedFile("testing/cookie-data.bin"),
    @embedFile("testing/heartbeat.bin"),
    @embedFile("testing/chromium-init.bin"),
};
const test_header: Header = .{
    .source_port = 5000,
    .destination_port = 5000,
    .verification_tag = 0,
};

test "SCTP packet: independent bitwise CRC vectors round trip exact bytes and borrowed ranges" {
    try std.testing.expectEqual(@as(u32, 0xe3069283), Crc32c.hash("123456789"));
    var chunks: [chunks_max]Chunk = undefined;
    var output: [512]u8 = undefined;
    var inputs: [chunks_max]Input = undefined;
    for (fixtures) |fixture| {
        const message = try parse(fixture, &chunks);
        try std.testing.expectEqual(@as(u16, 5000), message.header.source_port);
        for (message.chunks, 0..) |chunk, index| {
            inputs[index] = message.value(chunk);
            try std.testing.expectEqual(fixture.ptr + chunk.start, inputs[index].value.ptr);
        }
        const encoded = try encode(.{
            .header = message.header,
            .chunks = inputs[0..message.chunks.len],
        }, &output);
        try std.testing.expectEqualSlices(u8, fixture, encoded);
    }
}

test "SCTP packet: all INIT truncations bit flips malformed lengths and zero ports reject" {
    const fixture = fixtures[0];
    var chunks: [chunks_max]Chunk = undefined;
    var copy: [256]u8 = undefined;
    for (0..fixture.len) |length| {
        @memcpy(copy[0..length], fixture[0..length]);
        if (length >= 12) std.mem.writeInt(u32, copy[8..12], checksum(copy[0..length]), .little);
        if (parse(copy[0..length], &chunks)) |_| return error.TestUnexpectedResult else |_| {}
    }
    for (0..fixture.len * 8) |bit| {
        @memcpy(copy[0..fixture.len], fixture);
        copy[bit / 8] ^= @as(u8, 1) << @as(u3, @intCast(bit % 8));
        try std.testing.expectError(
            error.SctpInvalidChecksum,
            parse(copy[0..fixture.len], &chunks),
        );
    }
    for (0..4) |length| {
        @memcpy(copy[0..fixture.len], fixture);
        std.mem.writeInt(u16, copy[14..16], @intCast(length), .big);
        std.mem.writeInt(u32, copy[8..12], checksum(copy[0..fixture.len]), .little);
        try std.testing.expectError(error.SctpInvalidLength, parse(copy[0..fixture.len], &chunks));
    }
    @memcpy(copy[0..fixture.len], fixture);
    @memset(copy[0..2], 0);
    try std.testing.expectError(error.SctpInvalidPort, parse(copy[0..fixture.len], &chunks));
}

test "SCTP packet: queue limits and aliased metadata or payload fail before output mutation" {
    var chunks: [chunks_max]Chunk = undefined;
    var output: [256]u8 = @splat(0xaa);
    try std.testing.expectError(error.SctpChunksFull, parse(fixtures[0], chunks[0..0]));
    try std.testing.expectError(error.SctpEmptyPacket, encode(.{
        .header = test_header,
        .chunks = &.{},
    }, &output));
    try std.testing.expectError(error.SctpAliasedBuffer, encode(.{
        .header = test_header,
        .chunks = &.{.{ .kind = 4, .value = output[0..8] }},
    }, &output));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xaa));
    const bytes = std.mem.asBytes(&chunks);
    @memcpy(bytes[0..fixtures[0].len], fixtures[0]);
    try std.testing.expectError(error.SctpAliasedBuffer, parse(bytes[0..fixtures[0].len], &chunks));
    var inputs: [chunks_max + 1]Input = @splat(.{ .kind = 132, .value = "" });
    _ = try encode(.{ .header = test_header, .chunks = inputs[0..chunks_max] }, &output);
    const parsed = try parse(output[0 .. header_bytes + chunks_max * 4], &chunks);
    try std.testing.expectEqual(@as(usize, chunks_max), parsed.chunks.len);
    try std.testing.expectError(error.SctpChunksFull, encode(.{
        .header = test_header,
        .chunks = &inputs,
    }, &output));
    output[header_bytes + chunks_max * 4 ..][0..4].* = .{ 132, 0, 0, 4 };
    const length = header_bytes + (chunks_max + 1) * 4;
    std.mem.writeInt(u32, output[8..12], checksum(output[0..length]), .little);
    try std.testing.expectError(error.SctpChunksFull, parse(output[0..length], &chunks));
}

test "SCTP packet: parameter padding is ignored and final padding may be inside or outside chunk" {
    var indices: [parameters_max]Parameter = undefined;
    var bytes: [32]u8 = undefined;
    const encoded = try encode_parameters(&.{
        .{ .kind = 0x8008, .value = "a" },
        .{ .kind = 7, .value = "xyz" },
    }, &bytes);
    try std.testing.expectEqual(@as(usize, 16), encoded.len);
    for ([_]usize{ 15, 16 }) |length| {
        const parsed = try parse_parameters(bytes[0..length], &indices);
        try std.testing.expectEqual(@as(usize, 2), parsed.items.len);
        try std.testing.expectEqualStrings("xyz", parsed.value(parsed.items[1]));
    }
    bytes[5] = 0xff;
    bytes[15] = 0xee;
    const parsed = try parse_parameters(encoded, &indices);
    try std.testing.expectEqualStrings("a", parsed.value(parsed.items[0]));
    try std.testing.expectError(error.SctpTruncated, parse_parameters(bytes[0..14], &indices));
    try std.testing.expectError(error.SctpParametersFull, parse_parameters(encoded, indices[0..1]));
    for (0..4) |action| {
        const expected: UnknownAction = @fromBackingInt(@intCast(action));
        try std.testing.expectEqual(expected, chunk_action(@as(u8, @intCast(action)) << 6));
        try std.testing.expectEqual(expected, parameter_action(@as(u16, @intCast(action)) << 14));
    }
}

test "SCTP packet: byte limits and parameter input overlap remain explicit" {
    var oversized: [packet_bytes_max + 4]u8 = undefined;
    var chunks: [chunks_max]Chunk = undefined;
    var parameters: [parameters_max]Parameter = undefined;
    try std.testing.expectError(error.SctpPacketTooLarge, parse(&oversized, &chunks));
    try std.testing.expectError(
        error.SctpParametersTooLarge,
        parse_parameters(&oversized, &parameters),
    );
    try std.testing.expectError(error.SctpAliasedBuffer, encode_parameters(&.{
        .{ .kind = 7, .value = oversized[0..3] },
    }, &oversized));
    try std.testing.expectError(error.BufferTooSmall, encode(.{
        .header = test_header,
        .chunks = &.{.{ .kind = 11, .value = "" }},
    }, oversized[0..15]));
}

test "SCTP packet: bounded hostile and checksum-valid chunks and parameters fuzz" {
    try std.testing.fuzz({}, fuzz_packet, .{});
}

fn fuzz_packet(_: void, smith: *std.testing.Smith) !void {
    var storage: [packet_bytes_max + 4]u8 = undefined;
    var source = storage[0..smith.index(storage.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const fixture = fixtures[smith.index(fixtures.len)];
        source = storage[0..fixture.len];
        @memcpy(source, fixture);
        source[smith.index(source.len)] ^= smith.value(u8);
    }
    if (smith.value(bool)) {
        const parameters = "\x80\x08\x00\x06\x82\xc0\x00\x00\xc0\x00\x00\x04";
        source = storage[0..parameters.len];
        @memcpy(source, parameters);
        source[smith.index(source.len)] ^= smith.value(u8);
    }
    if (source.len >= 12 and smith.value(bool))
        std.mem.writeInt(u32, source[8..12], checksum(source), .little);
    var chunks: [chunks_max]Chunk = undefined;
    var parameters: [parameters_max]Parameter = undefined;
    if (parse(source, &chunks)) |message| {
        for (message.chunks) |chunk| {
            try std.testing.expect(chunk.start <= chunk.end and chunk.end <= source.len);
        }
    } else |_| {}
    if (parse_parameters(source, &parameters)) |parsed| {
        for (parsed.items) |parameter| {
            try std.testing.expect(
                parameter.start <= parameter.end and parameter.end <= source.len,
            );
        }
    } else |_| {}
}
