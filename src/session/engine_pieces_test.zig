const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const Engine = engine_module.Engine;
const tcp_module = @import("../net/tcp.zig");
const wire = @import("../peer/message.zig");
const alerts = engine_module.alerts;
const ip_filter_rules = engine_module.ip_filter_rules;
const network_settings = engine_module.network_settings;

const piece_bytes = 16384;
const pieces_count = 8;
const first_file_bytes = 40000;
const data_bytes = piece_bytes * pieces_count;
const poll_ms = 1;
const polls_max = 20000;

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,
    data: [data_bytes]u8 = undefined,
    source: [512]u8 = undefined,
    source_len: usize = 0,
    seed_handle: u32 = 0,
    uri: [192]u8 = undefined,
    uri_len: usize = 0,

    fn init(self: *Fixture) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{ .transfers_limit = 3 });
        errdefer self.engine.deinit();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
        try self.write_seed();
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], name });
    }

    fn write_seed(self: *Fixture) !void {
        const io = testing_io;
        for (&self.data, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 7);
        try self.temporary.dir.createDir(io, "seed", .default_dir);
        var seed_dir = try self.temporary.dir.openDir(io, "seed", .{});
        defer seed_dir.close(io);
        try seed_dir.writeFile(io, .{ .sub_path = "a", .data = self.data[0..first_file_bytes] });
        try seed_dir.writeFile(io, .{ .sub_path = "b", .data = self.data[first_file_bytes..] });
        var writer: Io.Writer = .fixed(&self.source);
        try writer.print("d4:infod5:filesld6:lengthi{d}e4:pathl1:aeed6:lengthi{d}e4:pathl1:beee", .{
            first_file_bytes,
            data_bytes - first_file_bytes,
        });
        try writer.print("4:name1:t12:piece lengthi{d}e6:pieces{d}:", .{
            piece_bytes,
            pieces_count * 20,
        });
        for (0..pieces_count) |index| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(self.piece(@intCast(index)), &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        self.source_len = writer.end;
    }

    fn piece(self: *const Fixture, index: u32) []const u8 {
        return self.data[index * piece_bytes ..][0..piece_bytes];
    }

    fn start_seed(self: *Fixture) !void {
        var seed_path: [engine_module.path_bytes_max]u8 = undefined;
        self.seed_handle = try self.engine.start_seed(.{
            .torrent = self.source[0..self.source_len],
            .source_path = try self.path("seed", &seed_path),
            .announce_trackers = false,
        });
        const ready = try wait_seed_ready(self.engine, self.seed_handle);
        const torrent = try self.engine.metadata(self.seed_handle);
        const uri = try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
            std.fmt.bytesToHex(&torrent.info_hash, .lower),
            ready.network.bound_address.?.getPort(),
        });
        self.uri_len = uri.len;
    }

    fn start(self: *Fixture, options: StartOptions) !u32 {
        var output_path: [engine_module.path_bytes_max]u8 = undefined;
        return self.engine.start(.{
            .magnet = self.uri[0..self.uri_len],
            .torrent = self.source[0..self.source_len],
            .output_path = try self.path(options.output, &output_path),
            .timeout_ms = 30000,
            .defer_storage = options.defer_storage,
            .keep_discovering = options.dynamic,
            .dynamic_selection = options.dynamic,
            .seed_after_download = if (options.dynamic) .{} else null,
            .sequential_download = options.sequential,
            .resume_data = options.resume_data,
        });
    }
};

const StartOptions = struct {
    output: []const u8,
    defer_storage: bool = false,
    dynamic: bool = false,
    sequential: bool = false,
    resume_data: []const u8 = &.{},
};

pub fn wait_seed_ready(engine: *Engine, handle: u32) !engine_module.Snapshot {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding) return snapshot;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

pub fn wait_metadata(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        if (engine.metadata(handle)) |_| return else |err| {
            if (err != error.MetadataNotReady) return err;
        }
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

pub fn enable_all_alerts(engine: *Engine) !void {
    var settings = engine.session_settings();
    settings.alert_mask = alerts.mask_all;
    try engine.apply_settings(settings);
}

pub const PieceLog = struct {
    finished: [64]u32 = undefined,
    finished_len: usize = 0,
    reads: [64]alerts.Alert = undefined,
    reads_len: usize = 0,

    fn drain(self: *PieceLog, engine: *Engine, handle: u32) !void {
        var buffer: [alerts.pop_max]alerts.Alert = undefined;
        while (true) {
            const popped = try engine.pop_alerts(&buffer);
            for (popped.alerts) |alert| try self.record(alert, handle);
            if (popped.pending == 0) return;
        }
    }

    fn record(self: *PieceLog, alert: alerts.Alert, handle: u32) !void {
        if (alert.handle != handle) return;
        if (alert.kind == .piece_finished) {
            if (self.finished_len == self.finished.len) return error.TestUnexpectedResult;
            self.finished[self.finished_len] = alert.payload.piece;
            self.finished_len += 1;
        }
        if (alert.kind == .read_piece) {
            if (self.reads_len == self.reads.len) return error.TestUnexpectedResult;
            self.reads[self.reads_len] = alert;
            self.reads_len += 1;
        }
    }

    pub fn wait_finished(self: *PieceLog, engine: *Engine, handle: u32, count: usize) !void {
        for (0..polls_max) |_| {
            try self.drain(engine, handle);
            if (self.finished_len >= count) return;
            const snapshot = try engine.snapshot(handle);
            if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
            try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn wait_reads(self: *PieceLog, engine: *Engine, handle: u32, count: usize) !void {
        for (0..polls_max) |_| {
            try self.drain(engine, handle);
            if (self.reads_len >= count) return;
            try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }
};

fn limit_download(engine: *Engine, handle: u32) !void {
    _ = try engine.set_rate_limits(handle, .{ .download_limit_bytes_s = 3 * piece_bytes });
}

test "engine pieces: sequential download verifies pieces in index order" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try enable_all_alerts(engine);
    try fixture.start_seed();
    const handle = try fixture.start(.{ .output = "sequential", .sequential = true });
    try limit_download(engine, handle);
    try std.testing.expect(try engine.sequential_download(handle));
    var log: PieceLog = .{};
    try log.wait_finished(engine, handle, pieces_count);
    for (log.finished[0..log.finished_len], 0..) |piece_index, position| {
        try std.testing.expectEqual(@as(u32, @intCast(position)), piece_index);
    }
    try engine.set_sequential_download(handle, false);
    try std.testing.expect(!try engine.sequential_download(handle));
    try std.testing.expectError(
        error.InvalidEngineOperation,
        engine.set_sequential_download(fixture.seed_handle, true),
    );
    try engine.remove(handle);
}

const NamedPeer = struct {
    fixture: Fixture = undefined,
    server: ?Io.net.Server = null,
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    handle: u32 = 0,

    fn init(self: *NamedPeer) !void {
        try self.fixture.init();
        errdefer self.fixture.deinit();
        self.server = try self.address.listen(testing_io, .{});
        errdefer self.hide();
        self.address = self.server.?.socket.address;
        var settings = self.fixture.engine.session_settings();
        settings.dialing.min_reconnect_time_s = 0;
        settings.encryption = .{};
        try self.fixture.engine.apply_settings(settings);
    }

    fn deinit(self: *NamedPeer) void {
        self.fixture.deinit();
        self.hide();
    }

    fn hide(self: *NamedPeer) void {
        if (self.server) |*server| server.deinit(testing_io);
        self.server = null;
    }

    fn start(self: *NamedPeer, listening: bool) !void {
        const fixture = &self.fixture;
        var info_hash: [20]u8 = undefined;
        const info = fixture.source["d4:info".len .. fixture.source_len - 1];
        std.crypto.hash.Sha1.hash(info, &info_hash, .{});
        const uri = try std.fmt.bufPrint(
            &fixture.uri,
            "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}",
            .{ std.fmt.bytesToHex(&info_hash, .lower), self.address.getPort() },
        );
        fixture.uri_len = uri.len;
        if (listening) _ = try fixture.engine.listen_tcp(.{ .ip4 = .loopback(0) });
        self.handle = try fixture.start(.{ .output = "named-peer", .dynamic = true });
    }

    fn accept(self: *NamedPeer, wait_ms: i64) !Io.net.Stream {
        return @import("../net/tcp_deadline.zig").accept(testing_io, &self.server.?, .{
            .duration = .{ .clock = .awake, .raw = .fromMilliseconds(wait_ms) },
        });
    }

    fn serve_block(self: *NamedPeer, stream: Io.net.Stream) !void {
        const engine = self.fixture.engine;
        const torrent = try engine.metadata(self.handle);
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        var channel: tcp_module.Channel = .{
            .network = .{ .io = testing_io, .stream = stream, .timeout = .none },
            .frame = &frame,
            .layout = try tcp_module.layout_for(torrent),
        };
        channel.set_timeout(.{ .duration = .{ .clock = .awake, .raw = .fromSeconds(10) } });
        _ = try channel.exchange_handshake_features(.{
            .info_hash = torrent.info_hash,
            .peer_id = @splat('s'),
        });
        try channel.send(.{ .bitfield = &.{0xff} });
        while (true) switch (try channel.receive()) {
            .interested => try channel.send(.unchoke),
            .request => |request| {
                try channel.send(.{ .piece = .{
                    .piece_index = request.piece_index,
                    .begin_bytes = request.begin_bytes,
                    .block = self.fixture.piece(request.piece_index)[0..request.length_bytes],
                } });
                break;
            },
            else => {},
        };
        for (0..polls_max) |_| {
            if ((try engine.snapshot(self.handle)).progress.verified_bytes != 0) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn count_calls(self: *NamedPeer, window_ms: i64) !u32 {
        const finish_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + window_ms;
        var calls: u32 = 0;
        while (true) {
            const left_ms = finish_ms - Io.Clock.awake.now(testing_io).toMilliseconds();
            if (left_ms <= 0) return calls;
            const stream = self.accept(left_ms) catch |err| {
                if (err == error.Timeout) return calls;
                return err;
            };
            stream.close(testing_io);
            calls += 1;
        }
    }
};

test "engine pieces: a torrent given with its magnet calls a peer the magnet names once" {
    for ([_]bool{ true, false }) |listening| {
        var named: NamedPeer = .{};
        try named.init();
        defer named.deinit();
        try named.start(listening);
        const stream = try named.accept(10_000);
        defer stream.close(testing_io);
        try std.testing.expectError(error.Timeout, named.accept(1500));
        try named.fixture.engine.remove(named.handle);
    }
}

test "engine pieces: a peer the magnet names is called again after a pause when it hangs up" {
    for ([_]bool{ true, false }) |listening| {
        var named: NamedPeer = .{};
        try named.init();
        defer named.deinit();
        try named.start(listening);
        const stream = try named.accept(10_000);
        stream.close(testing_io);
        const calls = try named.count_calls(4000);
        errdefer std.debug.print("listening {}, calls {d}\n", .{ listening, calls });
        try std.testing.expect(calls >= 1 and calls <= 2);
        try named.fixture.engine.remove(named.handle);
    }
}

test "engine pieces: a lost peer that gave data is called again after the shortest pause" {
    var named: NamedPeer = .{};
    try named.init();
    defer named.deinit();
    try named.start(true);
    for (0..3) |_| {
        const dropped = try named.accept(10_000);
        dropped.close(testing_io);
    }
    const serving = try named.accept(10_000);
    {
        defer serving.close(testing_io);
        try named.serve_block(serving);
    }
    const lost_ms = Io.Clock.awake.now(testing_io).toMilliseconds();
    const again = try named.accept(10_000);
    again.close(testing_io);
    const pause_ms = Io.Clock.awake.now(testing_io).toMilliseconds() - lost_ms;
    errdefer std.debug.print("called again after {d} ms\n", .{pause_ms});
    try std.testing.expect(pause_ms >= 900 and pause_ms < 4000);
    try named.fixture.engine.remove(named.handle);
}

test "engine pieces: a peer the magnet names is called again when it comes back" {
    for ([_]bool{ true, false }) |listening| {
        var named: NamedPeer = .{};
        try named.init();
        defer named.deinit();
        named.hide();
        try named.start(listening);
        try testing_io.sleep(.fromMilliseconds(500), .awake);
        named.server = try named.address.listen(testing_io, .{ .reuse_address = true });
        const stream = try named.accept(10_000);
        stream.close(testing_io);
        try named.fixture.engine.remove(named.handle);
    }
}

test "engine pieces: deadline piece is fetched first and posts read_piece with its bytes" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try enable_all_alerts(engine);
    try fixture.start_seed();
    const handle = try fixture.start(.{ .output = "deadline", .defer_storage = true });
    try wait_metadata(engine, handle);
    const last = pieces_count - 1;
    try engine.set_piece_deadline(handle, .{
        .piece_index = last,
        .deadline_ms = 0,
        .alert_when_available = true,
    });
    try std.testing.expectError(error.InvalidPieceIndex, engine.set_piece_deadline(handle, .{
        .piece_index = pieces_count,
        .deadline_ms = 0,
    }));
    _ = try engine.pause(handle);
    _ = try engine.resume_transfer(handle);
    _ = try engine.set_rate_limits(handle, .{ .download_limit_bytes_s = piece_bytes });
    try wait_metadata(engine, handle);
    _ = try engine.admit_storage(handle);
    var log: PieceLog = .{};
    try log.wait_finished(engine, handle, 1);
    try std.testing.expectEqual(@as(u32, last), log.finished[0]);
    try log.wait_reads(engine, handle, 1);
    try std.testing.expectEqual(@as(usize, 1), log.reads_len);
    const read = log.reads[0].payload.piece_read;
    try std.testing.expectEqual(@as(u32, last), read.piece);
    try std.testing.expectEqual(@as(u64, piece_bytes), read.length_bytes);
    try std.testing.expectEqualStrings("", log.reads[0].error_name);
    var bytes: [piece_bytes]u8 = undefined;
    const copied = try engine.read_piece_data(handle, .{ .piece_index = last }, &bytes);
    try std.testing.expectEqualSlices(u8, fixture.piece(last), copied);
    try engine.remove(handle);
}

test "engine pieces: priorities, have_piece, file_progress and read_piece on a finished transfer" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try enable_all_alerts(engine);
    try fixture.start_seed();
    const handle = try fixture.start(.{ .output = "complete", .defer_storage = true });
    try wait_metadata(engine, handle);
    var progress: [2]u64 = undefined;
    try std.testing.expectEqualSlices(u64, &.{ 0, 0 }, try engine.file_progress(handle, &progress));
    try std.testing.expect(!try engine.have_piece(handle, 0));
    var priorities: [pieces_count]u8 = undefined;
    const derived = try engine.piece_priorities(handle, &priorities);
    try std.testing.expectEqualSlices(u8, &@as([pieces_count]u8, @splat(4)), derived);
    try engine.prioritize_pieces(handle, &.{ 7, 6, 5, 4, 3, 2, 1, 1 });
    try engine.set_piece_priority(handle, 0, 2);
    try std.testing.expectEqual(@as(u8, 2), try engine.piece_priority(handle, 0));
    try std.testing.expectEqual(@as(u8, 6), try engine.piece_priority(handle, 1));
    try std.testing.expectError(
        error.InvalidPiecePriority,
        engine.set_piece_priority(handle, 0, 8),
    );
    try std.testing.expectError(
        error.PiecePriorityCountMismatch,
        engine.prioritize_pieces(handle, &.{ 1, 2 }),
    );
    try std.testing.expectError(error.InvalidPieceIndex, engine.piece_priority(handle, 99));
    try engine.read_piece(handle, 0);
    _ = try engine.admit_storage(handle);
    var log: PieceLog = .{};
    try log.wait_finished(engine, handle, pieces_count);
    try std.testing.expect(log.reads_len >= 1);
    try std.testing.expectEqualStrings("PieceNotAvailable", log.reads[0].error_name);
    const files = try engine.file_progress(handle, &progress);
    const expected = [_]u64{ first_file_bytes, data_bytes - first_file_bytes };
    try std.testing.expectEqualSlices(u64, &expected, files);
    for (0..pieces_count) |index| {
        try std.testing.expect(try engine.have_piece(handle, @intCast(index)));
    }
    try engine.read_piece(handle, 3);
    try log.drain(engine, handle);
    const ready = log.reads[log.reads_len - 1];
    try std.testing.expectEqual(@as(u32, 3), ready.payload.piece_read.piece);
    var bytes: [100]u8 = undefined;
    const partial = try engine.read_piece_data(handle, .{
        .piece_index = 3,
        .offset_bytes = 9,
    }, &bytes);
    try std.testing.expectEqualSlices(u8, fixture.piece(3)[9..][0..100], partial);
    try std.testing.expectError(error.InvalidRange, engine.read_piece_data(handle, .{
        .piece_index = 3,
        .offset_bytes = piece_bytes,
    }, &bytes));
    var availability: [pieces_count]u8 = undefined;
    _ = try engine.piece_availability(handle, &availability);
    try engine.remove(handle);
}

test "engine pieces: resume data carries explicit piece priorities and the sequential flag" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try fixture.start_seed();
    const handle = try fixture.start(.{ .output = "resumed", .defer_storage = true });
    try wait_metadata(engine, handle);
    const wanted = [pieces_count]u8{ 0, 1, 2, 3, 4, 5, 6, 7 };
    try engine.prioritize_pieces(handle, &wanted);
    try engine.set_sequential_download(handle, true);
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const saved = try engine.save_resume_data(handle, output);
    const workspace = try std.testing.allocator.create(engine_module.resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const decoded = try engine_module.resume_data.decode(saved, workspace);
    try std.testing.expectEqualSlices(u8, &wanted, decoded.piece_priority);
    try std.testing.expect(decoded.sequential_download);
    try engine.remove(handle);
    const restored = try fixture.start(.{
        .output = "resumed",
        .defer_storage = true,
        .resume_data = saved,
    });
    try wait_metadata(engine, restored);
    try std.testing.expect(try engine.sequential_download(restored));
    var priorities: [pieces_count]u8 = undefined;
    const listed = try engine.piece_priorities(restored, &priorities);
    try std.testing.expectEqualSlices(u8, &wanted, listed);
    try engine.remove(restored);
}

const EngineSlot = @typeInfo(@FieldType(Engine, "slots")).pointer.child;

fn slot_of(engine: *Engine, handle: u32) !*EngineSlot {
    for (engine.slots) |*slot| if (slot.state != .empty and slot.handle == handle) return slot;
    return error.InvalidHandle;
}

test "engine pieces: resume limits, disable flags and banned peers apply and save back" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try fixture.start_seed();
    const handle = try fixture.start(.{ .output = "controlled", .defer_storage = true });
    try wait_metadata(engine, handle);
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const workspace = try std.testing.allocator.create(engine_module.resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var data = try engine_module.resume_data.decode(
        try engine.save_resume_data(handle, output),
        workspace,
    );
    try engine.remove(handle);
    data.max_connections = 3;
    data.max_uploads = 2;
    data.disable_dht = true;
    data.disable_lsd = true;
    data.disable_pex = true;
    data.banned_peers = "\x0a\x00\x00\x09\x1a\xe1";
    const input = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(input);
    const encoded = try engine_module.resume_data.encode(data, input);
    const restored = try fixture.start(.{
        .output = "controlled",
        .defer_storage = true,
        .resume_data = encoded,
    });
    try wait_metadata(engine, restored);
    const slot = try slot_of(engine, restored);
    try std.testing.expectEqual(@as(u8, 3), slot.options.swarm_tuning.peers_max);
    const choking = slot.options.swarm_tuning.choking;
    try std.testing.expectEqual(@as(?u16, 2), choking.unchoke_slots_limit);
    try std.testing.expect(!slot.options.swarm_tuning.pex);
    try std.testing.expect(slot.resume_controls.disable_dht and slot.resume_controls.disable_lsd);
    const banned: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 9 }, .port = 7 } };
    try std.testing.expectError(error.PeerBanned, engine.connect_peer(restored, banned));
    try std.testing.expect(slot.options.bans == &slot.resume_controls.bans);
    const arena = slot.options.peer_memory orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(engine.download_peers_max, arena.peers_count);
    const hooks: @import("peer_hooks.zig").Hooks = .{ .bans = slot.options.bans };
    const smart: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 11 }, .port = 8 } };
    hooks.banned(testing_io, smart);
    try std.testing.expectError(error.PeerBanned, engine.connect_peer(restored, smart));
    const saved = try engine_module.resume_data.decode(
        try engine.save_resume_data(restored, output),
        workspace,
    );
    try std.testing.expectEqual(@as(i64, 3), saved.max_connections);
    try std.testing.expectEqual(@as(i64, 2), saved.max_uploads);
    try std.testing.expect(saved.disable_dht and saved.disable_lsd and saved.disable_pex);
    try std.testing.expectEqual(@as(usize, 12), saved.banned_peers.len);
    try std.testing.expectEqualSlices(u8, data.banned_peers, saved.banned_peers[0..6]);
    try std.testing.expectEqualSlices(u8, "\x0a\x00\x00\x0b\x00\x08", saved.banned_peers[6..]);
    try engine.remove(restored);
}

test "engine pieces: set_max_connections and set_max_uploads apply live and save back" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try fixture.start_seed();
    const handle = try fixture.start(.{ .output = "limited", .defer_storage = true });
    try wait_metadata(engine, handle);
    try engine.set_max_connections(handle, 3);
    try engine.set_max_uploads(handle, 1);
    const slot = try slot_of(engine, handle);
    try std.testing.expectEqual(@as(u8, 3), slot.live.limits.connections_allowed(8));
    try std.testing.expectEqual(@as(?u16, 1), slot.live.limits.uploads_cap());
    try std.testing.expectEqual(@as(u8, 3), slot.options.swarm_tuning.peers_max);
    const values = try engine.torrent_limits(handle);
    try std.testing.expectEqual(@as(i32, 3), values.max_connections);
    try std.testing.expectEqual(@as(i32, 1), values.max_uploads);
    try std.testing.expectError(error.InvalidPeerLimit, engine.set_max_uploads(handle, -2));
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const workspace = try std.testing.allocator.create(engine_module.resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const saved = try engine_module.resume_data.decode(
        try engine.save_resume_data(handle, output),
        workspace,
    );
    try std.testing.expectEqual(@as(i64, 3), saved.max_connections);
    try std.testing.expectEqual(@as(i64, 1), saved.max_uploads);
    try engine.set_max_connections(handle, -1);
    try std.testing.expectEqual(@as(u8, 8), slot.live.limits.connections_allowed(8));
    try engine.remove(handle);
    try std.testing.expectError(error.InvalidTransferHandle, engine.torrent_limits(handle));
}

test "engine pieces: save_state round trips ip filter port filter and peer classes" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    _ = try engine.set_ip_filter(&.{.{
        .first = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 0 }, .port = 0 } },
        .last = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 255 }, .port = 0 } },
        .flags = ip_filter_rules.flag_blocked,
    }});
    _ = try engine.set_port_filter(&.{.{
        .first = 1000,
        .last = 2000,
        .flags = ip_filter_rules.flag_blocked,
    }});
    _ = try engine.set_peer_class(.tcp, .{ .upload_limit_bytes_s = 1234, .upload_priority = 2 });
    const state = try std.testing.allocator.alloc(u8, network_settings.state_bytes_max);
    defer std.testing.allocator.free(state);
    const saved = try engine.save_state(state);
    const restored = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(restored);
    restored.prepare();
    try restored.init();
    defer restored.deinit();
    try restored.load_state(saved);
    const io = restored.runtime.io();
    const snapshot = try restored.ip_filter_snapshot();
    try std.testing.expectEqual(@as(u32, 1), snapshot.ranges_count);
    try std.testing.expect(snapshot.port_rules_count != 0);
    try std.testing.expect(!restored.ip_filter.allows(io, .{ .ip4 = .{
        .bytes = .{ 10, 0, 0, 9 },
        .port = 6881,
    } }));
    try std.testing.expect(restored.ip_filter.allows(io, .{ .ip4 = .{
        .bytes = .{ 10, 0, 1, 9 },
        .port = 6881,
    } }));
    const tcp = try restored.peer_class(.tcp);
    try std.testing.expectEqual(@as(i32, 1234), tcp.upload_limit_bytes_s);
    try std.testing.expectEqual(@as(u8, 2), tcp.upload_priority);
    try std.testing.expectError(error.InvalidSessionState, restored.load_state(
        "d9:ip filter1:x8:settingsdee",
    ));
}

test "engine pieces: dht autostart starts the shared node at init when enabled" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{ .dht_autostart = .{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .bootstrap = .{ .ip4 = .loopback(9) },
    } });
    defer engine.deinit();
    try std.testing.expect((try engine.dht_snapshot()).listening());
}

const check_rounds = 40;

fn write_truncated_copy(fixture: *Fixture, name: []const u8) !void {
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, name, .default_dir);
    var directory = try fixture.temporary.dir.openDir(io, name, .{});
    defer directory.close(io);
    const second_bytes = (data_bytes - first_file_bytes) / 2;
    try directory.writeFile(io, .{ .sub_path = "a", .data = fixture.data[0..first_file_bytes] });
    try directory.writeFile(io, .{
        .sub_path = "b",
        .data = fixture.data[first_file_bytes..][0..second_bytes],
    });
}

fn start_paused_check(fixture: *Fixture, magnet: []const u8) !u32 {
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .torrent = fixture.source[0..fixture.source_len],
        .output_path = try fixture.path("verify", &output_path),
        .timeout_ms = std.math.maxInt(u32),
        .defer_storage = true,
        .keep_discovering = true,
        .dynamic_selection = true,
        .resume_existing = true,
        .seed_after_download = .{},
        .file_priorities = &.{ 4, 4 },
    });
    _ = try fixture.engine.pause(handle);
    _ = try fixture.engine.admit_storage(handle);
    return handle;
}

fn wait_check_published(
    engine: *Engine,
    handle: u32,
    paused: bool,
) !engine_module.TorrentStatus {
    for (0..polls_max) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        const published = status.state != .checking_files and status.pieces_verified != 0;
        if (published and status.paused == paused) return status;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine pieces: check_then_pause on a truncated file publishes the paused end of the check" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try write_truncated_copy(&fixture, "verify");
    var info_hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(fixture.source[7 .. fixture.source_len - 1], &info_hash, .{});
    var magnet: [96]u8 = undefined;
    const uri = try std.fmt.bufPrint(&magnet, "magnet:?xt=urn:btih:{s}", .{
        std.fmt.bytesToHex(&info_hash, .lower),
    });
    const intact_pieces = (first_file_bytes + (data_bytes - first_file_bytes) / 2) / piece_bytes;
    for (0..check_rounds) |_| {
        const handle = try start_paused_check(&fixture, uri);
        const status = try wait_check_published(fixture.engine, handle, true);
        try std.testing.expectEqual(@as(u32, intact_pieces), status.pieces_verified);
        try std.testing.expectEqual(@as(u32, pieces_count), status.pieces_checked);
        try std.testing.expectEqualStrings("", status.error_name);
        try fixture.engine.remove(handle);
    }
}

fn start_checked_seed(fixture: *Fixture, directory: []const u8) !u32 {
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    return fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_len],
        .source_path = try fixture.path(directory, &source_path),
        .announce_trackers = false,
        .check_full = true,
    });
}

test "engine pieces: a pause requested during a full seed check applies after the check" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try write_truncated_copy(&fixture, "verify");
    const intact_pieces = (first_file_bytes + (data_bytes - first_file_bytes) / 2) / piece_bytes;
    for (0..check_rounds) |_| {
        const handle = try start_checked_seed(&fixture, "verify");
        _ = try fixture.engine.request_pause(handle);
        const status = try wait_check_published(fixture.engine, handle, true);
        try std.testing.expectEqual(@as(u32, intact_pieces), status.pieces_verified);
        try std.testing.expectEqual(@as(u32, pieces_count), status.pieces_checked);
        try std.testing.expectEqualStrings("", status.error_name);
        try fixture.engine.remove(handle);
    }
}

test "engine pieces: a resume requested during a full seed check keeps the seed running" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const handle = try start_checked_seed(&fixture, "seed");
    _ = try fixture.engine.request_pause(handle);
    _ = try fixture.engine.request_resume(handle);
    const status = try wait_check_published(fixture.engine, handle, false);
    try std.testing.expectEqual(@as(u32, pieces_count), status.pieces_verified);
    try fixture.engine.remove(handle);
}

test "engine pieces: a new check restarts the count of checked pieces" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.start_seed();
    const handle = fixture.seed_handle;
    const first = try fixture.engine.torrent_status(handle);
    try std.testing.expectEqual(@as(u32, pieces_count), first.pieces_checked);
    _ = try fixture.engine.pause(handle);
    _ = try fixture.engine.resume_transfer(handle);
    _ = try wait_seed_ready(fixture.engine, handle);
    const second = try fixture.engine.torrent_status(handle);
    try std.testing.expectEqual(@as(u32, pieces_count), second.pieces_verified);
    try std.testing.expectEqual(@as(u32, pieces_count), second.pieces_checked);
    try fixture.engine.remove(handle);
}

test "engine pieces: a seed check cut by an immediate pause never stays checking" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try write_truncated_copy(&fixture, "verify");
    for (0..check_rounds) |_| {
        const handle = try start_checked_seed(&fixture, "verify");
        _ = try fixture.engine.pause(handle);
        fixture.engine.tick();
        const status = try fixture.engine.torrent_status(handle);
        try std.testing.expect(status.paused);
        try std.testing.expect(!status.finished);
        try std.testing.expect(status.state != .checking_files);
        try fixture.engine.remove(handle);
    }
}
