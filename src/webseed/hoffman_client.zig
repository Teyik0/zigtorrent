const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const hoffman = @import("hoffman.zig");
const client = @import("client.zig");
const tls = @import("../tls/client.zig");
const chain = @import("../crypto/chain.zig");
const trust = @import("../crypto/trust_bundle.zig");
const proxy_route = @import("../net/proxy/route.zig");

pub const retry_body_bytes_max = 64;

pub const Workspace = struct {
    url: [hoffman.url_bytes_max]u8 = undefined,
    request: [hoffman.url_bytes_max + 512]u8 = undefined,
    header: [hoffman.header_bytes_max]u8 = undefined,
    incoming: [4096]u8 = undefined,
};

pub const Buffers = struct {
    workspace: *Workspace,
    tls: *tls.Workspace,
};

pub const Options = struct {
    address: Io.net.IpAddress,
    route: client.Route = .direct,
    proxy_options: ?client.proxy.DialOptions = null,
    proxy: ?proxy_route.Config = null,
    deadline: Io.Clock.Timestamp,
    tls_root_der: []const u8 = &.{},
    local_network_allowed: bool = false,
};

pub const Outcome = union(enum) {
    complete: u64,
    retry_after_sec: u32,
    failure_status: u16,
};

pub const Connection = union(enum) {
    plain: Plain,
    secure: tls.Connection,

    const Plain = struct { io: Io, stream: Io.net.Stream, timeout: Io.Timeout };

    pub fn read(self: *Connection, output: []u8) !usize {
        switch (self.*) {
            .secure => |*connection| return connection.read(output),
            .plain => |plain| {
                var slices = [_][]u8{output};
                const result = try plain.io.operateTimeout(.{ .net_read = .{
                    .socket_handle = plain.stream.socket.handle,
                    .data = &slices,
                } }, plain.timeout);
                return (try result.net_read).data_len;
            },
        }
    }

    pub fn write_all(self: *Connection, bytes: []const u8) !void {
        switch (self.*) {
            .secure => |*connection| try connection.write(bytes),
            .plain => |plain| {
                var offset: usize = 0;
                while (offset < bytes.len) {
                    const result = try plain.io.operateTimeout(.{ .net_write = .{
                        .socket_handle = plain.stream.socket.handle,
                        .data = &.{bytes[offset..]},
                    } }, plain.timeout);
                    const count = try result.net_write;
                    if (count == 0) return error.EndOfStream;
                    offset += count;
                }
            },
        }
    }

    pub fn close(self: *Connection) void {
        switch (self.*) {
            .secure => |*connection| connection.close(),
            .plain => |plain| plain.stream.close(plain.io),
        }
    }
};

pub fn encode_request(base: client.url.Http, target: []const u8, output: []u8) ![]const u8 {
    try base.validate();
    const slash = if (std.mem.startsWith(u8, target, "/")) "" else "/";
    return std.fmt.bufPrint(output, "GET {s}{s} HTTP/1.1\r\nHost: {s}\r\n" ++
        "Accept-Encoding: identity\r\nConnection: close\r\n\r\n", .{
        slash, target, base.authority,
    }) catch error.BufferTooSmall;
}

fn request_target(base: client.url.Http, encoded: []const u8) ![]const u8 {
    const scheme_bytes: usize = if (base.secure) "https://".len else "http://".len;
    const prefix_bytes = scheme_bytes + base.authority.len;
    if (encoded.len < prefix_bytes) return error.InvalidUrl;
    const target = encoded[prefix_bytes..];
    for (target) |byte| {
        if (byte <= 32 or byte >= 127 or byte == '#' or byte == '\\') return error.InvalidUrl;
    }
    return target;
}

pub fn fetch(
    io: Io,
    options: Options,
    request: hoffman.Request,
    buffers: Buffers,
    sink: anytype,
) !Outcome {
    const workspace = buffers.workspace;
    const expected_bytes = try hoffman.expected_bytes(request);
    try io.checkCancel();
    try validate_options(io, options);
    const url = try client.url.parse(request.base_url);
    if (options.address.getPort() != url.port) return error.InvalidAddress;
    const encoded = try hoffman.encode_url(request, &workspace.url);
    const message = try encode_request(url, try request_target(url, encoded), &workspace.request);
    var connection = try open(io, options, url, buffers.tls);
    defer connection.close();
    try connection.write_all(message);
    const head = try read_head(&connection, workspace);
    const buffered = workspace.header[head.header_bytes..head.filled_bytes];
    return switch (head.status) {
        200 => .{ .complete = try stream_body(&connection, .{
            .expected_bytes = expected_bytes,
            .content_length_bytes = head.content_length_bytes,
            .buffered = buffered,
            .incoming = &workspace.incoming,
        }, sink) },
        503 => .{ .retry_after_sec = try read_retry(&connection, head, workspace) },
        else => .{ .failure_status = head.status },
    };
}

fn validate_options(io: Io, options: Options) !void {
    try client.validate_route(options.route);
    if (options.proxy_options != null) return error.ProxyTransportUnavailable;
    if (options.proxy) |config| {
        if (options.route != .direct) return error.SourceRouteDenied;
        switch (config.route(.webseed_http)) {
            .direct, .tunnel => {},
            .deny, .udp_relay => return error.SourceRouteDenied,
        }
    }
    if (options.deadline.clock != .awake) return error.InvalidDeadline;
    const now = Io.Clock.awake.now(io).nanoseconds;
    if (options.deadline.raw.nanoseconds <= now) return error.Timeout;
    if (options.deadline.raw.nanoseconds - now > 60000 * std.time.ns_per_ms)
        return error.InvalidDeadline;
}

pub fn open(
    io: Io,
    options: Options,
    url: client.url.Http,
    workspace: *tls.Workspace,
) !Connection {
    const timeout: Io.Timeout = .{ .deadline = options.deadline };
    if (!url.secure) return .{ .plain = .{
        .io = io,
        .stream = try connect_stream(io, options, url, timeout),
        .timeout = timeout,
    } };
    if (options.tls_root_der.len == 0) return error.TlsTrustRequired;
    var spans: [chain.roots_max]chain.Span = undefined;
    const roots = try trust.parse(options.tls_root_der, &spans);
    const secure: tls.Options = .{
        .address = options.address,
        .hostname = url.host,
        .roots = roots,
        .timeout = timeout,
    };
    const stream = try connect_stream(io, options, url, timeout);
    return .{ .secure = try tls.Connection.adopt_stream(io, stream, secure, workspace) };
}

fn connect_stream(
    io: Io,
    options: Options,
    url: client.url.Http,
    timeout: Io.Timeout,
) !Io.net.Stream {
    return @import("dial.zig").connect(io, .{
        .config = options.proxy,
        .address = options.address,
        .host = url.host,
        .timeout = timeout,
        .local_network_allowed = options.local_network_allowed,
    });
}

pub const Head = struct {
    status: u16,
    content_length_bytes: ?u64,
    header_bytes: usize,
    filled_bytes: usize,
};

pub fn read_head(connection: *Connection, workspace: *Workspace) !Head {
    var filled: usize = 0;
    while (true) {
        if (filled == workspace.header.len) return error.HeaderTooLarge;
        const count = try connection.read(workspace.header[filled..]);
        if (count == 0) return error.TruncatedHeader;
        filled += count;
        const head = hoffman.parse_head(workspace.header[0..filled]) catch |err| {
            if (err == error.TruncatedHeader) continue;
            return err;
        };
        return .{
            .status = head.status,
            .content_length_bytes = head.content_length_bytes,
            .header_bytes = head.header_bytes,
            .filled_bytes = filled,
        };
    }
}

const Body = struct {
    expected_bytes: u64,
    content_length_bytes: ?u64,
    buffered: []const u8,
    incoming: []u8,
};

fn stream_body(connection: *Connection, body: Body, sink: anytype) !u64 {
    if (body.content_length_bytes) |length| {
        if (length != body.expected_bytes) return error.InvalidLength;
    }
    var received_bytes: u64 = 0;
    var chunk = body.buffered;
    while (true) {
        if (chunk.len > body.expected_bytes - received_bytes) return error.InvalidLength;
        if (chunk.len != 0) try sink.write(chunk);
        received_bytes += chunk.len;
        if (received_bytes == body.expected_bytes and body.content_length_bytes != null) break;
        const count = try connection.read(body.incoming);
        if (count == 0) break;
        chunk = body.incoming[0..count];
    }
    if (received_bytes != body.expected_bytes) return error.TruncatedBody;
    return received_bytes;
}

fn read_retry(connection: *Connection, head: Head, workspace: *Workspace) !u32 {
    var body: [retry_body_bytes_max]u8 = undefined;
    const buffered = workspace.header[head.header_bytes..head.filled_bytes];
    if (buffered.len > body.len) return error.ExcessBody;
    @memcpy(body[0..buffered.len], buffered);
    var filled = buffered.len;
    const limit = head.content_length_bytes orelse body.len;
    if (limit > body.len) return error.ExcessBody;
    while (filled < limit) {
        const count = try connection.read(body[filled..]);
        if (count == 0) break;
        filled += count;
    }
    if (filled > limit) return error.ExcessBody;
    if (head.content_length_bytes != null and filled != limit) return error.TruncatedBody;
    return hoffman.parse_retry(body[0..filled]);
}

const TestServer = struct {
    io: Io,
    listener: *Io.net.Server,
    responses: []const []const u8,
    targets: [4][256]u8 = undefined,
    target_lengths: [4]usize = @splat(0),

    fn run(self: *TestServer) !void {
        for (self.responses, 0..) |response, index| {
            const stream = try self.listener.accept(self.io);
            defer stream.close(self.io);
            var input: [4096]u8 = undefined;
            var reader = stream.reader(self.io, &input);
            const line = try reader.interface.takeDelimiterInclusive('\n');
            const length = @min(line.len, self.targets[index].len);
            @memcpy(self.targets[index][0..length], line[0..length]);
            self.target_lengths[index] = length;
            while (true) {
                const header = try reader.interface.takeDelimiterInclusive('\n');
                if (std.mem.eql(u8, header, "\r\n")) break;
            }
            var output: [512]u8 = undefined;
            var writer = stream.writer(self.io, &output);
            try writer.interface.writeAll(response);
            try writer.interface.flush();
        }
    }

    fn target(self: *const TestServer, index: usize) []const u8 {
        return self.targets[index][0..self.target_lengths[index]];
    }
};

const TestSink = struct {
    bytes: [16]u8 = undefined,
    length: usize = 0,

    pub fn write(self: *TestSink, bytes: []const u8) !void {
        if (bytes.len > self.bytes.len - self.length) return error.BufferTooSmall;
        @memcpy(self.bytes[self.length..][0..bytes.len], bytes);
        self.length += bytes.len;
    }
};

test "hoffman client: loopback seed serves whole pieces 503 retries and wrong lengths" {
    const io = testing_io;
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    const responses = [_][]const u8{
        "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nabcd",
        "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 2\r\n\r\n45",
        "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabc",
        "HTTP/1.0 200 OK\r\n\r\nabcde",
    };
    var server: TestServer = .{ .io = io, .listener = &listener, .responses = &responses };
    var future = try io.concurrent(TestServer.run, .{&server});
    defer future.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const port = listener.socket.address.getPort();
    const base = try std.fmt.bufPrint(&url_bytes, "http://127.0.0.1:{d}/seed", .{port});
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const tls_workspace = try std.testing.allocator.create(tls.Workspace);
    defer std.testing.allocator.destroy(tls_workspace);
    const buffers: Buffers = .{ .workspace = workspace, .tls = tls_workspace };
    const finish = Io.Clock.awake.now(io).nanoseconds + 5000 * std.time.ns_per_ms;
    const options: Options = .{
        .address = listener.socket.address,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
        .local_network_allowed = true,
    };
    const request: hoffman.Request = .{
        .base_url = base,
        .info_hash = @splat('a'),
        .piece_index = 3,
        .piece_length_bytes = 4,
    };
    var sink: TestSink = .{};
    const complete = try fetch(io, options, request, buffers, &sink);
    try std.testing.expectEqual(@as(u64, 4), complete.complete);
    try std.testing.expectEqualStrings("abcd", sink.bytes[0..sink.length]);
    const busy = try fetch(io, options, request, buffers, &sink);
    try std.testing.expectEqual(@as(u32, 45), busy.retry_after_sec);
    try std.testing.expectError(error.InvalidLength, fetch(io, options, request, buffers, &sink));
    try std.testing.expectError(error.InvalidLength, fetch(io, options, request, buffers, &sink));
    try future.await(io);
    try std.testing.expectEqualStrings(
        "GET /seed?info_hash=aaaaaaaaaaaaaaaaaaaa&piece=3 HTTP/1.1\r\n",
        server.target(0),
    );
}

test "hoffman client: invalid deadlines routes and ports fail before connecting" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const request: hoffman.Request = .{
        .base_url = "http://127.0.0.1:9/seed",
        .info_hash = @splat(0),
        .piece_index = 0,
        .piece_length_bytes = 4,
    };
    var sink: TestSink = .{};
    const later = Io.Clock.awake.now(io).nanoseconds + 1000 * std.time.ns_per_ms;
    var options: Options = .{
        .address = .{ .ip4 = .loopback(10) },
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(later) },
    };
    const buffers: Buffers = .{ .workspace = workspace, .tls = undefined };
    try std.testing.expectError(error.InvalidAddress, fetch(io, options, request, buffers, &sink));
    options.route = .deny;
    const denied = fetch(io, options, request, buffers, &sink);
    try std.testing.expectError(error.SourceRouteDenied, denied);
    options.route = .direct;
    options.deadline.raw = .fromNanoseconds(0);
    try std.testing.expectError(error.Timeout, fetch(io, options, request, buffers, &sink));
}

test "hoffman client: configured socks5 proxy tunnels the seed request and denial stays offline" {
    const io = testing_io;
    const test_relay = @import("../net/proxy/test_relay.zig");
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    const responses = [_][]const u8{"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nwxyz"};
    var server: TestServer = .{ .io = io, .listener = &listener, .responses = &responses };
    var future = try io.concurrent(TestServer.run, .{&server});
    defer future.cancel(io) catch {};
    var relay = try test_relay.Relay.init(io, .socks5);
    defer relay.deinit(io);
    var relay_task = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer relay_task.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const port = listener.socket.address.getPort();
    const base = try std.fmt.bufPrint(&url_bytes, "http://127.0.0.1:{d}/seed", .{port});
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const buffers: Buffers = .{ .workspace = workspace, .tls = undefined };
    const finish = Io.Clock.awake.now(io).nanoseconds + 5000 * std.time.ns_per_ms;
    var options: Options = .{
        .address = listener.socket.address,
        .proxy = .{ .address = relay.address(), .policy = .{ .kind = .socks5 } },
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
        .local_network_allowed = true,
    };
    const request: hoffman.Request = .{
        .base_url = base,
        .info_hash = @splat('b'),
        .piece_index = 1,
        .piece_length_bytes = 4,
    };
    var sink: TestSink = .{};
    const complete = try fetch(io, options, request, buffers, &sink);
    try std.testing.expectEqual(@as(u64, 4), complete.complete);
    try std.testing.expectEqualStrings("wxyz", sink.bytes[0..sink.length]);
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
    try std.testing.expect(relay.target.?.eql(&listener.socket.address));
    options.proxy.?.policy.webseeds = false;
    const denied = fetch(io, options, request, buffers, &sink);
    try std.testing.expectError(error.SourceRouteDenied, denied);
    options.proxy.?.policy.webseeds = true;
    options.route = .tunnel;
    const mixed = fetch(io, options, request, buffers, &sink);
    try std.testing.expectError(error.ProxyTransportUnavailable, mixed);
    try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
}
