const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const engine_module = @import("engine.zig");
const Io = std.Io;
const Engine = engine_module.Engine;

const piece_bytes = 16384;
const pieces_count = 6;
const content_bytes = piece_bytes * pieces_count - 1000;
const poll_ms = 5;
const polls_max = 6000;

const Payload = struct {
    content: [content_bytes]u8 = undefined,
    torrent: [512]u8 = undefined,
    torrent_len: usize = 0,
    magnet: [96]u8 = undefined,
    magnet_len: usize = 0,

    fn encode(self: *Payload) !void {
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index * 13 + 5);
        var info: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&info);
        try writer.print("d6:lengthi{d}e4:name6:ss.bin12:piece lengthi{d}e6:pieces{d}:", .{
            content_bytes, piece_bytes, pieces_count * 20,
        });
        var offset: usize = 0;
        while (offset < content_bytes) : (offset += piece_bytes) {
            var hash: [20]u8 = undefined;
            const end = @min(content_bytes, offset + piece_bytes);
            std.crypto.hash.Sha1.hash(self.content[offset..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("e");
        const bytes = writer.buffered();
        var info_hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(bytes, &info_hash, .{});
        self.torrent_len = (try std.fmt.bufPrint(&self.torrent, "d4:info{s}e", .{bytes})).len;
        self.magnet_len = (try std.fmt.bufPrint(&self.magnet, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(info_hash, .lower),
        })).len;
    }
};

fn open_engine() !*Engine {
    const engine = try std.testing.allocator.create(Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    return engine;
}

fn close_engine(engine: *Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

fn listen(engine: *Engine) !Io.net.IpAddress {
    const status = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    return status.address orelse error.TestUnexpectedResult;
}

fn wait_seed_ready(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn verified_bytes(engine: *Engine, handle: u32) !u64 {
    const snapshot = try engine.snapshot(handle);
    if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
    return snapshot.progress.verified_bytes;
}

test "engine super seeding: two downloaders complete by exchanging pieces with each other" {
    const io = testing_io;
    const payload = try std.testing.allocator.create(Payload);
    defer std.testing.allocator.destroy(payload);
    try payload.encode();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = &payload.content });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    const seeder = try open_engine();
    defer close_engine(seeder);
    const seed_address = try listen(seeder);
    const seed = try seeder.start_seed(.{
        .torrent = payload.torrent[0..payload.torrent_len],
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/source", .{root[0..root_len]}),
        .announce_trackers = false,
    });
    try wait_seed_ready(seeder, seed);
    _ = try seeder.set_super_seeding(seed, true);
    var engines: [2]*Engine = undefined;
    var addresses: [2]Io.net.IpAddress = undefined;
    var handles: [2]u32 = undefined;
    var output_paths: [2][engine_module.path_bytes_max]u8 = undefined;
    for (&engines, &addresses) |*engine, *address| {
        engine.* = try open_engine();
        address.* = try listen(engine.*);
    }
    defer for (engines) |engine| close_engine(engine);
    for (engines, &handles, &output_paths, 0..) |engine, *handle, *path, index| {
        handle.* = try engine.start(.{
            .magnet = payload.magnet[0..payload.magnet_len],
            .torrent = payload.torrent[0..payload.torrent_len],
            .output_path = try std.fmt.bufPrint(path, "{s}/out{d}", .{ root[0..root_len], index }),
            .keep_discovering = true,
            .timeout_ms = 60000,
        });
    }
    for (engines, handles, 0..) |engine, handle, index| {
        _ = try engine.connect_peer(handle, seed_address);
        _ = try engine.connect_peer(handle, addresses[1 - index]);
    }
    for (0..polls_max) |_| {
        const first = try verified_bytes(engines[0], handles[0]);
        const second = try verified_bytes(engines[1], handles[1]);
        if (first == content_bytes and second == content_bytes) break;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.Timeout;
    const uploaded = (try seeder.snapshot(seed)).network.uploaded_bytes;
    try std.testing.expect(uploaded < 2 * content_bytes);
    for (engines, handles) |engine, handle| try engine.remove(handle);
    try seeder.remove(seed);
    const output = try std.testing.allocator.alloc(u8, content_bytes);
    defer std.testing.allocator.free(output);
    for ([_][]const u8{ "out0", "out1" }) |name| {
        const written = try temporary.dir.readFile(io, name, output);
        try std.testing.expectEqualSlices(u8, &payload.content, written);
    }
}
