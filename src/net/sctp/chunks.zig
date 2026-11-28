const std = @import("std");
const packet = @import("packet.zig");

pub const ack_blocks_max = 32;
pub const body_bytes_max = packet.packet_bytes_max - packet.header_bytes - 4;
pub const Init = struct {
    initiate_tag: u32,
    receiver_window_bytes: u32,
    outbound_streams: u16,
    inbound_streams: u16,
    initial_tsn: u32,
    parameters: packet.Parameters,
};
pub const InitEncoding = struct {
    initiate_tag: u32,
    receiver_window_bytes: u32,
    outbound_streams: u16,
    inbound_streams: u16,
    initial_tsn: u32,
    parameters: []const packet.ParameterInput = &.{},
    acknowledgement: bool = false,
};
pub const Data = struct {
    tsn: u32,
    stream: u16,
    stream_sequence: u16,
    ppid: u32,
    flags: u8,
    payload: []const u8,
};
pub const Gap = struct { start: u16, end: u16 };
pub const SackEncoding = struct {
    cumulative_tsn: u32,
    receiver_window_bytes: u32,
    gaps: []const Gap = &.{},
    duplicates: []const u32 = &.{},
};
pub const Sack = struct {
    cumulative_tsn: u32,
    receiver_window_bytes: u32,
    gaps_bytes: []const u8,
    duplicates_bytes: []const u8,

    pub fn gap(self: Sack, index: usize) !Gap {
        if (index >= self.gaps_bytes.len / 4) return error.SctpInvalidAckIndex;
        const bytes = self.gaps_bytes[index * 4 ..][0..4];
        return .{
            .start = std.mem.readInt(u16, bytes[0..2], .big),
            .end = std.mem.readInt(u16, bytes[2..4], .big),
        };
    }

    pub fn duplicate(self: Sack, index: usize) !u32 {
        if (index >= self.duplicates_bytes.len / 4) return error.SctpInvalidAckIndex;
        return std.mem.readInt(u32, self.duplicates_bytes[index * 4 ..][0..4], .big);
    }
};

pub fn decode_init(input: packet.Input, parameters: []packet.Parameter) !Init {
    if (input.kind != 1 and input.kind != 2) return error.SctpUnexpectedChunk;
    const bytes = input.value;
    if (bytes.len < 16) return error.SctpTruncated;
    if (bytes.len > body_bytes_max) return error.SctpPacketTooLarge;
    if (packet.overlap(bytes, std.mem.sliceAsBytes(parameters))) return error.SctpAliasedBuffer;
    const result = Init{
        .initiate_tag = std.mem.readInt(u32, bytes[0..4], .big),
        .receiver_window_bytes = std.mem.readInt(u32, bytes[4..8], .big),
        .outbound_streams = std.mem.readInt(u16, bytes[8..10], .big),
        .inbound_streams = std.mem.readInt(u16, bytes[10..12], .big),
        .initial_tsn = std.mem.readInt(u32, bytes[12..16], .big),
        .parameters = try packet.parse_parameters(bytes[16..], parameters),
    };
    try check_init(result);
    return result;
}

pub fn encode_init(options: InitEncoding, output: []u8) !packet.Input {
    const length = 16 + try packet.parameter_bytes(options.parameters);
    if (length > body_bytes_max) return error.SctpPacketTooLarge;
    if (output.len < length) return error.BufferTooSmall;
    if (packet.overlap(output[0..length], std.mem.sliceAsBytes(options.parameters)))
        return error.SctpAliasedBuffer;
    for (options.parameters) |parameter| {
        if (packet.overlap(output[0..length], parameter.value)) return error.SctpAliasedBuffer;
    }
    try check_init(options);
    _ = try packet.encode_parameters(options.parameters, output[16..length]);
    std.mem.writeInt(u32, output[0..4], options.initiate_tag, .big);
    std.mem.writeInt(u32, output[4..8], options.receiver_window_bytes, .big);
    std.mem.writeInt(u16, output[8..10], options.outbound_streams, .big);
    std.mem.writeInt(u16, output[10..12], options.inbound_streams, .big);
    std.mem.writeInt(u32, output[12..16], options.initial_tsn, .big);
    return .{ .kind = if (options.acknowledgement) 2 else 1, .value = output[0..length] };
}

pub fn validate_dtls_init(value: Init) !void {
    for (value.parameters.items) |parameter| {
        switch (parameter.kind) {
            5, 6, 11, 12 => return error.SctpAddressParameterForbidden,
            else => {},
        }
    }
}

pub fn decode_data(input: packet.Input) !Data {
    if (input.kind != 0) return error.SctpUnexpectedChunk;
    const bytes = input.value;
    if (bytes.len < 12) return error.SctpTruncated;
    if (bytes.len == 12) return error.SctpEmptyData;
    if (bytes.len > body_bytes_max) return error.SctpPacketTooLarge;
    return .{
        .tsn = std.mem.readInt(u32, bytes[0..4], .big),
        .stream = std.mem.readInt(u16, bytes[4..6], .big),
        .stream_sequence = std.mem.readInt(u16, bytes[6..8], .big),
        .ppid = std.mem.readInt(u32, bytes[8..12], .big),
        .flags = input.flags & 15,
        .payload = bytes[12..],
    };
}

pub fn encode_data(value: Data, output: []u8) !packet.Input {
    if (value.payload.len == 0) return error.SctpEmptyData;
    if (value.payload.len > body_bytes_max - 12) return error.SctpPacketTooLarge;
    if (value.flags & 0xf0 != 0) return error.SctpInvalidDataFlags;
    const length = 12 + value.payload.len;
    if (output.len < length) return error.BufferTooSmall;
    if (packet.overlap(output[0..length], value.payload)) return error.SctpAliasedBuffer;
    std.mem.writeInt(u32, output[0..4], value.tsn, .big);
    std.mem.writeInt(u16, output[4..6], value.stream, .big);
    std.mem.writeInt(u16, output[6..8], value.stream_sequence, .big);
    std.mem.writeInt(u32, output[8..12], value.ppid, .big);
    @memcpy(output[12..length], value.payload);
    return .{ .kind = 0, .flags = value.flags, .value = output[0..length] };
}

pub fn decode_sack(input: packet.Input) !Sack {
    if (input.kind != 3) return error.SctpUnexpectedChunk;
    const bytes = input.value;
    if (bytes.len < 12) return error.SctpTruncated;
    const gaps = std.mem.readInt(u16, bytes[8..10], .big);
    const duplicates = std.mem.readInt(u16, bytes[10..12], .big);
    try check_ack_counts(gaps, duplicates);
    const gaps_end = 12 + @as(usize, gaps) * 4;
    if (bytes.len != gaps_end + @as(usize, duplicates) * 4) return error.SctpInvalidLength;
    const result = Sack{
        .cumulative_tsn = std.mem.readInt(u32, bytes[0..4], .big),
        .receiver_window_bytes = std.mem.readInt(u32, bytes[4..8], .big),
        .gaps_bytes = bytes[12..gaps_end],
        .duplicates_bytes = bytes[gaps_end..],
    };
    var previous: u16 = 0;
    for (0..gaps) |index| {
        const current = try result.gap(index);
        try check_gap(current, previous);
        previous = current.end;
    }
    return result;
}

pub fn encode_sack(options: SackEncoding, output: []u8) !packet.Input {
    try check_ack_counts(options.gaps.len, options.duplicates.len);
    const length = 12 + options.gaps.len * 4 + options.duplicates.len * 4;
    if (output.len < length) return error.BufferTooSmall;
    if (packet.overlap(output[0..length], std.mem.sliceAsBytes(options.gaps)) or
        packet.overlap(output[0..length], std.mem.sliceAsBytes(options.duplicates)))
        return error.SctpAliasedBuffer;
    var previous: u16 = 0;
    for (options.gaps) |gap| {
        try check_gap(gap, previous);
        previous = gap.end;
    }
    std.mem.writeInt(u32, output[0..4], options.cumulative_tsn, .big);
    std.mem.writeInt(u32, output[4..8], options.receiver_window_bytes, .big);
    std.mem.writeInt(u16, output[8..10], @intCast(options.gaps.len), .big);
    std.mem.writeInt(u16, output[10..12], @intCast(options.duplicates.len), .big);
    var offset: usize = 12;
    for (options.gaps) |gap| {
        std.mem.writeInt(u16, output[offset..][0..2], gap.start, .big);
        std.mem.writeInt(u16, output[offset + 2 ..][0..2], gap.end, .big);
        offset += 4;
    }
    for (options.duplicates) |duplicate| {
        std.mem.writeInt(u32, output[offset..][0..4], duplicate, .big);
        offset += 4;
    }
    return .{ .kind = 3, .value = output[0..length] };
}

fn check_init(value: anytype) !void {
    if (value.initiate_tag == 0) return error.SctpInvalidInitiateTag;
    if (value.receiver_window_bytes < 1500) return error.SctpInvalidReceiverWindow;
    if (value.outbound_streams == 0 or value.inbound_streams == 0)
        return error.SctpInvalidStreamCount;
}

fn check_ack_counts(gaps: usize, duplicates: usize) !void {
    if (gaps > ack_blocks_max or duplicates > ack_blocks_max) return error.SctpAckBlocksFull;
}

fn check_gap(gap: Gap, previous: u16) !void {
    if (gap.start == 0 or gap.end < gap.start or gap.start <= previous)
        return error.SctpInvalidGap;
}

test "SCTP chunks: independent INIT and INIT ACK encode exact bytes with borrowed parameters" {
    const fixtures = [_][]const u8{
        @embedFile("testing/init.bin"),
        @embedFile("testing/init-ack.bin"),
        @embedFile("testing/chromium-init.bin"),
    };
    var indices: [packet.chunks_max]packet.Chunk = undefined;
    var parameters: [packet.parameters_max]packet.Parameter = undefined;
    var inputs: [packet.parameters_max]packet.ParameterInput = undefined;
    var output: [256]u8 = undefined;
    for (fixtures) |fixture| {
        const message = try packet.parse(fixture, &indices);
        const input = message.value(message.chunks[0]);
        const initial = try decode_init(input, &parameters);
        try validate_dtls_init(initial);
        for (initial.parameters.items, 0..) |parameter, index| inputs[index] = .{
            .kind = parameter.kind,
            .value = initial.parameters.value(parameter),
        };
        const encoded = try encode_init(.{
            .initiate_tag = initial.initiate_tag,
            .receiver_window_bytes = initial.receiver_window_bytes,
            .outbound_streams = initial.outbound_streams,
            .inbound_streams = initial.inbound_streams,
            .initial_tsn = initial.initial_tsn,
            .parameters = inputs[0..initial.parameters.items.len],
            .acknowledgement = input.kind == 2,
        }, &output);
        try std.testing.expectEqual(input.kind, encoded.kind);
        try std.testing.expect(encoded.value.len >= input.value.len);
        try std.testing.expect(encoded.value.len - input.value.len <= 3);
        try std.testing.expectEqualSlices(u8, input.value, encoded.value[0..input.value.len]);
        _ = try decode_init(encoded, &parameters);
    }
}

test "SCTP chunks: INIT mandatory values address ban and all fixed truncations reject" {
    var body: [128]u8 = undefined;
    var parameters: [packet.parameters_max]packet.Parameter = undefined;
    var options: InitEncoding = .{
        .initiate_tag = 1,
        .receiver_window_bytes = 1500,
        .outbound_streams = 1,
        .inbound_streams = 1,
        .initial_tsn = 0,
    };
    _ = try encode_init(options, &body);
    for (0..16) |length| {
        try std.testing.expectError(error.SctpTruncated, decode_init(.{
            .kind = 1,
            .value = body[0..length],
        }, &parameters));
    }
    options.initiate_tag = 0;
    try std.testing.expectError(error.SctpInvalidInitiateTag, encode_init(options, &body));
    options.initiate_tag = 1;
    options.receiver_window_bytes = 1499;
    try std.testing.expectError(error.SctpInvalidReceiverWindow, encode_init(options, &body));
    options.receiver_window_bytes = 1500;
    options.outbound_streams = 0;
    try std.testing.expectError(error.SctpInvalidStreamCount, encode_init(options, &body));
    options.outbound_streams = 1;
    for ([_]u16{ 5, 6, 11, 12 }) |kind| {
        options.parameters = &.{.{ .kind = kind, .value = "address" }};
        const initial = try decode_init(try encode_init(options, &body), &parameters);
        try std.testing.expectError(
            error.SctpAddressParameterForbidden,
            validate_dtls_init(initial),
        );
    }
}

test "SCTP chunks: DATA PPIDs TSN wrap boundaries and flags match independent packets" {
    const fixtures = [_][]const u8{
        @embedFile("testing/data-open.bin"),
        @embedFile("testing/data-binary.bin"),
        @embedFile("testing/data-empty.bin"),
    };
    var indices: [packet.chunks_max]packet.Chunk = undefined;
    var body: [512]u8 = undefined;
    for (fixtures, 0..) |fixture, index| {
        const message = try packet.parse(fixture, &indices);
        const input = message.value(message.chunks[0]);
        const value = try decode_data(input);
        try std.testing.expectEqual(@as(u32, 0xfffffffe) +% @as(u32, @intCast(index)), value.tsn);
        try std.testing.expectEqual(@as(u16, 1), value.stream);
        try std.testing.expectEqual(@as(u8, 3), value.flags);
        const encoded = try encode_data(value, &body);
        try std.testing.expectEqualSlices(u8, input.value, encoded.value);
        try std.testing.expectEqual(input.flags, encoded.flags);
    }
    var value = try decode_data(.{ .kind = 0, .flags = 0xff, .value = body[0..13] });
    try std.testing.expectEqual(@as(u8, 15), value.flags);
    value.flags = 16;
    try std.testing.expectError(error.SctpInvalidDataFlags, encode_data(value, &body));
    value.flags = 3;
    value.payload = "";
    try std.testing.expectError(error.SctpEmptyData, encode_data(value, &body));
    try std.testing.expectError(error.SctpEmptyData, decode_data(.{
        .kind = 0,
        .value = body[0..12],
    }));
}

test "SCTP chunks: SACK gaps duplicates exact lengths and zero receiver window match reference" {
    var indices: [packet.chunks_max]packet.Chunk = undefined;
    const message = try packet.parse(@embedFile("testing/sack.bin"), &indices);
    const input = message.value(message.chunks[0]);
    const sack = try decode_sack(input);
    try std.testing.expectEqual(@as(u32, 0xffffffff), sack.cumulative_tsn);
    try std.testing.expectEqual(Gap{ .start = 2, .end = 4 }, try sack.gap(0));
    try std.testing.expectEqual(@as(u32, 7), try sack.duplicate(1));
    try std.testing.expectError(error.SctpInvalidAckIndex, sack.gap(2));
    try std.testing.expectError(error.SctpInvalidAckIndex, sack.duplicate(2));
    var body: [256]u8 = undefined;
    const encoded = try encode_sack(.{
        .cumulative_tsn = sack.cumulative_tsn,
        .receiver_window_bytes = sack.receiver_window_bytes,
        .gaps = &.{ try sack.gap(0), try sack.gap(1) },
        .duplicates = &.{ try sack.duplicate(0), try sack.duplicate(1) },
    }, &body);
    try std.testing.expectEqualSlices(u8, input.value, encoded.value);
    const zero = try decode_sack(try encode_sack(.{
        .cumulative_tsn = 0,
        .receiver_window_bytes = 0,
    }, &body));
    try std.testing.expectEqual(@as(u32, 0), zero.receiver_window_bytes);
    for ([_]Gap{ .{ .start = 0, .end = 1 }, .{ .start = 2, .end = 1 } }) |gap| {
        try std.testing.expectError(error.SctpInvalidGap, encode_sack(.{
            .cumulative_tsn = 0,
            .receiver_window_bytes = 0,
            .gaps = &.{gap},
        }, &body));
    }
    for (0..input.value.len) |length| {
        if (decode_sack(.{ .kind = 3, .value = input.value[0..length] })) |_|
            return error.TestUnexpectedResult
        else |_| {}
    }
}

test "SCTP chunks: malformed gap ordering counts and all encoder aliases reject" {
    var body: [512]u8 align(@alignOf(u32)) = undefined;
    const encoded = try encode_sack(.{
        .cumulative_tsn = 0,
        .receiver_window_bytes = 0,
        .gaps = &.{ .{ .start = 1, .end = 3 }, .{ .start = 4, .end = 5 } },
    }, &body);
    std.mem.writeInt(u16, body[16..18], 3, .big);
    try std.testing.expectError(error.SctpInvalidGap, decode_sack(encoded));
    std.mem.writeInt(u16, body[8..10], 33, .big);
    try std.testing.expectError(error.SctpAckBlocksFull, decode_sack(encoded));
    try std.testing.expectError(error.SctpAliasedBuffer, encode_data(.{
        .tsn = 0,
        .stream = 0,
        .stream_sequence = 0,
        .ppid = 53,
        .flags = 3,
        .payload = body[0..1],
    }, &body));
    try std.testing.expectError(error.SctpAliasedBuffer, encode_sack(.{
        .cumulative_tsn = 0,
        .receiver_window_bytes = 0,
        .duplicates = std.mem.bytesAsSlice(u32, body[0..4]),
    }, &body));
}

test "SCTP chunks: maximum acknowledgement blocks and duplicates stay inside fixed bounds" {
    var gaps: [ack_blocks_max]Gap = undefined;
    var duplicates: [ack_blocks_max]u32 = undefined;
    for (&gaps, &duplicates, 0..) |*gap, *duplicate, index| {
        const start: u16 = @intCast(index * 2 + 1);
        gap.* = .{ .start = start, .end = start };
        duplicate.* = @intCast(index);
    }
    var output: [512]u8 = undefined;
    const encoded = try encode_sack(.{
        .cumulative_tsn = 0xffffffff,
        .receiver_window_bytes = 0,
        .gaps = &gaps,
        .duplicates = &duplicates,
    }, &output);
    const decoded = try decode_sack(encoded);
    for (gaps, duplicates, 0..) |gap, duplicate, index| {
        try std.testing.expectEqual(gap, try decoded.gap(index));
        try std.testing.expectEqual(duplicate, try decoded.duplicate(index));
    }
    var too_many: [ack_blocks_max + 1]u32 = @splat(0);
    try std.testing.expectError(error.SctpAckBlocksFull, encode_sack(.{
        .cumulative_tsn = 0,
        .receiver_window_bytes = 0,
        .duplicates = &too_many,
    }, &output));
}

test "SCTP chunks: bounded hostile and structured typed bodies fuzz" {
    try std.testing.fuzz({}, fuzz_chunk, .{});
}

fn fuzz_chunk(_: void, smith: *std.testing.Smith) !void {
    var storage: [body_bytes_max + 1]u8 = undefined;
    var input: packet.Input = .{
        .kind = @intCast(smith.index(4)),
        .flags = smith.value(u8),
        .value = storage[0..smith.index(storage.len + 1)],
    };
    for (storage[0..input.value.len]) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const fixtures = [_][]const u8{
            @embedFile("testing/init.bin"),
            @embedFile("testing/init-ack.bin"),
            @embedFile("testing/data-open.bin"),
            @embedFile("testing/sack.bin"),
        };
        var indices: [packet.chunks_max]packet.Chunk = undefined;
        const message = try packet.parse(fixtures[smith.index(fixtures.len)], &indices);
        const source = message.value(message.chunks[0]);
        @memcpy(storage[0..source.value.len], source.value);
        storage[smith.index(source.value.len)] ^= smith.value(u8);
        input.kind = source.kind;
        input.value = storage[0..source.value.len];
    }
    var parameters: [packet.parameters_max]packet.Parameter = undefined;
    switch (input.kind) {
        0 => {
            const value = decode_data(input) catch return;
            try std.testing.expect(value.payload.len > 0 and value.flags <= 15);
        },
        1, 2 => {
            const value = decode_init(input, &parameters) catch return;
            try std.testing.expect(value.initiate_tag != 0 and value.receiver_window_bytes >= 1500);
            try std.testing.expect(value.outbound_streams > 0 and value.inbound_streams > 0);
        },
        3 => {
            const value = decode_sack(input) catch return;
            try std.testing.expect(value.gaps_bytes.len / 4 <= ack_blocks_max);
            for (0..value.gaps_bytes.len / 4) |index| _ = try value.gap(index);
            for (0..value.duplicates_bytes.len / 4) |index| _ = try value.duplicate(index);
        },
        else => return error.TestUnexpectedResult,
    }
}
