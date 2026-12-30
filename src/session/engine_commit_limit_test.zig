const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const capacity = @import("engine_capacity_test.zig");
const seed = @import("seed.zig");
const piece_blocks = @import("piece_blocks.zig");
const tcp = @import("../net/tcp.zig");
const merkle = @import("../torrent/merkle.zig");
const wire = @import("../peer/message.zig");

const Engine = engine_module.Engine;
const windows = std.os.windows;
const mib = 1024 * 1024;
const poll_ms = 5;
const polls_max = 6000;
const spare_bytes = piece_blocks.spare_bytes_len;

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
        piece_blocks.refusals_tested.store(0, .monotonic);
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
    peer.download(testing_io, hash, 9) catch |err| switch (@as(anyerror, err)) {
        error.EndOfStream,
        error.TruncatedFrame,
        error.ConnectionResetByPeer,
        error.ConnectionAborted,
        error.BrokenPipe,
        => return,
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

const Shape = struct {
    piece_bytes: u32 = 64 * 1024,
    pieces: u32 = 32,
    hybrid: bool = false,
    salt: u8 = 0,
    first_file_pieces: u32 = 0,
};

const Payload = struct {
    shape: Shape,
    data: []u8,
    source: [16 * 1024]u8 = undefined,
    source_len: usize = 0,
    info_end: usize = 0,

    fn init(allocator: std.mem.Allocator, shape: Shape) !Payload {
        const bytes_len = @as(usize, shape.pieces) * shape.piece_bytes;
        var self: Payload = .{ .shape = shape, .data = try allocator.alloc(u8, bytes_len) };
        errdefer allocator.free(self.data);
        for (self.data, 0..) |*byte, index|
            byte.* = @truncate((index *% 131) ^ (index >> 11) ^ shape.salt);
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod");
        if (shape.hybrid) try self.write_tree(&writer);
        try self.write_files(&writer);
        if (shape.hybrid) try writer.writeAll("12:meta versioni2e");
        try writer.print("4:name1:p12:piece lengthi{d}e6:pieces{d}:", .{
            shape.piece_bytes,
            shape.pieces * 20,
        });
        for (0..shape.pieces) |index| {
            var digest: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(self.piece(index), &digest, .{});
            try writer.writeAll(&digest);
        }
        try writer.writeAll("e");
        self.info_end = writer.end;
        if (shape.hybrid) try self.write_layers(&writer);
        try writer.writeAll("e");
        self.source_len = writer.end;
        return self;
    }

    fn write_tree(self: *const Payload, writer: *Io.Writer) !void {
        try writer.writeAll("9:file treed");
        const first = self.first_file();
        if (first.len != 0) try write_leaf(writer, 'a', first);
        try write_leaf(writer, if (first.len != 0) 'b' else 'p', self.last_file());
        try writer.writeAll("e");
    }

    fn write_leaf(writer: *Io.Writer, name: u8, bytes: []const u8) !void {
        const root = try merkle.root(bytes);
        try writer.print("1:{c}d0:d6:lengthi{d}e11:pieces root32:", .{ name, bytes.len });
        try writer.writeAll(&root);
        try writer.writeAll("ee");
    }

    fn write_files(self: *const Payload, writer: *Io.Writer) !void {
        const first = self.first_file();
        const last = self.last_file();
        if (first.len == 0) return writer.print("6:lengthi{d}e", .{last.len});
        try writer.print("5:filesld6:lengthi{d}e4:pathl1:aeed6:lengthi{d}e4:pathl1:beee", .{
            first.len, last.len,
        });
    }

    fn write_layers(self: *const Payload, writer: *Io.Writer) !void {
        const file = self.last_file();
        const root = try merkle.root(file);
        try writer.writeAll("12:piece layersd32:");
        try writer.writeAll(&root);
        try writer.print("{d}:", .{(self.shape.pieces - self.shape.first_file_pieces) * 32});
        for (self.shape.first_file_pieces..self.shape.pieces) |index| {
            const hash = try merkle.piece_root(.{
                .bytes = self.piece(index),
                .file_length_bytes = file.len,
                .piece_length_bytes = self.shape.piece_bytes,
                .piece_index = index - self.shape.first_file_pieces,
            });
            try writer.writeAll(&hash);
        }
        try writer.writeAll("e");
    }

    fn first_file(self: *const Payload) []const u8 {
        return self.data[0 .. @as(usize, self.shape.first_file_pieces) * self.shape.piece_bytes];
    }

    fn last_file(self: *const Payload) []const u8 {
        return self.data[self.first_file().len..];
    }

    fn piece(self: *const Payload, index: usize) []const u8 {
        return self.data[index * self.shape.piece_bytes ..][0..self.shape.piece_bytes];
    }

    fn blocks(self: *const Payload) u32 {
        return @intCast(self.data.len / wire.block_bytes_max);
    }

    fn torrent(self: *const Payload) []const u8 {
        return self.source[0..self.source_len];
    }

    fn info_hash(self: *const Payload) [20]u8 {
        const info = self.source["d4:info".len..self.info_end];
        if (self.shape.hybrid) {
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
            return hash[0..20].*;
        }
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(info, &hash, .{});
        return hash;
    }

    fn start_download(self: *const Payload, fixture: *capacity.Fixture, name: []const u8) !u32 {
        var magnet: [96]u8 = undefined;
        var path: [engine_module.path_bytes_max]u8 = undefined;
        return fixture.engine.start(.{
            .magnet = try std.fmt.bufPrint(&magnet, "magnet:?xt=urn:btih:{s}", .{
                std.fmt.bytesToHex(self.info_hash(), .lower),
            }),
            .torrent = self.torrent(),
            .output_path = try fixture.path(name, &path),
            .timeout_ms = 60000,
            .peer_timeout_ms = 30000,
            .keep_discovering = true,
            .dynamic_selection = self.shape.first_file_pieces != 0,
            .swarm = .{ .peers_max = 40 },
        });
    }

    fn start_hybrid(
        self: *const Payload,
        fixture: *capacity.Fixture,
        name: []const u8,
        address: Io.net.IpAddress,
    ) !u32 {
        var path: [engine_module.path_bytes_max]u8 = undefined;
        return fixture.engine.start_v2(.{
            .torrent = self.torrent(),
            .address = address,
            .output_path = try fixture.path(name, &path),
            .timeout_ms = 60000,
            .dynamic_selection = self.shape.first_file_pieces != 0,
        });
    }

    fn expect_file(self: *const Payload, fixture: *capacity.Fixture, name: []const u8) !void {
        const io = testing_io;
        const file = try fixture.temporary.dir.openFile(io, name, .{});
        defer file.close(io);
        const expected = self.last_file();
        const written = try std.testing.allocator.alloc(u8, expected.len);
        defer std.testing.allocator.free(written);
        try std.testing.expectEqual(expected.len, try file.readPositionalAll(io, written, 0));
        try std.testing.expect(std.mem.eql(u8, expected, written));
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
    quota: std.atomic.Value(u32) = .init(std.math.maxInt(u32)),
    withholding: std.atomic.Value(bool) = .init(false),

    fn init(payload: *const Payload, host: u8) !HeldSeed {
        const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, host }, .port = 0 } };
        return .{ .server = try address.listen(testing_io, .{}), .payload = payload };
    }

    fn run(self: *HeldSeed) anyerror!void {
        const io = testing_io;
        while (true) {
            const stream = try self.server.accept(io);
            defer stream.close(io);
            self.serve(stream) catch |err| if (err == error.Canceled) return err;
        }
    }

    fn serve(self: *HeldSeed, stream: Io.net.Stream) !void {
        const shape = self.payload.shape;
        var frame: [17 * 1024]u8 = undefined;
        @memset(&frame, 0);
        const channel: tcp.Channel = .{
            .network = .{
                .io = testing_io,
                .stream = stream,
                .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(60) } },
            },
            .frame = &frame,
            .layout = .{
                .piece_count = shape.pieces,
                .piece_length_bytes = shape.piece_bytes,
                .last_piece_length_bytes = shape.piece_bytes,
            },
        };
        try channel.exchange_handshake(.{
            .info_hash = self.payload.info_hash(),
            .peer_id = @splat(7),
        });
        _ = self.handshakes.fetchAdd(1, .acq_rel);
        const bits: [16]u8 = @splat(0xff);
        std.debug.assert(shape.pieces % 8 == 0 and shape.pieces / 8 <= bits.len);
        try channel.send(.{ .bitfield = bits[0 .. shape.pieces / 8] });
        try self.release.wait(testing_io);
        try channel.send(.unchoke);
        while (true) switch (try channel.receive()) {
            .request => |request| {
                if (try self.withheld(request)) continue;
                const bytes = self.payload.piece(request.piece_index);
                try channel.send(.{ .piece = .{
                    .piece_index = request.piece_index,
                    .begin_bytes = request.begin_bytes,
                    .block = bytes[request.begin_bytes..][0..request.length_bytes],
                } });
                _ = self.blocks_sent.fetchAdd(1, .acq_rel);
            },
            else => {},
        };
    }

    fn withheld(self: *HeldSeed, request: wire.Request) !bool {
        if (self.withholding.load(.acquire) and request.begin_bytes % withheld_step_bytes == 0)
            return true;
        while (self.quota.load(.acquire) == 0)
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        _ = self.quota.fetchSub(1, .acq_rel);
        return false;
    }
};

const withheld_step_bytes = 16 * wire.block_bytes_max;

const Seeders = struct {
    items: [seeders_max]HeldSeed = undefined,
    serving: [seeders_max]Io.Future(anyerror!void) = undefined,
    len: usize = 0,

    const seeders_max = 30;

    fn start(self: *Seeders, payload: *const Payload) !*HeldSeed {
        const seeder = &self.items[self.len];
        seeder.* = try .init(payload, @intCast(self.len + 1));
        errdefer seeder.server.deinit(testing_io);
        self.serving[self.len] = try testing_io.concurrent(HeldSeed.run, .{seeder});
        self.len += 1;
        return seeder;
    }

    fn deinit(self: *Seeders) void {
        for (self.items[0..self.len], self.serving[0..self.len]) |*seeder, *serving| {
            serving.cancel(testing_io) catch {};
            seeder.server.deinit(testing_io);
        }
    }

    fn release(self: *Seeders) void {
        for (self.items[0..self.len]) |*seeder| seeder.release.set(testing_io);
    }

    fn withhold(self: *Seeders, withholding: bool) void {
        for (self.items[0..self.len]) |*seeder| seeder.withholding.store(withholding, .release);
    }

    fn grant(self: *Seeders, quota: u32) void {
        for (self.items[0..self.len]) |*seeder| seeder.quota.store(quota, .release);
    }

    fn hold(self: *Seeders) void {
        for (self.items[0..self.len]) |*seeder| seeder.release.reset();
    }

    fn wait_sent(self: *const Seeders) !void {
        return self.wait_total("blocks_sent", 1);
    }

    fn wait_total(self: *const Seeders, comptime counter: []const u8, least: u32) !void {
        for (0..polls_max) |_| {
            if (self.total(counter) >= least) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn total(self: *const Seeders, comptime counter: []const u8) u32 {
        var sum: u32 = 0;
        for (self.items[0..self.len]) |*seeder| sum += @field(seeder, counter).load(.acquire);
        return sum;
    }
};

fn start_spare_threads() !void {
    var tasks: [8 * Seeders.seeders_max]Io.Future(Io.Cancelable!void) = undefined;
    var started: usize = 0;
    var never: Io.Event = .unset;
    defer for (tasks[0..started]) |*task| task.cancel(testing_io) catch {};
    while (started < tasks.len) : (started += 1)
        tasks[started] = try testing_io.concurrent(Io.Event.wait, .{ &never, testing_io });
}

fn expect_held_back(engine: *Engine, handle: u32, peers: u32, duration_ms: u32) !void {
    for (0..duration_ms / poll_ms) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        try std.testing.expectEqual(@as(u64, 0), status.total_wanted_done_bytes);
        try std.testing.expectEqual(peers, status.num_peers);
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
}

fn wait_downloaded(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        if (status.total_wanted_done_bytes == status.total_wanted_bytes) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_verified(engine: *Engine, handle: u32, bytes_len: u64) !void {
    for (0..polls_max) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        if (status.total_wanted_done_bytes >= bytes_len) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn expect_refusals() !void {
    try std.testing.expect(piece_blocks.refusals_tested.load(.monotonic) != 0);
}

test "engine commit limit: a v1 download without memory for blocks takes a peer and ends exact" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    const payload: Payload = try .init(std.testing.allocator, .{});
    defer std.testing.allocator.free(payload.data);
    var seeders: Seeders = .{};
    defer seeders.deinit();
    const first = try seeders.start(&payload);
    const second = try seeders.start(&payload);
    var leecher: capacity.Fixture = undefined;
    try leecher.init(.{ .transfers_limit = 1, .download_peers_max = 40 });
    defer leecher.deinit();
    const handle = try payload.start_download(&leecher, "out");
    _ = try leecher.engine.connect_peer(handle, first.server.socket.address);
    try wait_peers(leecher.engine, handle, 1);
    try start_spare_threads();
    try limit.allow(spare_bytes);
    _ = try leecher.engine.connect_peer(handle, second.server.socket.address);
    try wait_peers(leecher.engine, handle, 2);
    seeders.release();
    try seeders.wait_sent();
    try expect_held_back(leecher.engine, handle, 2, 200);
    try expect_refusals();
    try limit.lift();
    try wait_downloaded(leecher.engine, handle);
    try payload.expect_file(&leecher, "out");
    try std.testing.expectEqual(@as(u32, 2), seeders.total("handshakes"));
    const controls = &leecher.engine.slots[0].resume_controls;
    try std.testing.expectEqual(@as(usize, 0), controls.bans.count());
}

fn finish_thirty_peers(limit: CommitLimit) !u32 {
    const payload: Payload = try .init(std.testing.allocator, .{
        .piece_bytes = 2 * mib,
        .pieces = 16,
    });
    defer std.testing.allocator.free(payload.data);
    var seeders: Seeders = .{};
    defer seeders.deinit();
    for (0..Seeders.seeders_max) |_| _ = try seeders.start(&payload);
    var leecher: capacity.Fixture = undefined;
    try leecher.init(.{ .transfers_limit = 1, .download_peers_max = 40 });
    defer leecher.deinit();
    const handle = try payload.start_download(&leecher, "out");
    for (seeders.items[0..seeders.len]) |*seeder|
        _ = try leecher.engine.connect_peer(handle, seeder.server.socket.address);
    try wait_peers(leecher.engine, handle, Seeders.seeders_max);
    try start_spare_threads();
    try limit.allow(spare_bytes + 6 * mib);
    seeders.release();
    try wait_downloaded(leecher.engine, handle);
    const refusals = piece_blocks.refusals_tested.load(.monotonic);
    try limit.lift();
    try payload.expect_file(&leecher, "out");
    try std.testing.expectEqual(@as(u32, Seeders.seeders_max), seeders.total("handshakes"));
    try std.testing.expect(seeders.total("blocks_sent") <= 2 * payload.blocks());
    const controls = &leecher.engine.slots[0].resume_controls;
    try std.testing.expectEqual(@as(usize, 0), controls.bans.count());
    return refusals;
}

test "engine commit limit: thirty peers finish a v1 download while Windows still refuses memory" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    for (0..5) |_| if (try finish_thirty_peers(limit) != 0) return;
    return error.TestUnexpectedResult;
}

test "engine commit limit: two downloads with memory for one piece finish one after the other" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    const names = [_][]const u8{ "first", "second" };
    const files = [_][]const u8{ "first/p", "second/p" };
    var payloads: [names.len]Payload = undefined;
    for (&payloads, 1..) |*payload, salt| payload.* = try .init(std.testing.allocator, .{
        .piece_bytes = 8 * mib,
        .pieces = 8,
        .hybrid = true,
        .salt = @intCast(salt),
    });
    defer for (payloads) |payload| std.testing.allocator.free(payload.data);
    var seeders: Seeders = .{};
    defer seeders.deinit();
    var leecher: capacity.Fixture = undefined;
    try leecher.init(.{ .transfers_limit = names.len, .download_peers_max = 40 });
    defer leecher.deinit();
    var handles: [names.len]u32 = undefined;
    for (&handles, &payloads, names) |*handle, *payload, name| {
        const seeder = try seeders.start(payload);
        handle.* = try payload.start_hybrid(&leecher, name, seeder.server.socket.address);
        try wait_peers(leecher.engine, handle.*, 1);
    }
    try start_spare_threads();
    try limit.allow(spare_bytes + 13 * mib);
    seeders.release();
    for (handles) |handle| try wait_downloaded(leecher.engine, handle);
    try expect_refusals();
    try limit.lift();
    for (&payloads, files) |*payload, file| try payload.expect_file(&leecher, file);
}

test "engine commit limit: a hybrid piece larger than the memory waits and ends exact" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    const payload: Payload = try .init(std.testing.allocator, .{
        .piece_bytes = 2 * mib,
        .pieces = 8,
        .hybrid = true,
    });
    defer std.testing.allocator.free(payload.data);
    var seeders: Seeders = .{};
    defer seeders.deinit();
    const seeder = try seeders.start(&payload);
    var leecher: capacity.Fixture = undefined;
    try leecher.init(.{ .transfers_limit = 1, .download_peers_max = 40 });
    defer leecher.deinit();
    const handle = try payload.start_hybrid(&leecher, "out", seeder.server.socket.address);
    try wait_peers(leecher.engine, handle, 1);
    try start_spare_threads();
    try limit.allow(spare_bytes + mib + mib / 2);
    seeders.release();
    try seeders.wait_sent();
    try expect_held_back(leecher.engine, handle, 1, 3000);
    const sent_blocks = seeders.total("blocks_sent");
    try expect_held_back(leecher.engine, handle, 1, 2000);
    try std.testing.expectEqual(sent_blocks, seeders.total("blocks_sent"));
    try expect_refusals();
    try limit.lift();
    try wait_downloaded(leecher.engine, handle);
    try payload.expect_file(&leecher, "out/p");
}

fn wait_blocks_committed(engine: *Engine, blocks_len: u32) !void {
    const arena = engine.slots[0].active.?.head.download_arena.?;
    const committed_blocks = arena.piece_memory(&.{}).reserved.?.committed_blocks;
    for (0..polls_max) |_| {
        if (@atomicLoad(u32, committed_blocks, .monotonic) >= blocks_len) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn finish_after_selection_change(hybrid: bool) !void {
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    const payload: Payload = try .init(std.testing.allocator, .{
        .piece_bytes = 8 * mib,
        .pieces = 8,
        .hybrid = hybrid,
        .first_file_pieces = 1,
    });
    defer std.testing.allocator.free(payload.data);
    var seeders: Seeders = .{};
    defer seeders.deinit();
    for (0..restart_seeders) |_| _ = try seeders.start(&payload);
    var leecher: capacity.Fixture = undefined;
    try leecher.init(.{ .transfers_limit = 1, .download_peers_max = 40 });
    defer leecher.deinit();
    const address = seeders.items[0].server.socket.address;
    const handle = if (hybrid)
        try payload.start_hybrid(&leecher, "out", address)
    else
        try payload.start_download(&leecher, "out");
    for (seeders.items[@intFromBool(hybrid)..seeders.len]) |*seeder|
        _ = try leecher.engine.connect_peer(handle, seeder.server.socket.address);
    try wait_peers(leecher.engine, handle, restart_seeders);
    try start_spare_threads();
    seeders.withhold(true);
    seeders.release();
    try wait_blocks_committed(leecher.engine, 14 * mib / piece_blocks.block_bytes_len);
    try restart_with_little_memory(&leecher, handle, &seeders, limit);
    try wait_verified(leecher.engine, handle, payload.last_file().len);
    try limit.lift();
    try payload.expect_file(&leecher, "out/b");
}

const restart_seeders = 4;

fn restart_with_little_memory(
    leecher: *capacity.Fixture,
    handle: u32,
    seeders: *Seeders,
    limit: CommitLimit,
) !void {
    seeders.hold();
    const handshakes = seeders.total("handshakes");
    _ = try leecher.engine.set_file_priorities(handle, &.{ 0, 4 }, false);
    try seeders.wait_total("handshakes", handshakes + 1);
    seeders.withhold(false);
    seeders.grant(1);
    const sent_blocks = seeders.total("blocks_sent");
    seeders.release();
    try seeders.wait_total("blocks_sent", sent_blocks + 1);
    try testing_io.sleep(.fromMilliseconds(300), .awake);
    try limit.allow(5 * mib);
    seeders.grant(std.math.maxInt(u32));
}

test "engine commit limit: a v1 selection change keeps the memory the download already has" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    try finish_after_selection_change(false);
}

test "engine commit limit: a hybrid selection change keeps the memory the download already has" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    try finish_after_selection_change(true);
}
