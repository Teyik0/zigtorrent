const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const exact_source = @import("exact_source.zig");
const magnet = @import("../torrent/magnet.zig");
const metainfo = @import("../torrent/metainfo.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const bencode = @import("../bencode.zig");
const proxy_route = @import("../net/proxy/route.zig");
const test_relay = @import("../net/proxy/test_relay.zig");

pub const TorrentServer = struct {
    io: Io,
    listener: *Io.net.Server,
    body: []const u8,
    status: []const u8 = "200 OK",
    requests: std.atomic.Value(u32) = .init(0),
    request_line: [256]u8 = undefined,
    request_line_len: usize = 0,

    pub fn run(self: *TorrentServer) !void {
        while (true) {
            const stream = try self.listener.accept(self.io);
            defer stream.close(self.io);
            self.serve(stream) catch {};
        }
    }

    fn serve(self: *TorrentServer, stream: Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(self.io, &input);
        const line = try reader.interface.takeDelimiterInclusive('\n');
        self.request_line_len = @min(line.len, self.request_line.len);
        @memcpy(self.request_line[0..self.request_line_len], line[0..self.request_line_len]);
        while (true) {
            const header = try reader.interface.takeDelimiterInclusive('\n');
            if (std.mem.eql(u8, header, "\r\n")) break;
        }
        _ = self.requests.fetchAdd(1, .acq_rel);
        var output: [512]u8 = undefined;
        var writer = stream.writer(self.io, &output);
        try writer.interface.print("HTTP/1.1 {s}\r\nContent-Length: {d}\r\n" ++
            "Connection: close\r\n\r\n", .{ self.status, self.body.len });
        try writer.interface.writeAll(self.body);
        try writer.interface.flush();
    }

    pub fn requested_line(self: *const TorrentServer) []const u8 {
        return self.request_line[0..self.request_line_len];
    }
};

const info_prefix = "d6:lengthi3e4:name1:f12:piece lengthi16384e6:pieces20:";

pub fn torrent_bytes(output: []u8, url_list: ?[]const u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    var sha1: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &sha1, .{});
    try writer.writeAll("d4:info" ++ info_prefix);
    try writer.writeAll(&sha1);
    try writer.writeByte('e');
    if (url_list) |url| try writer.print("8:url-list{d}:{s}", .{ url.len, url });
    try writer.writeByte('e');
    return output[0..writer.end];
}

pub fn info_hash(torrent: []const u8) [20]u8 {
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(torrent[7..][0 .. info_prefix.len + 21], &hash, .{});
    return hash;
}

const Fixture = struct {
    nodes: [64]bencode.Node = undefined,
    files: [2]metainfo.File = undefined,
    paths: [4]bencode.Span = undefined,
    workspace: exact_source.Workspace = .{},
    output: [256]u8 = undefined,

    fn expected(self: *Fixture, hash: [20]u8) exact_source.Expected {
        return .{ .info_hash = hash, .buffers = .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        } };
    }

    fn adopt(self: *Fixture, url: []const u8, hash: [20]u8, proxy: ?proxy_route.Config) !void {
        const io = testing_io;
        const torrent = try exact_source.adopt(io, .{
            .url = url,
            .proxy = proxy,
            .deadline = @import("dial.zig").deadline_after(io, 3000),
            .local_network_allowed = true,
        }, self.expected(hash), &self.workspace, &self.output);
        try std.testing.expectEqualSlices(u8, &hash, &torrent.info_hash);
        try std.testing.expectEqual(@as(u64, 3), torrent.length_bytes);
    }
};

fn serve(body: []const u8) !struct { listener: Io.net.Server, server: TorrentServer } {
    const listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(testing_io, .{});
    return .{ .listener = listener, .server = .{
        .io = testing_io,
        .listener = undefined,
        .body = body,
    } };
}

test "exact source: direct fetch verifies the info hash and bounds the payload" {
    const io = testing_io;
    var source: [256]u8 = undefined;
    const body = try torrent_bytes(&source, null);
    var served = try serve(body);
    defer served.listener.deinit(io);
    served.server.listener = &served.listener;
    var future = try io.concurrent(TorrentServer.run, .{&served.server});
    defer future.cancel(io) catch {};
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    var url: [96]u8 = undefined;
    const port = served.listener.socket.address.getPort();
    const text = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/t.torrent?k=1", .{port});
    try fixture.adopt(text, info_hash(body), null);
    const line = served.server.requested_line();
    try std.testing.expectEqualStrings("GET /t.torrent?k=1 HTTP/1.1\r\n", line);
    try std.testing.expectError(error.InfoHashMismatch, fixture.adopt(text, @splat(1), null));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.output, 0));
    const small = try exact_source.fetch(io, .{
        .url = text,
        .deadline = @import("dial.zig").deadline_after(io, 3000),
        .local_network_allowed = true,
    }, &fixture.workspace, fixture.output[0..body.len]);
    try std.testing.expectEqual(body.len, small.len);
    try std.testing.expectError(error.MetadataTooLarge, exact_source.fetch(io, .{
        .url = text,
        .deadline = @import("dial.zig").deadline_after(io, 3000),
        .local_network_allowed = true,
    }, &fixture.workspace, fixture.output[0 .. body.len - 1]));
    try std.testing.expectError(error.SsrfRejected, exact_source.fetch(io, .{
        .url = text,
        .deadline = @import("dial.zig").deadline_after(io, 3000),
    }, &fixture.workspace, fixture.output[0..body.len]));
    served.server.status = "302 Found";
    try std.testing.expectError(error.RedirectRejected, fixture.adopt(text, info_hash(body), null));
}

test "exact source: proxies resolve hostnames remotely and deny without dialing" {
    const io = testing_io;
    var source: [256]u8 = undefined;
    const body = try torrent_bytes(&source, null);
    var served = try serve(body);
    defer served.listener.deinit(io);
    served.server.listener = &served.listener;
    var future = try io.concurrent(TorrentServer.run, .{&served.server});
    defer future.cancel(io) catch {};
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    var url: [96]u8 = undefined;
    const port = served.listener.socket.address.getPort();
    const text = try std.fmt.bufPrint(&url, "http://localhost:{d}/t.torrent", .{port});
    for ([_]test_relay.Kind{ .socks5, .http_connect }) |kind| {
        var relay = try test_relay.Relay.init(io, kind);
        defer relay.deinit(io);
        relay.tunnels_max = 1;
        var relaying = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
        errdefer _ = relaying.cancel(io) catch {};
        try fixture.adopt(text, info_hash(body), .{
            .address = relay.address(),
            .policy = .{ .kind = if (kind == .socks5) .socks5 else .http_connect },
        });
        try std.testing.expectEqualStrings("localhost", relay.requested_hostname());
        try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
        try relaying.await(io);
    }
    const before = served.server.requests.load(.acquire);
    try std.testing.expectError(error.SourceRouteDenied, fixture.adopt(text, info_hash(body), .{
        .address = .{ .ip4 = .loopback(1) },
        .policy = .{ .kind = .socks5, .webseeds = false },
    }));
    var closed = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    const closed_address = closed.socket.address;
    closed.deinit(io);
    if (fixture.adopt(text, info_hash(body), .{
        .address = closed_address,
        .policy = .{ .kind = .socks5 },
    })) |_| return error.TestUnexpectedResult else |_| {}
    try std.testing.expectEqual(before, served.server.requests.load(.acquire));
}

const metainfo_v2 = @import("../torrent/metainfo_v2.zig");

pub const V2Source = struct { bytes: []const u8, info: []const u8 };

pub fn torrent_bytes_v2(output: []u8, hybrid: bool) !V2Source {
    var writer: Io.Writer = .fixed(output);
    var sha1: [20]u8 = undefined;
    var sha256: [32]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &sha1, .{});
    std.crypto.hash.sha2.Sha256.hash("abc", &sha256, .{});
    try writer.writeAll("d4:infod9:file treed1:fd0:d6:lengthi3e11:pieces root32:");
    try writer.writeAll(&sha256);
    try writer.writeAll("eee");
    if (hybrid) try writer.writeAll("6:lengthi3e");
    try writer.writeAll("12:meta versioni2e4:name1:f12:piece lengthi16384e");
    if (hybrid) {
        try writer.writeAll("6:pieces20:");
        try writer.writeAll(&sha1);
    }
    try writer.writeByte('e');
    const info_end = writer.end;
    try writer.writeAll("12:piece layersdee");
    return .{ .bytes = output[0..writer.end], .info = output[7..info_end] };
}

const FixtureV2 = struct {
    nodes: [64]bencode.Node = undefined,
    files: [2]metainfo_v2.File = undefined,
    paths: [4]bencode.Span = undefined,
    workspace: exact_source.Workspace = .{},
    output: [512]u8 = undefined,

    fn adopt(self: *FixtureV2, url: []const u8, hashes: Hashes) !metainfo_v2.Torrent {
        const io = testing_io;
        return exact_source.adopt_v2(io, .{
            .url = url,
            .deadline = @import("dial.zig").deadline_after(io, 3000),
            .local_network_allowed = true,
        }, .{
            .info_hash = hashes.v2,
            .info_hash_v1 = hashes.v1,
            .buffers = .{
                .nodes = &self.nodes,
                .files = &self.files,
                .path_components = &self.paths,
            },
        }, &self.workspace, &self.output);
    }
};

const Hashes = struct { v2: [32]u8, v1: ?[20]u8 = null };

fn hashes_of(info: []const u8, hybrid: bool) Hashes {
    var result: Hashes = .{ .v2 = undefined };
    std.crypto.hash.sha2.Sha256.hash(info, &result.v2, .{});
    if (!hybrid) return result;
    var v1: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &v1, .{});
    result.v1 = v1;
    return result;
}

fn expect_v2_adoption(hybrid: bool) !void {
    const io = testing_io;
    var source: [512]u8 = undefined;
    const body = try torrent_bytes_v2(&source, hybrid);
    var served = try serve(body.bytes);
    defer served.listener.deinit(io);
    served.server.listener = &served.listener;
    var future = try io.concurrent(TorrentServer.run, .{&served.server});
    defer future.cancel(io) catch {};
    const fixture = try std.testing.allocator.create(FixtureV2);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{};
    var url: [96]u8 = undefined;
    const port = served.listener.socket.address.getPort();
    const text = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/v2.torrent", .{port});
    const hashes = hashes_of(body.info, hybrid);
    const torrent = try fixture.adopt(text, hashes);
    try std.testing.expectEqualSlices(u8, &hashes.v2, &torrent.info_hash);
    try std.testing.expectEqual(hybrid, torrent.hybrid != null);
    var wrong_v2 = hashes;
    wrong_v2.v2[0] ^= 1;
    try std.testing.expectError(error.InfoHashMismatch, fixture.adopt(text, wrong_v2));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.output, 0));
    var wrong_v1 = hashes;
    wrong_v1.v1 = @splat(7);
    try std.testing.expectError(error.InfoHashMismatch, fixture.adopt(text, wrong_v1));
}

test "exact source: v2 and hybrid torrents verify against the v2 and the v1 info hash" {
    try expect_v2_adoption(false);
    try expect_v2_adoption(true);
}

test "exact source: v1-only payloads cannot satisfy a v2 expectation" {
    const io = testing_io;
    var source: [256]u8 = undefined;
    const body = try torrent_bytes(&source, null);
    var served = try serve(body);
    defer served.listener.deinit(io);
    served.server.listener = &served.listener;
    var future = try io.concurrent(TorrentServer.run, .{&served.server});
    defer future.cancel(io) catch {};
    const fixture = try std.testing.allocator.create(FixtureV2);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{};
    var url: [96]u8 = undefined;
    const port = served.listener.socket.address.getPort();
    const text = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/v1.torrent", .{port});
    if (fixture.adopt(text, .{ .v2 = @splat(3) })) |_| return error.TestUnexpectedResult else |_| {}
    try std.testing.expect(std.mem.allEqual(u8, &fixture.output, 0));
}

fn looked_up(io: Io, link: magnet.Magnet, fixture: *Fixture) !void {
    const found = exact_source.first(io, link, .{
        .timeout_ms = 10000,
        .local_network_allowed = true,
    }, fixture.expected(@splat(1)), .{
        .workspace = &fixture.workspace,
        .output = &fixture.output,
    });
    try std.testing.expect(found == null);
    try io.checkCancel();
}

test "exact source: a cancel during the lookup reaches the caller" {
    const io = testing_io;
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    var text: [160]u8 = undefined;
    const port = listener.socket.address.getPort();
    const source = try std.fmt.bufPrint(&text, "magnet:?xt=urn:btih:{s}&xs=http://127.0.0.1:{d}/t", .{
        &@as([40]u8, @splat('1')), port,
    });
    var parameters: [4]magnet.Parameter = undefined;
    var decoded: [160]u8 = undefined;
    const link = try magnet.parse(source, .{ .parameters = &parameters, .decoded = &decoded });
    var future = try io.concurrent(looked_up, .{ io, link, fixture });
    defer future.cancel(io) catch {};
    const silent = try tcp_deadline.accept(io, &listener, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
    });
    defer silent.close(io);
    try std.testing.expectError(error.Canceled, future.cancel(io));
}
