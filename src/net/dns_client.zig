const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const dns = @import("dns.zig");
const udp_send = @import("udp_send.zig");

pub const addresses_max = 16;
pub const resolvers_max = 3;
pub const config_bytes_max = 16384;
pub const packets_max = 64;
pub const attempts_max = 3;
pub const timeout_ms_max = 60000;

pub const Options = struct {
    server: Io.net.IpAddress,
    host: []const u8,
    port: u16,
    timeout_ms: u32 = 3000,
    deadline: ?Io.Clock.Timestamp = null,
    family: ?Io.net.IpAddress.Family = null,
};
pub const Buffers = struct { packet: []u8, addresses: []Io.net.IpAddress };

pub fn resolve(io: Io, options: Options, buffers: Buffers) ![]const Io.net.IpAddress {
    if (options.port == 0) return error.InvalidPort;
    if (options.timeout_ms == 0 or options.timeout_ms > timeout_ms_max) return error.InvalidTimeout;
    const output = buffers.addresses[0..@min(buffers.addresses.len, addresses_max)];
    if (output.len == 0) return error.BufferTooSmall;
    if (try resolve_local(options.host, options.port, options.family, output)) |addresses| {
        return addresses;
    }
    const host = try dns.Name.init(options.host);
    if (options.server.getPort() == 0) return error.InvalidPort;
    if (buffers.packet.len < 512) return error.BufferTooSmall;
    const deadline_ms = try expiration(io, options.timeout_ms, options.deadline);
    if (now_ms(io) >= deadline_ms) return error.Timeout;
    const socket = try bind_for(io, options.server);
    defer socket.close(io);
    var context = Context{
        .io = io,
        .socket = socket,
        .server = options.server,
        .deadline_ms = deadline_ms,
        .port = options.port,
        .packet = buffers.packet[0..@min(buffers.packet.len, dns.packet_bytes_max)],
        .transaction = 0,
    };
    var count: usize = 0;
    var last_error: anyerror = error.NoAddress;
    for ([_]dns.QueryType{ .a, .aaaa }) |kind| {
        if (options.family == .ip4 and kind != .a) continue;
        if (options.family == .ip6 and kind != .aaaa) continue;
        const remaining = deadline_ms - now_ms(io);
        context.deadline_ms = if (options.family == null and kind == .a)
            now_ms(io) + @divTrunc(@max(0, remaining), 2)
        else
            deadline_ms;
        const result = context.resolve_kind(host, kind, output[count..]);
        context.deadline_ms = deadline_ms;
        const addresses = result catch |err| {
            if (err == error.NoAddress) continue;
            if (err == error.Timeout and options.family == null) {
                last_error = err;
                continue;
            }
            return err;
        };
        count += addresses.len;
    }
    if (count == 0) return last_error;
    return output[0..count];
}

pub fn resolve_local(
    host: []const u8,
    port: u16,
    family: ?Io.net.IpAddress.Family,
    output: []Io.net.IpAddress,
) !?[]const Io.net.IpAddress {
    const literal = Io.net.IpAddress.parseIp4(host, port) catch
        Io.net.IpAddress.parseIp6(host, port) catch null;
    if (literal) |address| {
        if (family) |wanted| if (std.meta.activeTag(address) != wanted) return error.NoAddress;
        if (output.len == 0) return error.BufferTooSmall;
        output[0] = address;
        return output[0..1];
    }
    const name = try dns.Name.init(host);
    if (!std.mem.eql(u8, name.slice(), "localhost") and
        !std.mem.endsWith(u8, name.slice(), ".localhost")) return null;
    const count: usize = if (family == null) 2 else 1;
    if (output.len < count) return error.BufferTooSmall;
    output[0] = if (family == .ip6) .{ .ip6 = .loopback(port) } else .{ .ip4 = .loopback(port) };
    if (count == 2) output[1] = .{ .ip6 = .loopback(port) };
    return output[0..count];
}

fn bind_for(io: Io, server: Io.net.IpAddress) !Io.net.Socket {
    const local: Io.net.IpAddress = switch (server) {
        .ip4 => .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
        .ip6 => .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } },
    };
    return local.bind(io, .{ .mode = .dgram, .protocol = .udp });
}

pub const TextOptions = struct {
    server: Io.net.IpAddress,
    host: []const u8,
    timeout_ms: u32 = 3000,
    deadline: ?Io.Clock.Timestamp = null,
};

pub const TextResponse = struct { transaction_id: u16, packet: []const u8 };

pub fn query_text(io: Io, options: TextOptions, packet: []u8) !TextResponse {
    if (options.timeout_ms == 0 or options.timeout_ms > timeout_ms_max) return error.InvalidTimeout;
    if (options.server.getPort() == 0) return error.InvalidPort;
    if (packet.len < 512) return error.BufferTooSmall;
    const host = try dns.Name.init(options.host);
    const deadline_ms = try expiration(io, options.timeout_ms, options.deadline);
    if (now_ms(io) >= deadline_ms) return error.Timeout;
    const socket = try bind_for(io, options.server);
    defer socket.close(io);
    var context = Context{
        .io = io,
        .socket = socket,
        .server = options.server,
        .deadline_ms = deadline_ms,
        .port = 0,
        .packet = packet[0..@min(packet.len, dns.packet_bytes_max)],
        .transaction = 0,
    };
    return context.query_text(host.slice());
}

fn expiration(io: Io, timeout_ms: u32, deadline: ?Io.Clock.Timestamp) !i64 {
    const configured = now_ms(io) + timeout_ms;
    const timestamp = deadline orelse return configured;
    if (timestamp.clock != .awake) return error.UnsupportedClock;
    const milliseconds = @divTrunc(timestamp.raw.nanoseconds, std.time.ns_per_ms);
    const bounded = @min(@as(i96, configured), milliseconds);
    if (bounded < std.math.minInt(i64)) return error.Timeout;
    return @intCast(bounded);
}

const Context = struct {
    io: Io,
    socket: Io.net.Socket,
    server: Io.net.IpAddress,
    deadline_ms: i64,
    port: u16,
    packet: []u8,
    transaction: u16,
    packets_remaining: u8 = packets_max,

    fn resolve_kind(
        self: *Context,
        initial: dns.Name,
        kind: dns.QueryType,
        output: []Io.net.IpAddress,
    ) ![]const Io.net.IpAddress {
        var names: [dns.aliases_max + 1]dns.Name = undefined;
        names[0] = initial;
        var aliases: usize = 0;
        for (0..dns.aliases_max + 1) |query_index| {
            const response = try self.query(names[query_index].slice(), kind, output);
            aliases += response.aliases;
            if (aliases > dns.aliases_max) return error.AliasLimit;
            if (response.addresses.len != 0) return response.addresses;
            if (response.aliases == 0) return error.NoAddress;
            if (query_index == dns.aliases_max) return error.AliasLimit;
            for (names[0 .. query_index + 1]) |previous| {
                if (previous.eql(&response.canonical)) return error.AliasLoop;
            }
            names[query_index + 1] = response.canonical;
        }
        return error.AliasLimit;
    }

    fn next_transaction(self: *Context) void {
        var random: [2]u8 = undefined;
        self.io.random(&random);
        const transaction = std.mem.readInt(u16, &random, .big);
        self.transaction = if (transaction == self.transaction) transaction ^ 1 else transaction;
    }

    fn send(self: *Context, encoded: []const u8) !void {
        const finish = timeout(self.deadline_ms);
        try udp_send.send(self.io, &self.socket, &self.server, encoded, finish);
    }

    fn query_text(self: *Context, host: []const u8) !TextResponse {
        var request: [512]u8 = undefined;
        self.next_transaction();
        const encoded = try dns.encode_text_query(self.transaction, host, &request);
        for (0..attempts_max) |attempt| {
            if (now_ms(self.io) >= self.deadline_ms) return error.Timeout;
            try self.send(encoded);
            const shift: u5 = @intCast(attempt);
            const retry_ms = @min(self.deadline_ms, now_ms(self.io) + (@as(i64, 500) << shift));
            if (try self.receive_text(encoded, retry_ms)) |packet| {
                return .{ .transaction_id = self.transaction, .packet = packet };
            }
            if (retry_ms == self.deadline_ms) return error.Timeout;
        }
        return error.Timeout;
    }

    fn receive_text(self: *Context, request: []const u8, deadline_ms: i64) !?[]const u8 {
        while (now_ms(self.io) < deadline_ms) {
            const result = self.socket.receiveTimeout(self.io, self.packet, timeout(deadline_ms));
            const message = result catch |err| {
                if (err == error.Timeout) return null;
                return err;
            };
            if (self.packets_remaining == 0) return error.TooManyPackets;
            self.packets_remaining -= 1;
            if (!message.from.eql(&self.server)) continue;
            if (message.flags.trunc) return error.PacketTooLarge;
            if (!dns.question_echoed(message.data, request)) continue;
            return message.data;
        }
        return null;
    }

    fn query(
        self: *Context,
        host: []const u8,
        kind: dns.QueryType,
        output: []Io.net.IpAddress,
    ) !dns.Response {
        var request: [512]u8 = undefined;
        self.next_transaction();
        const encoded = try dns.encode_query(.{
            .transaction_id = self.transaction,
            .host = host,
            .kind = kind,
        }, &request);
        for (0..attempts_max) |attempt| {
            if (now_ms(self.io) >= self.deadline_ms) return error.Timeout;
            try self.send(encoded);
            const shift: u5 = @intCast(attempt);
            const retry_ms = @min(self.deadline_ms, now_ms(self.io) + (@as(i64, 500) << shift));
            if (try self.receive(host, kind, output, retry_ms)) |response| return response;
            if (retry_ms == self.deadline_ms) return error.Timeout;
        }
        return error.Timeout;
    }

    fn receive(
        self: *Context,
        host: []const u8,
        kind: dns.QueryType,
        output: []Io.net.IpAddress,
        deadline_ms: i64,
    ) !?dns.Response {
        while (now_ms(self.io) < deadline_ms) {
            const result = self.socket.receiveTimeout(self.io, self.packet, timeout(deadline_ms));
            const message = result catch |err| {
                if (err == error.Timeout) return null;
                return err;
            };
            if (self.packets_remaining == 0) return error.TooManyPackets;
            self.packets_remaining -= 1;
            if (!message.from.eql(&self.server)) continue;
            if (message.data.len < 2) continue;
            if (std.mem.readInt(u16, message.data[0..2], .big) != self.transaction) continue;
            if (message.flags.trunc) return error.PacketTooLarge;
            const response = dns.decode(message.data, .{
                .transaction_id = self.transaction,
                .host = host,
                .kind = kind,
                .port = self.port,
            }, output) catch |err| {
                if (err == error.TransactionMismatch or err == error.QuestionMismatch) continue;
                return err;
            };
            return response;
        }
        return null;
    }
};

pub fn parse_resolvers(source: []const u8, output: []Io.net.IpAddress) ![]const Io.net.IpAddress {
    if (source.len > config_bytes_max) return error.ConfigurationTooLarge;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        const end = std.mem.indexOfAny(u8, line, "#;") orelse line.len;
        var fields = std.mem.tokenizeAny(u8, line[0..end], " \t\r");
        const key = fields.next() orelse continue;
        if (!std.mem.eql(u8, key, "nameserver")) continue;
        const value = fields.next() orelse return error.InvalidNameServer;
        if (fields.next() != null) return error.InvalidNameServer;
        const address = Io.net.IpAddress.parseIp4(value, 53) catch
            Io.net.IpAddress.parseIp6(value, 53) catch return error.InvalidNameServer;
        var duplicate = false;
        for (output[0..count]) |previous| duplicate = duplicate or previous.eql(&address);
        if (duplicate) continue;
        if (count == resolvers_max) return error.TooManyResolvers;
        if (count == output.len) return error.BufferTooSmall;
        output[count] = address;
        count += 1;
    }
    if (count == 0) return error.NoNameServers;
    return output[0..count];
}

pub fn load_resolvers(io: Io, output: []Io.net.IpAddress) ![]const Io.net.IpAddress {
    const file = try Io.Dir.cwd().openFile(io, "/etc/resolv.conf", .{});
    defer file.close(io);
    var bytes: [config_bytes_max + 1]u8 = undefined;
    const count = try file.readPositionalAll(io, &bytes, 0);
    return parse_resolvers(bytes[0..count], output);
}

pub const HostOptions = struct {
    host: []const u8,
    port: u16,
    family: ?Io.net.IpAddress.Family = null,
};

pub fn parse_hosts(
    source: []const u8,
    options: HostOptions,
    output: []Io.net.IpAddress,
) ![]const Io.net.IpAddress {
    if (source.len > config_bytes_max) return error.ConfigurationTooLarge;
    if (options.port == 0) return error.InvalidPort;
    const expected = try dns.Name.init(options.host);
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const end = std.mem.indexOfScalar(u8, line, '#') orelse line.len;
        var fields = std.mem.tokenizeAny(u8, line[0..end], " \t\r");
        const text = fields.next() orelse continue;
        const address = Io.net.IpAddress.parseIp4(text, options.port) catch
            Io.net.IpAddress.parseIp6(text, options.port) catch continue;
        if (options.family) |wanted| if (std.meta.activeTag(address) != wanted) continue;
        var matches = false;
        while (fields.next()) |alias| {
            const name = dns.Name.init(alias) catch continue;
            matches = matches or expected.eql(&name);
        }
        if (!matches) continue;
        var duplicate = false;
        for (output[0..count]) |previous| duplicate = duplicate or previous.eql(&address);
        if (duplicate) continue;
        if (count == output.len or count == addresses_max) return error.BufferTooSmall;
        output[count] = address;
        count += 1;
    }
    if (count == 0) return error.NoAddress;
    return output[0..count];
}

pub fn load_hosts(
    io: Io,
    options: HostOptions,
    output: []Io.net.IpAddress,
) ![]const Io.net.IpAddress {
    const file = try Io.Dir.cwd().openFile(io, "/etc/hosts", .{});
    defer file.close(io);
    var bytes: [config_bytes_max + 1]u8 = undefined;
    const count = try file.readPositionalAll(io, &bytes, 0);
    return parse_hosts(bytes[0..count], options, output);
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn timeout(deadline_ms: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, deadline_ms) * std.time.ns_per_ms),
    } };
}

test "DNS client: resolver configuration and local address fast paths are bounded" {
    var addresses: [3]Io.net.IpAddress = undefined;
    const configuration = "# config\nsearch example\nnameserver 127.0.0.1 # local\n" ++
        "nameserver ::1\nnameserver 127.0.0.1\n";
    const configured = try parse_resolvers(configuration, &addresses);
    try std.testing.expectEqual(@as(usize, 2), configured.len);
    try std.testing.expectEqual(@as(u16, 53), configured[0].getPort());
    try std.testing.expectError(error.NoNameServers, parse_resolvers("search x", &addresses));
    try std.testing.expectError(
        error.InvalidNameServer,
        parse_resolvers("nameserver example.test", &addresses),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_resolvers("nameserver 127.0.0.1", addresses[0..0]),
    );
    const excessive = "nameserver 1.1.1.1\nnameserver 2.2.2.2\n" ++
        "nameserver 3.3.3.3\nnameserver 4.4.4.4";
    try std.testing.expectError(error.TooManyResolvers, parse_resolvers(excessive, &addresses));
    const local = (try resolve_local("LOCALHOST.", 80, null, &addresses)).?;
    try std.testing.expectEqual(@as(usize, 2), local.len);
    try std.testing.expect(local[0] == .ip4 and local[1] == .ip6);
    const literal = (try resolve_local("127.0.0.1", 80, .ip4, &addresses)).?;
    try std.testing.expectEqual(@as(u16, 80), literal[0].getPort());
    try std.testing.expectError(error.NoAddress, resolve_local("127.0.0.1", 80, .ip6, &addresses));
    try std.testing.expectError(
        error.BufferTooSmall,
        resolve_local("localhost", 80, null, addresses[0..1]),
    );
}

const TestMode = enum { valid, noise, truncated, silent, flood };
const test_timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };

fn serve_test(io: Io, socket: Io.net.Socket, mode: TestMode) !void {
    var bytes: [512]u8 = undefined;
    const request = try socket.receiveTimeout(io, &bytes, test_timeout);
    if (mode == .silent) return;
    var response: [1024]u8 = undefined;
    @memcpy(response[0..request.data.len], request.data);
    std.mem.writeInt(u16, response[2..4], if (mode == .truncated) 0x8380 else 0x8180, .big);
    std.mem.writeInt(u16, response[6..8], 1, .big);
    var writer: std.Io.Writer = .fixed(response[request.data.len..]);
    try writer.writeAll("\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04\x7f\x00\x00\x01");
    const packet = response[0 .. request.data.len + writer.buffered().len];
    if (mode == .flood) {
        response[0] ^= 1;
        for (0..packets_max + 1) |_| {
            try socket.sendTimeout(io, &request.from, packet, test_timeout);
        }
        return;
    }
    if (mode == .noise) {
        const rogue = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        });
        defer rogue.close(io);
        try rogue.sendTimeout(io, &request.from, packet, test_timeout);
        response[0] ^= 1;
        try socket.sendTimeout(io, &request.from, packet, test_timeout);
        response[0] ^= 1;
    }
    try socket.sendTimeout(io, &request.from, packet, test_timeout);
}

fn test_resolution(mode: TestMode) !void {
    return test_network(.ip4, mode);
}

fn test_network(family: Io.net.IpAddress.Family, mode: TestMode) !void {
    const io = testing_io;
    const address: Io.net.IpAddress = if (family == .ip4)
        .{ .ip4 = .loopback(0) }
    else
        .{ .ip6 = .loopback(0) };
    const server = try address.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer server.close(io);
    var future = try io.concurrent(serve_test, .{ io, server, mode });
    defer future.cancel(io) catch {};
    var packet: [512]u8 = undefined;
    var addresses: [4]Io.net.IpAddress = undefined;
    const options = Options{
        .server = server.address,
        .host = "tracker.test",
        .port = 6881,
        .family = .ip4,
        .timeout_ms = 100,
    };
    const result = resolve(io, options, .{ .packet = &packet, .addresses = &addresses });
    if (mode == .truncated) {
        try std.testing.expectError(error.TruncatedResponse, result);
    } else if (mode == .silent) {
        try std.testing.expectError(error.Timeout, result);
    } else if (mode == .flood) {
        try std.testing.expectError(error.TooManyPackets, result);
    } else {
        const response = try result;
        try std.testing.expectEqual(@as(usize, 1), response.len);
        try std.testing.expectEqual(@as(u16, 6881), response[0].getPort());
        try std.testing.expectEqualSlices(u8, "\x7f\x00\x00\x01", &response[0].ip4.bytes);
    }
    try future.await(io);
}

test "DNS client: scripted UDP resolver returns a validated address" {
    try test_resolution(.valid);
}

test "DNS client: a query refused for lack of system buffers is sent again" {
    const testing = @import("../io/testing.zig");
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const server = try local.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
    defer server.close(testing_io);
    var future = try testing_io.concurrent(serve_test, .{ testing_io, server, TestMode.valid });
    defer future.cancel(testing_io) catch {};
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 2 });
    defer refusal.uninstall();
    var packet: [512]u8 = undefined;
    var addresses: [4]Io.net.IpAddress = undefined;
    const resolved = try resolve(io, .{
        .server = server.address,
        .host = "tracker.test",
        .port = 6881,
        .family = .ip4,
        .timeout_ms = 2000,
    }, .{ .packet = &packet, .addresses = &addresses });
    try std.testing.expectEqual(@as(usize, 1), resolved.len);
    try std.testing.expectEqual(@as(u32, 1), refusal.refused_count());
}

test "DNS client: wrong source and transaction noise cannot poison the answer" {
    try test_resolution(.noise);
}

test "DNS client: truncated UDP responses and deadlines are explicit failures" {
    try test_resolution(.truncated);
    try test_resolution(.silent);
}

test "DNS client: packet flood has a fixed receive budget" {
    try test_resolution(.flood);
}

test "DNS client: hosts aliases family filtering and duplicate limits are explicit" {
    var addresses: [4]Io.net.IpAddress = undefined;
    const source = "# entries\n127.0.0.1 other.test tracker.test\n" ++
        "::1 tracker.test\n127.0.0.1 tracker.test\n";
    const both = try parse_hosts(source, .{ .host = "TRACKER.TEST.", .port = 80 }, &addresses);
    try std.testing.expectEqual(@as(usize, 2), both.len);
    const v6 = try parse_hosts(source, .{
        .host = "tracker.test",
        .port = 81,
        .family = .ip6,
    }, &addresses);
    try std.testing.expectEqual(@as(usize, 1), v6.len);
    try std.testing.expect(v6[0] == .ip6);
    try std.testing.expectEqual(@as(u16, 81), v6[0].getPort());
    const missing = HostOptions{ .host = "missing.test", .port = 80 };
    try std.testing.expectError(error.NoAddress, parse_hosts(source, missing, &addresses));
    const present = HostOptions{ .host = "tracker.test", .port = 80 };
    const exhausted = parse_hosts(source, present, addresses[0..1]);
    try std.testing.expectError(error.BufferTooSmall, exhausted);
}

const TestRequest = struct { bytes: []const u8, from: Io.net.IpAddress };

fn reply_test(io: Io, socket: Io.net.Socket, request: TestRequest, record: []const u8) !void {
    var response: [1024]u8 = undefined;
    @memcpy(response[0..request.bytes.len], request.bytes);
    std.mem.writeInt(u16, response[2..4], 0x8180, .big);
    std.mem.writeInt(u16, response[6..8], @intFromBool(record.len != 0), .big);
    @memcpy(response[request.bytes.len..][0..record.len], record);
    const packet = response[0 .. request.bytes.len + record.len];
    try socket.sendTimeout(io, &request.from, packet, test_timeout);
}

fn serve_alias(io: Io, socket: Io.net.Socket, cycle: bool) !void {
    var bytes: [512]u8 = undefined;
    const first = try socket.receiveTimeout(io, &bytes, test_timeout);
    const transaction = std.mem.readInt(u16, first.data[0..2], .big);
    const alias_record = "\xc0\x0c\x00\x05\x00\x01\x00\x00\x00\x3c\x00\x0c" ++
        "\x05alias\x04test\x00";
    try reply_test(io, socket, .{ .bytes = first.data, .from = first.from }, alias_record);
    const second = try socket.receiveTimeout(io, &bytes, test_timeout);
    try std.testing.expect(transaction != std.mem.readInt(u16, second.data[0..2], .big));
    try std.testing.expectEqualStrings("\x05alias\x04test\x00\x00\x01\x00\x01", second.data[12..]);
    const record = if (cycle)
        "\xc0\x0c\x00\x05\x00\x01\x00\x00\x00\x3c\x00\x0e\x07tracker\x04test\x00"
    else
        "\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04\x7f\x00\x00\x01";
    try reply_test(io, socket, .{ .bytes = second.data, .from = second.from }, record);
}

fn test_alias(cycle: bool) !void {
    const io = testing_io;
    const server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer server.close(io);
    var future = try io.concurrent(serve_alias, .{ io, server, cycle });
    defer future.cancel(io) catch {};
    var packet: [512]u8 = undefined;
    var addresses: [4]Io.net.IpAddress = undefined;
    const options = Options{
        .server = server.address,
        .host = "tracker.test",
        .port = 6881,
        .family = .ip4,
        .timeout_ms = 1000,
    };
    const result = resolve(io, options, .{
        .packet = &packet,
        .addresses = &addresses,
    });
    if (cycle) {
        try std.testing.expectError(error.AliasLoop, result);
    } else {
        try std.testing.expectEqual(@as(usize, 1), (try result).len);
    }
    try future.await(io);
}

test "DNS client: separate CNAME queries preserve correlation and detect cross-packet cycles" {
    try test_alias(false);
    try test_alias(true);
}

fn serve_both(io: Io, socket: Io.net.Socket, silent_a: bool) !void {
    var bytes: [512]u8 = undefined;
    const first = try socket.receiveTimeout(io, &bytes, test_timeout);
    const first_kind = std.mem.readInt(u16, first.data[first.data.len - 4 ..][0..2], .big);
    try std.testing.expectEqual(@as(u16, 1), first_kind);
    if (!silent_a) try reply_test(io, socket, .{ .bytes = first.data, .from = first.from }, "");
    const second = try socket.receiveTimeout(io, &bytes, test_timeout);
    const second_kind = std.mem.readInt(u16, second.data[second.data.len - 4 ..][0..2], .big);
    try std.testing.expectEqual(@as(u16, 28), second_kind);
    const address_record = "\xc0\x0c\x00\x1c\x00\x01\x00\x00\x00\x3c\x00\x10" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01";
    try reply_test(io, socket, .{ .bytes = second.data, .from = second.from }, address_record);
}

fn test_both(silent_a: bool) !void {
    const io = testing_io;
    const server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer server.close(io);
    var future = try io.concurrent(serve_both, .{ io, server, silent_a });
    defer future.cancel(io) catch {};
    var packet: [512]u8 = undefined;
    var addresses: [4]Io.net.IpAddress = undefined;
    const response = try resolve(io, .{
        .server = server.address,
        .host = "tracker.test",
        .port = 80,
        .timeout_ms = 400,
    }, .{ .packet = &packet, .addresses = &addresses });
    try std.testing.expectEqual(@as(usize, 1), response.len);
    try std.testing.expect(response[0] == .ip6);
    try future.await(io);
}

test "DNS client: missing or timed out A records cannot starve a valid AAAA lookup" {
    try test_both(false);
    try test_both(true);
}

test "DNS client: cancellation reaps an outstanding UDP lookup" {
    const io = testing_io;
    const server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer server.close(io);
    var packet: [512]u8 = undefined;
    var addresses: [1]Io.net.IpAddress = undefined;
    var future = try io.concurrent(resolve, .{ io, Options{
        .server = server.address,
        .host = "tracker.test",
        .port = 80,
        .family = .ip4,
    }, Buffers{ .packet = &packet, .addresses = &addresses } });
    try std.testing.expectError(error.Canceled, future.cancel(io));
}

test "DNS client: scripted resolver transport also supports IPv6 UDP" {
    try test_network(.ip6, .valid);
}

test "DNS client: extreme absolute timestamps are bounded before integer conversion" {
    const io = testing_io;
    var options = Options{
        .server = .{ .ip4 = .loopback(53) },
        .host = "tracker.test",
        .port = 80,
        .deadline = .{
            .clock = .awake,
            .raw = .fromNanoseconds(std.math.maxInt(i96)),
        },
    };
    const future = try expiration(io, options.timeout_ms, options.deadline);
    try std.testing.expect(future <= now_ms(io) + options.timeout_ms);
    options.deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(std.math.minInt(i96)),
    };
    try std.testing.expectError(
        error.Timeout,
        expiration(io, options.timeout_ms, options.deadline),
    );
}

fn serve_text(io: Io, socket: Io.net.Socket) !void {
    var bytes: [512]u8 = undefined;
    const request = try socket.receiveTimeout(io, &bytes, test_timeout);
    var response: [1024]u8 = undefined;
    @memcpy(response[0..request.data.len], request.data);
    std.mem.writeInt(u16, response[2..4], 0x8180, .big);
    std.mem.writeInt(u16, response[6..8], 1, .big);
    const record = "\xc0\x0c\x00\x10\x00\x01\x00\x00\x00\x3c\x00\x14" ++
        "\x13BITTORRENT DENY ALL";
    @memcpy(response[request.data.len..][0..record.len], record);
    const packet = response[0 .. request.data.len + record.len];
    const length = request.data.len;
    response[length - 3] = 1;
    try socket.sendTimeout(io, &request.from, packet, test_timeout);
    response[length - 3] = 0x10;
    response[0] ^= 1;
    try socket.sendTimeout(io, &request.from, packet, test_timeout);
    response[0] ^= 1;
    try socket.sendTimeout(io, &request.from, packet, test_timeout);
}

test "DNS client: TXT query returns only the correlated echoed response packet" {
    const io = testing_io;
    const server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer server.close(io);
    var future = try io.concurrent(serve_text, .{ io, server });
    defer future.cancel(io) catch {};
    var packet: [512]u8 = undefined;
    const response = try query_text(io, .{
        .server = server.address,
        .host = "Tracker.Test",
        .timeout_ms = 1000,
    }, &packet);
    try std.testing.expectEqual(response.transaction_id, std.mem.readInt(
        u16,
        response.packet[0..2],
        .big,
    ));
    try std.testing.expect(std.mem.endsWith(u8, response.packet, "BITTORRENT DENY ALL"));
    try std.testing.expectEqual(@as(u16, dns.text_type), std.mem.readInt(
        u16,
        response.packet[response.packet.len - 36 ..][0..2],
        .big,
    ));
    try future.await(io);
}

test "DNS client: TXT query validates options before opening sockets" {
    const io = testing_io;
    var packet: [512]u8 = undefined;
    const options = TextOptions{ .server = .{ .ip4 = .loopback(53) }, .host = "tracker.test" };
    var invalid = options;
    invalid.timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, query_text(io, invalid, &packet));
    invalid = options;
    invalid.server = .{ .ip4 = .loopback(0) };
    try std.testing.expectError(error.InvalidPort, query_text(io, invalid, &packet));
    invalid = options;
    invalid.host = "bad..host";
    try std.testing.expectError(error.InvalidHostName, query_text(io, invalid, &packet));
    try std.testing.expectError(error.BufferTooSmall, query_text(io, options, packet[0..100]));
}
