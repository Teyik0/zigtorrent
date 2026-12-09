const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
pub const client = @import("client.zig");
pub const catalog = @import("catalog.zig");
pub const table = @import("table.zig");
pub const adapter = @import("adapter.zig");
pub const mapping = @import("mapping.zig");
pub const hoffman = @import("hoffman.zig");
pub const hoffman_client = @import("hoffman_client.zig");
pub const dial = @import("dial.zig");
pub const exact_source = @import("exact_source.zig");
pub const metadata = @import("../torrent/webseed.zig");
const v1 = @import("../torrent/metainfo.zig");
const v2 = @import("../torrent/metainfo_v2.zig");
const piece = @import("../torrent/piece.zig");
const layout = @import("../torrent/v2_layout.zig");
const v2_piece = @import("../storage/v2_piece.zig");
const staging = @import("../storage/piece_stage.zig");
pub const ProxyConfig = @import("../net/proxy/route.zig").Config;

pub const Source = struct {
    url: []const u8,
    provenance: metadata.Provenance,
    disabled: bool = false,
    retry_after_sec: ?u32 = null,
};
pub const Options = struct {
    address: Io.net.IpAddress,
    route: client.Route = .direct,
    proxy_options: ?client.proxy.DialOptions = null,
    proxy: ?ProxyConfig = null,
    deadline: Io.Clock.Timestamp,
    tls_root_der: []const u8 = &.{},
    metadata_authenticated: bool,
    local_network_allowed: bool = false,
};
pub const Workspace = struct {
    http: client.Workspace = .{},
    url: [2048]u8 = undefined,
    block: [16384]u8 = undefined,
    hoffman: hoffman_client.Workspace = .{},
};

pub fn download_v1(
    io: Io,
    torrent: v1.Torrent,
    index: u32,
    source: *Source,
    stage: *staging.Stage,
    options: Options,
    workspace: *Workspace,
) !void {
    try admit(source.*, options);
    try io.checkCancel();
    const info = try piece.info(torrent, index);
    try stage.begin(.{
        .piece_index = index,
        .data_length_bytes = info.length_bytes,
        .sha1 = info.hash,
        .sha1_length_bytes = info.length_bytes,
    });
    const name = try span_bytes(torrent.source, torrent.name);
    const admitted = admitted_options(source.*, options);
    var sink: StageSink = .{
        .stage = stage,
        .block = &workspace.block,
        .deadline_ms = deadline_ms(options),
    };
    const piece_start_bytes = @as(u64, index) * torrent.piece_length_bytes;
    var filled: u32 = 0;
    while (filled < info.length_bytes) {
        const segment = try mapping.locate(
            torrent.files,
            piece_start_bytes + filled,
            info.length_bytes - filled,
        );
        const file = torrent.files[segment.file_index];
        const paths = try file_paths(torrent.path_components, file);
        const target = try mapping.file_url(
            source.url,
            name,
            paths,
            torrent.source,
            torrent.multi_file,
            &workspace.url,
        );
        try fetch(io, target, .{
            .start = segment.offset_bytes,
            .length = segment.length_bytes,
            .total = file.length_bytes,
        }, admitted, workspace, &sink);
        filled += segment.length_bytes;
    }
    try sink.finish();
    try authenticate(stage, source, options);
}

pub fn download_http_seed_v1(
    io: Io,
    torrent: v1.Torrent,
    index: u32,
    source: *Source,
    stage: *staging.Stage,
    options: Options,
    workspace: *Workspace,
) !void {
    try admit(source.*, options);
    try io.checkCancel();
    source.retry_after_sec = null;
    const info = try piece.info(torrent, index);
    try stage.begin(.{
        .piece_index = index,
        .data_length_bytes = info.length_bytes,
        .sha1 = info.hash,
        .sha1_length_bytes = info.length_bytes,
    });
    var sink: StageSink = .{
        .stage = stage,
        .block = &workspace.block,
        .deadline_ms = deadline_ms(options),
    };
    const outcome = try hoffman_client.fetch(io, .{
        .address = options.address,
        .route = options.route,
        .proxy_options = options.proxy_options,
        .proxy = options.proxy,
        .deadline = options.deadline,
        .tls_root_der = options.tls_root_der,
        .local_network_allowed = local_network_allowed(source.*, options),
    }, .{
        .base_url = source.url,
        .info_hash = torrent.info_hash,
        .piece_index = index,
        .piece_length_bytes = info.length_bytes,
    }, .{ .workspace = &workspace.hoffman, .tls = &workspace.http.tls }, &sink);
    switch (outcome) {
        .complete => {},
        .retry_after_sec => |seconds| {
            source.retry_after_sec = seconds;
            return error.WebseedBusy;
        },
        .failure_status => return error.StatusRejected,
    }
    try sink.finish();
    try authenticate(stage, source, options);
}

pub fn http_seed_hash_v2(torrent: v2.Torrent) [20]u8 {
    if (torrent.hybrid) |hybrid| return hybrid.info_hash;
    return torrent.info_hash[0..20].*;
}

pub fn download_http_seed_v2(
    io: Io,
    torrent: v2.Torrent,
    index: u32,
    source: *Source,
    stage: *staging.Stage,
    options: Options,
    workspace: *Workspace,
) !void {
    try admit(source.*, options);
    try io.checkCancel();
    source.retry_after_sec = null;
    const expected = try v2_piece.expected(torrent, index);
    const info = try layout.info_native(torrent, index);
    try stage.begin(expected);
    var sink: PaddedSink = .{
        .inner = .{
            .stage = stage,
            .block = &workspace.block,
            .deadline_ms = deadline_ms(options),
        },
        .data_bytes = info.length_bytes,
    };
    const outcome = try hoffman_client.fetch(io, .{
        .address = options.address,
        .route = options.route,
        .proxy_options = options.proxy_options,
        .proxy = options.proxy,
        .deadline = options.deadline,
        .tls_root_der = options.tls_root_der,
        .local_network_allowed = local_network_allowed(source.*, options),
    }, .{
        .base_url = source.url,
        .info_hash = http_seed_hash_v2(torrent),
        .piece_index = index,
        .piece_length_bytes = expected.sha1_length_bytes,
    }, .{ .workspace = &workspace.hoffman, .tls = &workspace.http.tls }, &sink);
    switch (outcome) {
        .complete => {},
        .retry_after_sec => |seconds| {
            source.retry_after_sec = seconds;
            return error.WebseedBusy;
        },
        .failure_status => return error.StatusRejected,
    }
    try sink.inner.finish();
    try authenticate(stage, source, options);
}

const PaddedSink = struct {
    inner: StageSink,
    data_bytes: u32,
    seen_bytes: u64 = 0,

    pub fn write(self: *PaddedSink, bytes: []const u8) !void {
        const remaining = self.data_bytes -| self.seen_bytes;
        const data_count: usize = @intCast(@min(bytes.len, remaining));
        if (data_count != 0) try self.inner.write(bytes[0..data_count]);
        for (bytes[data_count..]) |byte| if (byte != 0) return error.InvalidResponse;
        self.seen_bytes += bytes.len;
    }
};

const StageSink = struct {
    stage: *staging.Stage,
    block: *[16384]u8,
    deadline_ms: i64,
    block_index: u32 = 0,
    filled_bytes: u32 = 0,

    pub fn write(self: *StageSink, bytes: []const u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            const request = try self.stage.request(self.block_index);
            const count = @min(bytes.len - offset, request.length_bytes - self.filled_bytes);
            @memcpy(self.block[self.filled_bytes..][0..count], bytes[offset..][0..count]);
            self.filled_bytes += @intCast(count);
            offset += count;
            if (self.filled_bytes != request.length_bytes) continue;
            try self.stage.write_block(
                request,
                self.block[0..request.length_bytes],
                self.deadline_ms,
            );
            self.block_index += 1;
            self.filled_bytes = 0;
        }
    }

    fn finish(self: *const StageSink) !void {
        if (self.filled_bytes != 0 or self.block_index != self.stage.block_count())
            return error.TruncatedBody;
    }
};

pub fn download_v2(
    io: Io,
    torrent: v2.Torrent,
    index: u32,
    source: *Source,
    stage: *staging.Stage,
    options: Options,
    workspace: *Workspace,
) !void {
    try admit(source.*, options);
    try io.checkCancel();
    const expected = try v2_piece.expected(torrent, index);
    const info = try layout.info_native(torrent, index);
    const file = torrent.files[info.file_index];
    const paths = try file_paths(torrent.path_components, file);
    const name = try span_bytes(torrent.source, torrent.name);
    const single_file = torrent.files.len == 1 and paths.len == 1 and
        std.mem.eql(u8, name, try span_bytes(torrent.source, paths[0]));
    const target = try mapping.file_url(
        source.url,
        name,
        paths,
        torrent.source,
        !single_file,
        &workspace.url,
    );
    try stage.begin(expected);
    var sink: StageSink = .{
        .stage = stage,
        .block = &workspace.block,
        .deadline_ms = deadline_ms(options),
    };
    try fetch(io, target, .{
        .start = info.file_piece_index * torrent.piece_length_bytes,
        .length = expected.data_length_bytes,
        .total = file.length_bytes,
    }, admitted_options(source.*, options), workspace, &sink);
    try sink.finish();
    try authenticate(stage, source, options);
}

fn admitted_options(source: Source, options: Options) Options {
    var admitted = options;
    admitted.local_network_allowed = local_network_allowed(source, options);
    return admitted;
}

fn local_network_allowed(source: Source, options: Options) bool {
    return options.local_network_allowed or source.provenance == .explicit_user;
}

fn admit(source: Source, options: Options) !void {
    try client.validate_route(options.route);
    if (options.proxy_options != null and options.route != .tunnel)
        return error.SourceRouteDenied;
    try admit_proxy(options);
    if (source.disabled) return error.SourceDisabled;
    if (!options.metadata_authenticated) return error.MetadataNotAuthenticated;
    if (options.deadline.clock != .awake or options.deadline.raw.nanoseconds < 0 or
        options.deadline.raw.nanoseconds > @as(i96, std.math.maxInt(i64)) *
            std.time.ns_per_ms) return error.InvalidDeadline;
}

fn admit_proxy(options: Options) !void {
    const config = options.proxy orelse return;
    if (options.proxy_options != null or options.route != .direct)
        return error.SourceRouteDenied;
    switch (config.route(.webseed_http)) {
        .direct, .tunnel => {},
        .deny, .udp_relay => return error.SourceRouteDenied,
    }
}

fn authenticate(stage: *staging.Stage, source: *Source, options: Options) !void {
    stage.verify(deadline_ms(options)) catch |err| {
        if (err == error.HashMismatch or err == error.MerkleRootMismatch) source.disabled = true;
        return err;
    };
}

fn deadline_ms(options: Options) i64 {
    return @intCast(@divFloor(options.deadline.raw.nanoseconds, std.time.ns_per_ms));
}

fn span_bytes(source: []const u8, span: @import("../bencode.zig").Span) ![]const u8 {
    if (span.start > span.end or span.end > source.len) return error.InvalidMetadata;
    return source[span.start..span.end];
}

fn file_paths(paths: anytype, file: anytype) !@TypeOf(paths) {
    const start = file.path_components_start;
    const count = file.path_components_count;
    if (start > paths.len or count > paths.len - start) return error.InvalidMetadata;
    return paths[start..][0..count];
}

fn fetch(
    io: Io,
    target: []const u8,
    range: client.response.Range,
    options: Options,
    workspace: *Workspace,
    sink: *StageSink,
) !void {
    try client.fetch_stream(
        io,
        .{
            .address = options.address,
            .route = options.route,
            .proxy_options = options.proxy_options,
            .proxy_config = options.proxy,
            .url = try client.url.parse(target),
            .range = range,
            .deadline = options.deadline,
            .tls_root_der = options.tls_root_der,
            .local_network_allowed = options.local_network_allowed,
        },
        &workspace.http,
        sink,
    );
}

test {
    _ = mapping;
    _ = catalog;
    _ = table;
    _ = adapter;
    _ = metadata;
    _ = client.response;
    _ = hoffman;
    _ = hoffman_client;
    _ = dial;
    _ = exact_source;
    _ = @import("exact_source_test.zig");
    std.testing.refAllDecls(@This());
}

const TestSeed = struct {
    io: Io,
    server: *Io.net.Server,
    request_line: [64]u8 = undefined,
    request_line_len: usize = 0,

    fn run(self: *TestSeed) !void {
        const stream = try self.server.accept(self.io);
        defer stream.close(self.io);
        var incoming: [1024]u8 = undefined;
        var reader = stream.reader(self.io, &incoming);
        const line = try reader.interface.takeDelimiterInclusive('\n');
        self.request_line_len = @min(line.len, self.request_line.len);
        @memcpy(self.request_line[0..self.request_line_len], line[0..self.request_line_len]);
        while (true) {
            const header = try reader.interface.takeDelimiterInclusive('\n');
            if (std.mem.eql(u8, header, "\r\n")) break;
        }
        var outgoing: [256]u8 = undefined;
        var writer = stream.writer(self.io, &outgoing);
        try writer.interface.writeAll("HTTP/1.1 206 Partial Content\r\n" ++
            "Content-Length: 4\r\nContent-Range: bytes 0-3/4\r\n\r\nabcd");
        try writer.interface.flush();
    }
};

fn test_torrent(source: *[21]u8) v1.Torrent {
    source[0] = 't';
    std.crypto.hash.Sha1.hash("abcd", source[1..21], .{});
    const files = &[_]v1.File{
        .{ .length_bytes = 4, .path_components_start = 0, .path_components_count = 0 },
    };
    return .{
        .source = source,
        .files = files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{ .start = 0, .end = 1 },
        .pieces = .{ .start = 1, .end = 21 },
        .length_bytes = 4,
        .piece_length_bytes = 4,
        .info_hash = @splat(0),
        .multi_file = false,
    };
}

fn proxied_transfer(kind: @import("../net/proxy/test_relay.zig").Kind) !void {
    const io = testing_io;
    const test_relay = @import("../net/proxy/test_relay.zig");
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var seed: TestSeed = .{ .io = io, .server = &server };
    var future = try io.concurrent(TestSeed.run, .{&seed});
    defer future.cancel(io) catch {};
    var relay = try test_relay.Relay.init(io, kind);
    defer relay.deinit(io);
    var relay_task = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer relay_task.cancel(io) catch {};
    var bytes: [21]u8 = undefined;
    const torrent = test_torrent(&bytes);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const stage_workspace = try std.testing.allocator.create(staging.Workspace);
    defer std.testing.allocator.destroy(stage_workspace);
    var stage = try staging.Stage.open(io, stage_workspace);
    defer stage.close();
    var url_bytes: [128]u8 = undefined;
    const port = server.socket.address.getPort();
    const url = try std.fmt.bufPrint(&url_bytes, "http://127.0.0.1:{d}/base/", .{port});
    var source: Source = .{ .url = url, .provenance = .metainfo };
    const finish = Io.Clock.awake.now(io).nanoseconds + 5000 * std.time.ns_per_ms;
    const proxy_kind: @import("../net/proxy/policy.zig").Kind = switch (kind) {
        .socks5 => .socks5,
        .http_connect => .http_connect,
    };
    var options: Options = .{
        .address = server.socket.address,
        .proxy = .{ .address = relay.address(), .policy = .{ .kind = proxy_kind } },
        .metadata_authenticated = true,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
        .local_network_allowed = true,
    };
    try download_v1(io, torrent, 0, &source, &stage, options, workspace);
    try std.testing.expect(stage.ready());
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
    try std.testing.expect(relay.target.?.eql(&server.socket.address));
    try std.testing.expectEqualStrings(
        "GET /base/t HTTP/1.1\r\n",
        seed.request_line[0..seed.request_line_len],
    );
    options.proxy.?.policy.webseeds = false;
    const denied = download_v1(io, torrent, 0, &source, undefined, options, workspace);
    try std.testing.expectError(error.SourceRouteDenied, denied);
    try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
    try std.testing.expect(!source.disabled);
}

test "webseed download traverses configured HTTP CONNECT and SOCKS5 proxies" {
    try proxied_transfer(.http_connect);
    try proxied_transfer(.socks5);
}

test "webseed proxy config rejects mixed legacy routes before staging" {
    var source: Source = .{ .url = "http://127.0.0.1/x", .provenance = .metainfo };
    var options: Options = .{
        .address = .{ .ip4 = .loopback(80) },
        .proxy = .{ .address = .{ .ip4 = .loopback(1080) }, .policy = .{ .kind = .socks5 } },
        .metadata_authenticated = true,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) },
    };
    options.proxy.?.policy.require_proxy = false;
    options.proxy.?.policy.webseeds = false;
    try admit(source, options);
    options.proxy.?.policy.require_proxy = true;
    try std.testing.expectError(error.SourceRouteDenied, admit(source, options));
    options.proxy.?.policy.webseeds = true;
    options.route = .tunnel;
    try std.testing.expectError(error.ProxyTransportUnavailable, admit(source, options));
    source.disabled = true;
    options.route = .direct;
    try std.testing.expectError(error.SourceDisabled, admit(source, options));
}
