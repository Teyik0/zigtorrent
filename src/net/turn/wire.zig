const std = @import("std");
pub const stun = @import("../stun/packet.zig");
const address_policy = @import("../utp/address.zig");

pub const username_bytes_max = 128;
pub const realm_bytes_max = 128;
pub const nonce_bytes_max = 256;
pub const password_bytes_max = 256;
pub const payload_bytes_max = 1900;
pub const lifetime_secs_max = 3600;
pub const Family = enum { ip4, ip6 };
pub const Credentials = struct {
    username: []const u8,
    password: []const u8,

    pub fn validate(self: Credentials) !void {
        try validate_ascii(self.username, username_bytes_max);
        try validate_ascii(self.password, password_bytes_max);
    }
};
pub const Authentication = struct {
    username: []const u8,
    realm: []const u8,
    nonce: []const u8,
    key: [16]u8,
};
pub const Challenge = struct {
    realm_bytes: [realm_bytes_max]u8 = @splat(0),
    nonce_bytes: [nonce_bytes_max]u8 = @splat(0),
    realm_len: u8,
    nonce_len: u16,

    pub fn realm(self: *const Challenge) []const u8 {
        return self.realm_bytes[0..self.realm_len];
    }

    pub fn nonce(self: *const Challenge) []const u8 {
        return self.nonce_bytes[0..self.nonce_len];
    }

    pub fn authenticate(self: *const Challenge, credentials: Credentials) !Authentication {
        return .{
            .username = credentials.username,
            .realm = self.realm(),
            .nonce = self.nonce(),
            .key = try long_term_key(credentials, self.realm()),
        };
    }
};
pub const Request = struct {
    method: stun.Method,
    transaction: [12]u8,
    attributes: []const stun.Input,
    authentication: ?Authentication = null,
};
pub const Allocation = struct {
    relayed: std.Io.net.IpAddress,
    mapped: std.Io.net.IpAddress,
    lifetime_secs: u32,
};
pub const Data = struct { peer: std.Io.net.IpAddress, bytes: []const u8 };

pub fn long_term_key(credentials: Credentials, realm: []const u8) ![16]u8 {
    try credentials.validate();
    try validate_ascii(realm, realm_bytes_max);
    var md5 = std.crypto.hash.Md5.init(.{});
    md5.update(credentials.username);
    md5.update(":");
    md5.update(realm);
    md5.update(":");
    md5.update(credentials.password);
    var key: [16]u8 = undefined;
    md5.final(&key);
    return key;
}

pub fn request(options: Request, output: []u8) ![]const u8 {
    switch (options.method) {
        .allocate, .refresh, .create_permission => {},
        else => return error.TurnUnsupportedMethod,
    }
    if (options.attributes.len > 27) return error.StunAttributesFull;
    var attributes: [30]stun.Input = undefined;
    for (options.attributes, 0..) |attribute, index| {
        if (attribute.kind == 6 or attribute.kind == 0x14 or attribute.kind == 0x15)
            return error.TurnReservedAttribute;
        attributes[index] = attribute;
    }
    var count = options.attributes.len;
    if (options.authentication) |authentication| {
        try validate_ascii(authentication.username, username_bytes_max);
        try validate_ascii(authentication.realm, realm_bytes_max);
        try validate_ascii(authentication.nonce, nonce_bytes_max);
        attributes[count] = .{ .kind = 6, .value = authentication.username };
        attributes[count + 1] = .{ .kind = 0x14, .value = authentication.realm };
        attributes[count + 2] = .{ .kind = 0x15, .value = authentication.nonce };
        count += 3;
    }
    return stun.encode_method(.{
        .header = .{ .class = .request, .transaction = options.transaction },
        .attributes = attributes[0..count],
        .key = if (options.authentication) |*auth| &auth.key else null,
    }, options.method, output);
}

pub fn allocate(options: struct {
    transaction: [12]u8,
    family: Family,
    authentication: ?Authentication = null,
    lifetime_secs: u32 = 600,
}, output: []u8) ![]const u8 {
    if (options.lifetime_secs == 0 or options.lifetime_secs > lifetime_secs_max)
        return error.TurnInvalidLifetime;
    var lifetime: [4]u8 = undefined;
    std.mem.writeInt(u32, &lifetime, options.lifetime_secs, .big);
    const family = [4]u8{ if (options.family == .ip4) 1 else 2, 0, 0, 0 };
    return request(.{
        .method = .allocate,
        .transaction = options.transaction,
        .authentication = options.authentication,
        .attributes = &.{
            .{ .kind = 0x19, .value = &.{ 17, 0, 0, 0 } },
            .{ .kind = 0x17, .value = &family },
            .{ .kind = 0x0d, .value = &lifetime },
        },
    }, output);
}

pub fn refresh(options: struct {
    transaction: [12]u8,
    authentication: Authentication,
    lifetime_secs: u32,
}, output: []u8) ![]const u8 {
    if (options.lifetime_secs > lifetime_secs_max) return error.TurnInvalidLifetime;
    var lifetime: [4]u8 = undefined;
    std.mem.writeInt(u32, &lifetime, options.lifetime_secs, .big);
    return request(.{
        .method = .refresh,
        .transaction = options.transaction,
        .authentication = options.authentication,
        .attributes = &.{.{ .kind = 0x0d, .value = &lifetime }},
    }, output);
}

pub fn permission(options: struct {
    transaction: [12]u8,
    authentication: Authentication,
    peer: std.Io.net.IpAddress,
}, output: []u8) ![]const u8 {
    try address_policy.validate_peer(options.peer);
    var value: [20]u8 = undefined;
    const encoded = try stun.encode_xor_address(options.peer, options.transaction, &value);
    return request(.{
        .method = .create_permission,
        .transaction = options.transaction,
        .authentication = options.authentication,
        .attributes = &.{.{ .kind = 0x12, .value = encoded }},
    }, output);
}

pub fn send(options: struct {
    transaction: [12]u8,
    peer: std.Io.net.IpAddress,
    bytes: []const u8,
}, output: []u8) ![]const u8 {
    try address_policy.validate_peer(options.peer);
    if (options.bytes.len > payload_bytes_max) return error.TurnPayloadTooLarge;
    var value: [20]u8 = undefined;
    const encoded = try stun.encode_xor_address(options.peer, options.transaction, &value);
    return stun.encode_method(.{
        .header = .{ .class = .indication, .transaction = options.transaction },
        .attributes = &.{
            .{ .kind = 0x12, .value = encoded },
            .{ .kind = 0x13, .value = options.bytes },
        },
    }, .send, output);
}

pub fn decode_challenge(checked: stun.Checked) !Challenge {
    switch (try stun.message_method(checked.message.bytes)) {
        .allocate, .refresh, .create_permission => {},
        else => return error.TurnUnsupportedMethod,
    }
    const code = try error_code(checked);
    if (code != 401 and code != 438) return error.TurnNotChallenge;
    const realm = try unique(checked, 0x14);
    const nonce = try unique(checked, 0x15);
    try validate_ascii(realm, realm_bytes_max);
    try validate_ascii(nonce, nonce_bytes_max);
    if (std.mem.startsWith(u8, nonce, "obMatJos2"))
        return error.TurnPasswordNegotiationUnsupported;
    try known_attributes(checked, &.{ 9, 0x14, 0x15 });
    var result: Challenge = .{ .realm_len = @intCast(realm.len), .nonce_len = @intCast(nonce.len) };
    @memcpy(result.realm_bytes[0..realm.len], realm);
    @memcpy(result.nonce_bytes[0..nonce.len], nonce);
    return result;
}

pub fn decode_allocation(checked: stun.Checked) !Allocation {
    try require_success(checked, .allocate);
    try known_attributes(checked, &.{ 0x16, 0x20, 0x0d });
    const relayed = try stun.decode_xor_address(
        try unique(checked, 0x16),
        checked.message.header.transaction,
    );
    const mapped = try stun.decode_xor_address(
        try unique(checked, 0x20),
        checked.message.header.transaction,
    );
    try address_policy.validate_peer(relayed);
    try address_policy.validate_peer(mapped);
    const lifetime_secs = try lifetime_value(checked);
    if (lifetime_secs == 0) return error.TurnInvalidLifetime;
    return .{ .relayed = relayed, .mapped = mapped, .lifetime_secs = lifetime_secs };
}

pub fn decode_lifetime(checked: stun.Checked) !u32 {
    try require_success(checked, .refresh);
    try known_attributes(checked, &.{0x0d});
    return lifetime_value(checked);
}

fn lifetime_value(checked: stun.Checked) !u32 {
    const value = try unique(checked, 0x0d);
    if (value.len != 4) return error.TurnInvalidLifetime;
    const seconds = std.mem.readInt(u32, value[0..4], .big);
    if (seconds > lifetime_secs_max) return error.TurnInvalidLifetime;
    return seconds;
}

pub fn decode_permission(checked: stun.Checked) !void {
    try require_success(checked, .create_permission);
    try known_attributes(checked, &.{});
}

pub fn decode_data(checked: stun.Checked) !Data {
    if (checked.message.header.class != .indication) return error.TurnUnexpectedClass;
    if (try stun.message_method(checked.message.bytes) != .data)
        return error.TurnUnsupportedMethod;
    if (checked.integrity_verified) return error.TurnIndicationIntegrity;
    try known_attributes(checked, &.{ 0x12, 0x13 });
    const peer = try stun.decode_xor_address(
        try unique(checked, 0x12),
        checked.message.header.transaction,
    );
    try address_policy.validate_peer(peer);
    const bytes = try unique(checked, 0x13);
    if (bytes.len > payload_bytes_max) return error.TurnPayloadTooLarge;
    return .{ .peer = peer, .bytes = bytes };
}

pub fn error_code(checked: stun.Checked) !u16 {
    if (checked.message.header.class != .failure) return error.TurnUnexpectedClass;
    const value = try unique(checked, 9);
    if (value.len < 4 or value[2] & 7 < 3 or value[2] & 7 > 6 or value[3] > 99)
        return error.TurnInvalidError;
    return @as(u16, value[2] & 7) * 100 + value[3];
}

pub fn unique(checked: stun.Checked, kind: u16) ![]const u8 {
    var result: ?[]const u8 = null;
    for (checked.attributes) |attribute| {
        if (attribute.kind != kind) continue;
        if (result != null) return error.TurnDuplicateAttribute;
        result = checked.message.value(attribute);
    }
    return result orelse error.TurnMissingAttribute;
}

fn require_success(checked: stun.Checked, method: stun.Method) !void {
    if (try stun.message_method(checked.message.bytes) != method)
        return error.TurnUnsupportedMethod;
    if (checked.message.header.class != .success) return error.TurnUnexpectedClass;
    if (!checked.integrity_verified) return error.StunMissingIntegrity;
}

fn known_attributes(checked: stun.Checked, allowed: []const u16) !void {
    for (checked.attributes) |attribute| {
        if (attribute.kind == 0x8002) return error.TurnPasswordNegotiationUnsupported;
        if (attribute.kind >= 0x8000) {
            if (attribute.kind == 0x8004) return error.TurnIcmpUnsupported;
            continue;
        }
        if (!std.mem.containsAtLeast(u16, allowed, 1, &.{attribute.kind}))
            return error.TurnUnknownAttribute;
    }
}

fn validate_ascii(bytes: []const u8, bytes_max: usize) !void {
    if (bytes.len == 0 or bytes.len > bytes_max) return error.TurnCredentialBounds;
    for (bytes) |byte| if (byte < 0x20 or byte > 0x7e)
        return error.TurnCredentialEncodingUnsupported;
}

test "TURN credentials: ASCII legacy key matches independent MD5 and rejects unsupported input" {
    const key = try long_term_key(.{
        .username = "zt-user",
        .password = "local-fixture-only",
    }, "zigtorrent.test");
    const expected = std.fmt.hexToBytes;
    var bytes: [16]u8 = undefined;
    _ = try expected(&bytes, "7f55e61fe66e658426289e191359dc88");
    try std.testing.expectEqualSlices(u8, &bytes, &key);
    try std.testing.expectError(error.TurnCredentialBounds, long_term_key(.{
        .username = "",
        .password = "pass",
    }, "realm"));
    try std.testing.expectError(error.TurnCredentialEncodingUnsupported, long_term_key(.{
        .username = "user",
        .password = "\xc2\xad",
    }, "realm"));
}

const Fixture = struct {
    bytes: [stun.datagram_bytes_max]u8 = undefined,
    attributes: [stun.attributes_max]stun.Attribute = undefined,
    transaction: [12]u8 = @splat(0x21),
    key: [16]u8 = @splat(0x71),

    fn response(self: *Fixture, options: struct {
        method: stun.Method = .allocate,
        class: stun.Class = .success,
        attributes: []const stun.Input,
        authenticated: bool = true,
    }) !stun.Checked {
        const bytes = try stun.encode_method(.{
            .header = .{ .class = options.class, .transaction = self.transaction },
            .attributes = options.attributes,
            .key = if (options.authenticated) &self.key else null,
        }, options.method, &self.bytes);
        const message = try stun.parse_method(bytes, &self.attributes, options.method);
        return message.verify(.{
            .key = &self.key,
            .integrity_required = options.authenticated,
        });
    }
};

test "TURN challenge: values are owned, bounded, unique and password negotiation fails closed" {
    var fixture: Fixture = .{};
    const checked = try fixture.response(.{
        .class = .failure,
        .authenticated = false,
        .attributes = &.{
            .{ .kind = 9, .value = &.{ 0, 0, 4, 1 } },
            .{ .kind = 0x14, .value = "realm" },
            .{ .kind = 0x15, .value = "opaque-nonce" },
        },
    });
    const challenge = try decode_challenge(checked);
    @memset(&fixture.bytes, 0);
    try std.testing.expectEqualStrings("realm", challenge.realm());
    try std.testing.expectEqualStrings("opaque-nonce", challenge.nonce());
    const authentication = try challenge.authenticate(.{ .username = "user", .password = "pass" });
    try std.testing.expectEqualStrings("realm", authentication.realm);
    const modern = try fixture.response(.{
        .class = .failure,
        .authenticated = false,
        .attributes = &.{
            .{ .kind = 9, .value = &.{ 0, 0, 4, 38 } },
            .{ .kind = 0x14, .value = "realm" },
            .{ .kind = 0x15, .value = "obMatJos2example" },
        },
    });
    try std.testing.expectError(error.TurnPasswordNegotiationUnsupported, decode_challenge(modern));
}

test "TURN requests: allocation permission refresh and release carry authenticated exact methods" {
    var fixture: Fixture = .{};
    const authentication: Authentication = .{
        .username = "user",
        .realm = "realm",
        .nonce = "nonce",
        .key = fixture.key,
    };
    const bytes = try allocate(.{
        .transaction = fixture.transaction,
        .family = .ip6,
        .authentication = authentication,
    }, &fixture.bytes);
    const message = try stun.parse_method(bytes, &fixture.attributes, .allocate);
    const checked = try message.verify(.{ .key = &fixture.key });
    try std.testing.expectEqualSlices(u8, &.{ 17, 0, 0, 0 }, try unique(checked, 0x19));
    try std.testing.expectEqualSlices(u8, &.{ 2, 0, 0, 0 }, try unique(checked, 0x17));
    const peer: std.Io.net.IpAddress = .{ .ip6 = .loopback(5000) };
    const permission_bytes = try permission(.{
        .transaction = fixture.transaction,
        .authentication = authentication,
        .peer = peer,
    }, &fixture.bytes);
    const permission_message = try stun.parse_method(
        permission_bytes,
        &fixture.attributes,
        .create_permission,
    );
    const permission_checked = try permission_message.verify(.{ .key = &fixture.key });
    const decoded = try stun.decode_xor_address(
        try unique(permission_checked, 0x12),
        fixture.transaction,
    );
    try std.testing.expect(decoded.eql(&peer));
    const released = try refresh(.{
        .transaction = fixture.transaction,
        .authentication = authentication,
        .lifetime_secs = 0,
    }, &fixture.bytes);
    const released_message = try stun.parse_method(released, &fixture.attributes, .refresh);
    const released_checked = try released_message.verify(.{ .key = &fixture.key });
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, try unique(released_checked, 0x0d));
}

test "TURN data: zero copy IPv4 IPv6 and empty datagrams with explicit payload limits" {
    for ([_]std.Io.net.IpAddress{
        .{ .ip4 = .loopback(5000) }, .{ .ip6 = .loopback(5000) },
    }) |peer| {
        var fixture: Fixture = .{};
        var value: [20]u8 = undefined;
        const address = try stun.encode_xor_address(peer, fixture.transaction, &value);
        for ([_][]const u8{ "", "test payload" }) |payload| {
            const checked = try fixture.response(.{
                .method = .data,
                .class = .indication,
                .authenticated = false,
                .attributes = &.{
                    .{ .kind = 0x12, .value = address }, .{ .kind = 0x13, .value = payload },
                },
            });
            const data = try decode_data(checked);
            try std.testing.expect(data.peer.eql(&peer));
            try std.testing.expectEqualSlices(u8, payload, data.bytes);
            try std.testing.expect(@intFromPtr(data.bytes.ptr) >= @intFromPtr(&fixture.bytes));
        }
        const huge: [payload_bytes_max + 1]u8 = @splat(0);
        try std.testing.expectError(error.TurnPayloadTooLarge, send(.{
            .transaction = fixture.transaction,
            .peer = peer,
            .bytes = &huge,
        }, &fixture.bytes));
    }
}

test "TURN responses: allocation requires integrity and unique mandatory addresses" {
    var fixture: Fixture = .{};
    var value: [20]u8 = undefined;
    const peer: std.Io.net.IpAddress = .{ .ip4 = .loopback(5000) };
    const encoded = try stun.encode_xor_address(peer, fixture.transaction, &value);
    const checked = try fixture.response(.{ .attributes = &.{
        .{ .kind = 0x16, .value = encoded },           .{ .kind = 0x20, .value = encoded },
        .{ .kind = 0x0d, .value = &.{ 0, 0, 2, 88 } },
    } });
    const allocation = try decode_allocation(checked);
    try std.testing.expect(allocation.relayed.eql(&peer));
    try std.testing.expectEqual(@as(u32, 600), allocation.lifetime_secs);
    const unsigned = try fixture.response(.{
        .authenticated = false,
        .attributes = &.{},
    });
    try std.testing.expectError(error.StunMissingIntegrity, decode_allocation(unsigned));
    const duplicate = try fixture.response(.{ .attributes = &.{
        .{ .kind = 0x16, .value = encoded }, .{ .kind = 0x16, .value = encoded },
    } });
    try std.testing.expectError(error.TurnDuplicateAttribute, decode_allocation(duplicate));
}

test "TURN response methods: authenticated Binding cannot become a permission or refresh" {
    var fixture: Fixture = .{};
    const checked = try fixture.response(.{ .method = .binding, .attributes = &.{} });
    try std.testing.expectError(error.TurnUnsupportedMethod, decode_permission(checked));
    try std.testing.expectError(error.TurnUnsupportedMethod, decode_lifetime(checked));
    try std.testing.expectError(error.TurnUnsupportedMethod, decode_allocation(checked));
}

test "TURN hostile datagrams stay bounded across methods and credential challenge parsing" {
    try std.testing.fuzz({}, fuzz_datagram, .{});
}

fn fuzz_datagram(_: void, smith: *std.testing.Smith) !void {
    try fuzz_challenge(smith);
    try fuzz_response(smith);
    var bytes: [2049]u8 = undefined;
    const input = bytes[0..smith.index(bytes.len + 1)];
    for (input) |*byte| byte.* = smith.value(u8);
    var attributes: [stun.attributes_max]stun.Attribute = undefined;
    if (input.len >= 20 and smith.value(bool)) {
        std.mem.writeInt(u16, input[0..2], 0x0113, .big);
        std.mem.writeInt(u16, input[2..4], @intCast(input.len - 20), .big);
        std.mem.writeInt(u32, input[4..8], stun.cookie, .big);
    }
    const method = stun.message_method(input) catch return;
    const message = stun.parse_method(input, &attributes, method) catch return;
    const checked = message.verify(.{
        .integrity_required = false,
        .fingerprint_required = false,
    }) catch return;
    _ = decode_challenge(checked) catch {};
    _ = decode_data(checked) catch {};
    _ = error_code(checked) catch {};
    _ = decode_allocation(checked) catch {};
}

fn fuzz_challenge(smith: *std.testing.Smith) !void {
    var fixture: Fixture = .{};
    var realm_bytes: [realm_bytes_max + 1]u8 = undefined;
    var nonce_bytes: [nonce_bytes_max + 1]u8 = undefined;
    const realm = realm_bytes[0..smith.index(realm_bytes.len + 1)];
    const nonce = nonce_bytes[0..smith.index(nonce_bytes.len + 1)];
    for (realm) |*byte| byte.* = 32 + smith.value(u8) % 95;
    for (nonce) |*byte| byte.* = 32 + smith.value(u8) % 95;
    const checked = try fixture.response(.{
        .class = .failure,
        .authenticated = false,
        .attributes = &.{
            .{ .kind = 9, .value = &.{ 0, 0, 4, 1 } },
            .{ .kind = 0x14, .value = realm },
            .{ .kind = 0x15, .value = nonce },
        },
    });
    if (decode_challenge(checked)) |challenge| {
        try std.testing.expectEqualSlices(u8, realm, challenge.realm());
        try std.testing.expectEqualSlices(u8, nonce, challenge.nonce());
    } else |_| {}
}

fn fuzz_response(smith: *std.testing.Smith) !void {
    var fixture: Fixture = .{};
    var value: [20]u8 = undefined;
    const peer: std.Io.net.IpAddress = .{ .ip4 = .{
        .bytes = smith.value([4]u8),
        .port = smith.value(u16),
    } };
    const encoded = try stun.encode_xor_address(peer, fixture.transaction, &value);
    const seconds: u32 = if (smith.value(bool)) @intCast(smith.index(3602)) else smith.value(u32);
    var lifetime: [4]u8 = undefined;
    std.mem.writeInt(u32, &lifetime, seconds, .big);
    const checked = try fixture.response(.{ .attributes = &.{
        .{ .kind = 0x16, .value = encoded },   .{ .kind = 0x20, .value = encoded },
        .{ .kind = 0x0d, .value = &lifetime },
    } });
    if (decode_allocation(checked)) |allocation| {
        try std.testing.expect(seconds > 0 and seconds <= lifetime_secs_max);
        try std.testing.expect(allocation.relayed.eql(&peer));
    } else |_| {}
}

test "TURN challenge: advertised password algorithms reject even without nonce cookie" {
    var fixture: Fixture = .{};
    const checked = try fixture.response(.{
        .class = .failure,
        .authenticated = false,
        .attributes = &.{
            .{ .kind = 9, .value = &.{ 0, 0, 4, 1 } },
            .{ .kind = 0x14, .value = "realm" },
            .{ .kind = 0x15, .value = "plain-legacy-nonce" },
            .{ .kind = 0x8002, .value = &.{ 0, 2, 0, 0 } },
        },
    });
    const expected = error.TurnPasswordNegotiationUnsupported;
    try std.testing.expectError(expected, decode_challenge(checked));
}
