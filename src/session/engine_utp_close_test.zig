const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");

const Engine = engine_module.Engine;
const payload_bytes = 4 * 1024 * 1024;
const piece_bytes = 16 * 1024;
const pieces_count = payload_bytes / piece_bytes;
const poll_ms = 5;
const polls_max = 4000;
const close_ms_max = if (builtin.os.tag == .windows) 10000 else 5000;
const busy_workers = if (builtin.os.tag == .windows) 4 else 64;

const Fixture = struct {
    temporary: std.testing.TmpDir,
    seeder: *Engine,
    leecher: *Engine,
    info: [pieces_count * 20 + 128]u8,
    torrent: [pieces_count * 20 + 160]u8,

    fn open_engine() !*Engine {
        const engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(engine);
        engine.prepare();
        try engine.init_with_options(.{ .transfers_limit = 2 });
        return engine;
    }

    fn init(self: *Fixture) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.seeder = try open_engine();
        errdefer self.close(self.seeder);
        self.leecher = try open_engine();
    }

    fn close(_: *Fixture, engine: *Engine) void {
        engine.deinit();
        std.testing.allocator.destroy(engine);
    }

    fn deinit(self: *Fixture) void {
        self.close(self.leecher);
        self.close(self.seeder);
        self.temporary.cleanup();
    }

    fn write_payload(self: *Fixture) ![]const u8 {
        const bytes = try std.testing.allocator.alloc(u8, payload_bytes);
        defer std.testing.allocator.free(bytes);
        for (bytes, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% index / 257);
        try self.temporary.dir.writeFile(testing_io, .{ .sub_path = "utp", .data = bytes });
        const head = try std.fmt.bufPrint(
            &self.info,
            "d6:lengthi{d}e4:name3:utp12:piece lengthi{d}e6:pieces{d}:",
            .{ payload_bytes, piece_bytes, pieces_count * 20 },
        );
        for (0..pieces_count) |index| {
            const piece = bytes[index * piece_bytes ..][0..piece_bytes];
            const digest = self.info[head.len + index * 20 ..][0..20];
            std.crypto.hash.Sha1.hash(piece, digest, .{});
        }
        const length = head.len + pieces_count * 20;
        self.info[length] = 'e';
        return self.info[0 .. length + 1];
    }
};

fn wait_listening(engine: *Engine, handle: u32) !u16 {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding)
            return snapshot.network.bound_address.?.getPort();
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_moving(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        const verified = snapshot.progress.verified_bytes;
        if (verified >= 4 * piece_bytes and verified < payload_bytes) return;
        if (verified == payload_bytes) return error.TransferEndedEarly;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn expect_close_bounded(engine: *Engine) !void {
    const io = testing_io;
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    try engine.close();
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - started_ms;
    if (elapsed_ms >= close_ms_max) {
        std.debug.print("engine close took {d} ms, bound {d} ms\n", .{ elapsed_ms, close_ms_max });
        return error.Timeout;
    }
}

fn burn(stop: *std.atomic.Value(bool)) void {
    var value: u64 = 1;
    while (!stop.load(.monotonic)) value = value *% 6364136223846793005 +% 1;
    std.mem.doNotOptimizeAway(value);
}

const Closing = enum { leecher_first, seeder_first };

fn close_case(closing: Closing) !void {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init();
    defer fixture.deinit();
    const info = try fixture.write_payload();
    const torrent = try std.fmt.bufPrint(&fixture.torrent, "d4:info{s}e", .{info});
    var parent: [engine_module.path_bytes_max]u8 = undefined;
    const parent_len = try fixture.temporary.dir.realPath(testing_io, &parent);
    var source: [engine_module.path_bytes_max]u8 = undefined;
    var output: [engine_module.path_bytes_max]u8 = undefined;
    const limit: i32 = 256 * 1024;
    _ = try fixture.seeder.set_rate_limits(0, .{ .upload_limit_bytes_s = limit });
    _ = try fixture.leecher.set_rate_limits(0, .{ .download_limit_bytes_s = limit });
    const seed = try fixture.seeder.start_seed(.{
        .torrent = torrent,
        .source_path = try std.fmt.bufPrint(&source, "{s}/utp", .{parent[0..parent_len]}),
        .announce_trackers = false,
        .transport = .utp,
    });
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &hash, .{});
    var magnet: [128]u8 = undefined;
    const handle = try fixture.leecher.start(.{
        .magnet = try std.fmt.bufPrint(&magnet, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
            std.fmt.bytesToHex(hash, .lower),
            try wait_listening(fixture.seeder, seed),
        }),
        .torrent = torrent,
        .output_path = try std.fmt.bufPrint(&output, "{s}/out", .{parent[0..parent_len]}),
        .transport = .utp,
        .transport_fallback = false,
        .timeout_ms = 60000,
    });
    try wait_moving(fixture.leecher, handle);
    var stop: std.atomic.Value(bool) = .init(false);
    var threads: [busy_workers]std.Thread = undefined;
    var spawned: usize = 0;
    defer for (threads[0..spawned]) |thread| thread.join();
    defer stop.store(true, .release);
    while (spawned < busy_workers) : (spawned += 1)
        threads[spawned] = try std.Thread.spawn(.{}, burn, .{&stop});
    _ = fixture.leecher.runtime.retire_idle();
    _ = fixture.seeder.runtime.retire_idle();
    const first = if (closing == .leecher_first) fixture.leecher else fixture.seeder;
    const second = if (closing == .leecher_first) fixture.seeder else fixture.leecher;
    try expect_close_bounded(first);
    try expect_close_bounded(second);
}

test "engine uTP close: active download closes within its bound under CPU load" {
    try close_case(.leecher_first);
}

test "engine uTP close: active seed closes within its bound under CPU load" {
    try close_case(.seeder_first);
}

fn idle_pages_test_slot(engine: *Engine) !void {
    for (0..5) |_| {
        const slot = try engine.commit_slot();
        slot.state = .paused;
    }
    try std.testing.expectEqual(@as(usize, 5), engine.slots.len);
    const middle = &engine.slots[2];
    middle.path_length = 9;
    middle.state = .empty;
    engine.slots[4].state = .empty;
    engine.recycle_slot(&engine.slots[2]);
    try std.testing.expectEqual(@as(usize, 4), engine.slots.len);
    try std.testing.expectEqual(@as(usize, 0), middle.path_length);
    try std.testing.expect(middle.memory.files.len != 0);
    for (engine.slots) |*slot| slot.state = .empty;
    engine.recycle_slot(&engine.slots[0]);
    try std.testing.expectEqual(@as(usize, 0), engine.slots.len);
}

test "engine capacity: 4096 slots and the peer ceiling commit nothing before first use" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{
        .transfers_limit = 4096,
        .active_transfers_max = 32,
        .download_peers_max = 64,
        .seed_connections_max = 128,
    });
    defer engine.deinit();
    try std.testing.expectEqual(@as(usize, 0), engine.slots.len);
    try std.testing.expect(engine.runtime.workers > 1000);
    try std.testing.expect(engine.runtime.threads_live() < 16);
    try std.testing.expectEqual(@as(u32, 0), engine.active_pool.used);
    try idle_pages_test_slot(engine);
}
