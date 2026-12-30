const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;

pub const std_options: std.Options = .{ .signal_stack_size = null };

const Engine = zigtorrent.engine.Engine;
const Mode = enum { finish, save, pause, once, close };

const Session = struct {
    engine: *Engine,
    io: Io,
    handle: u32,
    resume_path: []const u8,
    resume_bytes: []u8,
    pause_max_ms: i64 = 0,
    resume_max_ms: i64 = 0,
    pauses: u32 = 0,
    resumed_at: ?Io.Timestamp = null,

    fn save(self: *Session) !void {
        self.engine.lock_calls();
        defer self.engine.unlock_calls();
        const bytes = self.engine.save_resume_data(self.handle, self.resume_bytes) catch return;
        var name: [256]u8 = undefined;
        const temporary = try std.fmt.bufPrint(&name, "{s}.new", .{self.resume_path});
        const cwd = Io.Dir.cwd();
        try cwd.writeFile(self.io, .{ .sub_path = temporary, .data = bytes });
        try Io.Dir.rename(cwd, temporary, cwd, self.resume_path, self.io);
    }

    fn pause_once(self: *Session, gap_ms: i64) !void {
        self.engine.lock_calls();
        defer self.engine.unlock_calls();
        if ((try self.engine.snapshot(self.handle)).state != .running) return;
        self.pauses += 1;
        std.debug.print("pausing {d}\n", .{self.pauses});
        const started = Io.Clock.awake.now(self.io);
        const paused = try self.engine.pause(self.handle);
        const paused_ms: i64 = @intCast(@divTrunc(started.untilNow(self.io, .awake).nanoseconds, 1000000));
        self.pause_max_ms = @max(self.pause_max_ms, paused_ms);
        std.debug.print("pause {d} took {d} ms\n", .{ self.pauses, paused_ms });
        if (paused.state != .paused) return;
        if (gap_ms != 0) try self.io.sleep(.fromMilliseconds(gap_ms), .awake);
        const again = Io.Clock.awake.now(self.io);
        _ = try self.engine.resume_transfer(self.handle);
        const resumed_ms: i64 = @intCast(@divTrunc(again.untilNow(self.io, .awake).nanoseconds, 1000000));
        self.resume_max_ms = @max(self.resume_max_ms, resumed_ms);
        self.resumed_at = Io.Clock.awake.now(self.io);
    }
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 8) return error.MissingArgument;
    const allocator = std.heap.page_allocator;
    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.InvalidMode;
    const step_ms = try std.fmt.parseInt(i64, args[2], 10);
    const peers = try std.fmt.parseInt(u8, args[7], 10);
    const cwd = Io.Dir.cwd();
    const source = try cwd.readFileAlloc(init.io, args[3], allocator, .limited(1 << 22));
    const again = std.mem.eql(u8, args[6], "again");
    const restored: []const u8 = if (!again) &.{} else cwd.readFileAlloc(
        init.io,
        args[5],
        allocator,
        .limited(1 << 24),
    ) catch |err| switch (err) {
        error.FileNotFound => &.{},
        else => return err,
    };
    var uri_bytes: [128]u8 = undefined;
    const uri = try magnet(source, &uri_bytes);
    const engine = &(try zigtorrent.lazy_memory.alloc(allocator, Engine, 1))[0];
    zigtorrent.lazy_memory.assign_defaults(allocator, Engine, engine);
    try engine.init_with_options(.{
        .network_autostart = false,
        .download_peers_max = 64,
        .active_transfers_max = 4,
        .transfers_capacity = 32,
        .transfers_limit = 32,
    });
    var settings: zigtorrent.engine.network_settings.Settings = .{};
    settings.allow_multiple_connections_per_ip = true;
    settings.encryption.out_policy = .disabled;
    try engine.apply_settings(settings);
    const io = engine.runtime.io();
    const started = Io.Clock.awake.now(io);
    const handle = try engine.start(.{
        .magnet = uri,
        .torrent = source,
        .output_path = args[4],
        .timeout_ms = 600000,
        .keep_discovering = true,
        .resume_existing = again,
        .resume_data = restored,
        .swarm = .{ .peers_max = 64 },
    });
    for (0..peers) |index| {
        const address: Io.net.IpAddress = .{ .ip4 = .{
            .bytes = .{ 127, 0, 0, if (@import("builtin").os.tag == .macos) 1 else @intCast(index + 2) },
            .port = @intCast(21000 + index),
        } };
        for (0..2000) |_| {
            engine.lock_calls();
            const joined = engine.connect_peer(handle, address);
            engine.unlock_calls();
            _ = joined catch |err| {
                if (err == error.TransferNotRunning or err == error.PeerBanned) break;
                try io.sleep(.fromMilliseconds(1), .awake);
                continue;
            };
            break;
        } else return error.PeerNotAdded;
    }
    var session: Session = .{
        .engine = engine,
        .io = io,
        .handle = handle,
        .resume_path = args[5],
        .resume_bytes = try allocator.alloc(u8, engine.resume_bytes_capacity()),
    };
    const end = try drive(&session, mode, step_ms, started);
    const elapsed_ns = started.untilNow(io, .awake).nanoseconds;
    var output: [160]u8 = undefined;
    const after_ns = if (session.resumed_at) |at| at.untilNow(io, .awake).nanoseconds else 0;
    const after_ms: i64 = @intCast(@divTrunc(after_ns, 1000000));
    const seconds = @as(f64, @floatFromInt(elapsed_ns)) / std.time.ns_per_s;
    const line = try std.fmt.bufPrint(&output, "{s} {d} {d} {d} {d} {d}\n", .{
        end,                   seconds,        session.pause_max_ms,
        session.resume_max_ms, session.pauses, after_ms,
    });
    try Io.File.stdout().writeStreamingAll(init.io, line);
    std.process.exit(0);
}

fn drive(session: *Session, mode: Mode, step_ms: i64, started: Io.Timestamp) ![]const u8 {
    var pauses: u32 = 0;
    var paused_mib: u64 = 0;
    var last = started;
    while (true) {
        session.engine.lock_calls();
        const observed = session.engine.snapshot(session.handle);
        session.engine.unlock_calls();
        const snapshot = try observed;
        if (snapshot.state == .complete) return "complete";
        if (snapshot.state == .failed) return snapshot.error_name;
        const done_mib = snapshot.wanted.done_bytes >> 20;
        if (mode == .pause) {
            if (done_mib < paused_mib + 12 + 4 * (pauses % 4)) {
                try session.io.sleep(.fromMicroseconds(500), .awake);
                continue;
            }
            paused_mib = done_mib;
            try session.io.sleep(.fromMilliseconds(7 * (pauses % 9)), .awake);
        }
        const waited_ns = last.untilNow(session.io, .awake).nanoseconds;
        if (waited_ns >= step_ms * std.time.ns_per_ms) {
            last = Io.Clock.awake.now(session.io);
            switch (mode) {
                .finish => {},
                .save => try session.save(),
                .pause => if (pauses < 300) {
                    pauses += 1;
                    try session.pause_once(0);
                },
                .once => if (pauses < 1) {
                    pauses += 1;
                    try session.pause_once(500);
                },
                .close => {
                    try session.save();
                    session.engine.close() catch |err| return @errorName(err);
                    return "closed";
                },
            }
        }
        try session.io.sleep(.fromMicroseconds(500), .awake);
    }
}

fn magnet(source: []const u8, output: []u8) ![]const u8 {
    const key = std.mem.find(u8, source, "4:info") orelse return error.MissingInfo;
    const info_start = key + "4:info".len;
    if (std.mem.findLast(u8, source, "12:piece layers")) |layers| {
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(source[info_start..layers], &hash, .{});
        const text = std.fmt.bytesToHex(&hash, .lower);
        return std.fmt.bufPrint(output, "magnet:?xt=urn:btmh:1220{s}", .{text});
    }
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source[info_start .. source.len - 1], &hash, .{});
    const text = std.fmt.bytesToHex(&hash, .lower);
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}", .{text});
}
