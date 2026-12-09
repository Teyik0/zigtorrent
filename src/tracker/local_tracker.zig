const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const dns = @import("../net/dns.zig");
const dns_srv = @import("../net/dns_srv.zig");
const local_discovery = @import("local_discovery.zig");

pub const url_bytes_max = dns.name_bytes_max + 32;
pub const attempts_max = 2;
pub const address_port_default: u16 = 80;
pub const announce_path = "/announce";

pub const Options = struct {
    server: Io.net.IpAddress,
    external: Io.net.IpAddress,
    config: local_discovery.Config,
    private_torrent: bool,
    timeout_ms: u32 = 3000,
    deadline_ms: i64,
};

pub const Found = struct {
    host: dns.Name,
    port: u16,
    url_bytes: [url_bytes_max]u8 = undefined,
    url_len: usize = 0,

    pub fn url(self: *const Found) []const u8 {
        return self.url_bytes[0..self.url_len];
    }
};

pub const Workspace = struct {
    request: [512]u8 = undefined,
    packet: [dns.packet_bytes_max]u8 = undefined,
    targets: [dns_srv.targets_max]dns_srv.Target = undefined,
};

const Answer = union(enum) { none, name_not_found, failure, domain: dns.Name, target: Found };

pub fn discover(io: Io, options: Options, workspace: *Workspace) !?Found {
    if (!local_discovery.admits(options.config, options.private_torrent)) {
        return error.LocalDiscoveryDisabled;
    }
    if (options.server.getPort() == 0) return error.InvalidPort;
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
    var state = try local_discovery.Discovery.init(options.config, options.external);
    const socket = try wildcard(options.server).bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    while (state.next_query()) |query| {
        const answer = try ask(io, socket, options, query, workspace);
        switch (query.kind) {
            .ptr => try state.accept_reverse(switch (answer) {
                .domain => |name| .{ .domain = name },
                .name_not_found => .name_not_found,
                .failure => .failure,
                .none, .target => .empty,
            }),
            .srv, .address => switch (answer) {
                .target => |tracker| return tracker,
                .name_not_found => try state.accept(.name_not_found),
                .failure => try state.accept(.failure),
                .none, .domain => try state.accept(.empty),
            },
        }
    }
    return null;
}

fn ask(
    io: Io,
    socket: Io.net.Socket,
    options: Options,
    query: local_discovery.Query,
    workspace: *Workspace,
) !Answer {
    var transaction_bytes: [2]u8 = undefined;
    io.random(&transaction_bytes);
    const transaction = std.mem.readInt(u16, &transaction_bytes, .big);
    const kind: u16 = switch (query.kind) {
        .ptr => dns_srv.ptr_type,
        .srv => dns_srv.srv_type,
        .address => dns_srv.a_type,
    };
    const request = try dns_srv.encode_typed_query(
        transaction,
        query.name.slice(),
        kind,
        &workspace.request,
    );
    const packet = exchange(io, socket, options, request, &workspace.packet) catch |err| {
        if (err == error.Canceled) return err;
        return .failure;
    };
    return interpret(query, packet, request, workspace) catch |err| switch (err) {
        error.NameNotFound => .name_not_found,
        else => .failure,
    };
}

fn interpret(
    query: local_discovery.Query,
    packet: []const u8,
    request: []const u8,
    workspace: *Workspace,
) !Answer {
    switch (query.kind) {
        .ptr => {
            const name = try dns_srv.decode_ptr(packet, request) orelse return .none;
            return .{ .domain = name };
        },
        .srv => {
            const answer = try dns_srv.decode_srv(packet, request, &workspace.targets);
            if (answer.targets.len == 0) return .none;
            const target = answer.targets[0];
            return .{ .target = try found(target.host, target.port) };
        },
        .address => {
            if (!try has_address(packet, request, query.name)) return .none;
            return .{ .target = try found(query.name, address_port_default) };
        },
    }
}

fn has_address(packet: []const u8, request: []const u8, name: dns.Name) !bool {
    const start = try dns_srv.validate_response(packet, request);
    var walker = try dns_srv.Walker.init(packet, start, .host);
    var result = false;
    while (try walker.next()) |record| {
        if (record.section != .answer or record.class != dns_srv.class_in) continue;
        const sized = (record.kind == dns_srv.a_type and record.length == 4) or
            (record.kind == dns_srv.aaaa_type and record.length == 16);
        if (!sized) continue;
        const owner = try record.owner_name(packet, .host);
        if (owner.eql(&name)) result = true;
    }
    return result;
}

pub fn found(host: dns.Name, port: u16) !Found {
    if (port == 0) return error.InvalidPort;
    if (host.length == 0) return error.InvalidHostName;
    var result: Found = .{ .host = host, .port = port };
    const text = std.fmt.bufPrint(&result.url_bytes, "http://{s}:{d}" ++ announce_path, .{
        host.slice(),
        port,
    }) catch return error.BufferTooSmall;
    result.url_len = text.len;
    return result;
}

fn exchange(
    io: Io,
    socket: Io.net.Socket,
    options: Options,
    request: []const u8,
    packet: []u8,
) ![]const u8 {
    for (0..attempts_max) |_| {
        const now_ms = Io.Clock.awake.now(io).toMilliseconds();
        const finish_ms = @min(options.deadline_ms, now_ms +| options.timeout_ms);
        if (finish_ms <= now_ms) return error.Timeout;
        const deadline: Io.Timeout = .{ .deadline = .{
            .clock = .awake,
            .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
        } };
        try socket.sendTimeout(io, &options.server, request, deadline);
        while (true) {
            const message = socket.receiveTimeout(io, packet, deadline) catch |err| switch (err) {
                error.Timeout => break,
                else => return err,
            };
            if (!message.from.eql(&options.server)) continue;
            if (message.flags.trunc) return error.PacketTooLarge;
            if (message.data.len < 2) continue;
            if (!std.mem.eql(u8, message.data[0..2], request[0..2])) continue;
            return message.data;
        }
    }
    return error.Timeout;
}

pub const found_interval_ms: u32 = 30 * 60 * 1000;
pub const retry_interval_ms: u32 = 60 * 1000;
pub const round_timeout_ms_max: u32 = 15000;

pub const ServiceConfig = struct {
    server: Io.net.IpAddress,
    external: Io.net.IpAddress,
    config: local_discovery.Config = .{ .enabled = true },
    timeout_ms: u32 = 3000,
    found_interval_ms: u32 = found_interval_ms,
    retry_interval_ms: u32 = retry_interval_ms,

    pub fn validate(self: ServiceConfig) !void {
        if (self.server.getPort() == 0) return error.InvalidPort;
        if (self.timeout_ms == 0 or self.timeout_ms > 60000) return error.InvalidTimeout;
        if (self.found_interval_ms == 0 or self.retry_interval_ms == 0)
            return error.InvalidTimeout;
        if (!self.config.enabled) return error.LocalDiscoveryDisabled;
        try local_discovery.validate_external(self.external);
    }

    fn same(self: ServiceConfig, other: ServiceConfig) bool {
        return self.server.eql(&other.server) and self.external.eql(&other.external) and
            self.config.method == other.config.method and self.timeout_ms == other.timeout_ms;
    }
};

pub const Latest = struct { found: Found, generation: u32 };

pub const Service = struct {
    mutex: Io.Mutex = .init,
    future: ?Io.Future(void) = null,
    config: ?ServiceConfig = null,
    workspace: Workspace = .{},
    found: ?Found = null,
    generation: u32 = 0,
    rounds: u32 = 0,
    failure: ?anyerror = null,

    pub fn start(self: *Service, io: Io, config: ServiceConfig) !void {
        try config.validate();
        if (self.future != null) {
            if (self.config) |current| if (current.same(config)) return;
            self.stop(io);
        }
        self.config = config;
        self.future = try io.concurrent(run, .{ self, io });
    }

    pub fn stop(self: *Service, io: Io) void {
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.config = null;
    }

    pub fn running(self: *const Service) bool {
        return self.future != null;
    }

    pub fn latest(self: *Service, io: Io) ?Latest {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const value = self.found orelse return null;
        return .{ .found = value, .generation = self.generation };
    }

    fn run(self: *Service, io: Io) void {
        const config = self.config orelse return;
        while (true) {
            const delay_ms = self.round(io, config) catch |err| {
                if (err == error.Canceled) return;
                self.record_failure(io, err);
                return;
            };
            io.sleep(.fromMilliseconds(delay_ms), .awake) catch return;
        }
    }

    fn round(self: *Service, io: Io, config: ServiceConfig) !u32 {
        const now_ms = Io.Clock.awake.now(io).toMilliseconds();
        const result = discover(io, .{
            .server = config.server,
            .external = config.external,
            .config = config.config,
            .private_torrent = false,
            .timeout_ms = config.timeout_ms,
            .deadline_ms = now_ms +| round_timeout_ms_max,
        }, &self.workspace) catch |err| {
            if (err == error.Canceled) return err;
            self.record_failure(io, err);
            return config.retry_interval_ms;
        };
        const value = result orelse {
            self.record_failure(io, error.LocalTrackerNotFound);
            return config.retry_interval_ms;
        };
        self.record_found(io, value);
        return config.found_interval_ms;
    }

    fn record_found(self: *Service, io: Io, value: Found) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.rounds +|= 1;
        self.failure = null;
        if (self.found) |previous| if (std.mem.eql(u8, previous.url(), value.url())) return;
        self.found = value;
        self.generation +%= 1;
        if (self.generation == 0) self.generation = 1;
    }

    fn record_failure(self: *Service, io: Io, failure: anyerror) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.rounds +|= 1;
        self.failure = failure;
    }
};

fn wildcard(address: Io.net.IpAddress) Io.net.IpAddress {
    return switch (address) {
        .ip4 => .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
        .ip6 => .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } },
    };
}

const FakeDns = struct {
    socket: Io.net.Socket,
    srv_domain: []const u8,
    answered: u32 = 0,

    fn serve(self: *FakeDns, io: Io, queries: usize) anyerror!void {
        for (0..queries) |_| {
            var bytes: [512]u8 = undefined;
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
            });
            var reply: [512]u8 = undefined;
            const length = try self.respond(message.data, &reply);
            self.answered += 1;
            try self.socket.sendTimeout(io, &message.from, reply[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }

    fn respond(self: *FakeDns, request: []const u8, reply: []u8) !usize {
        const question = try dns_srv.read_question(request, 12, .any);
        @memcpy(reply[0..question.end], request[0..question.end]);
        dns_srv.put_u16(reply[2..4], 0x8180);
        @memset(reply[6..12], 0);
        var length = question.end;
        const name = question.name.slice();
        if (question.kind == dns_srv.ptr_type) {
            length = append_record(reply, length, dns_srv.ptr_type, "\x04host\x03isp\x04test\x00");
        } else if (question.kind == dns_srv.srv_type and std.mem.eql(u8, name, self.srv_domain)) {
            const data = "\x00\x01\x00\x01\x1a\xe1\x07tracker\x03isp\x04test\x00";
            length = append_record(reply, length, dns_srv.srv_type, data);
        } else {
            dns_srv.put_u16(reply[2..4], 0x8183);
            return length;
        }
        dns_srv.put_u16(reply[6..8], 1);
        return length;
    }

    fn append_record(reply: []u8, start: usize, kind: u16, data: []const u8) usize {
        var cursor = start;
        dns_srv.put_u16(reply[cursor..][0..2], 0xc00c);
        dns_srv.put_u16(reply[cursor + 2 ..][0..2], kind);
        dns_srv.put_u16(reply[cursor + 4 ..][0..2], dns_srv.class_in);
        std.mem.writeInt(u32, reply[cursor + 6 ..][0..4], 60, .big);
        dns_srv.put_u16(reply[cursor + 10 ..][0..2], @intCast(data.len));
        cursor += 12;
        @memcpy(reply[cursor..][0..data.len], data);
        return cursor + data.len;
    }
};

test "local tracker: BEP 22 PTR then iterative SRV finds the ISP tracker URL" {
    const io = testing_io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server: FakeDns = .{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .srv_domain = "_bittorrent-tracker._tcp.isp.test",
    };
    defer server.socket.close(io);
    var future = try io.concurrent(FakeDns.serve, .{ &server, io, 3 });
    defer _ = future.cancel(io) catch {};
    var workspace: Workspace = .{};
    const result = (try discover(io, .{
        .server = server.socket.address,
        .external = .{ .ip4 = .{ .bytes = .{ 69, 107, 0, 14 }, .port = 0 } },
        .config = .{ .enabled = true },
        .private_torrent = false,
        .timeout_ms = 1000,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 3000,
    }, &workspace)).?;
    try future.await(io);
    try std.testing.expectEqualStrings("http://tracker.isp.test:6881/announce", result.url());
    try std.testing.expectEqual(@as(u32, 3), server.answered);
}

test "local tracker: service publishes one discovered tracker per generation and stops" {
    const io = testing_io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server: FakeDns = .{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .srv_domain = "_bittorrent-tracker._tcp.isp.test",
    };
    defer server.socket.close(io);
    var future = try io.concurrent(FakeDns.serve, .{ &server, io, 3 });
    defer _ = future.cancel(io) catch {};
    var service: Service = .{};
    defer service.stop(io);
    try std.testing.expectError(error.LocalDiscoveryAddressNotExternal, service.start(io, .{
        .server = server.socket.address,
        .external = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 0 } },
    }));
    try service.start(io, .{
        .server = server.socket.address,
        .external = .{ .ip4 = .{ .bytes = .{ 69, 107, 0, 14 }, .port = 0 } },
        .timeout_ms = 1000,
    });
    try future.await(io);
    var latest: ?Latest = null;
    for (0..500) |_| {
        latest = service.latest(io);
        if (latest != null) break;
        try io.sleep(.fromMilliseconds(4), .awake);
    }
    const expected = "http://tracker.isp.test:6881/announce";
    try std.testing.expectEqualStrings(expected, latest.?.found.url());
    try std.testing.expectEqual(@as(u32, 1), latest.?.generation);
    service.stop(io);
    try std.testing.expect(!service.running());
}

test "local tracker: private torrents disabled config and private addresses never query" {
    const io = testing_io;
    var workspace: Workspace = .{};
    const base: Options = .{
        .server = .{ .ip4 = .loopback(53) },
        .external = .{ .ip4 = .{ .bytes = .{ 69, 107, 0, 14 }, .port = 0 } },
        .config = .{ .enabled = true },
        .private_torrent = true,
        .deadline_ms = std.math.maxInt(i64),
    };
    try std.testing.expectError(error.LocalDiscoveryDisabled, discover(io, base, &workspace));
    var disabled = base;
    disabled.private_torrent = false;
    disabled.config.enabled = false;
    try std.testing.expectError(error.LocalDiscoveryDisabled, discover(io, disabled, &workspace));
    var internal = base;
    internal.private_torrent = false;
    internal.external = .{ .ip4 = .{ .bytes = .{ 192, 168, 1, 2 }, .port = 0 } };
    try std.testing.expectError(
        error.LocalDiscoveryAddressNotExternal,
        discover(io, internal, &workspace),
    );
    const bep25 = try found(try dns.Name.init("bittorrent-tracker.isp.test"), 80);
    const expected = "http://bittorrent-tracker.isp.test:80/announce";
    try std.testing.expectEqualStrings(expected, bep25.url());
    try std.testing.expectError(error.InvalidPort, found(bep25.host, 0));
}
