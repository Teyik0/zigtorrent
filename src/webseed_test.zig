const std = @import("std");
const webseed = @import("webseed/root.zig");

test {
    _ = @import("webseed_scheduler_test.zig");
    _ = webseed;
}

test "webseed metadata authentication precedes network and staging" {
    const options: webseed.Options = .{
        .address = .{ .ip4 = .loopback(80) },
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) },
        .metadata_authenticated = false,
    };
    var source: webseed.Source = .{ .url = "http://localhost/x", .provenance = .metainfo };
    try std.testing.expectError(error.MetadataNotAuthenticated, webseed.download_v1(
        std.testing.io,
        undefined,
        0,
        &source,
        undefined,
        options,
        undefined,
    ));
    try std.testing.expectError(error.MetadataNotAuthenticated, webseed.download_v2(
        std.testing.io,
        undefined,
        0,
        &source,
        undefined,
        options,
        undefined,
    ));
}

const Io = std.Io;
const HttpSeed = struct {
    io: Io,
    server: *Io.net.Server,
    corrupt: bool,
    v2: bool = false,

    fn run(self: *HttpSeed) !void {
        for (0..@as(usize, if (self.v2) 1 else 2)) |index| {
            const stream = try self.server.accept(self.io);
            defer stream.close(self.io);
            var incoming: [4096]u8 = undefined;
            var reader = stream.reader(self.io, &incoming);
            const request = try reader.interface.takeDelimiterInclusive('\n');
            const expected = if (index == 0) "GET /base/t/a " else "GET /base/t/b ";
            try std.testing.expect(std.mem.startsWith(u8, request, expected));
            while (true) {
                const line = try reader.interface.takeDelimiterInclusive('\n');
                if (std.mem.eql(u8, line, "\r\n")) break;
            }
            var outgoing: [256]u8 = undefined;
            var writer = stream.writer(self.io, &outgoing);
            if (self.v2) {
                try writer.interface.writeAll("HTTP/1.1 206 Partial Content\r\n" ++
                    "Content-Length: 4\r\nContent-Range: bytes 0-3/4\r\n\r\n");
                try writer.interface.writeAll(if (self.corrupt) "xxxx" else "abcd");
                try writer.interface.flush();
                continue;
            }
            try writer.interface.writeAll("HTTP/1.1 206 Partial Content\r\n" ++
                "Content-Length: 2\r\nContent-Range: bytes 0-1/2\r\n\r\n");
            const body = if (self.corrupt) "xx" else if (index == 0) "ab" else "cd";
            try writer.interface.writeAll(body);
            try writer.interface.flush();
        }
    }
};

fn crossing_transfer(corrupt: bool) !void {
    const io = std.testing.io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var seed: HttpSeed = .{ .io = io, .server = &server, .corrupt = corrupt };
    var future = try io.concurrent(HttpSeed.run, .{&seed});
    defer future.cancel(io) catch {};
    var data: [23]u8 = undefined;
    @memcpy(data[0..3], "tab");
    std.crypto.hash.Sha1.hash("abcd", data[3..23], .{});
    const meta = @import("torrent/metainfo.zig");
    const bencode = @import("bencode.zig");
    const files = [_]meta.File{
        .{ .length_bytes = 2, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 2, .path_components_start = 1, .path_components_count = 1 },
    };
    const paths = [_]bencode.Span{ .{ .start = 1, .end = 2 }, .{ .start = 2, .end = 3 } };
    const torrent: meta.Torrent = .{
        .source = &data,
        .files = &files,
        .path_components = &paths,
        .announce = .{},
        .info = .{},
        .name = .{ .start = 0, .end = 1 },
        .pieces = .{ .start = 3, .end = 23 },
        .length_bytes = 4,
        .piece_length_bytes = 4,
        .info_hash = @splat(0),
        .multi_file = true,
    };
    const workspace = try std.testing.allocator.create(webseed.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const staging = @import("storage/piece_stage.zig");
    const stage_workspace = try std.testing.allocator.create(staging.Workspace);
    defer std.testing.allocator.destroy(stage_workspace);
    var stage = try staging.Stage.open(io, stage_workspace);
    defer stage.close();
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(
        &url_buffer,
        "http://127.0.0.1:{d}/base/",
        .{server.socket.address.getPort()},
    );
    var source: webseed.Source = .{
        .url = url,
        .provenance = .metainfo,
    };
    const finish = Io.Clock.awake.now(io).nanoseconds + 5000 * std.time.ns_per_ms;
    var options: webseed.Options = .{
        .address = server.socket.address,
        .metadata_authenticated = true,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
    };
    try std.testing.expectError(
        error.SsrfRejected,
        webseed.download_v1(io, torrent, 0, &source, &stage, options, workspace),
    );
    try std.testing.expect(!source.disabled);
    options.local_network_allowed = true;
    const result = webseed.download_v1(io, torrent, 0, &source, &stage, options, workspace);
    if (corrupt) {
        try std.testing.expectError(error.HashMismatch, result);
        try std.testing.expect(source.disabled);
        try std.testing.expect(!stage.ready());
    } else {
        try result;
        try std.testing.expect(stage.ready());
    }
    try future.await(io);
}

test "webseed real HTTP crossing files authenticates or disables corrupt source" {
    try crossing_transfer(false);
    try crossing_transfer(true);
}

fn v2_transfer(hybrid: bool, corrupt: bool) !void {
    const io = std.testing.io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var seed: HttpSeed = .{ .io = io, .server = &server, .corrupt = corrupt, .v2 = true };
    var future = try io.concurrent(HttpSeed.run, .{&seed});
    defer future.cancel(io) catch {};
    var data: [54]u8 = undefined;
    data[0..32].* = try @import("torrent/merkle.zig").root("abcd");
    @memcpy(data[32..34], "ta");
    std.crypto.hash.Sha1.hash("abcd", data[34..54], .{});
    const paths = [_]@import("bencode.zig").Span{.{ .start = 33, .end = 34 }};
    const files = [_]@import("torrent/metainfo_v2.zig").File{.{
        .length_bytes = 4,
        .piece_start = 0,
        .piece_count = 1,
        .path_components_start = 0,
        .path_components_count = 1,
        .pieces_root = .{ .start = 0, .end = 32 },
    }};
    const torrent: @import("torrent/metainfo_v2.zig").Torrent = .{
        .source = &data,
        .info = .{},
        .name = .{ .start = 32, .end = 33 },
        .announce = .{},
        .files = &files,
        .path_components = &paths,
        .info_hash = @splat(0),
        .piece_length_bytes = 16384,
        .length_bytes = 4,
        .aligned_length_bytes = 16384,
        .piece_count = 1,
        .private_torrent = false,
        .hybrid = if (hybrid) .{
            .info_hash = @splat(0),
            .pieces = .{ .start = 34, .end = 54 },
            .length_bytes = 4,
        } else null,
    };
    const workspace = try std.testing.allocator.create(webseed.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const staging = @import("storage/piece_stage.zig");
    const stage_workspace = try std.testing.allocator.create(staging.Workspace);
    defer std.testing.allocator.destroy(stage_workspace);
    var stage = try staging.Stage.open(io, stage_workspace);
    defer stage.close();
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(
        &url_buffer,
        "http://127.0.0.1:{d}/base/",
        .{server.socket.address.getPort()},
    );
    var source: webseed.Source = .{ .url = url, .provenance = .explicit_user };
    const finish = Io.Clock.awake.now(io).nanoseconds + 5000 * std.time.ns_per_ms;
    const result = webseed.download_v2(io, torrent, 0, &source, &stage, .{
        .address = server.socket.address,
        .metadata_authenticated = true,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
    }, workspace);
    if (corrupt) {
        const expected = if (hybrid) error.HashMismatch else error.MerkleRootMismatch;
        try std.testing.expectError(expected, result);
        try std.testing.expect(source.disabled);
        try std.testing.expect(!stage.ready());
    } else {
        try result;
        try std.testing.expect(stage.ready());
    }
    try future.await(io);
}
test "webseed real HTTP v2 and hybrid authenticate Merkle and SHA1" {
    try v2_transfer(false, false);
    try v2_transfer(true, false);
    try v2_transfer(false, true);
    try v2_transfer(true, true);
}

test "webseed absolute deadline and TLS trust reject before network" {
    const workspace = try std.testing.allocator.create(webseed.client.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var output: [3]u8 = @splat(0xa5);
    var options: webseed.client.Options = .{
        .address = .{ .ip4 = .loopback(443) },
        .url = try webseed.client.url.parse("https://localhost/file"),
        .range = .{ .start = 0, .length = 3, .total = 3 },
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) },
    };
    try std.testing.expectError(
        error.Timeout,
        webseed.client.fetch(std.testing.io, options, workspace, &output),
    );
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
    options.deadline.raw = .fromNanoseconds(
        Io.Clock.awake.now(std.testing.io).nanoseconds + 5000 * std.time.ns_per_ms,
    );
    try std.testing.expectError(
        error.TlsTrustRequired,
        webseed.client.fetch(std.testing.io, options, workspace, &output),
    );
    options.deadline.raw = .fromNanoseconds(
        Io.Clock.awake.now(std.testing.io).nanoseconds + 61000 * std.time.ns_per_ms,
    );
    try std.testing.expectError(
        error.InvalidDeadline,
        webseed.client.fetch(std.testing.io, options, workspace, &output),
    );
}

fn canceled(_: ?*anyopaque) Io.Cancelable!void {
    return error.Canceled;
}

test "webseed cancellation propagates before connection without source banning" {
    var vtable = std.testing.io.vtable.*;
    vtable.checkCancel = canceled;
    const io: Io = .{ .userdata = std.testing.io.userdata, .vtable = &vtable };
    const workspace = try std.testing.allocator.create(webseed.client.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var output: [3]u8 = @splat(0xa5);
    const finish = Io.Clock.awake.now(std.testing.io).nanoseconds + 5000 * std.time.ns_per_ms;
    try std.testing.expectError(error.Canceled, webseed.client.fetch(io, .{
        .address = .{ .ip4 = .loopback(80) },
        .url = try webseed.client.url.parse("http://localhost/file"),
        .range = .{ .start = 0, .length = 3, .total = 3 },
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
    }, workspace, &output));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
    var source: webseed.Source = .{ .url = "http://localhost/file", .provenance = .metainfo };
    try std.testing.expectError(error.Canceled, webseed.download_v1(
        io,
        undefined,
        0,
        &source,
        undefined,
        .{
            .address = .{ .ip4 = .loopback(80) },
            .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
            .metadata_authenticated = true,
        },
        undefined,
    ));
    try std.testing.expect(!source.disabled);
}

test "webseed proxy and denied routes fail before stage and never fall back direct" {
    var source: webseed.Source = .{ .url = "http://localhost/x", .provenance = .magnet };
    const options: webseed.Options = .{
        .address = .{ .ip4 = .loopback(80) },
        .route = .tunnel,
        .metadata_authenticated = true,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) },
    };
    try std.testing.expectError(error.ProxyTransportUnavailable, webseed.download_v1(
        std.testing.io,
        undefined,
        0,
        &source,
        undefined,
        options,
        undefined,
    ));
    try std.testing.expectError(error.SourceRouteDenied, webseed.client.validate_route(.deny));
    try std.testing.expect(!source.disabled);
}

test "webseed proxy binding rejects cross authority deadline route and unknown privacy" {
    var options: webseed.client.Options = .{
        .address = .{ .ip4 = .loopback(443) },
        .route = .tunnel,
        .url = try webseed.client.url.parse("https://localhost/file"),
        .range = .{ .start = 0, .length = 3, .total = 3 },
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(1000) },
        .proxy_options = .{
            .proxy_address = .{ .ip4 = .loopback(1080) },
            .config = .{ .kind = .socks5 },
            .request = .{ .use = .webseed_http, .privacy = .public },
            .destination = .{ .address = .{ .hostname = "localhost" }, .port = 443 },
            .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(1000) },
        },
    };
    try webseed.client.validate_proxy(options);
    try std.testing.expectError(
        error.ProxyTransportUnavailable,
        webseed.client.validate_route(options.route),
    );
    options.route = .direct;
    try std.testing.expectError(
        error.SourceRouteDenied,
        webseed.client.validate_proxy(options),
    );
    options.route = .tunnel;
    options.proxy_options.?.request.privacy = .unknown;
    try std.testing.expectError(
        error.MetadataNotAuthenticated,
        webseed.client.validate_proxy(options),
    );
    options.proxy_options.?.request.privacy = .public;
    options.proxy_options.?.destination.address = .{ .hostname = "other.invalid" };
    try std.testing.expectError(
        error.InvalidProxyDestination,
        webseed.client.validate_proxy(options),
    );
    options.proxy_options.?.destination.address = .{ .hostname = "localhost" };
    options.proxy_options.?.deadline.raw = .fromNanoseconds(2000);
    try std.testing.expectError(
        error.InvalidDeadline,
        webseed.client.validate_proxy(options),
    );
    options.proxy_options.?.deadline = options.deadline;
    options.proxy_options.?.config.dns = .local;
    try std.testing.expectError(
        error.LocalResolutionRequired,
        webseed.client.validate_proxy(options),
    );
    options.proxy_options.?.destination.address = .{ .ipv4 = .{ 127, 0, 0, 1 } };
    try webseed.client.validate_proxy(options);
    options.proxy_options.?.destination.address = .{ .ipv4 = .{ 127, 0, 0, 2 } };
    try std.testing.expectError(
        error.InvalidProxyDestination,
        webseed.client.validate_proxy(options),
    );
}

const PieceSeed = struct {
    io: Io,
    server: *Io.net.Server,
    corrupt_padding: bool = false,
    requests: u32,
    targets: [2][128]u8 = undefined,
    target_lengths: [2]usize = @splat(0),

    fn run(self: *PieceSeed) !void {
        for (0..self.requests) |index| try self.serve_one(index);
    }

    fn serve_one(self: *PieceSeed, index: usize) !void {
        const stream = try self.server.accept(self.io);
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
        var body: [16384]u8 = @splat(0);
        const piece_one = std.mem.indexOf(u8, line, "piece=1") != null;
        const content: []const u8 = if (piece_one) "xy" else body[0..];
        if (!piece_one) @memcpy(body[0..4], "abcd");
        if (!piece_one and self.corrupt_padding) body[9000] = 1;
        var output: [512]u8 = undefined;
        var writer = stream.writer(self.io, &output);
        try writer.interface.print(
            "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n\r\n",
            .{content.len},
        );
        try writer.interface.writeAll(content);
        try writer.interface.flush();
    }

    fn target(self: *const PieceSeed, index: usize) []const u8 {
        return self.targets[index][0..self.target_lengths[index]];
    }
};

const TwoFileFixture = struct {
    data: [107]u8 = undefined,
    paths: [2]@import("bencode.zig").Span = .{
        .{ .start = 65, .end = 66 },
        .{ .start = 66, .end = 67 },
    },
    files: [2]@import("torrent/metainfo_v2.zig").File = undefined,

    fn torrent(
        self: *TwoFileFixture,
        hybrid: bool,
    ) !@import("torrent/metainfo_v2.zig").Torrent {
        const merkle = @import("torrent/merkle.zig");
        self.data[0..32].* = try merkle.root("abcd");
        self.data[32..64].* = try merkle.root("xy");
        @memcpy(self.data[64..67], "tab");
        var padded: [16384]u8 = @splat(0);
        @memcpy(padded[0..4], "abcd");
        std.crypto.hash.Sha1.hash(&padded, self.data[67..87], .{});
        std.crypto.hash.Sha1.hash("xy", self.data[87..107], .{});
        for (&self.files, 0..) |*file, index| file.* = .{
            .length_bytes = if (index == 0) 4 else 2,
            .piece_start = @intCast(index),
            .piece_count = 1,
            .path_components_start = @intCast(index),
            .path_components_count = 1,
            .pieces_root = .{ .start = @intCast(index * 32), .end = @intCast(index * 32 + 32) },
        };
        return .{
            .source = &self.data,
            .info = .{},
            .name = .{ .start = 64, .end = 65 },
            .announce = .{},
            .files = &self.files,
            .path_components = &self.paths,
            .info_hash = @splat('v'),
            .piece_length_bytes = 16384,
            .length_bytes = 6,
            .aligned_length_bytes = 32768,
            .piece_count = 2,
            .private_torrent = false,
            .hybrid = if (hybrid) .{
                .info_hash = @splat('h'),
                .pieces = .{ .start = 67, .end = 107 },
                .length_bytes = 16386,
            } else null,
        };
    }
};

fn http_seed_v2_transfer(corrupt_padding: bool) !void {
    const io = std.testing.io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var seed: PieceSeed = .{
        .io = io,
        .server = &server,
        .corrupt_padding = corrupt_padding,
        .requests = if (corrupt_padding) 1 else 2,
    };
    var future = try io.concurrent(PieceSeed.run, .{&seed});
    defer future.cancel(io) catch {};
    var fixture: TwoFileFixture = .{};
    const torrent = try fixture.torrent(true);
    const workspace = try std.testing.allocator.create(webseed.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const staging = @import("storage/piece_stage.zig");
    const stage_workspace = try std.testing.allocator.create(staging.Workspace);
    defer std.testing.allocator.destroy(stage_workspace);
    var stage = try staging.Stage.open(io, stage_workspace);
    defer stage.close();
    var url_buffer: [128]u8 = undefined;
    const port = server.socket.address.getPort();
    const url = try std.fmt.bufPrint(&url_buffer, "http://127.0.0.1:{d}/seed", .{port});
    var source: webseed.Source = .{ .url = url, .provenance = .explicit_user };
    const finish = Io.Clock.awake.now(io).nanoseconds + 5000 * std.time.ns_per_ms;
    const options: webseed.Options = .{
        .address = server.socket.address,
        .metadata_authenticated = true,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
    };
    const first = webseed.download_http_seed_v2(io, torrent, 0, &source, &stage, options, workspace);
    if (corrupt_padding) {
        try std.testing.expectError(error.InvalidResponse, first);
        try future.await(io);
        return;
    }
    try first;
    try std.testing.expect(stage.ready());
    try webseed.download_http_seed_v2(io, torrent, 1, &source, &stage, options, workspace);
    try std.testing.expect(stage.ready());
    try future.await(io);
    try std.testing.expectEqualStrings(
        "GET /seed?info_hash=hhhhhhhhhhhhhhhhhhhh&piece=0 HTTP/1.1\r\n",
        seed.target(0),
    );
}

test "webseed BEP 17 http seed serves hybrid v2 pieces by v1 hash with zero padding" {
    try http_seed_v2_transfer(false);
    try http_seed_v2_transfer(true);
}

test "webseed BEP 17 http seed on pure v2 requests the truncated v2 hash" {
    try std.testing.expectEqual(
        @as([20]u8, @splat('v')),
        webseed.http_seed_hash_v2(.{
            .source = "",
            .info = .{},
            .name = .{},
            .announce = .{},
            .files = &.{},
            .path_components = &.{},
            .info_hash = @splat('v'),
            .piece_length_bytes = 16384,
            .length_bytes = 0,
            .aligned_length_bytes = 0,
            .piece_count = 0,
            .private_torrent = false,
        }),
    );
}
