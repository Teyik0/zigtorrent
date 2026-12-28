const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const capacity = @import("engine_capacity_test.zig");
const seed = @import("seed.zig");
const tcp = @import("../net/tcp.zig");

const Engine = engine_module.Engine;
const windows = std.os.windows;
const mib = 1024 * 1024;
const poll_ms = 5;
const polls_max = 6000;

const IoCounters = extern struct { values: [6]u64 = @splat(0) };

const Limits = extern struct {
    process_user_time: i64 = 0,
    job_user_time: i64 = 0,
    flags: u32 = 0,
    working_set_min: usize = 0,
    working_set_max: usize = 0,
    active_processes: u32 = 0,
    affinity: usize = 0,
    priority_class: u32 = 0,
    scheduling_class: u32 = 0,
    io: IoCounters = .{},
    process_memory_bytes: usize = 0,
    job_memory_bytes: usize = 0,
    process_memory_peak_bytes: usize = 0,
    job_memory_peak_bytes: usize = 0,
};

const limits_class = 9;
const limit_process_memory = 0x100;

extern "kernel32" fn CreateJobObjectW(
    attributes: ?*anyopaque,
    name: ?[*:0]const u16,
) callconv(.winapi) ?windows.HANDLE;
extern "kernel32" fn AssignProcessToJobObject(
    job: windows.HANDLE,
    process: windows.HANDLE,
) callconv(.winapi) c_int;
extern "kernel32" fn SetInformationJobObject(
    job: windows.HANDLE,
    class: c_int,
    information: *const Limits,
    length: u32,
) callconv(.winapi) c_int;

pub const CommitLimit = struct {
    job: windows.HANDLE,

    pub fn init() !CommitLimit {
        const job = CreateJobObjectW(null, null) orelse return error.SystemResources;
        errdefer windows.CloseHandle(job);
        if (AssignProcessToJobObject(job, windows.GetCurrentProcess()) == 0)
            return error.SystemResources;
        return .{ .job = job };
    }

    pub fn deinit(self: CommitLimit) void {
        self.lift() catch {};
        windows.CloseHandle(self.job);
    }

    pub fn allow(self: CommitLimit, extra_bytes: usize) !void {
        return self.apply(.{
            .flags = limit_process_memory,
            .process_memory_bytes = try committed_bytes() + extra_bytes,
        });
    }

    pub fn lift(self: CommitLimit) !void {
        return self.apply(.{});
    }

    fn apply(self: CommitLimit, limits: Limits) !void {
        if (SetInformationJobObject(self.job, limits_class, &limits, @sizeOf(Limits)) == 0)
            return error.SystemResources;
    }
};

fn committed_bytes() !usize {
    var counters: windows.PROCESS.VM_COUNTERS = undefined;
    const status = windows.ntdll.NtQueryInformationProcess(
        windows.GetCurrentProcess(),
        .VmCounters,
        &counters,
        @sizeOf(windows.PROCESS.VM_COUNTERS),
        null,
    );
    if (status != .SUCCESS) return error.SystemResources;
    return counters.PagefileUsage;
}

const Case = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,

    fn init() !Case {
        var temporary = std.testing.tmpDir(.{});
        errdefer temporary.cleanup();
        try temporary.dir.createDirPath(testing_io, "m");
        try temporary.dir.writeFile(testing_io, .{ .sub_path = "m/a", .data = "abc" });
        try temporary.dir.writeFile(testing_io, .{ .sub_path = "m/b", .data = "def" });
        const engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(engine);
        engine.prepare();
        try engine.init_with_options(.{
            .transfers_limit = 4,
            .seed_connections_max = 128,
            .download_peers_max = 64,
        });
        return .{ .temporary = temporary, .engine = engine };
    }

    fn deinit(self: *Case) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn add(self: *Case, name: u8) !u32 {
        var digest: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash("abcdef", &digest, .{});
        var torrent: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&torrent);
        try writer.writeAll("d4:infod5:filesld6:lengthi3e4:pathl1:aeed6:lengthi3e4:pathl1:beee");
        try writer.print("4:name1:{c}12:piece lengthi16384e6:pieces20:{s}ee", .{ name, &digest });
        var path: [engine_module.path_bytes_max]u8 = undefined;
        var parent: [engine_module.path_bytes_max]u8 = undefined;
        const length = try self.temporary.dir.realPath(testing_io, &parent);
        return self.engine.start_seed(.{
            .torrent = writer.buffered(),
            .source_path = try std.fmt.bufPrint(&path, "{s}/m", .{parent[0..length]}),
            .announce_trackers = false,
        });
    }

    fn wait_seeding(self: *Case, handle: u32) !void {
        for (0..polls_max) |_| {
            self.engine.tick();
            const snapshot = try self.engine.snapshot(handle);
            if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
            if (snapshot.network.listening) return self.expect_content(handle);
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn expect_content(self: *Case, handle: u32) !void {
        var output: [3]u8 = undefined;
        try std.testing.expectEqualStrings("abc", try self.read(handle, &output));
    }

    fn read(self: *Case, handle: u32, output: *[3]u8) ![]const u8 {
        return self.engine.read(handle, .{
            .file_index = 0,
            .offset_bytes = 0,
            .length_bytes = 3,
        }, output);
    }

    fn expect_waiting(self: *Case, handle: u32) !void {
        for (0..3) |_| {
            self.engine.tick();
            const snapshot = try self.engine.snapshot(handle);
            try std.testing.expectEqual(engine_module.State.paused, snapshot.state);
            try std.testing.expectEqual(@as(u32, 0), self.engine.active_pool.used);
        }
    }

    fn expect_read_refused(self: *Case, handle: u32) !void {
        var output: [3]u8 = undefined;
        const result = self.read(handle, &output);
        try std.testing.expectError(error.ActiveTransfersExhausted, result);
    }
};

test "engine commit limit: torrents wait while Windows refuses memory and start afterwards" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    var case: Case = try .init();
    defer case.deinit();
    const first = try case.add('a');
    try case.wait_seeding(first);
    for ([_]usize{ 60 * mib, 80 * mib }, "bc") |extra_bytes, name| {
        _ = try case.engine.pause(first);
        try limit.allow(extra_bytes);
        _ = try case.engine.resume_transfer(first);
        const added = try case.add(name);
        try case.expect_waiting(first);
        try case.expect_waiting(added);
        try case.expect_read_refused(first);
        try limit.lift();
        try case.wait_seeding(first);
        try case.wait_seeding(added);
        try case.engine.remove(added);
    }
}

test "engine commit limit: an add refused by Windows reports it and succeeds afterwards" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    var case: Case = try .init();
    defer case.deinit();
    const first = try case.add('a');
    try case.wait_seeding(first);
    _ = try case.engine.pause(first);
    try limit.allow(16 * mib);
    _ = try case.engine.resume_transfer(first);
    try std.testing.expectError(error.OutOfMemory, case.add('b'));
    try case.expect_waiting(first);
    try case.expect_read_refused(first);
    try limit.lift();
    try case.wait_seeding(first);
    const added = try case.add('b');
    try case.wait_seeding(added);
}

fn wait_connections(engine: *Engine, handle: u32, count: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.network.active_connections == count) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_released_below(limit_bytes: usize) !void {
    for (0..polls_max) |_| {
        if (try committed_bytes() < limit_bytes) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn expect_refused(address: Io.net.IpAddress, hash: [20]u8) !void {
    var peer: capacity.RawPeer = try .open(testing_io, address);
    defer peer.stream.close(testing_io);
    peer.download(testing_io, hash, 9) catch |err| switch (err) {
        error.EndOfStream, error.ConnectionResetByPeer => return,
        else => return err,
    };
    return error.TestUnexpectedResult;
}

test "engine commit limit: a seed refuses a new peer and keeps serving the connected ones" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const io = testing_io;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    var fixture: capacity.Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 1, .seed_connections_max = 8 });
    defer fixture.deinit();
    const handle = try capacity.start_abc_seed(&fixture, "", &.{});
    const ready = try capacity.wait_seed_ready(fixture.engine, handle);
    const address = ready.network.bound_address.?;
    const hash = (try fixture.engine.metadata(handle)).info_hash;
    var peers: [2]capacity.RawPeer = undefined;
    peers[0] = try .open(io, address);
    defer peers[0].stream.close(io);
    peers[1] = try .open(io, address);
    defer peers[1].stream.close(io);
    for (&peers, 1..) |*peer, index| try peer.download(io, hash, @intCast(index));
    for (0..2) |_| {
        const connected_bytes = connected_bytes: {
            var served: capacity.RawPeer = try .open(io, address);
            defer served.stream.close(io);
            try served.download(io, hash, 3);
            break :connected_bytes try committed_bytes();
        };
        try wait_connections(fixture.engine, handle, peers.len);
        try wait_released_below(connected_bytes - @sizeOf(seed.PeerWorkspace) / 2);
        try limit.allow(@sizeOf(seed.PeerWorkspace) / 2);
        try expect_refused(address, hash);
        for (&peers) |*peer| try peer.request(io);
        try wait_connections(fixture.engine, handle, peers.len);
        try limit.lift();
    }
    try fixture.engine.remove(handle);
}

const payload_piece_bytes = 64 * 1024;
const payload_pieces = 32;
const payload_bytes = payload_pieces * payload_piece_bytes;

const Payload = struct {
    data: []u8,
    source: [1024]u8 = undefined,
    source_len: usize = 0,

    fn init(allocator: std.mem.Allocator) !Payload {
        var self: Payload = .{ .data = try allocator.alloc(u8, payload_bytes) };
        errdefer allocator.free(self.data);
        for (self.data, 0..) |*byte, index| byte.* = @truncate((index *% 131) ^ (index >> 11));
        var writer: Io.Writer = .fixed(&self.source);
        try writer.print("d4:infod6:lengthi{d}e4:name1:p12:piece lengthi{d}e6:pieces{d}:", .{
            payload_bytes,
            payload_piece_bytes,
            payload_pieces * 20,
        });
        for (0..payload_pieces) |piece| {
            var digest: [20]u8 = undefined;
            const bytes = self.data[piece * payload_piece_bytes ..][0..payload_piece_bytes];
            std.crypto.hash.Sha1.hash(bytes, &digest, .{});
            try writer.writeAll(&digest);
        }
        try writer.writeAll("ee");
        self.source_len = writer.end;
        return self;
    }

    fn torrent(self: *const Payload) []const u8 {
        return self.source[0..self.source_len];
    }

    fn info_hash(self: *const Payload) [20]u8 {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(self.source["d4:info".len .. self.source_len - 1], &hash, .{});
        return hash;
    }

    fn start_download(
        self: *const Payload,
        fixture: *capacity.Fixture,
    ) !u32 {
        var magnet: [96]u8 = undefined;
        var path: [engine_module.path_bytes_max]u8 = undefined;
        return fixture.engine.start(.{
            .magnet = try std.fmt.bufPrint(&magnet, "magnet:?xt=urn:btih:{s}", .{
                std.fmt.bytesToHex(self.info_hash(), .lower),
            }),
            .torrent = self.torrent(),
            .output_path = try fixture.path("out", &path),
            .timeout_ms = 60000,
            .peer_timeout_ms = 30000,
            .keep_discovering = true,
        });
    }

    fn expect_file(self: *const Payload, fixture: *capacity.Fixture) !void {
        const io = testing_io;
        const file = try fixture.temporary.dir.openFile(io, "out", .{});
        defer file.close(io);
        const written = try std.testing.allocator.alloc(u8, payload_bytes);
        defer std.testing.allocator.free(written);
        try std.testing.expectEqual(payload_bytes, try file.readPositionalAll(io, written, 0));
        try std.testing.expectEqualSlices(u8, self.data, written);
    }
};

fn wait_peers(engine: *Engine, handle: u32, count: u32) !void {
    for (0..polls_max) |_| {
        engine.tick();
        if ((try engine.torrent_status(handle)).num_peers == count) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

const HeldSeed = struct {
    server: Io.net.Server,
    payload: *const Payload,
    release: Io.Event = .unset,
    handshakes: std.atomic.Value(u32) = .init(0),
    blocks_sent: std.atomic.Value(u32) = .init(0),

    fn run(self: *HeldSeed) anyerror!void {
        const io = testing_io;
        while (true) {
            const stream = try self.server.accept(io);
            defer stream.close(io);
            self.serve(stream) catch |err| if (err == error.Canceled) return err;
        }
    }

    fn serve(self: *HeldSeed, stream: Io.net.Stream) !void {
        var frame: [17 * 1024]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{
                .io = testing_io,
                .stream = stream,
                .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(30) } },
            },
            .frame = &frame,
            .layout = .{
                .piece_count = payload_pieces,
                .piece_length_bytes = payload_piece_bytes,
                .last_piece_length_bytes = payload_piece_bytes,
            },
        };
        try channel.exchange_handshake(.{
            .info_hash = self.payload.info_hash(),
            .peer_id = @splat(7),
        });
        _ = self.handshakes.fetchAdd(1, .acq_rel);
        try channel.send(.{ .bitfield = &@as([payload_pieces / 8]u8, @splat(0xff)) });
        try self.release.wait(testing_io);
        try channel.send(.unchoke);
        while (true) switch (try channel.receive()) {
            .request => |request| {
                const begin = request.piece_index * payload_piece_bytes + request.begin_bytes;
                try channel.send(.{ .piece = .{
                    .piece_index = request.piece_index,
                    .begin_bytes = request.begin_bytes,
                    .block = self.payload.data[begin..][0..request.length_bytes],
                } });
                _ = self.blocks_sent.fetchAdd(1, .acq_rel);
            },
            else => {},
        };
    }

    fn wait_sent(self: *const HeldSeed) !void {
        for (0..polls_max) |_| {
            if (self.blocks_sent.load(.acquire) != 0) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }
};

fn expect_held_back(engine: *Engine, handle: u32) !void {
    for (0..40) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        try std.testing.expectEqual(@as(u64, 0), status.total_wanted_done_bytes);
        try std.testing.expectEqual(@as(u32, 1), status.num_peers);
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
}

fn wait_downloaded(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        if (status.total_wanted_done_bytes == payload_bytes) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine commit limit: a v1 download without memory for blocks keeps its peer and ends exact" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    const payload: Payload = try .init(std.testing.allocator);
    defer std.testing.allocator.free(payload.data);
    var seeder: HeldSeed = .{
        .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(testing_io, .{}),
        .payload = &payload,
    };
    defer seeder.server.deinit(testing_io);
    var serving = try testing_io.concurrent(HeldSeed.run, .{&seeder});
    defer serving.cancel(testing_io) catch {};
    var leecher: capacity.Fixture = undefined;
    try leecher.init(.{ .transfers_limit = 1, .download_peers_max = 40 });
    defer leecher.deinit();
    const handle = try payload.start_download(&leecher);
    _ = try leecher.engine.connect_peer(handle, seeder.server.socket.address);
    try wait_peers(leecher.engine, handle, 1);
    try limit.allow(256 * 1024);
    seeder.release.set(testing_io);
    try seeder.wait_sent();
    try expect_held_back(leecher.engine, handle);
    try limit.lift();
    try wait_downloaded(leecher.engine, handle);
    try payload.expect_file(&leecher);
    try std.testing.expectEqual(@as(u32, 1), seeder.handshakes.load(.acquire));
    const controls = &leecher.engine.slots[0].resume_controls;
    try std.testing.expectEqual(@as(usize, 0), controls.bans.count());
}
