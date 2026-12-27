const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");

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

const CommitLimit = struct {
    job: windows.HANDLE,

    fn init() !CommitLimit {
        const job = CreateJobObjectW(null, null) orelse return error.SystemResources;
        errdefer windows.CloseHandle(job);
        if (AssignProcessToJobObject(job, windows.GetCurrentProcess()) == 0)
            return error.SystemResources;
        return .{ .job = job };
    }

    fn deinit(self: CommitLimit) void {
        self.lift() catch {};
        windows.CloseHandle(self.job);
    }

    fn allow(self: CommitLimit, extra_bytes: usize) !void {
        return self.apply(.{
            .flags = limit_process_memory,
            .process_memory_bytes = try committed_bytes() + extra_bytes,
        });
    }

    fn lift(self: CommitLimit) !void {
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
    for ([_]usize{ 100 * mib, 380 * mib }, "bc") |extra_bytes, name| {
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
