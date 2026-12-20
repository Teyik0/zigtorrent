const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const Engine = engine_module.Engine;
const alerts = engine_module.alerts;

const piece_bytes = 16384;
const pieces_count = 1200;
const deadlines_capacity = 1100;
const data_bytes = piece_bytes * pieces_count;
const source_bytes_max = 256 + pieces_count * 20;
const poll_ms = 2;
const polls_max = 30000;

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,
    data: []u8 = &.{},
    source: []u8 = &.{},
    source_len: usize = 0,
    uri: [192]u8 = undefined,
    uri_len: usize = 0,

    fn init(self: *Fixture) !void {
        const allocator = std.testing.allocator;
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.data = try allocator.alloc(u8, data_bytes);
        errdefer allocator.free(self.data);
        self.source = try allocator.alloc(u8, source_bytes_max);
        errdefer allocator.free(self.source);
        self.engine = try allocator.create(Engine);
        errdefer allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{
            .transfers_limit = 2,
            .piece_deadlines_max = deadlines_capacity,
        });
        errdefer self.engine.deinit();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
        try self.write_seed();
    }

    fn deinit(self: *Fixture) void {
        const allocator = std.testing.allocator;
        self.engine.deinit();
        allocator.destroy(self.engine);
        allocator.free(self.source);
        allocator.free(self.data);
        self.temporary.cleanup();
    }

    fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], name });
    }

    fn write_seed(self: *Fixture) !void {
        const io = testing_io;
        for (self.data, 0..) |*byte, index| byte.* = @truncate(index *% 13 +% (index >> 14));
        try self.temporary.dir.createDir(io, "seed", .default_dir);
        var seed_dir = try self.temporary.dir.openDir(io, "seed", .{});
        defer seed_dir.close(io);
        try seed_dir.writeFile(io, .{ .sub_path = "big", .data = self.data });
        var writer: Io.Writer = .fixed(self.source);
        try writer.print("d4:infod6:lengthi{d}e4:name3:big12:piece lengthi{d}e6:pieces{d}:", .{
            data_bytes,
            piece_bytes,
            pieces_count * 20,
        });
        for (0..pieces_count) |index| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(self.data[index * piece_bytes ..][0..piece_bytes], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        self.source_len = writer.end;
    }

    fn start_seed(self: *Fixture) !void {
        var seed_path: [engine_module.path_bytes_max]u8 = undefined;
        const handle = try self.engine.start_seed(.{
            .torrent = self.source[0..self.source_len],
            .source_path = try self.path("seed/big", &seed_path),
            .announce_trackers = false,
        });
        const port = try wait_seed_port(self.engine, handle);
        const torrent = try self.engine.metadata(handle);
        const uri = try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
            std.fmt.bytesToHex(&torrent.info_hash, .lower),
            port,
        });
        self.uri_len = uri.len;
    }

    fn start(self: *Fixture) !u32 {
        var output_path: [engine_module.path_bytes_max]u8 = undefined;
        return self.engine.start(.{
            .magnet = self.uri[0..self.uri_len],
            .torrent = self.source[0..self.source_len],
            .output_path = try self.path("download", &output_path),
            .timeout_ms = 60000,
            .defer_storage = true,
        });
    }
};

fn wait_seed_port(engine: *Engine, handle: u32) !u16 {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding)
            return snapshot.network.bound_address.?.getPort();
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_metadata(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        if (engine.metadata(handle)) |_| return else |err| {
            if (err != error.MetadataNotReady) return err;
        }
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

const Observed = struct {
    first_finished: ?u32 = null,
    reads: u32 = 0,

    fn drain(self: *Observed, engine: *Engine, handle: u32) !void {
        var buffer: [alerts.pop_max]alerts.Alert = undefined;
        while (true) {
            const popped = try engine.pop_alerts(&buffer);
            for (popped.alerts) |alert| {
                if (alert.handle != handle) continue;
                if (alert.kind == .piece_finished and self.first_finished == null)
                    self.first_finished = alert.payload.piece;
                if (alert.kind == .read_piece) self.reads += 1;
            }
            if (popped.pending == 0) return;
        }
    }
};

fn wait_complete(engine: *Engine, handle: u32, observed: *Observed) !void {
    for (0..polls_max) |_| {
        try observed.drain(engine, handle);
        engine.completion(handle) catch |err| {
            if (err != error.TransferNotFinished) return err;
            try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
            continue;
        };
        return observed.drain(engine, handle);
    }
    return error.Timeout;
}

fn set_deadlines(engine: *Engine, handle: u32) !void {
    for (0..deadlines_capacity) |offset| {
        const piece_index: u32 = @intCast(pieces_count - 1 - offset);
        try engine.set_piece_deadline(handle, .{
            .piece_index = piece_index,
            .deadline_ms = @intCast(offset * 10),
            .alert_when_available = offset % 100 == 0,
        });
    }
    try std.testing.expectError(error.TooManyDeadlines, engine.set_piece_deadline(handle, .{
        .piece_index = 0,
        .deadline_ms = 0,
    }));
    try engine.set_piece_deadline(handle, .{
        .piece_index = pieces_count - 1,
        .deadline_ms = 0,
        .alert_when_available = true,
    });
}

test "engine piece deadlines: more than a thousand deadlines drive a live download in order" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var settings = engine.session_settings();
    settings.alert_mask = alerts.mask_all;
    try engine.apply_settings(settings);
    try fixture.start_seed();
    const handle = try fixture.start();
    try wait_metadata(engine, handle);
    try set_deadlines(engine, handle);
    _ = try engine.pause(handle);
    _ = try engine.resume_transfer(handle);
    try wait_metadata(engine, handle);
    _ = try engine.admit_storage(handle);
    var observed: Observed = .{};
    try wait_complete(engine, handle, &observed);
    const first = observed.first_finished orelse return error.TestUnexpectedResult;
    try std.testing.expect(first >= pieces_count - 64);
    try std.testing.expectEqual(@as(u32, deadlines_capacity / 100), observed.reads);
    for (0..pieces_count) |index| {
        try std.testing.expect(try engine.have_piece(handle, @intCast(index)));
    }
    try engine.clear_piece_deadlines(handle);
    try engine.remove(handle);
}

test "engine piece deadlines: capacity is validated at startup against the compile ceiling" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try std.testing.expectError(error.InvalidCapacity, engine.init_with_options(.{
        .piece_deadlines_max = engine_module.piece_controls.deadlines_max + 1,
    }));
    engine.prepare();
    try std.testing.expectError(error.InvalidCapacity, engine.init_with_options(.{
        .piece_deadlines_max = 0,
    }));
}
