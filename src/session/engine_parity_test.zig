const std = @import("std");
const engine_module = @import("engine.zig");
const resume_data = @import("../storage/resume_data.zig");
const dht_fixture = @import("../dht/node_fixture.zig");
const Io = std.Io;
const Engine = engine_module.Engine;

const poll_ms = 2;
const polls_max = 2500;

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    v2: [512]u8 = undefined,
    v2_len: usize = 0,
    hybrid: [640]u8 = undefined,
    hybrid_len: usize = 0,
    seed_path: [engine_module.path_bytes_max]u8 = undefined,
    seed_path_len: usize = 0,

    fn init(self: *Fixture) !void {
        const io = std.testing.io;
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init();
        errdefer self.engine.deinit();
        try self.temporary.dir.createDir(io, "seed", .default_dir);
        try self.temporary.dir.writeFile(io, .{ .sub_path = "seed/a", .data = "abc" });
        var parent: [engine_module.path_bytes_max]u8 = undefined;
        const parent_len = try self.temporary.dir.realPath(io, &parent);
        self.seed_path_len = (try std.fmt.bufPrint(&self.seed_path, "{s}/seed", .{
            parent[0..parent_len],
        })).len;
        self.v2_len = try encode_torrent(&self.v2, false);
        self.hybrid_len = try encode_torrent(&self.hybrid, true);
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn seed(self: *Fixture, hybrid: bool, resume_bytes: []const u8) !u32 {
        return self.engine.start_seed(.{
            .torrent = if (hybrid) self.hybrid[0..self.hybrid_len] else self.v2[0..self.v2_len],
            .source_path = self.seed_path[0..self.seed_path_len],
            .announce_trackers = false,
            .resume_data = resume_bytes,
        });
    }
};

fn encode_torrent(output: []u8, hybrid: bool) !usize {
    var writer: Io.Writer = .fixed(output);
    var root: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &root, .{});
    try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi3e11:pieces root32:");
    try writer.writeAll(&root);
    try writer.writeAll("eee");
    if (hybrid) try writer.writeAll("5:filesld6:lengthi3e4:pathl1:aeee");
    try writer.writeAll("12:meta versioni2e4:name1:t12:piece lengthi16384e");
    if (hybrid) {
        var piece: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash("abc", &piece, .{});
        try writer.writeAll("6:pieces20:");
        try writer.writeAll(&piece);
    }
    try writer.writeAll("e12:piece layersdee");
    return writer.end;
}

fn wait_ready(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_registered(engine: *Engine, handles: []const u32, torrents: u16) !void {
    for (0..polls_max) |_| {
        for (handles) |handle| _ = try engine.snapshot(handle);
        if ((try engine.dht_snapshot()).torrents == torrents) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn slot_of(engine: *Engine, handle: u32) !*@TypeOf(engine.slots[0]) {
    for (engine.slots) |*slot| if (slot.handle == handle) return slot;
    return error.InvalidTransferHandle;
}

test "engine parity: v2 and hybrid seeds attach to a DHT node started later and follow settings" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const pure = try fixture.seed(false, "");
    const hybrid = try fixture.seed(true, "");
    try wait_ready(engine, pure);
    try wait_ready(engine, hybrid);
    try std.testing.expect((try slot_of(engine, pure)).dht_handle == null);
    _ = try engine.dht_start_listen(.{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .bootstrap = .{ .ip4 = .loopback(9) },
    });
    try wait_registered(engine, &.{ pure, hybrid }, 3);
    try std.testing.expect((try slot_of(engine, pure)).dht_handle_v2 == null);
    try std.testing.expect((try slot_of(engine, hybrid)).dht_handle_v2 != null);
    const before = (try engine.dht_snapshot()).ip4.bound_address.?;
    var next = engine.session_settings();
    next.dht.node = dht_fixture.permissive;
    try engine.apply_settings(next);
    const restarted = try engine.dht_snapshot();
    try std.testing.expect(restarted.listening());
    try std.testing.expectEqual(before.getPort(), restarted.ip4.bound_address.?.getPort());
    try wait_registered(engine, &.{ pure, hybrid }, 3);
    next.dht.enabled = false;
    try engine.apply_settings(next);
    try std.testing.expect(!(try engine.dht_snapshot()).listening());
    _ = try engine.snapshot(pure);
    _ = try engine.snapshot(hybrid);
    try std.testing.expect((try slot_of(engine, pure)).dht_handle == null);
    try std.testing.expect((try slot_of(engine, hybrid)).dht_handle_v2 == null);
    try std.testing.expectEqual(@as(u16, 0), (try engine.dht_snapshot()).torrents);
    try engine.remove(pure);
    try engine.remove(hybrid);
}

test "engine parity: hybrid resume round trip saves libtorrent keys and applies flags on load" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    const handle = try fixture.seed(true, "");
    try wait_ready(engine, handle);
    _ = try engine.set_rate_limits(handle, .{
        .upload_limit_bytes_s = 1000,
        .download_limit_bytes_s = 2000,
    });
    _ = try engine.set_super_seeding(handle, true);
    const known: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 9 }, .port = 6881 } };
    (try slot_of(engine, handle)).peers.remember(io, known);
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const saved = try engine.save_resume_data(handle, output);
    const workspace = try std.testing.allocator.create(resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var data = try resume_data.decode(saved, workspace);
    try std.testing.expect(data.info_hash != null and data.info_hash2 != null);
    try std.testing.expect(data.info.len != 0 and data.piece_layers.len == 2);
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 9, 0x1a, 0xe1 }, data.peers);
    try std.testing.expectEqual(@as(i64, 1000), data.upload_rate_limit);
    try std.testing.expectEqual(@as(i64, 2000), data.download_rate_limit);
    try std.testing.expect(data.super_seeding and !data.paused and !data.auto_managed);
    try std.testing.expectEqualSlices(u8, &.{1}, data.pieces);
    try engine.remove(handle);
    data.paused = true;
    data.auto_managed = true;
    data.upload_rate_limit = 3000;
    const edited = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(edited);
    const restored_bytes = try resume_data.encode(data, edited);
    const restored = try fixture.seed(true, restored_bytes);
    const slot = try slot_of(engine, restored);
    try std.testing.expectEqual(engine_module.State.paused, slot.state);
    try std.testing.expect(slot.auto_managed);
    try std.testing.expect(slot.live.super_seed_mode.enabled(false));
    const limits = try engine.rate_limits(restored);
    try std.testing.expectEqual(@as(i32, 3000), limits.upload_limit_bytes_s);
    try std.testing.expectEqual(@as(i32, 2000), limits.download_limit_bytes_s);
    const again = try resume_data.decode(try engine.save_resume_data(restored, output), workspace);
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 9, 0x1a, 0xe1 }, again.peers);
    try std.testing.expect(again.paused and again.auto_managed);
    try engine.remove(restored);
}

fn seed_offers_pex(engine: *Engine, handle: u32) !bool {
    const io = engine.runtime.io();
    const tcp = @import("../net/tcp.zig");
    const torrent = try engine.metadata_v2(handle);
    const address = (try engine.snapshot(handle)).network.bound_address orelse
        return error.TestUnexpectedResult;
    const deadline: Io.Timeout = .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
    };
    const connection = try @import("../net/tcp_deadline.zig").connect(
        io,
        address,
        deadline.toDeadline(io),
    );
    defer connection.close(io);
    const buffer = try std.testing.allocator.alloc(u8, 2 * 16384 + 64);
    defer std.testing.allocator.free(buffer);
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = connection, .timeout = deadline.toDeadline(io) },
        .frame = buffer,
        .layout = try @import("../torrent/v2_layout.zig").layout_for(torrent),
    };
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    _ = try channel.exchange_handshake_features(.{
        .reserved = reserved,
        .info_hash = torrent.info_hash[0..20].*,
        .peer_id = @splat(7),
    });
    const hello = try channel.receive();
    if (hello != .extended or hello.extended.id != 0) return error.TestUnexpectedResult;
    return std.mem.indexOf(u8, hello.extended.payload, "ut_pex") != null;
}

test "engine parity: disable_pex from resume data withholds ut_pex on v2 and hybrid seeds" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const edited = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(edited);
    const workspace = try std.testing.allocator.create(resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    for ([_]bool{ false, true }) |hybrid| {
        const open = try fixture.seed(hybrid, "");
        try wait_ready(engine, open);
        try std.testing.expect(try seed_offers_pex(engine, open));
        var data = try resume_data.decode(try engine.save_resume_data(open, output), workspace);
        try engine.remove(open);
        data.disable_pex = true;
        const closed = try fixture.seed(hybrid, try resume_data.encode(data, edited));
        try wait_ready(engine, closed);
        try std.testing.expect(!try seed_offers_pex(engine, closed));
        const encoded = try engine.save_resume_data(closed, output);
        try std.testing.expect((try resume_data.decode(encoded, workspace)).disable_pex);
        try engine.remove(closed);
    }
}
