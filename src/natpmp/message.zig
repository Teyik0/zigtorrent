const std = @import("std");

pub const gateway_port = 5351;
pub const packet_bytes_max = 16;
pub const lifetime_seconds_default = 7200;
pub const Protocol = enum(u8) { udp = 1, tcp = 2 };
pub const MappingRequest = struct {
    protocol: Protocol,
    internal_port: u16,
    external_port: u16 = 0,
    lifetime_seconds: u32 = lifetime_seconds_default,
};
pub const Request = union(enum) { external_address, mapping: MappingRequest };
pub const Failure = struct { result_code: u16, epoch_seconds: u32 };
pub const ExternalAddress = struct { address: [4]u8, epoch_seconds: u32 };
pub const Mapping = struct {
    protocol: Protocol,
    internal_port: u16,
    external_port: u16,
    lifetime_seconds: u32,
    epoch_seconds: u32,
};
pub const Response = union(enum) {
    external_address: ExternalAddress,
    mapping: Mapping,
    failure: Failure,
};
pub const Error = error{
    NatPmpBufferTooSmall,
    NatPmpInvalidPort,
    NatPmpInvalidResponse,
    NatPmpResponseMismatch,
    NatPmpUnsupportedVersion,
};

pub fn encode(request: Request, output: []u8) Error![]const u8 {
    const length: usize = if (request == .external_address) 2 else 12;
    if (output.len < length) return error.NatPmpBufferTooSmall;
    if (request == .mapping and request.mapping.internal_port == 0)
        return error.NatPmpInvalidPort;
    @memset(output[0..length], 0);
    switch (request) {
        .external_address => {},
        .mapping => |mapping| {
            output[1] = @backingInt(mapping.protocol);
            std.mem.writeInt(u16, output[4..6], mapping.internal_port, .big);
            std.mem.writeInt(u16, output[6..8], if (mapping.lifetime_seconds == 0)
                0
            else
                mapping.external_port, .big);
            std.mem.writeInt(u32, output[8..12], mapping.lifetime_seconds, .big);
        },
    }
    return output[0..length];
}

pub fn decode(source: []const u8, expected: Request) Error!Response {
    if (expected == .mapping and expected.mapping.internal_port == 0)
        return error.NatPmpInvalidPort;
    if (source.len < 8 or source.len > packet_bytes_max) return error.NatPmpInvalidResponse;
    if (source[0] != 0) return error.NatPmpUnsupportedVersion;
    const code = std.mem.readInt(u16, source[2..4], .big);
    const epoch = std.mem.readInt(u32, source[4..8], .big);
    if (source[1] == 0 and code == 1 and source.len == 8)
        return .{ .failure = .{ .result_code = code, .epoch_seconds = epoch } };
    const opcode: u8 = if (expected == .external_address)
        128
    else
        128 + @backingInt(expected.mapping.protocol);
    if (source[1] != opcode) return error.NatPmpResponseMismatch;
    const length: usize = if (expected == .external_address) 12 else 16;
    if (source.len != length) return error.NatPmpInvalidResponse;
    if (expected == .mapping and
        std.mem.readInt(u16, source[8..10], .big) != expected.mapping.internal_port)
        return error.NatPmpResponseMismatch;
    if (code != 0) return .{ .failure = .{ .result_code = code, .epoch_seconds = epoch } };
    switch (expected) {
        .external_address => {
            if (source[8] == 0 or source[8] >= 224) return error.NatPmpInvalidResponse;
            return .{ .external_address = .{ .address = source[8..12].*, .epoch_seconds = epoch } };
        },
        .mapping => |mapping| return .{ .mapping = try decode_mapping(source, mapping, epoch) },
    }
}

fn decode_mapping(source: []const u8, expected: MappingRequest, epoch: u32) Error!Mapping {
    const external = std.mem.readInt(u16, source[10..12], .big);
    const lifetime = std.mem.readInt(u32, source[12..16], .big);
    if (expected.lifetime_seconds == 0) {
        if (external != 0 or lifetime != 0) return error.NatPmpInvalidResponse;
    } else if (external == 0 or lifetime == 0) return error.NatPmpInvalidResponse;
    return .{
        .protocol = expected.protocol,
        .internal_port = expected.internal_port,
        .external_port = external,
        .lifetime_seconds = lifetime,
        .epoch_seconds = epoch,
    };
}

test "NAT-PMP message: literal address and TCP UDP requests preserve endian and caller bounds" {
    var bytes: [20]u8 = @splat(0xaa);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0 }, try encode(.external_address, &bytes));
    for ([_]Protocol{ .tcp, .udp }) |protocol| {
        const source = try encode(.{ .mapping = .{
            .protocol = protocol,
            .internal_port = 0x1234,
            .external_port = 0xabcd,
            .lifetime_seconds = 0x12345678,
        } }, &bytes);
        try std.testing.expectEqualSlices(u8, &.{
            0, @backingInt(protocol), 0, 0, 0x12, 0x34, 0xab, 0xcd, 0x12, 0x34, 0x56, 0x78,
        }, source);
        try std.testing.expectEqualSlices(u8, &@as([8]u8, @splat(0xaa)), bytes[12..]);
    }
}

test "NAT-PMP message: deletion clears suggested port and refuses all-port deletion" {
    var bytes: [12]u8 = undefined;
    const request: Request = .{ .mapping = .{
        .protocol = .tcp,
        .internal_port = 6881,
        .external_port = 1234,
        .lifetime_seconds = 0,
    } };
    const encoded = try encode(request, &bytes);
    try std.testing.expectEqualSlices(u8, &.{ 0, 2, 0, 0, 0x1a, 0xe1, 0, 0, 0, 0, 0, 0 }, encoded);
    var invalid = request;
    invalid.mapping.internal_port = 0;
    try std.testing.expectError(error.NatPmpInvalidPort, encode(invalid, &bytes));
    for (0..12) |length| {
        try std.testing.expectError(error.NatPmpBufferTooSmall, encode(request, bytes[0..length]));
    }
    try std.testing.expectError(error.NatPmpBufferTooSmall, encode(.external_address, bytes[0..1]));
}

test "NAT-PMP message: successful address and server chosen mapping are owned values" {
    var bytes = [_]u8{ 0, 128, 0, 0, 0x12, 0x34, 0x56, 0x78, 203, 0, 113, 5 };
    const address = (try decode(&bytes, .external_address)).external_address;
    @memset(&bytes, 0);
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 5 }, &address.address);
    try std.testing.expectEqual(@as(u32, 0x12345678), address.epoch_seconds);
    const request: Request = .{ .mapping = .{
        .protocol = .udp,
        .internal_port = 6881,
        .external_port = 6881,
    } };
    const source = [_]u8{ 0, 129, 0, 0, 0, 0, 0, 7, 0x1a, 0xe1, 0xab, 0xcd, 0, 0, 0, 1 };
    const mapping = (try decode(&source, request)).mapping;
    try std.testing.expectEqual(@as(u16, 0xabcd), mapping.external_port);
    try std.testing.expectEqual(@as(u32, 1), mapping.lifetime_seconds);
    try std.testing.expectEqual(Protocol.udp, mapping.protocol);
}

test "NAT-PMP message: refusal and unknown codes ignore undefined success fields" {
    const request: Request = .{ .mapping = .{ .protocol = .tcp, .internal_port = 6881 } };
    var source = [_]u8{ 0, 130, 0, 0, 0, 0, 0, 3, 0x1a, 0xe1, 0xff, 0xff, 1, 2, 3, 4 };
    for ([_]u16{ 1, 2, 3, 4, 5, 6, 65535 }) |code| {
        std.mem.writeInt(u16, source[2..4], code, .big);
        const failure = (try decode(&source, request)).failure;
        try std.testing.expectEqual(code, failure.result_code);
        try std.testing.expectEqual(@as(u32, 3), failure.epoch_seconds);
    }
    const unsupported = [_]u8{ 0, 0, 0, 1, 0, 0, 0, 9 };
    const unsupported_failure = (try decode(&unsupported, request)).failure;
    try std.testing.expectEqual(@as(u16, 1), unsupported_failure.result_code);
    const address = [_]u8{ 0, 128, 0, 2, 0, 0, 0, 9, 255, 255, 255, 255 };
    const refused_address = (try decode(&address, .external_address)).failure;
    try std.testing.expectEqual(@as(u16, 2), refused_address.result_code);
}

test "NAT-PMP message: truncation extension opcode version and internal port cannot match" {
    const request: Request = .{ .mapping = .{ .protocol = .tcp, .internal_port = 6881 } };
    var source = [_]u8{ 0, 130, 0, 0, 0, 0, 0, 3, 0x1a, 0xe1, 0x1a, 0xe1, 0, 0, 0, 1 };
    for (0..16) |length| {
        try std.testing.expectError(
            error.NatPmpInvalidResponse,
            decode(source[0..length], request),
        );
    }
    var extended: [17]u8 = @splat(0);
    @memcpy(extended[0..16], &source);
    try std.testing.expectError(error.NatPmpInvalidResponse, decode(&extended, request));
    source[0] = 2;
    try std.testing.expectError(error.NatPmpUnsupportedVersion, decode(&source, request));
    source[0] = 0;
    source[1] = 129;
    try std.testing.expectError(error.NatPmpResponseMismatch, decode(&source, request));
    source[1] = 130;
    source[8] ^= 1;
    try std.testing.expectError(error.NatPmpResponseMismatch, decode(&source, request));
}

test "NAT-PMP message: active lease and deletion acknowledgements have distinct validity" {
    var source = [_]u8{ 0, 130, 0, 0, 0, 0, 0, 3, 0x1a, 0xe1, 0x1a, 0xe1, 0, 0, 0, 1 };
    var request: Request = .{ .mapping = .{ .protocol = .tcp, .internal_port = 6881 } };
    source[15] = 0;
    try std.testing.expectError(error.NatPmpInvalidResponse, decode(&source, request));
    source[15] = 1;
    source[10] = 0;
    source[11] = 0;
    try std.testing.expectError(error.NatPmpInvalidResponse, decode(&source, request));
    request.mapping.lifetime_seconds = 0;
    try std.testing.expectError(error.NatPmpInvalidResponse, decode(&source, request));
    source[15] = 0;
    const deletion = (try decode(&source, request)).mapping;
    try std.testing.expectEqual(@as(u32, 0), deletion.lifetime_seconds);
    request.mapping.internal_port = 0;
    try std.testing.expectError(error.NatPmpInvalidPort, decode(&source, request));
}
