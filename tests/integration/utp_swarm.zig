const std = @import("std");
const Io = std.Io;
const zt = @import("zigtorrent");
const context = @import("context.zig");
const network = @import("network.zig");
const Phase = zt.transfer_progress.Phase;

const Source = struct {
    state: context.Context = undefined,
    data: []const u8 = undefined,
    owned_data: ?[]u8 = null,
    metainfo: [2048]u8 = undefined,
    metadata_len: usize = 0,
    nodes: [128]zt.bencode.Node = undefined,
    files: [4]zt.torrent.File = undefined,
    paths: [8]zt.bencode.Span = undefined,
    torrent: zt.torrent.Torrent = undefined,
    workspace: *zt.swarm.Workspace = undefined,
    storage_workspace: zt.storage_files.Workspace = .{},
    storage: ?zt.storage_files.Storage = null,
    path: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    live: zt.stream.Live = .{},
    progress: zt.transfer_progress.Progress = .{},

    fn init(self: *Source, options: struct { multi: bool = false, large: bool = false }) !void {
        self.* = .{};
        try self.state.init();
        errdefer self.state.deinit();
        self.data = &self.state.data.data;
        if (options.large) {
            const data = try std.testing.allocator.alloc(u8, 4 * 1024 * 1024 + 123);
            self.owned_data = data;
            for (data, 0..) |*byte, index| byte.* = @intCast(index % 251);
            self.data = data;
        }
        errdefer if (self.owned_data) |data| std.testing.allocator.free(data);
        try self.encode(options.multi, if (options.large) 4 * 1024 * 1024 else 32768);
        self.torrent = try zt.torrent.parse(self.metainfo[0..self.metadata_len], .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
        self.workspace = try std.testing.allocator.create(zt.swarm.Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        var root_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const root_len = try self.state.directory.dir.realPath(std.testing.io, &root_buffer);
        const text = try std.fmt.bufPrint(&self.path, "{s}/output", .{root_buffer[0..root_len]});
        self.path_len = text.len;
    }

    fn encode(self: *Source, multi: bool, piece_bytes: usize) !void {
        var writer: Io.Writer = .fixed(&self.metainfo);
        try writer.writeAll("d4:infod");
        if (multi) {
            try writer.writeAll("5:filesl");
            for ([_][]const u8{ "first", "second" }, 0..) |name, index| {
                const length = if (index == 0) piece_bytes else self.data.len - piece_bytes;
                try writer.print("d6:lengthi{d}e4:pathl{d}:{s}ee", .{ length, name.len, name });
            }
            try writer.writeByte('e');
        } else try writer.print("6:lengthi{d}e", .{self.data.len});
        try writer.print("4:name8:utpswarm12:piece lengthi{d}e6:pieces40:", .{piece_bytes});
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(self.data[0..piece_bytes], &hash, .{});
        try writer.writeAll(&hash);
        std.crypto.hash.Sha1.hash(self.data[piece_bytes..], &hash, .{});
        try writer.writeAll(&hash);
        try writer.writeAll("ee");
        self.metadata_len = writer.end;
    }

    fn open(self: *Source, resume_existing: bool, selected: ?u64) !void {
        self.progress.reset();
        self.live.reset();
        self.storage = try zt.storage_files.open(std.testing.io, self.torrent, .{
            .path = self.path[0..self.path_len],
            .resume_existing = resume_existing,
            .selected_files = selected,
            .unselected_storage = .omit,
        }, &self.storage_workspace);
        self.live.selected_files.store(selected orelse std.math.maxInt(u64), .release);
        self.live.publish_metadata(self.torrent);
        self.live.publish_storage(self.storage.?);
    }

    fn close_output(self: *Source) void {
        self.live.storage_ready.store(false, .release);
        if (self.storage) |storage| storage.close(std.testing.io);
        self.storage = null;
    }

    fn deinit(self: *Source) void {
        self.close_output();
        std.testing.allocator.destroy(self.workspace);
        if (self.owned_data) |data| std.testing.allocator.free(data);
        self.state.deinit();
    }

    fn expect_full(self: *Source) !void {
        const storage = self.storage orelse return error.StorageNotReady;
        var bytes: [65536]u8 = undefined;
        var offset: usize = 0;
        while (offset < self.data.len) {
            const length = @min(bytes.len, self.data.len - offset);
            const actual = try storage.read(std.testing.io, bytes[0..length], offset);
            try std.testing.expectEqual(length, actual);
            try std.testing.expectEqualSlices(u8, self.data[offset..][0..length], bytes[0..length]);
            offset += length;
        }
    }
};

const Gate = struct {
    requested: Io.Event = .unset,
    release: Io.Event = .unset,
};
const PeerOptions = struct {
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    mask: u8 = 0xc0,
    corrupt: bool = false,
    blocked_piece: ?u32 = null,
    gate: ?*Gate = null,
    before_advertise: ?*Io.Event = null,
    request_notice: ?*Io.Event = null,
};
const Peer = struct {
    source: *Source = undefined,
    options: PeerOptions = .{},
    listener: ?zt.utp_stream.Listener = null,
    bound_address: Io.net.IpAddress = undefined,
    workspace: ?*zt.utp_stream.Workspace = null,
    future: ?Io.Future(anyerror!void) = null,
    requested: std.atomic.Value(u8) = .init(0),
    first: std.atomic.Value(u32) = .init(std.math.maxInt(u32)),
    sent_bytes: std.atomic.Value(u64) = .init(0),
    incoming: [16397]u8 = undefined,
    outgoing: [16397]u8 = undefined,

    fn init(self: *Peer, source: *Source, options: PeerOptions) !void {
        self.* = .{ .source = source, .options = options };
        self.workspace = try std.testing.allocator.create(zt.utp_stream.Workspace);
        errdefer self.deinit();
        self.listener = try zt.utp_stream.Listener.init(std.testing.io, .{
            .address = options.address,
            .timeout_ms = 25000,
        });
        self.bound_address = self.listener.?.address;
        self.future = try std.testing.io.concurrent(Peer.run, .{self});
    }

    fn finish_checked(self: *Peer) !void {
        if (self.future) |*future| {
            const result = future.cancel(std.testing.io);
            self.future = null;
            result catch |err| switch (err) {
                error.Canceled,
                error.EndOfStream,
                error.ConnectionReset,
                error.ConnectionClosed,
                error.Timeout,
                => {},
                else => return err,
            };
        }
    }

    fn deinit(self: *Peer) void {
        self.finish_checked() catch |err| std.debug.print("uTP peer cleanup: {s}\n", .{
            @errorName(err),
        });
        if (self.listener) |*listener| listener.deinit();
        self.listener = null;
        if (self.workspace) |workspace| std.testing.allocator.destroy(workspace);
        self.workspace = null;
    }

    fn run(self: *Peer) anyerror!void {
        const listener = if (self.listener) |*value| value else return error.ListenerMissing;
        var stream = try listener.accept(self.workspace orelse return error.WorkspaceMissing);
        defer stream.deinit();
        var hello: [68]u8 = undefined;
        try stream.read_all(&hello);
        try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
        try std.testing.expectEqualSlices(u8, &self.source.torrent.info_hash, hello[28..48]);
        @memset(hello[20..28], 0);
        @memset(hello[48..68], 0x51);
        try stream.write_all(&hello);
        if (self.options.before_advertise) |event|
            try event.waitTimeout(std.testing.io, network.deadline(std.testing.io, 5000));
        const advertised = [_]u8{ 0, 0, 0, 2, 5, self.options.mask, 0, 0, 0, 1, 1 };
        try stream.write_all(&advertised);
        for (0..4096) |_| {
            const frame = (try self.receive(&stream)) orelse return;
            if (frame.len == 0) continue;
            if (frame[0] != 6) continue;
            try std.testing.expectEqual(@as(usize, 13), frame.len);
            try self.respond(&stream, frame);
        }
        return error.PeerFrameLimit;
    }

    fn receive(self: *Peer, stream: *zt.utp_stream.Stream) !?[]const u8 {
        var prefix: [4]u8 = undefined;
        stream.read_all(&prefix) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionReset, error.ConnectionClosed => return null,
            else => return err,
        };
        const length = std.mem.readInt(u32, &prefix, .big);
        if (length > self.incoming.len) return error.PeerFrameLimit;
        try stream.read_all(self.incoming[0..length]);
        return self.incoming[0..length];
    }

    fn respond(self: *Peer, stream: *zt.utp_stream.Stream, request: []const u8) !void {
        const index = std.mem.readInt(u32, request[1..5], .big);
        const begin = std.mem.readInt(u32, request[5..9], .big);
        const length = std.mem.readInt(u32, request[9..13], .big);
        try std.testing.expect(index < 2 and length > 0 and length <= 16384);
        const bit = @as(u8, 0x80) >> @as(u3, @intCast(index));
        try std.testing.expect(self.options.mask & bit != 0);
        _ = self.first.cmpxchgStrong(std.math.maxInt(u32), index, .release, .monotonic);
        _ = self.requested.fetchOr(bit, .release);
        if (self.options.request_notice) |event| event.set(std.testing.io);
        if (self.options.blocked_piece == index) {
            const gate = self.options.gate orelse return error.MissingGate;
            gate.requested.set(std.testing.io);
            return;
        }
        const offset = @as(u64, index) * self.source.torrent.piece_length_bytes + begin;
        try std.testing.expect(offset < self.source.data.len);
        try std.testing.expect(length <= self.source.data.len - offset);
        std.mem.writeInt(u32, self.outgoing[0..4], length + 9, .big);
        self.outgoing[4] = 7;
        std.mem.writeInt(u32, self.outgoing[5..9], index, .big);
        std.mem.writeInt(u32, self.outgoing[9..13], begin, .big);
        @memcpy(self.outgoing[13..][0..length], self.source.data[@intCast(offset)..][0..length]);
        if (self.options.corrupt) self.outgoing[13] ^= 0x80;
        try stream.write_all(self.outgoing[0 .. 13 + length]);
        _ = self.sent_bytes.fetchAdd(length, .release);
    }
};

const Job = struct {
    source: *Source,
    fallback: bool = false,
    peer_timeout_ms: u32 = 5000,
    timeout_ms: u32 = 20000,
    peers: [2]Io.net.IpAddress = undefined,
    count: usize,
    selected_files: ?u64 = null,
    io: Io = std.testing.io,
    done: std.atomic.Value(bool) = .init(false),
    future: ?Io.Future(anyerror!void) = null,

    fn start(self: *Job) !void {
        self.done.store(false, .release);
        self.future = try self.io.concurrent(Job.run, .{self});
    }

    fn run(self: *Job) anyerror!void {
        defer self.done.store(true, .release);
        try zt.swarm.transfer(self.io, self.source.torrent, .{
            .storage = self.source.storage orelse return error.StorageNotReady,
            .peers = self.peers[0..self.count],
            .peer_id = @splat(0x4a),
            .deadline_ms = now_ms() + self.timeout_ms,
            .peer_timeout_ms = self.peer_timeout_ms,
            .selected_files = self.selected_files,
            .progress = &self.source.progress,
            .live = &self.source.live,
            .transport = if (self.fallback) .tcp else .utp,
            .transport_fallback = self.fallback,
        }, self.source.workspace);
    }

    fn finish(self: *Job) !void {
        if (self.future) |*future| {
            const result = future.await(self.io);
            self.future = null;
            try result;
        }
    }

    fn cancel(self: *Job) !void {
        if (self.future) |*future| {
            const result = future.cancel(self.io);
            self.future = null;
            try result;
        }
    }

    fn deinit(self: *Job) void {
        self.cancel() catch {};
    }
};

fn now_ms() i64 {
    return @intCast(Io.Clock.awake.now(std.testing.io).toMilliseconds());
}

const SyncProbe = struct {
    var active: ?*SyncProbe = null;
    handle: Io.File.Handle,
    progress: *zt.transfer_progress.Progress,
    original: @TypeOf(std.testing.io.vtable.fileSync),
    block: bool = false,
    fail: bool = false,
    called: Io.Event = .unset,
    release: Io.Event = .unset,
    calls: std.atomic.Value(u32) = .init(0),
    flushing: std.atomic.Value(bool) = .init(false),

    fn sync(userdata: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        const self = active orelse return error.Unexpected;
        if (file.handle != self.handle) return self.original(userdata, file);
        _ = self.calls.fetchAdd(1, .release);
        self.flushing.store(self.progress.snapshot().phase == .flushing, .release);
        self.called.set(std.testing.io);
        if (self.block) try self.release.wait(std.testing.io);
        if (self.fail) return error.NoSpaceLeft;
        return self.original(userdata, file);
    }
};

fn wait_probe(probe: *SyncProbe) !void {
    try probe.called.wait(std.testing.io);
}

fn wait_tail(source: *Source) !void {
    const range = try source.live.range(0, 32768, 32);
    for (0..300) |_| {
        source.live.range_verified(range) catch |err| {
            if (err != error.RangeNotReady) return err;
            try std.testing.io.sleep(.fromMilliseconds(10), .awake);
            continue;
        };
        return;
    }
    return error.RangeNotReady;
}

fn expect_tail(source: *Source) !void {
    var scratch: [16384]u8 = undefined;
    var bytes: [32]u8 = undefined;
    const captured = try zt.verified_piece.capture(
        std.testing.io,
        source.storage.?,
        source.torrent,
        .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 32 },
        &bytes,
        &scratch,
        now_ms() + 2000,
    );
    try std.testing.expectEqualSlices(u8, source.data[32768..32800], captured);
}

test "integration utp swarm: complementary peers finish only after the file flush" {
    var source: Source = undefined;
    try source.init(.{});
    defer source.deinit();
    try source.open(false, null);
    var first: Peer = undefined;
    try first.init(&source, .{ .mask = 0x80 });
    defer first.deinit();
    var second: Peer = undefined;
    try second.init(&source, .{ .mask = 0x40 });
    defer second.deinit();
    var probe: SyncProbe = .{
        .handle = source.storage.?.single.handle,
        .progress = &source.progress,
        .original = std.testing.io.vtable.fileSync,
        .block = true,
    };
    SyncProbe.active = &probe;
    defer SyncProbe.active = null;
    var vtable = std.testing.io.vtable.*;
    vtable.fileSync = SyncProbe.sync;
    var job: Job = .{
        .source = &source,
        .count = 2,
        .peers = .{ first.bound_address, second.bound_address },
        .io = .{ .userdata = std.testing.io.userdata, .vtable = &vtable },
    };
    defer job.deinit();
    try job.start();
    try network.bounded(std.testing.io, wait_probe, .{&probe}, 10000);
    try std.testing.expect(probe.flushing.load(.acquire));
    try std.testing.expect(!job.done.load(.acquire));
    try std.testing.expectEqual(Phase.flushing, source.progress.snapshot().phase);
    try source.expect_full();
    probe.release.set(std.testing.io);
    try job.finish();
    try std.testing.expectEqual(Phase.completed, source.progress.snapshot().phase);
    try std.testing.expectEqual(@as(u8, 0x80), first.requested.load(.acquire));
    try std.testing.expectEqual(@as(u8, 0x40), second.requested.load(.acquire));
    try first.finish_checked();
    try second.finish_checked();
}

test "integration utp swarm: a connected healthy peer reclaims a corrupt peer lease" {
    var source: Source = undefined;
    try source.init(.{});
    defer source.deinit();
    try source.open(false, null);
    var requested: Io.Event = .unset;
    var corrupt: Peer = undefined;
    try corrupt.init(&source, .{ .mask = 0x80, .corrupt = true, .request_notice = &requested });
    defer corrupt.deinit();
    var healthy: Peer = undefined;
    try healthy.init(&source, .{ .before_advertise = &requested });
    defer healthy.deinit();
    var job: Job = .{
        .source = &source,
        .count = 2,
        .peers = .{ corrupt.bound_address, healthy.bound_address },
    };
    defer job.deinit();
    try job.start();
    try job.finish();
    try source.expect_full();
    try std.testing.expect(corrupt.sent_bytes.load(.acquire) > 0);
    try std.testing.expectEqual(@as(u8, 0xc0), healthy.requested.load(.acquire));
    try std.testing.expectEqual(Phase.completed, source.progress.snapshot().phase);
    try corrupt.finish_checked();
    try healthy.finish_checked();
}

test "integration utp swarm: priority and verified live reads survive cancellation and resume" {
    var source: Source = undefined;
    try source.init(.{});
    defer source.deinit();
    try source.open(false, null);
    var gate: Gate = .{};
    var peer: Peer = undefined;
    try peer.init(&source, .{ .blocked_piece = 0, .gate = &gate });
    defer peer.deinit();
    try source.live.prioritize(0, 32768, 32);
    try std.testing.expectEqual((@as(u64, 1) << 32) | 2, source.live.window.load(.acquire));
    var job: Job = .{ .source = &source, .count = 1, .peers = .{ peer.bound_address, undefined } };
    defer job.deinit();
    try job.start();
    try wait_tail(&source);
    try std.testing.expectEqual(@as(u32, 1), peer.first.load(.acquire));
    try expect_tail(&source);
    try gate.requested.waitTimeout(std.testing.io, network.deadline(std.testing.io, 3000));
    try std.testing.expectEqual(Phase.transferring, source.progress.snapshot().phase);
    try std.testing.expect(!job.done.load(.acquire));
    try std.testing.expectError(error.Canceled, job.cancel());
    try peer.finish_checked();
    peer.deinit();
    source.close_output();
    try source.open(true, null);
    var resumed: Peer = undefined;
    try resumed.init(&source, .{});
    defer resumed.deinit();
    var resumed_job: Job = .{
        .source = &source,
        .count = 1,
        .peers = .{ resumed.bound_address, undefined },
    };
    defer resumed_job.deinit();
    try resumed_job.start();
    try resumed_job.finish();
    try source.expect_full();
    try std.testing.expectEqual(@as(u8, 0x80), resumed.requested.load(.acquire));
    try std.testing.expectEqual(@as(u64, 32768), source.progress.snapshot().written_bytes);
    try std.testing.expectEqual(@as(u64, 40001), source.progress.snapshot().verified_bytes);
    try resumed.finish_checked();
}

test "integration utp swarm: selected files and ranges omit unselected file storage" {
    var source: Source = undefined;
    try source.init(.{ .multi = true });
    defer source.deinit();
    try source.open(false, 2);
    try source.live.prioritize(1, 0, 32);
    var peer: Peer = undefined;
    try peer.init(&source, .{});
    defer peer.deinit();
    var job: Job = .{
        .source = &source,
        .count = 1,
        .selected_files = 2,
        .peers = .{ peer.bound_address, undefined },
    };
    defer job.deinit();
    try job.start();
    try job.finish();
    try std.testing.expectEqual(@as(u8, 0x40), peer.requested.load(.acquire));
    try std.testing.expectError(error.FileNotSelected, source.live.range(0, 0, 1));
    try source.live.range_verified(try source.live.range(1, 0, 32));
    try expect_tail(&source);
    try source.state.expect_file("output/second", source.data[32768..]);
    try std.testing.expectError(error.FileNotFound, source.state.directory.dir.openFile(
        std.testing.io,
        "output/first",
        .{},
    ));
    try std.testing.expectEqual(@as(u64, 7233), source.progress.snapshot().written_bytes);
    try std.testing.expectEqual(Phase.completed, source.progress.snapshot().phase);
    try peer.finish_checked();
}

test "integration utp swarm: native CLI seeder supplies a staged 4MiB piece" {
    const io = std.testing.io;
    var source: Source = undefined;
    try source.init(.{ .large = true });
    defer source.deinit();
    try source.state.write("large.torrent", source.metainfo[0..source.metadata_len]);
    try source.state.write("source", source.data);
    var seeder = try source.state.spawn(&.{
        "seed-utp", "large.torrent", "127.0.0.1:0", "source", "25000", "0",
    });
    defer seeder.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&seeder, &ready);
    try source.open(false, null);
    var job: Job = .{ .source = &source, .count = 1, .peers = .{ address, undefined } };
    defer job.deinit();
    try job.start();
    try job.finish();
    try source.expect_full();
    try std.testing.expectEqual(
        @as(u64, source.data.len),
        source.progress.snapshot().written_bytes,
    );
    try std.testing.expectEqual(Phase.completed, source.progress.snapshot().phase);
}

test "integration utp swarm: a real transfer with failed final sync never completes" {
    var source: Source = undefined;
    try source.init(.{});
    defer source.deinit();
    try source.open(false, null);
    var peer: Peer = undefined;
    try peer.init(&source, .{});
    defer peer.deinit();
    var probe: SyncProbe = .{
        .handle = source.storage.?.single.handle,
        .progress = &source.progress,
        .original = std.testing.io.vtable.fileSync,
        .fail = true,
    };
    SyncProbe.active = &probe;
    defer SyncProbe.active = null;
    var vtable = std.testing.io.vtable.*;
    vtable.fileSync = SyncProbe.sync;
    var job: Job = .{
        .source = &source,
        .count = 1,
        .peers = .{ peer.bound_address, undefined },
        .io = .{ .userdata = std.testing.io.userdata, .vtable = &vtable },
    };
    defer job.deinit();
    try job.start();
    try std.testing.expectError(error.NoSpaceLeft, job.finish());
    try std.testing.expect(probe.flushing.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), probe.calls.load(.acquire));
    try std.testing.expectEqual(Phase.flushing, source.progress.snapshot().phase);
    try source.expect_full();
    try peer.finish_checked();
}

test "integration utp swarm: refused TCP retries the uTP provider and preserves final flush" {
    var source: Source = undefined;
    try source.init(.{});
    defer source.deinit();
    try source.open(false, null);
    var peer: Peer = undefined;
    try peer.init(&source, .{});
    defer peer.deinit();
    var job: Job = .{
        .source = &source,
        .fallback = true,
        .count = 1,
        .peers = .{ peer.bound_address, undefined },
    };
    defer job.deinit();
    try job.start();
    try job.finish();
    try source.expect_full();
    try std.testing.expectEqual(Phase.completed, source.progress.snapshot().phase);
    try std.testing.expectEqual(@as(u8, 0xc0), peer.requested.load(.acquire));
    try peer.finish_checked();
}

const PartialTcpPeer = struct {
    source: *Source,
    server: *Io.net.Server,
    requested: u8 = 0,
    sent_bytes: usize = 0,

    fn run(self: *PartialTcpPeer) !void {
        const io = std.testing.io;
        const stream = try self.server.accept(io);
        defer stream.close(io);
        var frame: [16397]u8 = undefined;
        const channel: zt.tcp.Channel = .{
            .network = .{ .io = io, .stream = stream, .timeout = network.deadline(io, 5000) },
            .frame = &frame,
            .layout = try zt.tcp.layout_for(self.source.torrent),
        };
        try channel.exchange_handshake(.{
            .info_hash = self.source.torrent.info_hash,
            .peer_id = @splat(0x61),
        });
        try channel.send(.{ .bitfield = "\xc0" });
        try channel.send(.unchoke);
        for (0..128) |_| {
            const message = channel.receive() catch |err| switch (err) {
                error.EndOfStream, error.ConnectionReset, error.ConnectionResetByPeer => return,
                else => return err,
            };
            if (message != .request) continue;
            const request = message.request;
            if (request.piece_index > 1) return error.TestUnexpectedPiece;
            self.requested |= @as(u8, 0x80) >> @as(u3, @intCast(request.piece_index));
            if (request.piece_index == 1) continue;
            const begin: usize = request.begin_bytes;
            const length: usize = request.length_bytes;
            if (begin > self.source.data.len or length > self.source.data.len - begin)
                return error.TestUnexpectedRange;
            try channel.send(.{ .piece = .{
                .piece_index = 0,
                .begin_bytes = request.begin_bytes,
                .block = self.source.data[begin..][0..length],
            } });
            self.sent_bytes += length;
        }
        return error.TestFrameLimit;
    }
};

test "integration utp swarm: TCP verified prefix survives fallback and its lease is released" {
    try tcp_prefix_case(.{ .peer_timeout_ms = 200, .timeout_ms = 20000 });
}

test "integration utp swarm: short global deadline reserves time for fallback" {
    try tcp_prefix_case(.{ .peer_timeout_ms = 5000, .timeout_ms = 1000 });
}

fn tcp_prefix_case(options: struct { peer_timeout_ms: u32, timeout_ms: u32 }) !void {
    var source: Source = undefined;
    try source.init(.{});
    defer source.deinit();
    try source.open(false, null);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(std.testing.io, .{});
    defer server.deinit(std.testing.io);
    var tcp_peer: PartialTcpPeer = .{ .source = &source, .server = &server };
    var tcp_future = try std.testing.io.concurrent(PartialTcpPeer.run, .{&tcp_peer});
    defer tcp_future.cancel(std.testing.io) catch {};
    var peer: Peer = undefined;
    try peer.init(&source, .{ .address = server.socket.address });
    defer peer.deinit();
    var job: Job = .{
        .source = &source,
        .fallback = true,
        .peer_timeout_ms = options.peer_timeout_ms,
        .timeout_ms = options.timeout_ms,
        .count = 1,
        .peers = .{ peer.bound_address, undefined },
    };
    defer job.deinit();
    try job.start();
    try job.finish();
    try tcp_future.await(std.testing.io);
    try source.expect_full();
    try std.testing.expectEqual(Phase.completed, source.progress.snapshot().phase);
    try std.testing.expectEqual(@as(u8, 0xc0), tcp_peer.requested);
    try std.testing.expectEqual(@as(usize, 32768), tcp_peer.sent_bytes);
    try std.testing.expectEqual(@as(u8, 0x40), peer.requested.load(.acquire));
    try std.testing.expectEqual(@as(u64, source.data.len - 32768), peer.sent_bytes.load(.acquire));
    try peer.finish_checked();
}
