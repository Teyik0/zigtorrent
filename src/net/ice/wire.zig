const std = @import("std");
const stun = @import("../stun/packet.zig");
const credentials = @import("credentials.zig");
const Credentials = credentials.Credentials;

pub const username_kind: u16 = 0x0006;
pub const priority_kind: u16 = 0x0024;
pub const use_candidate_kind: u16 = 0x0025;
pub const controlled_kind: u16 = 0x8029;
pub const controlling_kind: u16 = 0x802a;
pub const error_kind: u16 = 0x0009;
pub const Role = enum { controlling, controlled };

pub const Request = struct {
    transaction: [12]u8,
    priority: ?u32 = null,
    role: ?Role = null,
    tiebreaker: u64 = 0,
    nominate: bool = false,
};

pub const Response = struct {
    transaction: [12]u8,
    mapped: ?std.Io.net.IpAddress = null,
    error_code: ?u16 = null,
};

pub const Checking = struct {
    local: *const Credentials,
    remote: *const Credentials,
    transaction: [12]u8,
    role: Role,
    tiebreaker: u64,
    priority: u32,
    nominate: bool = false,
};

pub fn encode_check(options: Checking, output: []u8) ![]const u8 {
    if (options.priority == 0 or options.priority > std.math.maxInt(i32))
        return error.IceInvalidPriority;
    if (options.nominate and options.role != .controlling) return error.IceInvalidNomination;
    var name: [credentials.username_bytes_max]u8 = undefined;
    var priority: [4]u8 = undefined;
    var tiebreaker: [8]u8 = undefined;
    std.mem.writeInt(u32, &priority, options.priority, .big);
    std.mem.writeInt(u64, &tiebreaker, options.tiebreaker, .big);
    const attributes = [_]stun.Input{
        .{
            .kind = username_kind,
            .value = try credentials.username(.{
                .receiver = options.remote,
                .sender = options.local,
            }, &name),
        },
        .{ .kind = priority_kind, .value = &priority },
        .{
            .kind = if (options.role == .controlling) controlling_kind else controlled_kind,
            .value = &tiebreaker,
        },
        .{ .kind = use_candidate_kind, .value = "" },
    };
    return stun.encode(.{
        .header = .{ .class = .request, .transaction = options.transaction },
        .attributes = attributes[0..if (options.nominate) 4 else 3],
        .key = options.remote.password(),
    }, output);
}

pub fn decode_request(bytes: []const u8, options: struct {
    local: *const Credentials,
    remote: *const Credentials,
}, attributes: []stun.Attribute) !Request {
    try options.local.validate_stored();
    try options.remote.validate_stored();
    const message = try stun.parse(bytes, attributes);
    if (message.header.class != .request) return error.IceUnexpectedClass;
    const checked = try message.verify(.{ .key = options.local.password() });
    var name: [credentials.username_bytes_max]u8 = undefined;
    const expected = try credentials.username(.{
        .receiver = options.local,
        .sender = options.remote,
    }, &name);
    var found_username = false;
    var result: Request = .{ .transaction = message.header.transaction };
    for (checked.attributes) |attribute| {
        const value = message.value(attribute);
        switch (attribute.kind) {
            username_kind => {
                if (found_username) return error.IceDuplicateAttribute;
                found_username = true;
                if (!std.mem.eql(u8, value, expected)) return error.IceWrongUsername;
            },
            priority_kind => {
                if (result.priority != null) return error.IceDuplicateAttribute;
                if (value.len != 4) return error.IceInvalidPriority;
                const priority = std.mem.readInt(u32, value[0..4], .big);
                if (priority == 0 or priority > std.math.maxInt(i32))
                    return error.IceInvalidPriority;
                result.priority = priority;
            },
            controlled_kind, controlling_kind => {
                if (result.role != null) return error.IceDuplicateAttribute;
                if (value.len != 8) return error.IceInvalidRole;
                result.role = if (attribute.kind == controlling_kind) .controlling else .controlled;
                result.tiebreaker = std.mem.readInt(u64, value[0..8], .big);
            },
            use_candidate_kind => {
                if (result.nominate) return error.IceDuplicateAttribute;
                if (value.len != 0) return error.IceInvalidNomination;
                result.nominate = true;
            },
            else => if (attribute.kind < 0x8000) return error.IceUnknownAttribute,
        }
    }
    if (!found_username) return error.IceWrongUsername;
    if (result.priority != null and result.role == null) return error.IceInvalidRole;
    if (result.nominate and (result.role != .controlling or result.priority == null))
        return error.IceInvalidNomination;
    return result;
}

pub fn encode_response(options: struct {
    transaction: [12]u8,
    source: std.Io.net.IpAddress,
    local: *const Credentials,
    role_conflict: bool = false,
}, output: []u8) ![]const u8 {
    try options.local.validate_stored();
    var mapped: [20]u8 = undefined;
    const value = try stun.encode_xor_address(options.source, options.transaction, &mapped);
    const attributes = [_]stun.Input{if (options.role_conflict)
        .{ .kind = error_kind, .value = "\x00\x00\x04\x57Role Conflict" }
    else
        .{ .kind = stun.xor_address_kind, .value = value }};
    return stun.encode(.{
        .header = .{
            .class = if (options.role_conflict) .failure else .success,
            .transaction = options.transaction,
        },
        .attributes = &attributes,
        .key = options.local.password(),
    }, output);
}

pub fn decode_response(
    bytes: []const u8,
    remote: *const Credentials,
    attributes: []stun.Attribute,
) !Response {
    try remote.validate_stored();
    const message = try stun.parse(bytes, attributes);
    if (message.header.class != .success and message.header.class != .failure)
        return error.IceUnexpectedClass;
    const checked = try message.verify(.{ .key = remote.password() });
    var result: Response = .{ .transaction = message.header.transaction };
    for (checked.attributes) |attribute| {
        const value = message.value(attribute);
        switch (attribute.kind) {
            stun.xor_address_kind => {
                if (result.mapped != null) return error.IceDuplicateAttribute;
                result.mapped = try stun.decode_xor_address(value, message.header.transaction);
            },
            error_kind => {
                if (result.error_code != null) return error.IceDuplicateAttribute;
                if (value.len < 4) return error.IceInvalidErrorCode;
                const code = @as(u16, value[2] & 7) * 100 + value[3];
                if (code < 300 or code > 699) return error.IceInvalidErrorCode;
                result.error_code = code;
            },
            else => if (attribute.kind < 0x8000) return error.IceUnknownAttribute,
        }
    }
    if (message.header.class == .success) {
        if (result.mapped == null or result.error_code != null) return error.IceInvalidResponse;
    } else if (result.error_code == null or result.mapped != null) return error.IceInvalidResponse;
    return result;
}

test "ICE wire: authenticated role priority and nomination reject every truncated prefix" {
    const first = try Credentials.init(.{ .ufrag = "aaaa", .password = "aaaaaaaaaaaaaaaaaaaaaa" });
    const second = try Credentials.init(.{ .ufrag = "bbbb", .password = "bbbbbbbbbbbbbbbbbbbbbb" });
    var output: [stun.datagram_bytes_max]u8 = undefined;
    const bytes = try encode_check(.{
        .local = &first,
        .remote = &second,
        .transaction = @splat(1),
        .role = .controlling,
        .tiebreaker = 5,
        .priority = 1845494015,
        .nominate = true,
    }, &output);
    var attributes: [stun.attributes_max]stun.Attribute = undefined;
    const request = try decode_request(bytes, .{ .local = &second, .remote = &first }, &attributes);
    try std.testing.expect(request.nominate);
    try std.testing.expectEqual(Role.controlling, request.role.?);
    try std.testing.expectEqual(@as(u64, 5), request.tiebreaker);
    for (0..bytes.len) |length| {
        if (decode_request(bytes[0..length], .{
            .local = &second,
            .remote = &first,
        }, &attributes)) |_| return error.TestExpectedError else |_| {}
    }
    var wrong = first;
    wrong.fragment[0] = 'z';
    try std.testing.expectError(error.IceWrongUsername, decode_request(bytes, .{
        .local = &second,
        .remote = &wrong,
    }, &attributes));
    try std.testing.expectError(error.IceInvalidNomination, encode_check(.{
        .local = &first,
        .remote = &second,
        .transaction = @splat(1),
        .role = .controlled,
        .tiebreaker = 5,
        .priority = 1845494015,
        .nominate = true,
    }, &output));
}

test "ICE wire: duplicate malformed and unknown mandatory attributes reject after authentication" {
    const first = try Credentials.init(.{ .ufrag = "aaaa", .password = "aaaaaaaaaaaaaaaaaaaaaa" });
    const second = try Credentials.init(.{ .ufrag = "bbbb", .password = "bbbbbbbbbbbbbbbbbbbbbb" });
    const cases = [_]struct { extra: stun.Input, expected: anyerror }{
        .{
            .extra = .{ .kind = username_kind, .value = "bbbb:aaaa" },
            .expected = error.IceDuplicateAttribute,
        },
        .{
            .extra = .{ .kind = priority_kind, .value = "\x01" },
            .expected = error.IceInvalidPriority,
        },
        .{
            .extra = .{ .kind = controlling_kind, .value = "\x01" },
            .expected = error.IceInvalidRole,
        },
        .{
            .extra = .{ .kind = use_candidate_kind, .value = "\x01" },
            .expected = error.IceInvalidNomination,
        },
        .{ .extra = .{ .kind = 0x1234, .value = "" }, .expected = error.IceUnknownAttribute },
    };
    var output: [stun.datagram_bytes_max]u8 = undefined;
    var attributes: [stun.attributes_max]stun.Attribute = undefined;
    for (cases) |case| {
        const input = [_]stun.Input{
            .{ .kind = username_kind, .value = "bbbb:aaaa" }, case.extra,
        };
        const bytes = try stun.encode(.{
            .header = .{ .class = .request, .transaction = @splat(1) },
            .attributes = &input,
            .key = second.password(),
        }, &output);
        try std.testing.expectError(case.expected, decode_request(bytes, .{
            .local = &second,
            .remote = &first,
        }, &attributes));
    }
}

test "ICE wire: unprotected nomination after MESSAGE INTEGRITY never grants nomination" {
    const first = try Credentials.init(.{ .ufrag = "aaaa", .password = "aaaaaaaaaaaaaaaaaaaaaa" });
    const second = try Credentials.init(.{ .ufrag = "bbbb", .password = "bbbbbbbbbbbbbbbbbbbbbb" });
    const inputs = [_]stun.Input{
        .{ .kind = username_kind, .value = "bbbb:aaaa" },
        .{ .kind = priority_kind, .value = "\x6e\xff\xff\xff" },
        .{ .kind = controlling_kind, .value = "\x00\x00\x00\x00\x00\x00\x00\x01" },
    };
    var output: [stun.datagram_bytes_max]u8 = undefined;
    const signed = try stun.encode(.{
        .header = .{ .class = .request, .transaction = @splat(1) },
        .attributes = &inputs,
        .key = second.password(),
        .fingerprint = false,
    }, &output);
    const end = signed.len;
    @memcpy(output[end..][0..4], "\x00\x25\x00\x00");
    @memcpy(output[end + 4 ..][0..4], "\x80\x28\x00\x04");
    std.mem.writeInt(u16, output[2..4], @intCast(end + 12 - stun.header_bytes), .big);
    const fingerprint = std.hash.crc.@"CRC-32/ISO-HDLC".hash(output[0 .. end + 4]) ^ 0x5354554e;
    std.mem.writeInt(u32, output[end + 8 ..][0..4], fingerprint, .big);
    var attributes: [stun.attributes_max]stun.Attribute = undefined;
    const request = try decode_request(output[0 .. end + 12], .{
        .local = &second,
        .remote = &first,
    }, &attributes);
    try std.testing.expect(!request.nominate);
}

test "ICE wire: signed success IPv6 mapping role conflict and minimal consent request" {
    const first = try Credentials.init(.{ .ufrag = "aaaa", .password = "aaaaaaaaaaaaaaaaaaaaaa" });
    const second = try Credentials.init(.{ .ufrag = "bbbb", .password = "bbbbbbbbbbbbbbbbbbbbbb" });
    var output: [stun.datagram_bytes_max]u8 = undefined;
    var attributes: [stun.attributes_max]stun.Attribute = undefined;
    const source: std.Io.net.IpAddress = .{ .ip6 = .loopback(40000) };
    const success = try encode_response(.{
        .transaction = @splat(3),
        .source = source,
        .local = &second,
    }, &output);
    const response = try decode_response(success, &second, &attributes);
    try std.testing.expect(response.mapped.?.eql(&source));
    const failure = try encode_response(.{
        .transaction = @splat(3),
        .source = source,
        .local = &second,
        .role_conflict = true,
    }, &output);
    try std.testing.expectEqual(
        @as(u16, 487),
        (try decode_response(failure, &second, &attributes)).error_code.?,
    );
    const consent = try stun.encode(.{
        .header = .{ .class = .request, .transaction = @splat(3) },
        .attributes = &.{.{ .kind = username_kind, .value = "bbbb:aaaa" }},
        .key = second.password(),
    }, &output);
    const request = try decode_request(consent, .{
        .local = &second,
        .remote = &first,
    }, &attributes);
    try std.testing.expect(request.priority == null and request.role == null);
}
