const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const tcp = @import("../net/tcp.zig");
const bencode = @import("../bencode.zig");
const dns_srv = @import("../net/dns_srv.zig");
const duplex = @import("../net/mse/duplex.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const metadata = @import("../peer/metadata.zig");
const metadata_service = @import("../peer/metadata_service.zig");
const resume_data = @import("../storage/resume_data.zig");

const Engine = engine_module.Engine;
const poll_ms = 2;
const polls_max = 15000;
const name_bytes = 5;
const piece_bytes = 16384;
const abc_layout: @import("../peer/message.zig").Layout = .{
    .piece_count = 1,
    .piece_length_bytes = 16384,
    .last_piece_length_bytes = 3,
};

pub const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,

    pub fn init(self: *Fixture, options: engine_module.InitOptions) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(options);
        errdefer self.engine.deinit();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
    }

    pub fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    pub fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], name });
    }
};

const Layout = struct {
    count: usize,
    file_bytes: usize,

    fn total_bytes(self: Layout) usize {
        return self.count * self.file_bytes;
    }

    fn piece_count(self: Layout) usize {
        return (self.total_bytes() + piece_bytes - 1) / piece_bytes;
    }
};

fn file_name(index: usize, output: *[name_bytes]u8) []const u8 {
    std.debug.assert(index < 10000);
    output[0] = 'f';
    var remainder = index;
    var position: usize = name_bytes;
    while (position > 1) {
        position -= 1;
        output[position] = @intCast('0' + remainder % 10);
        remainder /= 10;
    }
    return output;
}

fn payload_byte(offset: usize) u8 {
    return @truncate(offset *% 13 +% 5);
}

fn write_seed_files(fixture: *Fixture, layout: Layout) !void {
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "seed", .default_dir);
    var seed_dir = try fixture.temporary.dir.openDir(io, "seed", .{});
    defer seed_dir.close(io);
    var data: [64]u8 = undefined;
    for (0..layout.count) |index| {
        for (data[0..layout.file_bytes], 0..) |*byte, offset|
            byte.* = payload_byte(index * layout.file_bytes + offset);
        var name: [name_bytes]u8 = undefined;
        try seed_dir.writeFile(io, .{
            .sub_path = file_name(index, &name),
            .data = data[0..layout.file_bytes],
        });
    }
}

fn v1_source(allocator: std.mem.Allocator, layout: Layout) ![]u8 {
    var writer: Io.Writer.Allocating = .init(allocator);
    errdefer writer.deinit();
    const output = &writer.writer;
    try output.writeAll("d4:infod5:filesl");
    for (0..layout.count) |index| {
        var name: [name_bytes]u8 = undefined;
        try output.print("d6:lengthi{d}e4:pathl5:{s}ee", .{
            layout.file_bytes,
            file_name(index, &name),
        });
    }
    try output.print("e4:name1:t12:piece lengthi{d}e6:pieces{d}:", .{
        piece_bytes,
        layout.piece_count() * 20,
    });
    var piece: [piece_bytes]u8 = undefined;
    for (0..layout.piece_count()) |index| {
        const start = index * piece_bytes;
        const length = @min(piece_bytes, layout.total_bytes() - start);
        for (piece[0..length], 0..) |*byte, offset| byte.* = payload_byte(start + offset);
        var digest: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(piece[0..length], &digest, .{});
        try output.writeAll(&digest);
    }
    try output.writeAll("ee");
    return writer.toOwnedSlice();
}

pub fn wait_seed_ready(engine: *Engine, handle: u32) !engine_module.Snapshot {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding) return snapshot;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_complete(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        engine.completion(handle) catch |err| {
            if (err != error.TransferNotFinished) return err;
            try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
            continue;
        };
        return;
    }
    return error.Timeout;
}

fn expect_file(fixture: *Fixture, root: []const u8, index: usize, layout: Layout) !void {
    const io = testing_io;
    var dir = try fixture.temporary.dir.openDir(io, root, .{});
    defer dir.close(io);
    var name: [name_bytes]u8 = undefined;
    var buffer: [64]u8 = undefined;
    const data = try dir.readFile(io, file_name(index, &name), &buffer);
    try std.testing.expectEqual(layout.file_bytes, data.len);
    for (data, 0..) |byte, offset|
        try std.testing.expectEqual(payload_byte(index * layout.file_bytes + offset), byte);
}

fn magnet_for(engine: *Engine, handle: u32, port: u16, output: []u8) ![]const u8 {
    const torrent = try engine.metadata(handle);
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
        std.fmt.bytesToHex(torrent.info_hash, .lower),
        port,
    });
}

const Seeded = struct { handle: u32, port: u16 };

fn start_seed(fixture: *Fixture, source: []const u8) !Seeded {
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
        .peer_timeout_ms = 60000,
    });
    const ready = try wait_seed_ready(fixture.engine, handle);
    return .{ .handle = handle, .port = ready.network.bound_address.?.getPort() };
}

test "engine capacity: 5000-file magnet download honors an add-time selection beyond 64" {
    const allocator = std.testing.allocator;
    const layout: Layout = .{ .count = 5000, .file_bytes = 16 };
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2, .files_capacity = 8192 });
    defer fixture.deinit();
    try write_seed_files(&fixture, layout);
    const source = try v1_source(allocator, layout);
    defer allocator.free(source);
    const seeded = try start_seed(&fixture, source);
    var uri: [192]u8 = undefined;
    const magnet = try magnet_for(fixture.engine, seeded.handle, seeded.port, &uri);
    const priorities = try allocator.alloc(u8, layout.count);
    defer allocator.free(priorities);
    @memset(priorities, 0);
    const selected = [_]usize{ 100, 2500, 4999 };
    for (selected) |index| priorities[index] = 4;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 60000,
        .file_priorities = priorities,
    });
    try wait_complete(fixture.engine, handle);
    for (selected) |index| try expect_file(&fixture, "out", index, layout);
    const policy = try fixture.engine.file_policy(handle);
    try std.testing.expectEqual(@as(u32, layout.count), policy.files_count);
    try std.testing.expectEqual(@as(u32, selected.len), policy.requested_count);
    try std.testing.expect(policy.counters.target_pieces < layout.piece_count());
    const tables = try allocator.alloc(u8, 2 * layout.count);
    defer allocator.free(tables);
    _ = try fixture.engine.file_policy_tables(
        handle,
        tables[0..layout.count],
        tables[layout.count..],
    );
    try std.testing.expectEqualSlices(u8, priorities, tables[0..layout.count]);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(seeded.handle);
}

test "engine capacity: 5000-file magnet so= past 64 selects through the file policy" {
    const allocator = std.testing.allocator;
    const layout: Layout = .{ .count = 5000, .file_bytes = 16 };
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2, .files_capacity = 8192 });
    defer fixture.deinit();
    try write_seed_files(&fixture, layout);
    const source = try v1_source(allocator, layout);
    defer allocator.free(source);
    const seeded = try start_seed(&fixture, source);
    var uri: [256]u8 = undefined;
    const base = try magnet_for(fixture.engine, seeded.handle, seeded.port, &uri);
    var select_uri: [320]u8 = undefined;
    const magnet = try std.fmt.bufPrint(&select_uri, "{s}&so=100,2500-2501,4999", .{base});
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 60000,
    });
    try wait_complete(fixture.engine, handle);
    for ([_]usize{ 100, 2500, 2501, 4999 }) |index| try expect_file(&fixture, "out", index, layout);
    const policy = try fixture.engine.file_policy(handle);
    try std.testing.expectEqual(@as(u32, 4), policy.requested_count);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(seeded.handle);
}

fn resume_pattern(output: []u8) void {
    for (output, 0..) |*priority, index| {
        priority.* = if (index % 3 == 0) 0 else @intCast(index % 7 + 1);
    }
}

fn wait_priorities(engine: *Engine, handle: u32, expected: []const u8, output: []u8) !void {
    for (0..polls_max) |_| {
        const tables = output[0 .. 2 * expected.len];
        const requested = tables[0..expected.len];
        if (engine.file_policy_tables(handle, requested, tables[expected.len..])) |_| {
            if (std.mem.eql(u8, requested, expected)) return;
        } else |err| if (err != error.FilePolicyNotReady) return err;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine capacity: resume data round trips more than 64 file priorities" {
    const allocator = std.testing.allocator;
    const layout: Layout = .{ .count = 100, .file_bytes = 4 };
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2 });
    defer fixture.deinit();
    try write_seed_files(&fixture, layout);
    const source = try v1_source(allocator, layout);
    defer allocator.free(source);
    const seeded = try start_seed(&fixture, source);
    var uri: [192]u8 = undefined;
    const magnet = try magnet_for(fixture.engine, seeded.handle, seeded.port, &uri);
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const start: engine_module.Start = .{
        .magnet = magnet,
        .torrent = source,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 60000,
        .dynamic_selection = true,
    };
    const handle = try fixture.engine.start(start);
    try wait_complete(fixture.engine, handle);
    var pattern: [layout.count]u8 = undefined;
    resume_pattern(&pattern);
    _ = try fixture.engine.set_file_priorities(handle, &pattern, false);
    var tables: [2 * layout.count]u8 = undefined;
    try wait_priorities(fixture.engine, handle, &pattern, &tables);
    const saved = try allocator.alloc(u8, engine_module.resume_bytes_max);
    defer allocator.free(saved);
    const bytes = try fixture.engine.save_resume_data(handle, saved);
    const workspace = try allocator.create(resume_data.Workspace);
    defer allocator.destroy(workspace);
    const decoded = try resume_data.decode(bytes, workspace);
    try std.testing.expectEqualSlices(u8, &pattern, decoded.file_priority);
    try fixture.engine.remove(handle);
    var resumed = start;
    resumed.resume_data = bytes;
    const restored = try fixture.engine.start(resumed);
    try wait_priorities(fixture.engine, restored, &pattern, &tables);
    try fixture.engine.remove(restored);
    try fixture.engine.remove(seeded.handle);
}

const LargeMetadataPeer = struct {
    server: *Io.net.Server,
    info: []const u8,
    frame: []u8,
    blocks_served: std.atomic.Value(u32) = .init(0),

    fn serve(self: *LargeMetadataPeer) !void {
        const io = testing_io;
        const timeout = (Io.Timeout{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(10000),
        } }).toDeadline(io);
        const stream = try @import("../net/tcp_deadline.zig").accept(io, self.server, timeout);
        defer stream.close(io);
        const channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = stream, .timeout = timeout },
            .frame = self.frame,
            .layout = abc_layout,
        };
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(self.info, &hash, .{});
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        _ = try channel.exchange_handshake_features(.{
            .reserved = reserved,
            .info_hash = hash,
            .peer_id = @splat(9),
        });
        var nodes: [64]bencode.Node = undefined;
        var output: [metadata_service.output_bytes_max]u8 = undefined;
        var service = try metadata_service.Service.init(self.info, hash, &nodes);
        try channel.send(.{ .extended = .{ .id = 0, .payload = try service.handshake(&output) } });
        const blocks = metadata.block_count(@intCast(self.info.len));
        while (self.blocks_served.load(.acquire) < blocks) {
            const message = try channel.receive();
            if (message != .extended) continue;
            const response = try service.receive(message.extended, .{
                .nodes = &nodes,
                .output = &output,
            }) orelse continue;
            try channel.send(.{ .extended = response });
            _ = self.blocks_served.fetchAdd(1, .acq_rel);
        }
    }
};

fn large_info(allocator: std.mem.Allocator, padding_bytes: usize) ![]u8 {
    var writer: Io.Writer.Allocating = .init(allocator);
    errdefer writer.deinit();
    const output = &writer.writer;
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &digest, .{});
    try output.writeAll("d6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:");
    try output.writeAll(&digest);
    try output.print("1:x{d}:", .{padding_bytes});
    for (0..padding_bytes) |index| try output.writeByte(@truncate(index));
    try output.writeByte('e');
    return writer.toOwnedSlice();
}

test "engine capacity: an Engine magnet fetches info metadata larger than one MiB" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const info = try large_info(allocator, 3 * metadata.metadata_bytes_max / 2);
    defer allocator.free(info);
    try std.testing.expect(info.len > metadata.metadata_bytes_max);
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 1, .metadata_bytes_max = 2 * 1024 * 1024 });
    defer fixture.deinit();
    var settings = fixture.engine.session_settings();
    settings.encryption = .{};
    try fixture.engine.apply_settings(settings);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const frame = try allocator.alloc(u8, @import("../peer/message.zig").extension_bytes_max + 6);
    defer allocator.free(frame);
    var peer: LargeMetadataPeer = .{ .server = &server, .info = info, .frame = frame };
    var future = try io.concurrent(LargeMetadataPeer.serve, .{&peer});
    defer _ = future.cancel(io) catch {};
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &hash, .{});
    var uri: [192]u8 = undefined;
    const magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
        std.fmt.bytesToHex(hash, .lower),
        server.socket.address.getPort(),
    });
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("large", &output_path),
        .timeout_ms = 20000,
        .peer_timeout_ms = 10000,
        .source_timeout_ms = 10000,
    });
    const torrent = try wait_metadata(fixture.engine, handle);
    try std.testing.expectEqualSlices(u8, &hash, &torrent.info_hash);
    try std.testing.expectEqualSlices(u8, info, try torrent.info_bytes());
    const blocks = metadata.block_count(@intCast(info.len));
    try std.testing.expectEqual(blocks, peer.blocks_served.load(.acquire));
    try fixture.engine.remove(handle);
}

fn wait_metadata(engine: *Engine, handle: u32) !@import("../torrent/metainfo.zig").Torrent {
    for (0..polls_max) |_| {
        if (engine.metadata(handle)) |torrent| return torrent else |_| {}
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

pub const RawPeer = struct {
    stream: Io.net.Stream,
    encryption: ?*duplex.Duplex = null,
    frame: [128]u8 = undefined,

    fn channel(self: *RawPeer, io: Io) tcp.Channel {
        return .{
            .network = .{
                .io = io,
                .stream = self.stream,
                .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(5000) } },
            },
            .frame = &self.frame,
            .encryption = self.encryption,
            .layout = abc_layout,
        };
    }

    pub fn open(io: Io, address: Io.net.IpAddress) !RawPeer {
        return .{ .stream = try @import("../net/tcp_deadline.zig").connect(io, address, .{
            .duration = .{ .clock = .awake, .raw = .fromMilliseconds(5000) },
        }) };
    }

    pub fn download(self: *RawPeer, io: Io, hash: [20]u8, index: u8) !void {
        const channel_value = self.channel(io);
        try channel_value.exchange_handshake(.{ .info_hash = hash, .peer_id = @splat(index) });
        try std.testing.expect((try channel_value.receive()) == .bitfield);
        try channel_value.send(.interested);
        try std.testing.expect((try channel_value.receive()) == .unchoke);
        try self.request(io);
    }

    pub fn request(self: *RawPeer, io: Io) !void {
        const channel_value = self.channel(io);
        try channel_value.send(.{ .request = .{
            .piece_index = 0,
            .begin_bytes = 0,
            .length_bytes = 3,
        } });
        const message = try channel_value.receive();
        try std.testing.expectEqualStrings("abc", message.piece.block);
    }
};

fn abc_source(output: []u8, announce: []const u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &digest, .{});
    try writer.writeByte('d');
    if (announce.len != 0) try writer.print("8:announce{d}:{s}", .{ announce.len, announce });
    try writer.writeAll("4:infod6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:");
    try writer.writeAll(&digest);
    try writer.writeAll("ee");
    return writer.buffered();
}

pub fn start_abc_seed(fixture: *Fixture, announce: []const u8, resume_bytes: []const u8) !u32 {
    const io = testing_io;
    fixture.temporary.dir.createDir(io, "abc", .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "abc/a", .data = "abc" });
    var source: [256]u8 = undefined;
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    return fixture.engine.start_seed(.{
        .torrent = try abc_source(&source, announce),
        .source_path = try fixture.path("abc/a", &seed_path),
        .announce_trackers = announce.len != 0,
        .tracker_timeout_ms = 2000,
        .peer_timeout_ms = 60000,
        .resume_data = resume_bytes,
    });
}

test "engine capacity: a seed Engine serves eight concurrent downloaders" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 1, .seed_connections_max = 8 });
    defer fixture.deinit();
    const handle = try start_abc_seed(&fixture, "", &.{});
    const ready = try wait_seed_ready(fixture.engine, handle);
    const hash = (try fixture.engine.metadata(handle)).info_hash;
    var peers: [8]?RawPeer = @splat(null);
    defer for (&peers) |*peer| if (peer.*) |*active| active.stream.close(io);
    var futures: [8]?Io.Future(anyerror!void) = @splat(null);
    defer for (&futures) |*future| if (future.*) |*active| {
        _ = active.cancel(io) catch {};
    };
    for (&peers, &futures, 0..) |*peer, *future, index| {
        peer.* = try RawPeer.open(io, ready.network.bound_address.?);
        const peer_index: u8 = @intCast(index + 1);
        future.* = try io.concurrent(download_peer, .{ &peer.*.?, io, hash, peer_index });
    }
    for (&futures) |*future| {
        try future.*.?.await(io);
        future.* = null;
    }
    const snapshot = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u32, 8), snapshot.network.active_connections);
    try std.testing.expectEqual(@as(u32, 0), snapshot.network.peer_errors);
    var ninth = try RawPeer.open(io, ready.network.bound_address.?);
    defer ninth.stream.close(io);
    try std.testing.expectError(error.UnexpectedTestResult, ninth_admitted(&ninth, io, hash));
    try fixture.engine.remove(handle);
}

fn download_peer(peer: *RawPeer, io: Io, hash: [20]u8, index: u8) anyerror!void {
    return peer.download(io, hash, index);
}

fn ninth_admitted(peer: *RawPeer, io: Io, hash: [20]u8) !void {
    peer.download(io, hash, 9) catch return error.UnexpectedTestResult;
}

const leechers_count = 40;
const leechers_seed_peers = 48;

test "engine capacity: one seed serves 40 concurrent leechers within the session budget" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init(.{
        .transfers_limit = 1,
        .seed_connections_max = leechers_seed_peers,
        .metadata_bytes_max = 64 * 1024,
        .files_capacity = 16,
    });
    defer fixture.deinit();
    var settings = fixture.engine.session_settings();
    settings.swarm.connections_limit = leechers_count;
    try fixture.engine.apply_settings(settings);
    const handle = try start_abc_seed(&fixture, "", &.{});
    const ready = try wait_seed_ready(fixture.engine, handle);
    const hash = (try fixture.engine.metadata(handle)).info_hash;
    var peers: [leechers_count]?RawPeer = @splat(null);
    defer for (&peers) |*peer| if (peer.*) |*active| active.stream.close(io);
    var futures: [leechers_count]?Io.Future(anyerror!void) = @splat(null);
    defer for (&futures) |*future| if (future.*) |*active| {
        _ = active.cancel(io) catch {};
    };
    for (&peers, &futures, 0..) |*peer, *future, index| {
        peer.* = try RawPeer.open(io, ready.network.bound_address.?);
        const peer_index: u8 = @intCast(index + 1);
        future.* = try io.concurrent(download_peer, .{ &peer.*.?, io, hash, peer_index });
    }
    for (&futures) |*future| {
        try future.*.?.await(io);
        future.* = null;
    }
    const snapshot = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u32, leechers_count), snapshot.network.active_connections);
    try std.testing.expectEqual(@as(u32, 0), snapshot.network.peer_errors);
    try std.testing.expectEqual(
        @as(u32, leechers_count),
        fixture.engine.connection_budget.in_use(),
    );
    var over_budget = try RawPeer.open(io, ready.network.bound_address.?);
    defer over_budget.stream.close(io);
    try std.testing.expectError(
        error.UnexpectedTestResult,
        ninth_admitted(&over_budget, io, hash),
    );
    try fixture.engine.remove(handle);
}

const encrypted_leechers_count = 50;

const EncryptedLeecher = struct {
    state: duplex.Duplex = undefined,
    connection: ?tcp_peer.Connection = null,

    fn download(
        self: *EncryptedLeecher,
        io: Io,
        address: Io.net.IpAddress,
        hash: [20]u8,
        index: u8,
    ) anyerror!void {
        self.connection = try tcp_peer.Connection.open(io, .{
            .address = address,
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(30) } },
            .encryption = .{
                .settings = .{ .out_policy = .forced, .allowed_level = .rc4 },
                .info_hash = hash,
                .state = &self.state,
            },
        });
        const connection = &self.connection.?;
        var peer: RawPeer = .{
            .stream = connection.stream,
            .encryption = connection.channel_encryption(),
        };
        try peer.download(io, hash, index);
    }
};

test "engine capacity: 50 peers that require encryption connect at their first attempt" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 1, .seed_connections_max = encrypted_leechers_count });
    defer fixture.deinit();
    fixture.engine.incoming_tcp.handshake_grace_ms = 10000;
    const listening = try fixture.engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const handle = try start_abc_seed(&fixture, "", &.{});
    _ = try wait_seed_ready(fixture.engine, handle);
    const hash = (try fixture.engine.metadata(handle)).info_hash;
    const peers = try std.testing.allocator.create([encrypted_leechers_count]EncryptedLeecher);
    defer std.testing.allocator.destroy(peers);
    for (peers) |*peer| peer.connection = null;
    defer for (peers) |*peer| if (peer.connection) |*connection| connection.close(io);
    var futures: [encrypted_leechers_count]?Io.Future(anyerror!void) = @splat(null);
    defer for (&futures) |*future| if (future.*) |*active| {
        _ = active.cancel(io) catch {};
    };
    for (peers, &futures, 0..) |*peer, *future, index| {
        const peer_index: u8 = @intCast(index + 1);
        future.* = try io.concurrent(EncryptedLeecher.download, .{
            peer, io, listening.address.?, hash, peer_index,
        });
    }
    for (&futures) |*future| {
        try future.*.?.await(io);
        future.* = null;
    }
    const snapshot = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(
        @as(u32, encrypted_leechers_count),
        snapshot.network.active_connections,
    );
    try std.testing.expectEqual(@as(u32, 0), snapshot.network.peer_errors);
    const listener = try fixture.engine.listen_tcp_snapshot();
    try std.testing.expectEqual(@as(u64, encrypted_leechers_count), listener.accepted);
    try std.testing.expectEqual(@as(u64, 0), listener.rejected);
    try fixture.engine.remove(handle);
}

test "engine capacity: seed connection limits validate against the startup arena" {
    var engine: *Engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try std.testing.expectError(error.InvalidCapacity, engine.init_with_options(.{
        .seed_connections_max = 0,
    }));
    try std.testing.expectError(error.InvalidCapacity, engine.init_with_options(.{
        .metadata_bytes_max = 32 * 1024 * 1024 + 1,
    }));
    try engine.init_with_options(.{ .transfers_limit = 1, .metadata_bytes_max = 1024 * 1024 });
    defer engine.deinit();
    var settings = engine.session_settings();
    try std.testing.expectEqual(@as(u32, 1024 * 1024), settings.max_metadata_size);
    settings.max_metadata_size = 2 * 1024 * 1024;
    try std.testing.expectError(error.InvalidCapacity, engine.apply_settings(settings));
    const report = try engine.storage_memory_report();
    try std.testing.expect(report.slot_startup_bytes > 1024 * 1024);
}

test "engine capacity: download peers size one startup arena per active workspace" {
    const download_peers = @import("download_peers.zig");
    var engine: *Engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try std.testing.expectError(error.InvalidCapacity, engine.init_with_options(.{
        .download_peers_max = 0,
    }));
    try std.testing.expectError(error.InvalidCapacity, engine.init_with_options(.{
        .download_peers_max = 40,
        .v2_peers_max = 41,
    }));
    try engine.init_with_options(.{
        .transfers_limit = 3,
        .active_transfers_max = 2,
        .download_peers_max = 255,
        .v2_peers_max = 200,
    });
    defer engine.deinit();
    try std.testing.expectEqual(@as(u8, 255), engine.download_peers_max);
    try std.testing.expectEqual(@as(u8, 200), engine.v2_peers_max);
    for (engine.active_pool.leases) |*lease| {
        const arena = lease.download_arena orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(u8, 255), arena.peers_count);
        try std.testing.expectEqual(download_peers.Arena.bytes_required(255), arena.bytes.len);
    }
    try std.testing.expect(engine.runtime_workers >= 96 + 2 * 255);
    const report = try engine.storage_memory_report();
    const arena_bytes = download_peers.Arena.bytes_required(255);
    try std.testing.expectEqual(arena_bytes, report.download_peer_bytes);
    try std.testing.expect(report.active_entry_bytes > report.download_peer_bytes);
}

const UdpTracker = struct {
    socket: Io.net.Socket,
    announces: std.atomic.Value(u32) = .init(0),

    fn open(io: Io) !UdpTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    fn serve(self: *UdpTracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        while (true) {
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(30000) },
            });
            if (message.data.len < 16) continue;
            var reply: [32]u8 = @splat(0);
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            std.mem.writeInt(u32, reply[0..4], action, .big);
            @memcpy(reply[4..8], message.data[12..16]);
            const length: usize = switch (action) {
                0 => connect: {
                    std.mem.writeInt(u64, reply[8..16], 99, .big);
                    break :connect 16;
                },
                1 => announce: {
                    _ = self.announces.fetchAdd(1, .acq_rel);
                    std.mem.writeInt(u32, reply[8..12], 1800, .big);
                    break :announce 20;
                },
                else => continue,
            };
            try self.socket.sendTimeout(io, &message.from, reply[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }

    fn url(self: *const UdpTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "udp://{f}", .{self.socket.address});
    }

    fn wait_announces(self: *UdpTracker, engine: *Engine, handle: u32, count: u32) !void {
        for (0..polls_max) |_| {
            if (self.announces.load(.acquire) >= count) return;
            _ = try engine.snapshot(handle);
            try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }
};

fn listed(engine: *Engine, handle: u32, url: []const u8) !bool {
    var entries: [engine_module.tracker_list_max]engine_module.TrackerEntry = undefined;
    for (try engine.trackers(handle, &entries)) |*entry|
        if (std.mem.eql(u8, entry.url_text(), url)) return true;
    return false;
}

test "engine capacity: replaced trackers persist through resume without original announces" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var original = try UdpTracker.open(io);
    defer original.socket.close(io);
    var replacement = try UdpTracker.open(io);
    defer replacement.socket.close(io);
    var original_future = try io.concurrent(UdpTracker.serve, .{ &original, io });
    defer _ = original_future.cancel(io) catch {};
    var replacement_future = try io.concurrent(UdpTracker.serve, .{ &replacement, io });
    defer _ = replacement_future.cancel(io) catch {};
    var original_url_bytes: [64]u8 = undefined;
    const original_url = try original.url(&original_url_bytes);
    var replacement_url_bytes: [64]u8 = undefined;
    const replacement_url = try replacement.url(&replacement_url_bytes);
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 1 });
    defer fixture.deinit();
    const first = try start_abc_seed(&fixture, original_url, &.{});
    try original.wait_announces(fixture.engine, first, 1);
    try fixture.engine.replace_trackers(first, &.{.{ .url = replacement_url, .tier = 0 }});
    try replacement.wait_announces(fixture.engine, first, 1);
    try std.testing.expect(!try listed(fixture.engine, first, original_url));
    const saved = try allocator.alloc(u8, engine_module.resume_bytes_max);
    defer allocator.free(saved);
    const bytes = try fixture.engine.save_resume_data(first, saved);
    const workspace = try allocator.create(resume_data.Workspace);
    defer allocator.destroy(workspace);
    const decoded = try resume_data.decode(bytes, workspace);
    try std.testing.expectEqual(@as(usize, 1), decoded.trackers.len);
    try std.testing.expectEqualStrings(replacement_url, decoded.trackers[0].url);
    try fixture.engine.remove(first);
    const original_before = original.announces.load(.acquire);
    const replacement_before = replacement.announces.load(.acquire);
    const second = try start_abc_seed(&fixture, original_url, bytes);
    try replacement.wait_announces(fixture.engine, second, replacement_before + 1);
    try fixture.engine.runtime.io().sleep(.fromMilliseconds(200), .awake);
    try std.testing.expectEqual(original_before, original.announces.load(.acquire));
    try std.testing.expect(try listed(fixture.engine, second, replacement_url));
    try std.testing.expect(!try listed(fixture.engine, second, original_url));
    try fixture.engine.remove(second);
}

const FakeDns = struct {
    socket: Io.net.Socket,
    srv_domain: []const u8,
    answered: std.atomic.Value(u32) = .init(0),

    fn serve(self: *FakeDns, io: Io, queries: usize) anyerror!void {
        for (0..queries) |_| {
            var bytes: [512]u8 = undefined;
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(10000) },
            });
            var reply: [512]u8 = undefined;
            const length = try self.respond(message.data, &reply);
            _ = self.answered.fetchAdd(1, .acq_rel);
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

test "engine capacity: local tracker discovery adds the ISP tracker to public torrents" {
    const io = testing_io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var dns: FakeDns = .{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .srv_domain = "_bittorrent-tracker._tcp.isp.test",
    };
    defer dns.socket.close(io);
    var dns_future = try io.concurrent(FakeDns.serve, .{ &dns, io, 3 });
    defer _ = dns_future.cancel(io) catch {};
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 1 });
    defer fixture.deinit();
    const handle = try start_abc_seed(&fixture, "", &.{});
    _ = try wait_seed_ready(fixture.engine, handle);
    const expected = "http://tracker.isp.test:6881/announce";
    try std.testing.expect(!try listed(fixture.engine, handle, expected));
    var settings = fixture.engine.session_settings();
    settings.tracker.local_tracker_discovery = true;
    settings.tracker.local_tracker_dns = dns.socket.address;
    settings.tracker.announce_ip = .{ .ip4 = .{ .bytes = .{ 69, 107, 0, 14 }, .port = 0 } };
    try fixture.engine.apply_settings(settings);
    for (0..polls_max) |_| {
        _ = try fixture.engine.snapshot(handle);
        if (try listed(fixture.engine, handle, expected)) break;
        try fixture.engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.Timeout;
    try dns_future.await(io);
    try std.testing.expectEqual(@as(u32, 3), dns.answered.load(.acquire));
    settings.tracker.local_tracker_discovery = false;
    try fixture.engine.apply_settings(settings);
    try std.testing.expect(!fixture.engine.local_trackers.running());
    try fixture.engine.remove(handle);
}

test "engine capacity: seed announces carry the configured announce_ip" {
    const io = testing_io;
    const script = @import("../tracker/download_lifecycle_test.zig");
    var tracker = try script.ScriptHttpTracker.init(io, &.{"d8:intervali1800e5:peers0:e"});
    defer tracker.server.deinit(io);
    var tracker_future = try io.concurrent(script.ScriptHttpTracker.serve, .{ &tracker, io });
    defer _ = tracker_future.cancel(io) catch {};
    var url_bytes: [64]u8 = undefined;
    const url = try tracker.url(&url_bytes);
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 1 });
    defer fixture.deinit();
    var settings = fixture.engine.session_settings();
    settings.tracker.announce_ip = .{ .ip4 = .{ .bytes = .{ 69, 107, 0, 14 }, .port = 0 } };
    try fixture.engine.apply_settings(settings);
    const handle = try start_abc_seed(&fixture, url, &.{});
    try tracker_future.await(io);
    try std.testing.expect(std.mem.indexOf(u8, tracker.request(0), "&ipv4=69.107.0.14") != null);
    try fixture.engine.remove(handle);
}

test "engine capacity: workers fit the OS thread budget and keep the documented maxima" {
    const wide: engine_module.InitOptions = .{
        .transfers_limit = 4096,
        .active_transfers_max = 32,
        .seed_connections_max = 128,
        .download_peers_max = 64,
    };
    try std.testing.expectEqual(@as(u32, 96 + 128 + 4 * 32 + 32 * 64), wide.workers_requested());
    try std.testing.expectEqual(@as(u32, 1900), try wide.workers(1900));
    try std.testing.expectEqual(@as(u32, 2400), try wide.workers(std.math.maxInt(u32)));
    try std.testing.expectEqual(@as(u32, 1900 - 96 - 128), wide.peer_connections_ceiling(1900));
    try std.testing.expectEqual(std.math.maxInt(u32), wide.peer_connections_ceiling(2400));
    const deep: engine_module.InitOptions = .{
        .transfers_limit = 4096,
        .active_transfers_max = 8,
        .download_peers_max = 255,
    };
    try std.testing.expectEqual(@as(u32, 96 + 2 + 32 + 8 * 255), deep.workers_requested());
    try std.testing.expectEqual(@as(u32, 1500), try deep.workers(1500));
    try std.testing.expectError(error.ThreadLimitReached, deep.workers(95));
    const capped = try deep.workers(std.math.maxInt(u32));
    try std.testing.expectEqual(deep.workers_requested(), capped);
}

test "engine capacity: active transfers above the loaded count name the limit" {
    var engine: *Engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try std.testing.expectError(error.ActiveTransfersAboveLoaded, engine.init_with_options(.{
        .transfers_limit = 2,
        .active_transfers_max = 8,
    }));
}

test "engine capacity: 32 active x 64 peers and 8 active x 255 peers open within the OS" {
    const shapes = [_]engine_module.InitOptions{
        .{
            .transfers_limit = 64,
            .active_transfers_max = 32,
            .seed_connections_max = 128,
            .download_peers_max = 64,
        },
        .{ .transfers_limit = 16, .active_transfers_max = 8, .download_peers_max = 255 },
    };
    for (shapes) |shape| {
        var engine: *Engine = try std.testing.allocator.create(Engine);
        defer std.testing.allocator.destroy(engine);
        engine.prepare();
        try engine.init_with_options(shape);
        defer engine.deinit();
        try std.testing.expect(engine.runtime_workers <= shape.workers_requested());
        try std.testing.expect(engine.runtime_workers >= 96);
        try std.testing.expectEqual(shape.workers_requested(), engine.workers_requested);
        const limit = engine.connection_budget.limit.load(.acquire);
        try std.testing.expect(limit <= engine.peer_connections_ceiling);
        try std.testing.expect(limit >= 1);
    }
}
