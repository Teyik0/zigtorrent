const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");

const Engine = engine_module.Engine;
const torrents_count = 30;
const mib = 1024 * 1024;

const Usage = struct { commit: usize = 0, commit_peak: usize = 0, resident: usize = 0 };

fn usage() Usage {
    if (comptime builtin.os.tag != .windows) return .{};
    const windows = std.os.windows;
    var counters: windows.PROCESS.VM_COUNTERS = undefined;
    const status = windows.ntdll.NtQueryInformationProcess(
        windows.GetCurrentProcess(),
        .VmCounters,
        &counters,
        @sizeOf(windows.PROCESS.VM_COUNTERS),
        null,
    );
    if (status != .SUCCESS) return .{};
    return .{
        .commit = counters.PagefileUsage,
        .commit_peak = counters.PeakPagefileUsage,
        .resident = counters.WorkingSetSize,
    };
}

const Probe = struct {
    label: []const u8,
    since: Io.Timestamp,

    fn begin(label: []const u8) Probe {
        return .{ .label = label, .since = Io.Clock.awake.now(testing_io) };
    }

    fn step(self: *Probe, name: []const u8) void {
        const spent = self.since.durationTo(Io.Clock.awake.now(testing_io)).toMicroseconds();
        testing_io.sleep(.fromMilliseconds(300), .awake) catch {};
        const used = usage();
        std.debug.print("probe {s} {s} us={d} commit_mib={d} peak_mib={d} resident_mib={d}\n", .{
            self.label,             name,                 spent, used.commit / mib,
            used.commit_peak / mib, used.resident / mib,
        });
        self.since = Io.Clock.awake.now(testing_io);
    }
};

fn info_dict(index: usize, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &digest, .{});
    try writer.print("d6:lengthi3e4:name5:t{d:0>4}12:piece lengthi16384e6:pieces20:", .{index});
    try writer.writeAll(&digest);
    try writer.writeAll("e");
    return writer.buffered();
}

const Shape = struct { active: u16, seed_peers: u8, download_peers: u8 };

fn run(label: []const u8, shape: Shape) !void {
    const downloads = false;
    const network = false;
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    var parent: [engine_module.path_bytes_max]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var silent = try loopback.listen(io, .{});
    defer silent.deinit(io);
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    var probe: Probe = .begin(label);
    probe.step("start");
    engine.prepare();
    try engine.init_with_options(.{
        .transfers_limit = 4096,
        .transfers_capacity = 4096,
        .active_transfers_max = shape.active,
        .seed_connections_max = shape.seed_peers,
        .download_peers_max = shape.download_peers,
        .network_autostart = network,
        .dht_system_resolver = false,
        .dht_autostart = if (network) .{ .address_ip4 = loopback } else null,
    });
    probe.step("open");
    const report = try engine.storage_memory_report();
    std.debug.print("probe {s} workspace_mib={d}\n", .{ label, report.active_entry_bytes / mib });
    var handles: [torrents_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        var info: [192]u8 = undefined;
        const dict = try info_dict(index, &info);
        var source: [256]u8 = undefined;
        const torrent = try std.fmt.bufPrint(&source, "d4:info{s}e", .{dict});
        var path: [engine_module.path_bytes_max]u8 = undefined;
        if (downloads) {
            var digest: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(dict, &digest, .{});
            var uri: [128]u8 = undefined;
            const root = parent[0..parent_len];
            handle.* = try engine.start(.{
                .magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{x}", .{&digest}),
                .torrent = torrent,
                .output_path = try std.fmt.bufPrint(&path, "{s}/d{d}", .{ root, index }),
                .dynamic_selection = true,
                .keep_discovering = true,
                .timeout_ms = std.math.maxInt(u32),
            });
            _ = engine.connect_peer(handle.*, silent.socket.address) catch |err| {
                if (index == 0) std.debug.print("probe connect {s}\n", .{@errorName(err)});
            };
        } else {
            handle.* = try engine.start_seed(.{
                .torrent = torrent,
                .source_path = try std.fmt.bufPrint(&path, "{s}/a", .{parent[0..parent_len]}),
                .announce_trackers = false,
            });
        }
        if (index == 0) probe.step("one");
    }
    probe.step("thirty");
    try io.sleep(.fromMilliseconds(1000), .awake);
    engine.tick();
    probe.step("thirty_settled");
    std.debug.print("probe {s} active_used={d}\n", .{ label, engine.active_pool.used });
    for (handles) |handle| _ = try engine.request_pause(handle);
    engine.tick();
    probe.step("paused");
    for (handles) |handle| _ = try engine.request_resume(handle);
    engine.tick();
    probe.step("resumed");
    for (handles) |handle| try engine.remove(handle);
    probe.step("removed");
    for (&handles, 0..) |*handle, index| {
        var info: [192]u8 = undefined;
        const dict = try info_dict(index, &info);
        var source: [256]u8 = undefined;
        var path: [engine_module.path_bytes_max]u8 = undefined;
        handle.* = try engine.start_seed(.{
            .torrent = try std.fmt.bufPrint(&source, "d4:info{s}e", .{dict}),
            .source_path = try std.fmt.bufPrint(&path, "{s}/a", .{parent[0..parent_len]}),
            .announce_trackers = false,
        });
    }
    probe.step("added_again");
    try engine.close();
    probe.step("closed");
}

test "windows memory probe" {
    try run("a_32x128x64", .{ .active = 32, .seed_peers = 128, .download_peers = 64 });
    try run("b_32x32x64", .{ .active = 32, .seed_peers = 32, .download_peers = 64 });
    try run("c_32x32x32", .{ .active = 32, .seed_peers = 32, .download_peers = 32 });
    try run("d_12x128x64", .{ .active = 12, .seed_peers = 128, .download_peers = 64 });
}
