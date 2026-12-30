const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const tcp = @import("../net/tcp.zig");
const wire = @import("../peer/message.zig");
const merkle = @import("../torrent/merkle.zig");

const Engine = engine_module.Engine;
const piece_bytes = 1024 * 1024;
const pieces_len = 16;
const content_bytes = pieces_len * piece_bytes;
const blocks_len = content_bytes / wire.block_bytes_max;
const blocks_sent_max = blocks_len + blocks_len * 3 / 10;
const seeders_max = 30;
const attempts_max = 3;
const poll_ms = 5;
const polls_max = 6000;
const bitfield: [pieces_len / 8]u8 = @splat(0xff);

const Version = enum { v1, v2 };

const Payload = struct {
    version: Version,
    content: []u8,
    source: [4096]u8 = undefined,
    source_len: usize = 0,
    hash: [32]u8 = @splat(0),

    fn init(version: Version) !Payload {
        var self: Payload = .{
            .version = version,
            .content = try std.testing.allocator.alloc(u8, content_bytes),
        };
        errdefer std.testing.allocator.free(self.content);
        for (self.content, 0..) |*byte, index| byte.* = @truncate((index *% 131) ^ (index >> 11));
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:info");
        const info_start = writer.end;
        const root = try merkle.root(self.content);
        switch (version) {
            .v1 => try self.write_v1(&writer),
            .v2 => try write_v2(&writer, root),
        }
        const info = self.source[info_start..writer.end];
        switch (version) {
            .v1 => std.crypto.hash.Sha1.hash(info, self.hash[0..20], .{}),
            .v2 => std.crypto.hash.sha2.Sha256.hash(info, &self.hash, .{}),
        }
        if (version == .v2) try self.write_layers(&writer, root);
        try writer.writeAll("e");
        self.source_len = writer.end;
        return self;
    }

    fn deinit(self: *Payload) void {
        std.testing.allocator.free(self.content);
    }

    fn write_v1(self: *const Payload, writer: *Io.Writer) !void {
        try writer.print("d6:lengthi{d}e4:name1:p12:piece lengthi{d}e6:pieces{d}:", .{
            content_bytes, piece_bytes, pieces_len * 20,
        });
        for (0..pieces_len) |index| {
            var digest: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(self.piece(index), &digest, .{});
            try writer.writeAll(&digest);
        }
        try writer.writeAll("e");
    }

    fn write_v2(writer: *Io.Writer, root: merkle.Hash) !void {
        try writer.print("d9:file treed1:pd0:d6:lengthi{d}e11:pieces root32:", .{content_bytes});
        try writer.writeAll(&root);
        try writer.writeAll("eee12:meta versioni2e4:name1:p");
        try writer.print("12:piece lengthi{d}ee", .{piece_bytes});
    }

    fn write_layers(self: *const Payload, writer: *Io.Writer, root: merkle.Hash) !void {
        try writer.writeAll("12:piece layersd32:");
        try writer.writeAll(&root);
        try writer.print("{d}:", .{pieces_len * 32});
        for (0..pieces_len) |index| {
            const hash = try merkle.piece_root(.{
                .bytes = self.piece(index),
                .file_length_bytes = content_bytes,
                .piece_length_bytes = piece_bytes,
                .piece_index = index,
            });
            try writer.writeAll(&hash);
        }
        try writer.writeAll("e");
    }

    fn piece(self: *const Payload, index: usize) []const u8 {
        return self.content[index * piece_bytes ..][0..piece_bytes];
    }

    fn magnet(self: *const Payload, output: []u8) ![]const u8 {
        return switch (self.version) {
            .v1 => std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}", .{
                std.fmt.bytesToHex(self.hash[0..20].*, .lower),
            }),
            .v2 => std.fmt.bufPrint(output, "magnet:?xt=urn:btmh:1220{s}", .{
                std.fmt.bytesToHex(self.hash, .lower),
            }),
        };
    }
};

const Seeder = struct {
    payload: *const Payload,
    server: Io.net.Server,
    peer_id: [20]u8,
    honors_cancel: bool,
    release: *Io.Event,
    mutex: Io.Mutex = .init,
    queued: Io.Condition = .init,
    requests: [blocks_len]wire.Request = undefined,
    requests_len: usize = 0,
    blocks_sent: std.atomic.Value(u32) = .init(0),

    fn run(self: *Seeder) anyerror!void {
        const io = testing_io;
        const stream = try self.server.accept(io);
        defer stream.close(io);
        var frame: [17 * 1024]u8 = @splat(0);
        const channel = channel_of(stream, &frame);
        try channel.exchange_handshake(.{
            .info_hash = self.payload.hash[0..20].*,
            .peer_id = self.peer_id,
        });
        try channel.send(.{ .bitfield = &bitfield });
        try self.release.wait(io);
        try channel.send(.unchoke);
        var sending = try io.concurrent(send_blocks, .{ self, stream });
        defer sending.cancel(io) catch {};
        while (true) switch (try channel.receive()) {
            .request => |request| try self.push(request),
            .cancel => |request| if (self.honors_cancel) try self.remove(request),
            else => {},
        };
    }

    fn channel_of(stream: Io.net.Stream, frame: []u8) tcp.Channel {
        return .{
            .network = .{
                .io = testing_io,
                .stream = stream,
                .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(60) } },
            },
            .frame = frame,
            .layout = .{
                .piece_count = pieces_len,
                .piece_length_bytes = piece_bytes,
                .last_piece_length_bytes = piece_bytes,
            },
        };
    }

    fn push(self: *Seeder, request: wire.Request) !void {
        try self.mutex.lock(testing_io);
        defer self.mutex.unlock(testing_io);
        if (self.requests_len == self.requests.len) return error.TestUnexpectedResult;
        self.requests[self.requests_len] = request;
        self.requests_len += 1;
        self.queued.signal(testing_io);
    }

    fn remove(self: *Seeder, request: wire.Request) !void {
        try self.mutex.lock(testing_io);
        defer self.mutex.unlock(testing_io);
        for (self.requests[0..self.requests_len], 0..) |queued, index| {
            if (std.meta.eql(queued, request)) return self.remove_at(index);
        }
    }

    fn remove_at(self: *Seeder, index: usize) void {
        self.requests_len -= 1;
        const moved = self.requests_len - index;
        @memmove(self.requests[index..][0..moved], self.requests[index + 1 ..][0..moved]);
    }

    fn take(self: *Seeder) !wire.Request {
        try self.mutex.lock(testing_io);
        defer self.mutex.unlock(testing_io);
        while (self.requests_len == 0) try self.queued.wait(testing_io, &self.mutex);
        const request = self.requests[0];
        self.remove_at(0);
        return request;
    }

    fn send_blocks(self: *Seeder, stream: Io.net.Stream) anyerror!void {
        var frame: [17 * 1024]u8 = @splat(0);
        const channel = channel_of(stream, &frame);
        while (true) {
            const request = try self.take();
            const piece = self.payload.piece(request.piece_index);
            _ = self.blocks_sent.fetchAdd(1, .acq_rel);
            try channel.send(.{ .piece = .{
                .piece_index = request.piece_index,
                .begin_bytes = request.begin_bytes,
                .block = piece[request.begin_bytes..][0..request.length_bytes],
            } });
        }
    }
};

const Download = struct {
    directory: std.testing.TmpDir,
    engine: *Engine,

    fn init(self: *Download) !void {
        self.directory = std.testing.tmpDir(.{});
        errdefer self.directory.cleanup();
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{ .transfers_limit = 1, .download_peers_max = 40 });
        errdefer self.engine.deinit();
        var settings = self.engine.network;
        settings.allow_multiple_connections_per_ip = true;
        settings.encryption.out_policy = .disabled;
        try self.engine.apply_settings(settings);
    }

    fn deinit(self: *Download) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.directory.cleanup();
    }

    fn start(self: *Download, payload: *const Payload, seeders: []Seeder) !u32 {
        var parent: [engine_module.path_bytes_max]u8 = undefined;
        const parent_len = try self.directory.dir.realPath(testing_io, &parent);
        var path: [engine_module.path_bytes_max]u8 = undefined;
        var magnet: [96]u8 = undefined;
        const handle = try self.engine.start(.{
            .magnet = try payload.magnet(&magnet),
            .torrent = payload.source[0..payload.source_len],
            .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..parent_len]}),
            .timeout_ms = 60_000,
            .keep_discovering = true,
            .swarm = .{ .peers_max = 40 },
        });
        for (seeders) |*seeder|
            _ = try self.engine.connect_peer(handle, seeder.server.socket.address);
        return handle;
    }

    fn wait_peers(self: *Download, handle: u32, count: u32) !void {
        for (0..polls_max) |_| {
            self.engine.tick();
            if ((try self.engine.torrent_status(handle)).num_peers >= count) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn wait_complete(self: *Download, handle: u32) !void {
        for (0..polls_max) |_| {
            const snapshot = try self.engine.snapshot(handle);
            if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
            if (snapshot.state == .complete) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }
};

fn blocks_sent_for(payload: *const Payload, honors_cancel: bool) !u32 {
    const io = testing_io;
    const seeders = try std.testing.allocator.alloc(Seeder, seeders_max);
    defer std.testing.allocator.free(seeders);
    var release: Io.Event = .unset;
    var serving: [seeders_max]Io.Future(anyerror!void) = undefined;
    var started: usize = 0;
    defer for (seeders[0..started], serving[0..started]) |*seeder, *future| {
        future.cancel(io) catch {};
        seeder.server.deinit(io);
    };
    while (started < seeders_max) : (started += 1) {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const seeder = &seeders[started];
        seeder.* = .{
            .payload = payload,
            .server = try loopback.listen(io, .{}),
            .peer_id = @splat(@intCast(started + 1)),
            .honors_cancel = honors_cancel,
            .release = &release,
        };
        errdefer seeder.server.deinit(io);
        serving[started] = try io.concurrent(Seeder.run, .{seeder});
    }
    var download: Download = undefined;
    try download.init();
    defer download.deinit();
    const handle = try download.start(payload, seeders);
    try download.wait_peers(handle, seeders_max);
    release.set(io);
    try download.wait_complete(handle);
    var total: u32 = 0;
    for (seeders) |*seeder| total += seeder.blocks_sent.load(.acquire);
    return total;
}

fn expect_few_duplicates(version: Version) !void {
    var payload: Payload = try .init(version);
    defer payload.deinit();
    for ([_]bool{ true, false }) |honors_cancel| {
        var fewest: u32 = std.math.maxInt(u32);
        for (0..attempts_max) |_| {
            fewest = @min(fewest, try blocks_sent_for(&payload, honors_cancel));
            try std.testing.expect(fewest >= blocks_len);
            if (fewest <= blocks_sent_max) break;
        } else {
            std.debug.print("{t} honors cancel {}: {d} blocks sent for {d}\n", .{
                version, honors_cancel, fewest, blocks_len,
            });
            return error.TestUnexpectedResult;
        }
    }
}

test "block waste: thirty fast v1 peers send few blocks twice" {
    try expect_few_duplicates(.v1);
}

test "block waste: thirty fast v2 peers send few blocks twice" {
    try expect_few_duplicates(.v2);
}
