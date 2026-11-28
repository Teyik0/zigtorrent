const std = @import("std");
const stun = @import("../stun/packet.zig");
const address_policy = @import("../utp/address.zig");
const types = @import("types.zig");

pub const attempts_max = 7;
pub const packets_max = 4096;
pub const State = enum { waiting, mapped, rejected, failed, closed };
pub const Options = struct {
    local_socket: u8,
    local: std.Io.net.IpAddress,
    server: std.Io.net.IpAddress,
    transaction: [12]u8,
    now_ms: u64,
    timeout_ms: u32 = 39500,
};
pub const Incoming = struct {
    local_socket: u8,
    source: std.Io.net.IpAddress,
    bytes: []const u8,
    now_ms: u64,
};

pub const Binding = struct {
    local: std.Io.net.IpAddress,
    server: std.Io.net.IpAddress,
    transaction: [12]u8,
    last_ms: u64,
    deadline_ms: u64,
    next_ms: u64,
    mapped: ?std.Io.net.IpAddress = null,
    failure: ?anyerror = null,
    error_code: ?u16 = null,
    packets: u16 = 0,
    local_socket: u8,
    attempts: u8 = 0,
    state: State = .waiting,

    pub fn init(options: Options) !Binding {
        try address_policy.validate_peer(options.local);
        try address_policy.validate_peer(options.server);
        if (!address_policy.same_family(options.local, options.server))
            return error.GatherAddressFamily;
        if (options.local_socket >= types.local_candidates_max) return error.GatherInvalidSocket;
        if (options.timeout_ms == 0 or options.timeout_ms > 60000)
            return error.GatherInvalidTimeout;
        if (options.now_ms > std.math.maxInt(u64) - 120000) return error.InvalidClock;
        return .{
            .local = options.local,
            .server = options.server,
            .transaction = options.transaction,
            .local_socket = options.local_socket,
            .last_ms = options.now_ms,
            .deadline_ms = options.now_ms + options.timeout_ms,
            .next_ms = options.now_ms,
        };
    }

    pub fn poll(self: *Binding, now_ms: u64, output: []u8) !?types.Datagram {
        try self.tick(now_ms);
        if (self.state != .waiting or now_ms < self.next_ms) return null;
        if (overlap(std.mem.asBytes(self), output)) return error.GatherAliasedInput;
        const bytes = try stun.encode(.{
            .header = .{ .class = .request, .transaction = self.transaction },
            .attributes = &.{},
        }, output);
        self.attempts += 1;
        const delay_ms: u64 = if (self.attempts == attempts_max)
            8000
        else
            @as(u64, 500) << @as(u6, @intCast(self.attempts - 1));
        self.next_ms = now_ms + delay_ms;
        return .{
            .local_socket = self.local_socket,
            .destination = self.server,
            .bytes = bytes,
        };
    }

    pub fn receive(self: *Binding, incoming: Incoming) !void {
        try self.tick(incoming.now_ms);
        if (self.state != .waiting) return error.GatherFinished;
        if (overlap(std.mem.asBytes(self), incoming.bytes)) return error.GatherAliasedInput;
        if (self.packets == packets_max) return self.fail(error.GatherPacketsFull);
        self.packets += 1;
        try address_policy.validate_peer(incoming.source);
        if (incoming.local_socket != self.local_socket or !self.server.eql(&incoming.source))
            return error.GatherWrongSource;
        var attributes: [stun.attributes_max]stun.Attribute = undefined;
        const message = try stun.parse(incoming.bytes, &attributes);
        if (self.attempts == 0 or !std.mem.eql(u8, &message.header.transaction, &self.transaction))
            return error.GatherUnknownTransaction;
        if (message.header.class != .success and message.header.class != .failure)
            return error.GatherUnexpectedClass;
        const checked = try message.verify(.{
            .integrity_required = false,
            .fingerprint_required = false,
        });
        if (message.header.class == .failure) {
            self.error_code = try decode_error(checked);
            self.state = .rejected;
        } else {
            const mapped = try decode_mapped(checked);
            try address_policy.validate_peer(mapped);
            if (!address_policy.same_family(self.local, mapped)) return error.GatherAddressFamily;
            self.mapped = mapped;
            self.state = .mapped;
        }
    }

    pub fn tick(self: *Binding, now_ms: u64) !void {
        if (self.failure) |err| return err;
        if (self.state == .closed) return error.GatherClosed;
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        if (now_ms > std.math.maxInt(u64) - 120000) return error.InvalidClock;
        self.last_ms = now_ms;
        if (self.state != .waiting) return;
        if (now_ms >= self.deadline_ms or
            (self.attempts == attempts_max and now_ms >= self.next_ms))
            return self.fail(error.GatherTimeout);
    }

    pub fn candidate(self: *const Binding, options: struct {
        priority: u32,
        foundation: u32,
    }) !types.Candidate {
        if (self.failure) |err| return err;
        if (self.state != .mapped) return error.GatherNotMapped;
        if (options.priority == 0 or options.priority > std.math.maxInt(i32))
            return error.IceInvalidPriority;
        if (options.foundation == 0) return error.IceInvalidFoundation;
        return .{
            .address = self.mapped orelse return error.GatherNotMapped,
            .kind = .server_reflexive,
            .base = self.local_socket,
            .priority = options.priority,
            .foundation = options.foundation,
        };
    }

    pub fn cancel(self: *Binding) void {
        self.mapped = null;
        @memset(&self.transaction, 0);
        self.state = .closed;
    }

    fn fail(self: *Binding, err: anyerror) anyerror {
        if (self.failure == null) self.failure = err;
        self.mapped = null;
        self.state = .failed;
        return self.failure.?;
    }
};

fn decode_mapped(checked: stun.Checked) !std.Io.net.IpAddress {
    var mapped: ?std.Io.net.IpAddress = null;
    for (checked.attributes) |attribute| {
        const value = checked.message.value(attribute);
        switch (attribute.kind) {
            stun.xor_address_kind => {
                if (mapped != null) return error.GatherDuplicateAddress;
                mapped = try stun.decode_xor_address(value, checked.message.header.transaction);
            },
            0x0001 => {},
            else => if (attribute.kind < 0x8000) return error.GatherUnknownAttribute,
        }
    }
    return mapped orelse error.GatherMissingAddress;
}

fn decode_error(checked: stun.Checked) !u16 {
    var code: ?u16 = null;
    for (checked.attributes) |attribute| {
        const value = checked.message.value(attribute);
        switch (attribute.kind) {
            0x0009 => {
                if (code != null) return error.GatherDuplicateError;
                if (value.len < 4 or value[2] & 7 < 3 or value[2] & 7 > 6 or value[3] > 99)
                    return error.GatherInvalidError;
                code = @as(u16, value[2] & 7) * 100 + value[3];
            },
            0x000a, 0x0014, 0x0015 => {},
            else => if (attribute.kind < 0x8000) return error.GatherUnknownAttribute,
        }
    }
    return code orelse error.GatherMissingError;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

const Fixture = struct {
    binding: Binding,
    output: [stun.datagram_bytes_max]u8 = undefined,
    input: [stun.datagram_bytes_max]u8 = undefined,

    fn init() !Fixture {
        return .{ .binding = try Binding.init(.{
            .local_socket = 0,
            .local = try std.Io.net.IpAddress.parseLiteral("127.0.0.1:30000"),
            .server = try std.Io.net.IpAddress.parseLiteral("127.0.0.1:3478"),
            .transaction = @splat(0x71),
            .now_ms = 0,
        }) };
    }

    fn request(self: *Fixture) !void {
        _ = try self.binding.poll(0, &self.output);
    }

    fn response(self: *Fixture, attributes: []const stun.Input, fingerprint: bool) ![]const u8 {
        return stun.encode(.{
            .header = .{ .class = .success, .transaction = self.binding.transaction },
            .attributes = attributes,
            .fingerprint = fingerprint,
        }, &self.input);
    }

    fn receive(self: *Fixture, bytes: []const u8) !void {
        return self.binding.receive(.{
            .local_socket = 0,
            .source = self.binding.server,
            .bytes = bytes,
            .now_ms = self.binding.last_ms,
        });
    }

    fn mapped_response(self: *Fixture, address: std.Io.net.IpAddress) ![]const u8 {
        var value: [20]u8 = undefined;
        const encoded = try stun.encode_xor_address(address, self.binding.transaction, &value);
        return self.response(&.{.{ .kind = stun.xor_address_kind, .value = encoded }}, true);
    }
};

test "gather: RFC8489 retransmissions preserve exact request and stop at 39500ms" {
    var fixture = try Fixture.init();
    var first: [28]u8 = undefined;
    for ([_]u64{ 0, 500, 1500, 3500, 7500, 15500, 31500 }, 0..) |time, index| {
        const packet = (try fixture.binding.poll(time, &fixture.output)).?;
        if (index == 0) @memcpy(&first, packet.bytes);
        try std.testing.expectEqualSlices(u8, &first, packet.bytes);
        try std.testing.expectEqual(@as(u8, 0), packet.local_socket);
        try std.testing.expect(packet.destination.eql(&fixture.binding.server));
        try std.testing.expectEqual(null, try fixture.binding.poll(time + 1, &fixture.output));
    }
    try std.testing.expectEqual(@as(u8, 7), fixture.binding.attempts);
    try std.testing.expectError(error.GatherTimeout, fixture.binding.tick(39500));
    fixture.binding.cancel();
    try std.testing.expectError(error.GatherTimeout, fixture.binding.poll(39501, &fixture.output));
}

test "gather: valid IPv4 and IPv6 mapping produces explicit server reflexive candidate" {
    for ([_][]const u8{ "192.0.2.8:50001", "[2001:db8::8]:50001" }) |text| {
        var fixture = try Fixture.init();
        const mapped = try std.Io.net.IpAddress.parseLiteral(text);
        if (mapped == .ip6) {
            fixture.binding.local = .{ .ip6 = .loopback(30000) };
            fixture.binding.server = .{ .ip6 = .loopback(3478) };
        }
        try fixture.request();
        try fixture.receive(try fixture.mapped_response(mapped));
        const candidate = try fixture.binding.candidate(.{
            .priority = 1694498815,
            .foundation = 2,
        });
        try std.testing.expect(candidate.address.eql(&mapped));
        try std.testing.expectEqual(types.Kind.server_reflexive, candidate.kind);
        try std.testing.expectEqual(@as(?u8, 0), candidate.base);
        try std.testing.expectEqual(null, try fixture.binding.poll(500, &fixture.output));
        try std.testing.expectError(error.GatherFinished, fixture.receive(&.{}));
        fixture.binding.cancel();
        try std.testing.expectEqual(null, fixture.binding.mapped);
        try std.testing.expectError(error.GatherClosed, fixture.binding.tick(501));
    }
}

test "gather: optional fingerprint and rejected malformed fingerprints" {
    var fixture = try Fixture.init();
    try fixture.request();
    const mapped = try std.Io.net.IpAddress.parseLiteral("192.0.2.8:50001");
    const bytes = try fixture.mapped_response(mapped);
    fixture.input[bytes.len - 1] ^= 1;
    try std.testing.expectError(error.StunInvalidFingerprint, fixture.receive(bytes));
    try std.testing.expectEqual(State.waiting, fixture.binding.state);
    fixture.input[bytes.len - 1] ^= 1;
    std.mem.writeInt(u16, fixture.input[2..4], @intCast(bytes.len - 28), .big);
    try fixture.receive(fixture.input[0 .. bytes.len - 8]);
    try std.testing.expectEqual(State.mapped, fixture.binding.state);
}

test "gather: wrong source socket transaction class and unsolicited responses stay pending" {
    var fixture = try Fixture.init();
    const mapped = try std.Io.net.IpAddress.parseLiteral("192.0.2.8:50001");
    var bytes = try fixture.mapped_response(mapped);
    try std.testing.expectError(error.GatherUnknownTransaction, fixture.receive(bytes));
    try fixture.request();
    try std.testing.expectError(error.GatherWrongSource, fixture.binding.receive(.{
        .local_socket = 1,
        .source = fixture.binding.server,
        .bytes = bytes,
        .now_ms = 0,
    }));
    try std.testing.expectError(error.GatherWrongSource, fixture.binding.receive(.{
        .local_socket = 0,
        .source = mapped,
        .bytes = bytes,
        .now_ms = 0,
    }));
    fixture.input[8] ^= 1;
    try std.testing.expectError(error.GatherUnknownTransaction, fixture.receive(bytes));
    bytes = try stun.encode(.{
        .header = .{ .class = .request, .transaction = fixture.binding.transaction },
        .attributes = &.{},
    }, &fixture.input);
    try std.testing.expectError(error.GatherUnexpectedClass, fixture.receive(bytes));
    try std.testing.expectEqual(State.waiting, fixture.binding.state);
}

test "gather: missing duplicate unknown invalid and wrong family mappings reject" {
    var fixture = try Fixture.init();
    try fixture.request();
    try std.testing.expectError(error.GatherMissingAddress, fixture.receive(
        try fixture.response(&.{}, true),
    ));
    try std.testing.expectError(error.GatherUnknownAttribute, fixture.receive(
        try fixture.response(&.{.{ .kind = 0x7777, .value = "" }}, true),
    ));
    var value: [20]u8 = undefined;
    const mapped = try std.Io.net.IpAddress.parseLiteral("192.0.2.8:50001");
    const encoded = try stun.encode_xor_address(mapped, fixture.binding.transaction, &value);
    const attribute: stun.Input = .{ .kind = stun.xor_address_kind, .value = encoded };
    try std.testing.expectError(error.GatherDuplicateAddress, fixture.receive(
        try fixture.response(&.{ attribute, attribute }, true),
    ));
    try std.testing.expectError(error.GatherAddressFamily, fixture.receive(
        try fixture.mapped_response(.{ .ip6 = .loopback(1) }),
    ));
    try std.testing.expectError(error.InvalidPort, fixture.receive(
        try fixture.mapped_response(.{ .ip4 = .loopback(0) }),
    ));
    try std.testing.expectEqual(State.waiting, fixture.binding.state);
}

test "gather: authentication challenge is terminal and never redirects or adds credentials" {
    var fixture = try Fixture.init();
    try fixture.request();
    const bytes = try stun.encode(.{
        .header = .{ .class = .failure, .transaction = fixture.binding.transaction },
        .attributes = &.{
            .{ .kind = 9, .value = &.{ 0, 0, 4, 1 } },
            .{ .kind = 0x14, .value = "realm" },
            .{ .kind = 0x15, .value = "nonce" },
        },
    }, &fixture.input);
    try fixture.receive(bytes);
    try std.testing.expectEqual(State.rejected, fixture.binding.state);
    try std.testing.expectEqual(@as(?u16, 401), fixture.binding.error_code);
    try std.testing.expectEqual(null, try fixture.binding.poll(1000, &fixture.output));
    try std.testing.expectError(error.GatherNotMapped, fixture.binding.candidate(.{
        .priority = 1,
        .foundation = 1,
    }));
}

test "gather: bounds clock capacity aliases and cancellation do not send extra packets" {
    var fixture = try Fixture.init();
    try std.testing.expectError(error.BufferTooSmall, fixture.binding.poll(0, &.{}));
    try std.testing.expectEqual(@as(u8, 0), fixture.binding.attempts);
    try std.testing.expectError(error.GatherAliasedInput, fixture.binding.poll(
        0,
        std.mem.asBytes(&fixture.binding),
    ));
    try fixture.request();
    try fixture.binding.tick(1);
    try std.testing.expectError(error.ClockWentBackwards, fixture.binding.tick(0));
    try std.testing.expectError(error.InvalidClock, fixture.binding.tick(std.math.maxInt(u64)));
    fixture.binding.packets = packets_max;
    try std.testing.expectError(error.GatherPacketsFull, fixture.receive(&.{}));
    try std.testing.expectEqual(State.failed, fixture.binding.state);
    var second = try Fixture.init();
    second.binding.cancel();
    try std.testing.expectError(error.GatherClosed, second.binding.poll(0, &second.output));
    try std.testing.expectEqualSlices(u8, &@as([12]u8, @splat(0)), &second.binding.transaction);
}

test "gather: untrusted datagrams remain bounded" {
    try std.testing.fuzz({}, fuzz_datagram, .{});
}

fn fuzz_datagram(_: void, smith: *std.testing.Smith) !void {
    var input: [2049]u8 = undefined;
    const bytes = input[0..smith.index(input.len + 1)];
    for (bytes) |*byte| byte.* = smith.value(u8);
    var fixture = try Fixture.init();
    try fixture.request();
    if (bytes.len >= 20 and smith.value(bool)) {
        std.mem.writeInt(u16, bytes[0..2], 0x0101, .big);
        std.mem.writeInt(u16, bytes[2..4], @intCast(bytes.len - 20), .big);
        std.mem.writeInt(u32, bytes[4..8], stun.cookie, .big);
        @memcpy(bytes[8..20], &fixture.binding.transaction);
    }
    fixture.receive(bytes) catch {};
    if (fixture.binding.state == .waiting) {
        const mapped = try fixture.mapped_response(.{ .ip4 = .{
            .bytes = smith.value([4]u8),
            .port = smith.value(u16),
        } });
        fixture.receive(mapped) catch {};
    }
    try std.testing.expect(fixture.binding.attempts == 1);
    try std.testing.expect(fixture.binding.packets >= 1 and fixture.binding.packets <= 2);
}

test "gather: initialization enforces socket family endpoint timeout and clock bounds" {
    const fixture = try Fixture.init();
    const valid: Options = .{
        .local_socket = 0,
        .local = fixture.binding.local,
        .server = fixture.binding.server,
        .transaction = @splat(1),
        .now_ms = 0,
    };
    var options = valid;
    options.local_socket = types.local_candidates_max;
    try std.testing.expectError(error.GatherInvalidSocket, Binding.init(options));
    options = valid;
    options.server = .{ .ip6 = .loopback(1) };
    try std.testing.expectError(error.GatherAddressFamily, Binding.init(options));
    options = valid;
    options.local.setPort(0);
    try std.testing.expectError(error.InvalidPort, Binding.init(options));
    for ([_]u32{ 0, 60001 }) |timeout_ms| {
        options = valid;
        options.timeout_ms = timeout_ms;
        try std.testing.expectError(error.GatherInvalidTimeout, Binding.init(options));
    }
    options = valid;
    options.now_ms = std.math.maxInt(u64);
    try std.testing.expectError(error.InvalidClock, Binding.init(options));
    options.now_ms = std.math.maxInt(u64) - 120000;
    var binding = try Binding.init(options);
    var output: [28]u8 = undefined;
    _ = try binding.poll(options.now_ms, &output);
}

test "gather: error responses validate required numeric code without mutating pending state" {
    var fixture = try Fixture.init();
    try fixture.request();
    const invalid = [_][]const u8{
        "", "abc", &.{ 0, 0, 2, 99 }, &.{ 0, 0, 7, 0 }, &.{ 0, 0, 4, 100 },
    };
    for (invalid) |value| {
        const bytes = try stun.encode(.{
            .header = .{ .class = .failure, .transaction = fixture.binding.transaction },
            .attributes = &.{.{ .kind = 9, .value = value }},
        }, &fixture.input);
        try std.testing.expectError(error.GatherInvalidError, fixture.receive(bytes));
        try std.testing.expectEqual(State.waiting, fixture.binding.state);
    }
    const bytes = try stun.encode(.{
        .header = .{ .class = .failure, .transaction = fixture.binding.transaction },
        .attributes = &.{},
    }, &fixture.input);
    try std.testing.expectError(error.GatherMissingError, fixture.receive(bytes));
}

test "gather: unauthenticated profile never accepts integrity without a configured key" {
    var fixture = try Fixture.init();
    try fixture.request();
    const bytes = try stun.encode(.{
        .header = .{ .class = .success, .transaction = fixture.binding.transaction },
        .attributes = &.{},
        .key = "unknown-server-key",
    }, &fixture.input);
    try std.testing.expectError(error.StunMissingKey, fixture.receive(bytes));
    try std.testing.expectEqual(State.waiting, fixture.binding.state);
}

test "gather: caller deadline wins over delayed retries and late responses" {
    var fixture = try Fixture.init();
    fixture.binding.deadline_ms = 100;
    try fixture.request();
    const response = try fixture.mapped_response(.{ .ip4 = .loopback(1) });
    try std.testing.expectError(error.GatherTimeout, fixture.binding.receive(.{
        .local_socket = 0,
        .source = fixture.binding.server,
        .bytes = response,
        .now_ms = 100,
    }));
    try std.testing.expectEqual(null, fixture.binding.mapped);
    try std.testing.expectEqual(@as(u8, 1), fixture.binding.attempts);
}

test "gather: learned address enters ICE and equal host mapping is pruned" {
    const agent_module = @import("agent.zig");
    const credentials = try agent_module.Credentials.init(.{
        .ufrag = "gather",
        .password = "abcdefghijklmnopqrstuv",
    });
    for ([_]bool{ false, true }) |same| {
        var fixture = try Fixture.init();
        try fixture.request();
        const external = try std.Io.net.IpAddress.parseLiteral("192.0.2.1:5555");
        const mapped = if (same) fixture.binding.local else external;
        try fixture.receive(try fixture.mapped_response(mapped));
        var agent = try agent_module.Agent.init(.{
            .local = credentials,
            .remote = credentials,
            .seed = @splat(1),
            .tiebreaker = 1,
            .role = .controlled,
            .now_ms = 0,
        });
        _ = try agent.add_local(.{ .address = fixture.binding.local });
        const candidate = try fixture.binding.candidate(.{
            .priority = 1694498815,
            .foundation = 2,
        });
        const slot = try agent.add_local(candidate);
        try std.testing.expectEqual(@as(u8, if (same) 0 else 1), slot);
        try std.testing.expectEqual(@as(u8, if (same) 1 else 2), agent.local_count);
    }
}
