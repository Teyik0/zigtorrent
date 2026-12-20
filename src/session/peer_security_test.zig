const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const seed = @import("seed.zig");
const swarm = @import("swarm.zig");
const tcp = @import("../net/tcp.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const bencode = @import("../bencode.zig");
const files_module = @import("../storage/files.zig");
const monitor_module = @import("seed_monitor.zig");
const stream_module = @import("stream.zig");
const progress_module = @import("progress.zig");
const mse = @import("../net/mse/root.zig");
const proxy = @import("../net/proxy/root.zig");
const test_relay = @import("../net/proxy/test_relay.zig");

const piece_length_bytes = 16384;
const payload_bytes_len = 2 * piece_length_bytes + 7000;
const forced: mse.policy.Settings = .{
    .out_policy = .forced,
    .in_policy = .forced,
    .allowed_level = .rc4,
};

fn test_payload() [payload_bytes_len]u8 {
    var bytes: [payload_bytes_len]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @truncate(index *% 131 +% 17);
    return bytes;
}

const SeedFixture = struct {
    const ServeResult = @typeInfo(@TypeOf(seed.serve_with_workspace)).@"fn".return_type.?;
    workspace: *seed.Workspace = undefined,
    temporary: std.testing.TmpDir = undefined,
    source: [512]u8 = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,
    path: [files_module.path_bytes_max]u8 = undefined,
    monitor: monitor_module.Monitor = .{},
    live: stream_module.Live = .{},
    progress: progress_module.Progress = .{},
    task: ?Io.Future(ServeResult) = null,

    fn start(self: *SeedFixture, encryption: mse.policy.Settings) !torrent_module.Torrent {
        const io = testing_io;
        self.workspace = try std.testing.allocator.create(seed.Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        const payload = test_payload();
        const torrent = try self.parse(&payload);
        const file = try self.temporary.dir.createFile(io, "source", .{});
        defer file.close(io);
        try file.writeStreamingAll(io, &payload);
        var parent: [files_module.path_bytes_max]u8 = undefined;
        const length = try self.temporary.dir.realPath(io, &parent);
        const path = try std.fmt.bufPrint(&self.path, "{s}/source", .{parent[0..length]});
        self.task = try io.concurrent(seed.serve_with_workspace, .{ io, torrent, seed.Options{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = path,
            .persistent = true,
            .connections_limit = 0,
            .peer_timeout_ms = 3000,
            .monitor = &self.monitor,
            .live = &self.live,
            .progress = &self.progress,
            .encryption = encryption,
        }, self.workspace });
        return torrent;
    }

    fn parse(self: *SeedFixture, payload: []const u8) !torrent_module.Torrent {
        var writer: Io.Writer = .fixed(&self.source);
        const pieces = (payload.len + piece_length_bytes - 1) / piece_length_bytes;
        try writer.print("d4:infod6:lengthi{d}e4:name4:data12:piece lengthi{d}e6:pieces{d}:", .{
            payload.len, piece_length_bytes, pieces * 20,
        });
        var offset: usize = 0;
        while (offset < payload.len) : (offset += piece_length_bytes) {
            var hash: [20]u8 = undefined;
            const end = @min(offset + piece_length_bytes, payload.len);
            std.crypto.hash.Sha1.hash(payload[offset..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        return torrent_module.parse(writer.buffered(), .{
            .nodes = self.workspace.begin_startup(),
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn address(self: *SeedFixture) !Io.net.IpAddress {
        const io = testing_io;
        for (0..3000) |_| {
            if (self.monitor.snapshot().bound_address) |bound|
                return .{ .ip4 = .loopback(bound.getPort()) };
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.TestStartTimeout;
    }

    fn deinit(self: *SeedFixture) void {
        if (self.task) |*task| _ = task.cancel(testing_io) catch {};
        self.live.close(testing_io);
        self.temporary.cleanup();
        std.testing.allocator.destroy(self.workspace);
    }
};

const Download = struct {
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    deadline_ms: u32 = 6000,
};

fn swarm_download(
    torrent: torrent_module.Torrent,
    peer: Io.net.IpAddress,
    options: Download,
) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const workspace = try std.testing.allocator.create(swarm.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try swarm.transfer(io, torrent, .{
        .storage = .{ .single = file },
        .peers = &.{peer},
        .peer_id = @splat(0x33),
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + options.deadline_ms,
        .peer_timeout_ms = 3000,
        .encryption = options.encryption,
        .proxy = options.proxy,
    }, workspace);
    try expect_payload(file);
}

fn tcp_download(
    torrent: torrent_module.Torrent,
    peer: Io.net.IpAddress,
    encryption: mse.policy.Settings,
) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const workspace = try std.testing.allocator.create(tcp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try tcp.fetch_with_file(io, torrent, file, .{
        .address = peer,
        .timeout_ms = 5000,
        .peer_id = @splat(0x34),
        .encryption = encryption,
    }, workspace);
    try expect_payload(file);
}

fn expect_payload(file: Io.File) !void {
    var actual: [payload_bytes_len]u8 = undefined;
    const count = try file.readPositionalAll(testing_io, &actual, 0);
    try std.testing.expectEqual(@as(usize, payload_bytes_len), count);
    try std.testing.expectEqualSlices(u8, &test_payload(), &actual);
}

test "peer security: forced RC4 swarm download from a forced seed listener" {
    var fixture: SeedFixture = .{};
    const torrent = try fixture.start(forced);
    defer fixture.deinit();
    try swarm_download(torrent, try fixture.address(), .{ .encryption = forced });
    const uploaded_bytes = fixture.monitor.snapshot().uploaded_bytes;
    try std.testing.expectEqual(@as(u64, payload_bytes_len), uploaded_bytes);
}

test "peer security: forced seed rejects plaintext and accepts an enabled fetch" {
    var fixture: SeedFixture = .{};
    const torrent = try fixture.start(forced);
    defer fixture.deinit();
    const address = try fixture.address();
    try std.testing.expect(std.meta.isError(tcp_download(torrent, address, .{})));
    try tcp_download(torrent, address, .{ .out_policy = .enabled });
}

test "peer security: enabled seed serves plaintext and RC4 preferring downloaders" {
    var fixture: SeedFixture = .{};
    const torrent = try fixture.start(mse.policy.libtorrent_defaults);
    defer fixture.deinit();
    const address = try fixture.address();
    try tcp_download(torrent, address, .{});
    try swarm_download(torrent, address, .{ .encryption = .{
        .out_policy = .enabled,
        .allowed_level = .both,
    } });
}

fn proxied_download(kind: test_relay.Kind, credentials: bool) !void {
    const io = testing_io;
    var fixture: SeedFixture = .{};
    const torrent = try fixture.start(forced);
    defer fixture.deinit();
    const seed_address = try fixture.address();
    var relay = try test_relay.Relay.init(io, kind);
    defer relay.deinit(io);
    if (credentials) {
        relay.username = "user";
        relay.password = "secret";
    }
    var task = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer _ = task.cancel(io) catch {};
    try swarm_download(torrent, seed_address, .{
        .encryption = forced,
        .proxy = .{
            .address = relay.address(),
            .policy = .{ .kind = switch (kind) {
                .socks5 => .socks5,
                .http_connect => .http_connect,
            } },
            .credentials = if (credentials) .{ .username = "user", .password = "secret" } else null,
        },
    });
    try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
    try std.testing.expect(relay.target.?.eql(&seed_address));
}

test "peer security: encrypted swarm download through SOCKS5 with authentication" {
    try proxied_download(.socks5, true);
}

test "peer security: encrypted swarm download through HTTP CONNECT" {
    try proxied_download(.http_connect, false);
}

test "peer security: required proxy failure never falls back to a direct peer connection" {
    const io = testing_io;
    var fixture: SeedFixture = .{};
    const torrent = try fixture.start(.{});
    defer fixture.deinit();
    const seed_address = try fixture.address();
    var closed = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    const dead_proxy = closed.socket.address;
    closed.deinit(io);
    const unreachable_proxy: proxy.Config = .{
        .address = dead_proxy,
        .policy = .{ .kind = .socks5 },
    };
    try std.testing.expect(std.meta.isError(swarm_download(torrent, seed_address, .{
        .proxy = unreachable_proxy,
        .deadline_ms = 1500,
    })));
    var unproxied = unreachable_proxy;
    unproxied.policy.peers = false;
    try std.testing.expect(std.meta.isError(swarm_download(torrent, seed_address, .{
        .proxy = unproxied,
        .deadline_ms = 1500,
    })));
    try io.sleep(.fromMilliseconds(50), .awake);
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.snapshot().connections_accepted);
}

test "peer security: fail-closed proxy policy denies seed incoming peers and side channels" {
    const config: proxy.Config = .{
        .address = .{ .ip4 = .loopback(1080) },
        .policy = .{ .kind = .socks5 },
    };
    const outgoing: @import("seed_server.zig").Connection = .{ .outgoing = config.address };
    var options: seed.Options = .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = "",
        .proxy = config,
    };
    try std.testing.expect(seed.incoming_admitted(options, outgoing));
    options.dht_bootstrap = .{ .ip4 = .loopback(6881) };
    try std.testing.expectError(error.SourceRouteDenied, seed.validate_exposure(options));
    options.dht_bootstrap = null;
    options.announce_trackers = true;
    try std.testing.expectError(error.ProxyTransportUnavailable, seed.validate_exposure(options));
    try std.testing.expect(!proxy.exposure(config).incoming_peers);
}
