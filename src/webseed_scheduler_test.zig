const std = @import("std");
const testing_io = @import("io/testing.zig").io();
const in_place = @import("io/in_place.zig");
const Io = std.Io;
const swarm = @import("session/swarm.zig");
const webseed = @import("webseed/root.zig");
const staging = @import("storage/piece_stage.zig");
const metadata = @import("torrent/metainfo.zig");

const Setup = struct {
    swarm_workspace: swarm.Workspace,
    http_workspace: webseed.Workspace,
    stage_workspace: staging.Workspace,
    catalog: webseed.catalog.Catalog = .{},
    data: [21]u8,
    files: [1]metadata.File,

    fn torrent(self: *Setup) metadata.Torrent {
        self.data[0] = 'f';
        std.crypto.hash.Sha1.hash("abc", self.data[1..21], .{});
        self.files = .{.{
            .length_bytes = 3,
            .path_components_start = 0,
            .path_components_count = 0,
        }};
        return .{
            .source = &self.data,
            .files = &self.files,
            .path_components = &.{},
            .announce = .{},
            .info = .{},
            .name = .{ .start = 0, .end = 1 },
            .pieces = .{ .start = 1, .end = 21 },
            .length_bytes = 3,
            .piece_length_bytes = 3,
            .info_hash = @splat(0),
        };
    }

    fn add(self: *Setup, address: Io.net.IpAddress) !void {
        var buffer: [128]u8 = undefined;
        const url = try std.fmt.bufPrint(
            &buffer,
            "http://127.0.0.1:{d}/f",
            .{address.getPort()},
        );
        _ = try self.catalog.add(.{ .bytes = url, .provenance = .metainfo });
    }
};

pub const Server = struct {
    io: Io,
    listener: *Io.net.Server,
    corrupt: bool,
    requests: u32 = 0,

    pub fn run(self: *Server) !void {
        const stream = try self.listener.accept(self.io);
        defer stream.close(self.io);
        var input: [4096]u8 = undefined;
        var reader = stream.reader(self.io, &input);
        try std.testing.expectEqualStrings(
            "GET /f HTTP/1.1\r\n",
            try reader.interface.takeDelimiterInclusive('\n'),
        );
        while (true) {
            const line = try reader.interface.takeDelimiterInclusive('\n');
            if (std.mem.eql(u8, line, "\r\n")) break;
        }
        self.requests += 1;
        var output: [256]u8 = undefined;
        var writer = stream.writer(self.io, &output);
        try writer.interface.writeAll("HTTP/1.1 206 Partial Content\r\n" ++
            "Content-Length: 3\r\nContent-Range: bytes 0-2/3\r\n\r\n");
        try writer.interface.writeAll(if (self.corrupt) "xxx" else "abc");
        try writer.interface.flush();
    }
};

fn transfer_sources(corrupt_first: bool) !void {
    const io = testing_io;
    const setup = try std.testing.allocator.create(Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(@TypeOf(setup.catalog), &setup.catalog);
    setup.catalog.local_network_allowed = true;
    const torrent = setup.torrent();
    var stage = try staging.Stage.open(io, &setup.stage_workspace);
    defer stage.close();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "output", .{ .read = true });
    defer file.close(io);
    var first = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer first.deinit(io);
    var second = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer second.deinit(io);
    try setup.add(first.socket.address);
    if (corrupt_first) try setup.add(second.socket.address);
    var server: Server = .{ .io = io, .listener = &first, .corrupt = corrupt_first };
    var backup: Server = .{ .io = io, .listener = &second, .corrupt = false };
    var future = try io.concurrent(Server.run, .{&server});
    defer future.cancel(io) catch {};
    var alternate = if (corrupt_first) try io.concurrent(Server.run, .{&backup}) else null;
    defer if (alternate) |*active| active.cancel(io) catch {};
    const addresses = [_]Io.net.IpAddress{ first.socket.address, second.socket.address };
    try swarm.transfer(io, torrent, .{
        .storage = .{ .single = file },
        .peers = &.{},
        .peer_id = @splat(1),
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5000,
        .peer_timeout_ms = 3000,
        .webseeds = .{
            .catalog = &setup.catalog,
            .workspace = &setup.http_workspace,
            .stage = &stage,
            .addresses = addresses[0..setup.catalog.count],
            .route = .direct,
            .metadata_authenticated = true,
        },
    }, &setup.swarm_workspace);
    try future.await(io);
    if (alternate) |*active| try active.await(io);
    var actual: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(io, &actual, 0));
    try std.testing.expectEqualStrings("abc", &actual);
    try std.testing.expectEqual(corrupt_first, setup.catalog.disabled[0]);
    try std.testing.expectEqual(@as(u32, 1), server.requests);
    if (corrupt_first) try std.testing.expectEqual(@as(u32, 1), backup.requests);
}

test "webseed scheduler transfers without peers and falls back after corrupt source" {
    try transfer_sources(false);
    try transfer_sources(true);
}

const V2Setup = struct {
    scratch: @import("session/v2_download.zig").Workspace,
    http: webseed.Workspace,
    stage: staging.Workspace,
    catalog: webseed.catalog.Catalog = .{},
    data: [53]u8,
    files: [1]@import("torrent/metainfo_v2.zig").File,
    paths: [1]@import("bencode.zig").Span,

    fn torrent(self: *V2Setup, hybrid: bool) !@import("torrent/metainfo_v2.zig").Torrent {
        self.data[0..32].* = try @import("torrent/merkle.zig").root("abc");
        self.data[32] = 'f';
        std.crypto.hash.Sha1.hash("abc", self.data[33..53], .{});
        self.paths = .{.{ .start = 32, .end = 33 }};
        self.files = .{.{
            .length_bytes = 3,
            .piece_start = 0,
            .piece_count = 1,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
        }};
        return .{
            .source = &self.data,
            .info = .{},
            .name = .{ .start = 32, .end = 33 },
            .announce = .{},
            .files = &self.files,
            .path_components = &self.paths,
            .info_hash = @splat(0),
            .piece_length_bytes = 16384,
            .length_bytes = 3,
            .aligned_length_bytes = 16384,
            .piece_count = 1,
            .private_torrent = false,
            .hybrid = if (hybrid) .{
                .info_hash = @splat(0),
                .pieces = .{ .start = 33, .end = 53 },
                .length_bytes = 3,
            } else null,
        };
    }
};

fn transfer_v2(hybrid: bool) !void {
    const io = testing_io;
    const setup = try std.testing.allocator.create(V2Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(@TypeOf(setup.catalog), &setup.catalog);
    setup.catalog.local_network_allowed = true;
    const torrent = try setup.torrent(hybrid);
    var stage = try staging.Stage.open(io, &setup.stage);
    defer stage.close();
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var server: Server = .{ .io = io, .listener = &listener, .corrupt = false };
    var future = try io.concurrent(Server.run, .{&server});
    defer future.cancel(io) catch {};
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(
        &url_buffer,
        "http://127.0.0.1:{d}/f",
        .{listener.socket.address.getPort()},
    );
    _ = try setup.catalog.add(.{ .bytes = url, .provenance = .explicit_user });
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var parent: [4096]u8 = undefined;
    var path: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    const output = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..length]});
    const addresses = [_]Io.net.IpAddress{listener.socket.address};
    try @import("session/v2_download.zig").fetch(io, torrent, .{
        .address = .{ .ip4 = .loopback(0) },
        .output_path = output,
        .timeout_ms = 5000,
        .webseeds = .{
            .catalog = &setup.catalog,
            .workspace = &setup.http,
            .stage = &stage,
            .addresses = &addresses,
            .route = .direct,
            .metadata_authenticated = true,
        },
    }, &setup.scratch);
    try future.await(io);
    var actual: [3]u8 = undefined;
    const file = try temporary.dir.openFile(io, "output/f", .{});
    defer file.close(io);
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(io, &actual, 0));
    try std.testing.expectEqualStrings("abc", &actual);
    try std.testing.expectEqual(@as(u32, 1), server.requests);
}

test "webseed v2 scheduler and hybrid complete without a peer endpoint" {
    try transfer_v2(false);
    try transfer_v2(true);
}

test "webseed cached magnet forwards admitted source with no discovered peers" {
    const io = testing_io;
    const setup = try std.testing.allocator.create(Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(@TypeOf(setup.catalog), &setup.catalog);
    setup.catalog.local_network_allowed = true;
    const torrent = setup.torrent();
    var stage = try staging.Stage.open(io, &setup.stage_workspace);
    defer stage.close();
    const magnet_session = @import("session/magnet.zig");
    const workspace = try std.testing.allocator.create(magnet_session.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    try setup.add(listener.socket.address);
    var server: Server = .{ .io = io, .listener = &listener, .corrupt = false };
    var future = try io.concurrent(Server.run, .{&server});
    defer future.cancel(io) catch {};
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var parent: [4096]u8 = undefined;
    var path: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    const magnet_module = @import("torrent/magnet.zig");
    var parameters: [4]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(
        "magnet:?xt=urn:btih:0000000000000000000000000000000000000000",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    const addresses = [_]Io.net.IpAddress{listener.socket.address};
    try magnet_session.get(io, magnet, .{
        .cached_torrent = torrent,
        .output_path = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..length]}),
        .timeout_ms = 5000,
        .peer_timeout_ms = 3000,
        .webseeds = .{
            .catalog = &setup.catalog,
            .workspace = &setup.http_workspace,
            .stage = &stage,
            .addresses = &addresses,
            .route = .direct,
            .metadata_authenticated = true,
        },
    }, workspace);
    try future.await(io);
    const file = try temporary.dir.openFile(io, "output", .{});
    defer file.close(io);
    var actual: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(io, &actual, 0));
    try std.testing.expectEqualStrings("abc", &actual);
    try std.testing.expectEqual(@as(u32, 1), server.requests);
}
