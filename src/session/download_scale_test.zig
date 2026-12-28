const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const bencode = @import("../bencode.zig");
const swarm = @import("swarm.zig");
const seed = @import("seed.zig");
const seed_monitor = @import("seed_monitor.zig");
const download_peers = @import("download_peers.zig");
const resume_controls = @import("resume_controls.zig");
const stream = @import("stream.zig");

const release_build = builtin.mode != .debug;
const measured_bytes = if (release_build) 256 * 1024 * 1024 else 8 * 1024 * 1024;
const seed_start_poll_ms = 2;
const seed_start_ms_max = 120_000;
const seed_timeout_ms = 600_000;

const Scenario = struct {
    transport: tcp.Transport,
    seeds_count: u8,
    piece_bytes: u32,
    content_bytes: usize,
    label: []const u8,
    live: ?*stream.Live = null,
};

const Content = struct {
    data: []u8,
    hashes: []u8,
    info: []u8,
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,

    fn init(self: *Content, allocator: std.mem.Allocator, scenario: Scenario) !void {
        const pieces_count = scenario.content_bytes / scenario.piece_bytes;
        self.data = try allocator.alloc(u8, scenario.content_bytes);
        for (self.data, 0..) |*byte, index| byte.* = @truncate((index *% 131) ^ (index >> 11));
        self.hashes = try allocator.alloc(u8, pieces_count * 20);
        for (0..pieces_count) |piece| {
            const bytes = self.data[piece * scenario.piece_bytes ..][0..scenario.piece_bytes];
            std.crypto.hash.Sha1.hash(bytes, self.hashes[piece * 20 ..][0..20], .{});
        }
        self.info = try allocator.alloc(u8, self.hashes.len + 128);
    }

    fn deinit(self: *Content, allocator: std.mem.Allocator) void {
        allocator.free(self.info);
        allocator.free(self.hashes);
        allocator.free(self.data);
    }

    fn torrent(self: *Content, piece_bytes: u32) !torrent_module.Torrent {
        const info = try std.fmt.bufPrint(
            self.info,
            "d6:lengthi{d}e4:name1:x12:piece lengthi{d}e6:pieces{d}:{s}e",
            .{ self.data.len, piece_bytes, self.hashes.len, self.hashes },
        );
        return torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

const Seeds = struct {
    workspaces: []seed.Workspace,
    monitors: []seed_monitor.Monitor,
    tasks: []?Io.Future(anyerror!void),
    addresses: []Io.net.IpAddress,

    fn init(allocator: std.mem.Allocator, count: u8) !Seeds {
        const tasks = try allocator.alloc(?Io.Future(anyerror!void), count);
        @memset(tasks, null);
        const monitors = try allocator.alloc(seed_monitor.Monitor, count);
        for (monitors) |*monitor| monitor.* = .{};
        return .{
            .workspaces = try allocator.alloc(seed.Workspace, count),
            .monitors = monitors,
            .tasks = tasks,
            .addresses = try allocator.alloc(Io.net.IpAddress, count),
        };
    }

    fn deinit(self: *Seeds, allocator: std.mem.Allocator, io: Io) void {
        for (self.tasks) |*slot| {
            if (slot.*) |*task| task.cancel(io) catch {};
            slot.* = null;
        }
        allocator.free(self.addresses);
        allocator.free(self.tasks);
        allocator.free(self.monitors);
        allocator.free(self.workspaces);
    }

    const LaunchOptions = struct {
        torrent: torrent_module.Torrent,
        transport: tcp.Transport,
        source_path: []const u8,
        bans: ?*const resume_controls.Bans = null,
    };

    fn launch(self: *Seeds, io: Io, options: LaunchOptions) !void {
        for (self.monitors, self.workspaces, self.tasks) |*monitor, *workspace, *task| {
            try monitor.set_connection_limit(seed_monitor.active_connections_max);
            task.* = try io.concurrent(serve_seed, .{ io, options.torrent, seed.Options{
                .transport = options.transport,
                .address = .{ .ip4 = .loopback(0) },
                .source_path = options.source_path,
                .timeout_ms = seed_timeout_ms,
                .peer_timeout_ms = 30000,
                .connections_limit = seed_monitor.active_connections_max,
                .persistent = true,
                .pex = false,
                .monitor = monitor,
                .bans = options.bans,
            }, workspace });
        }
        for (self.monitors, self.addresses) |*monitor, *address| {
            for (0..seed_start_ms_max / seed_start_poll_ms) |_| {
                if (monitor.listening.load(.acquire)) break;
                try io.sleep(.fromMilliseconds(seed_start_poll_ms), .awake);
            } else return error.SeedNotListening;
            address.* = monitor.bound_address;
        }
    }

    fn contributing(self: *const Seeds) u32 {
        var count: u32 = 0;
        for (self.monitors) |*monitor| {
            count += @intFromBool(monitor.uploaded_bytes.load(.acquire) != 0);
        }
        return count;
    }
};

fn serve_seed(
    io: Io,
    torrent: torrent_module.Torrent,
    options: seed.Options,
    workspace: *seed.Workspace,
) anyerror!void {
    return seed.serve_with_workspace(io, torrent, options, workspace);
}

const Outcome = struct { elapsed_ms: i64, contributing: u32 };

fn run_scenario(scenario: Scenario) !Outcome {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var content: Content = .{ .data = &.{}, .hashes = &.{}, .info = &.{} };
    try content.init(allocator, scenario);
    defer content.deinit(allocator);
    const torrent = try content.torrent(scenario.piece_bytes);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = content.data });
    var parent: [4096]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    var source_path: [4096]u8 = undefined;
    const source = try std.fmt.bufPrint(&source_path, "{s}/source", .{parent[0..parent_len]});
    var seeds = try Seeds.init(allocator, scenario.seeds_count);
    defer seeds.deinit(allocator, io);
    try seeds.launch(io, .{
        .torrent = torrent,
        .transport = scenario.transport,
        .source_path = source,
    });
    const workspace = try allocator.create(swarm.Workspace);
    defer allocator.destroy(workspace);
    var arena = try download_peers.Arena.init(allocator, scenario.seeds_count);
    defer arena.deinit(allocator);
    const file = try temporary.dir.createFile(io, "out", .{ .read = true });
    defer file.close(io);
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    try swarm.transfer(io, torrent, .{
        .transport = scenario.transport,
        .storage = .{ .single = file },
        .peers = seeds.addresses,
        .peers_max = scenario.seeds_count,
        .peer_memory = arena,
        .live = scenario.live,
        .peer_id = @splat(0x52),
        .deadline_ms = started_ms + 600000,
        .peer_timeout_ms = 30000,
    }, workspace);
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - started_ms;
    const written = try allocator.alloc(u8, content.data.len);
    defer allocator.free(written);
    try std.testing.expectEqual(content.data.len, try file.readPositionalAll(io, written, 0));
    try std.testing.expectEqualSlices(u8, content.data, written);
    const outcome: Outcome = .{ .elapsed_ms = elapsed_ms, .contributing = seeds.contributing() };
    if (release_build) report(scenario, outcome);
    return outcome;
}

fn report(scenario: Scenario, outcome: Outcome) void {
    const elapsed_ms: u64 = @intCast(@max(outcome.elapsed_ms, 1));
    const mib_per_s = (scenario.content_bytes * 1000 / elapsed_ms) / (1024 * 1024);
    std.debug.print("download scale {s}: {d} seeds {d} KiB pieces {d} MiB in {d} ms = " ++
        "{d} MiB/s, {d} seeds contributed\n", .{
        scenario.label,
        scenario.seeds_count,
        scenario.piece_bytes / 1024,
        scenario.content_bytes / (1024 * 1024),
        elapsed_ms,
        mib_per_s,
        outcome.contributing,
    });
}

test "download scale: sixteen uTP seeds all serve one v1 download" {
    const outcome = try run_scenario(.{
        .transport = .utp,
        .seeds_count = 16,
        .piece_bytes = 64 * 1024,
        .content_bytes = measured_bytes / 4,
        .label = "utp",
    });
    const contributing_min: u32 = if (release_build) 9 else 1;
    try std.testing.expect(outcome.contributing >= contributing_min);
}

test "download scale: sixty four TCP seeds complete one v1 download with exact bytes" {
    const outcome = try run_scenario(.{
        .transport = .tcp,
        .seeds_count = 64,
        .piece_bytes = if (release_build) 256 * 1024 else 64 * 1024,
        .content_bytes = measured_bytes,
        .label = "tcp",
    });
    try std.testing.expect(outcome.contributing != 0);
}

test "seed bans: incoming uTP from a banned address is refused before any upload" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const scenario: Scenario = .{
        .transport = .utp,
        .seeds_count = 1,
        .piece_bytes = 64 * 1024,
        .content_bytes = 256 * 1024,
        .label = "ban",
    };
    var content: Content = .{ .data = &.{}, .hashes = &.{}, .info = &.{} };
    try content.init(allocator, scenario);
    defer content.deinit(allocator);
    const torrent = try content.torrent(scenario.piece_bytes);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = content.data });
    var parent: [4096]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    var source_path: [4096]u8 = undefined;
    const source = try std.fmt.bufPrint(&source_path, "{s}/source", .{parent[0..parent_len]});
    const ban_records = try allocator.create(resume_controls.BanRecords);
    defer allocator.destroy(ban_records);
    const bans = try allocator.create(resume_controls.Bans);
    defer allocator.destroy(bans);
    bans.* = .{ .records = ban_records };
    _ = try bans.ban(io, .{ .ip4 = .loopback(0) });
    var seeds = try Seeds.init(allocator, 1);
    defer seeds.deinit(allocator, io);
    try seeds.launch(io, .{
        .torrent = torrent,
        .transport = .utp,
        .source_path = source,
        .bans = bans,
    });
    const workspace = try allocator.create(swarm.Workspace);
    defer allocator.destroy(workspace);
    const file = try temporary.dir.createFile(io, "out", .{ .read = true });
    defer file.close(io);
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    const result = swarm.transfer(io, torrent, .{
        .transport = .utp,
        .storage = .{ .single = file },
        .peers = seeds.addresses,
        .peers_max = 1,
        .peer_id = @splat(0x53),
        .deadline_ms = started_ms + 2000,
        .peer_timeout_ms = 1000,
    }, workspace);
    try std.testing.expect(std.meta.isError(result));
    const monitor = &seeds.monitors[0];
    try std.testing.expectEqual(@as(u64, 0), monitor.uploaded_bytes.load(.acquire));
    try std.testing.expect(monitor.peer_errors.load(.acquire) != 0);
}

test "torrent limits: a live max_connections keeps a v1 download on that many peers" {
    const live = try std.testing.allocator.create(stream.Live);
    defer std.testing.allocator.destroy(live);
    live.* = .{};
    defer live.close(testing_io);
    try live.limits.store(.{ .max_connections = 2 });
    const outcome = try run_scenario(.{
        .transport = .tcp,
        .seeds_count = 8,
        .piece_bytes = 16 * 1024,
        .content_bytes = 1024 * 1024,
        .label = "limited",
        .live = live,
    });
    try std.testing.expect(outcome.contributing >= 1 and outcome.contributing <= 2);
}
