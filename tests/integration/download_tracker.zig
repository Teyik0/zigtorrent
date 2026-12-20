const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const fixture = @import("fixture.zig");
const metadata = @import("metadata_peer.zig");

const connection_id: u64 = 0x1020304050607080;
const Mode = enum { valid, corrupt, disconnect };
const Options = struct {
    magnet: bool = false,
    resume_existing: bool = false,
    periodic: bool = false,
    drop_stopped: bool = false,
    reject_periodic: bool = false,
    metadata_wait: bool = false,
    mode: Mode = .valid,
};

const Shared = struct {
    identity: metadata.Identity = .{},
    periodic: Io.Event = .unset,
    completed: bool = false,
    stopped: bool = false,
    periodic_count: u32 = 0,
};

const Tracker = struct {
    test_context: *context.Context,
    socket: *Io.net.Socket,
    peer_port: u16,
    options: Options,
    shared: *Shared,
    source: ?Io.net.IpAddress = null,
    key: ?u32 = null,
    port: ?u16 = null,
    transaction: ?u32 = null,
    announces: u32 = 0,
    connects: u32 = 0,
    first_announce_ms: i64 = 0,

    fn serve(self: *Tracker) !void {
        const io = testing_io;
        var bytes: [256]u8 = undefined;
        for (0..32) |_| {
            const packet = try self.socket.receiveTimeout(io, &bytes, network.deadline(io, 7000));
            try std.testing.expect(!packet.flags.trunc);
            if (self.source) |source| try std.testing.expect(source.eql(&packet.from));
            self.source = packet.from;
            if (packet.data.len == 16) {
                try self.connect(packet.data);
                continue;
            }
            try self.announce(packet.data);
            if (self.shared.stopped) return;
        }
        return error.TrackerPacketBudgetExhausted;
    }

    fn connect(self: *Tracker, bytes: []const u8) !void {
        self.connects += 1;
        try std.testing.expectEqual(@as(u64, 0x41727101980), get(u64, bytes, 0));
        try std.testing.expectEqual(@as(u32, 0), get(u32, bytes, 8));
        var response: [16]u8 = @splat(0);
        @memcpy(response[4..8], bytes[12..16]);
        std.mem.writeInt(u64, response[8..16], connection_id + self.connects - 1, .big);
        try self.send(&response);
    }

    fn announce(self: *Tracker, bytes: []const u8) !void {
        try std.testing.expectEqual(@as(usize, 98), bytes.len);
        try std.testing.expectEqual(connection_id + self.connects - 1, get(u64, bytes, 0));
        try std.testing.expectEqual(@as(u32, 1), get(u32, bytes, 8));
        const transaction = get(u32, bytes, 12);
        if (self.transaction) |previous| try std.testing.expect(transaction != previous);
        self.transaction = transaction;
        try std.testing.expectEqualSlices(u8, &self.test_context.data.info_hash, bytes[16..36]);
        try self.shared.identity.observe(bytes[36..56]);
        try self.observe_identity(bytes);
        const event = get(u32, bytes, 80);
        if (self.announces == 0) {
            self.first_announce_ms = Io.Clock.awake.now(testing_io).toMilliseconds();
            try std.testing.expectEqual(@as(u32, 2), event);
            try std.testing.expectEqual(@as(u64, 0), get(u64, bytes, 56));
            const left: u64 = if (self.options.magnet) 1 else fixture.data_len;
            try std.testing.expectEqual(left, get(u64, bytes, 64));
            const wanted: i32 = if (self.options.magnet) 64 else 128;
            try std.testing.expectEqual(wanted, get(i32, bytes, 92));
        } else {
            try std.testing.expectEqual(@as(i32, 0), get(i32, bytes, 92));
            try self.observe_event(bytes, event);
        }
        self.announces += 1;
        if (event == 3 and self.options.drop_stopped) return;
        try self.reply(bytes, self.announces == 1);
    }

    fn observe_identity(self: *Tracker, bytes: []const u8) !void {
        try std.testing.expectEqual(@as(u64, 0), get(u64, bytes, 72));
        try std.testing.expectEqual(@as(u32, 0), get(u32, bytes, 84));
        const key = get(u32, bytes, 88);
        if (self.key) |previous| try std.testing.expectEqual(previous, key);
        self.key = key;
        const port = get(u16, bytes, 96);
        try std.testing.expect(port != 0);
        if (self.port) |previous| try std.testing.expectEqual(previous, port);
        self.port = port;
    }

    fn observe_event(self: *Tracker, bytes: []const u8, event: u32) !void {
        const downloaded = get(u64, bytes, 56);
        const left = get(u64, bytes, 64);
        switch (event) {
            0 => {
                const now_ms = Io.Clock.awake.now(testing_io).toMilliseconds();
                try std.testing.expect(now_ms - self.first_announce_ms >= 1000);
                try std.testing.expect(!self.shared.completed and !self.shared.stopped);
                try std.testing.expect(downloaded <= fixture.data_len);
                if (self.options.metadata_wait and left == 1) {
                    try std.testing.expectEqual(@as(u64, 0), downloaded);
                } else {
                    try std.testing.expectEqual(@as(u64, fixture.data_len) - downloaded, left);
                }
                if (self.shared.periodic_count == 0) {
                    try std.testing.expectEqual(@as(u64, 0), downloaded);
                }
                self.shared.periodic_count += 1;
                if (!self.options.reject_periodic) self.shared.periodic.set(testing_io);
            },
            1 => {
                try std.testing.expect(!self.shared.completed and !self.shared.stopped);
                try std.testing.expect(!self.options.resume_existing);
                try std.testing.expectEqual(Mode.valid, self.options.mode);
                try std.testing.expectEqual(@as(u64, fixture.data_len), downloaded);
                try std.testing.expectEqual(@as(u64, 0), left);
                try self.test_context.expect_file("download", &self.test_context.data.data);
                self.shared.completed = true;
            },
            3 => {
                const success = self.options.mode == .valid;
                const completed = success and !self.options.resume_existing;
                try std.testing.expectEqual(completed, self.shared.completed);
                const expected_received: u64 = if (self.options.mode == .corrupt)
                    fixture.piece_len
                else if (completed)
                    fixture.data_len
                else
                    0;
                try std.testing.expectEqual(expected_received, downloaded);
                const remaining: u64 = if (success) 0 else fixture.data_len;
                try std.testing.expectEqual(remaining, left);
                self.shared.stopped = true;
            },
            else => return error.UnexpectedTrackerEvent,
        }
    }

    fn reply(self: *Tracker, request: []const u8, peers: bool) !void {
        var response: [26]u8 = @splat(0);
        if (self.options.reject_periodic and get(u32, request, 80) == 0) {
            std.mem.writeInt(u32, response[0..4], 3, .big);
            @memcpy(response[4..8], request[12..16]);
            try self.send(response[0..8]);
            self.shared.periodic.set(testing_io);
            return;
        }
        std.mem.writeInt(u32, response[0..4], 1, .big);
        @memcpy(response[4..8], request[12..16]);
        const interval: u32 = if (self.options.periodic) 1 else 1800;
        std.mem.writeInt(u32, response[8..12], interval, .big);
        if (peers) {
            @memcpy(response[20..24], &[_]u8{ 127, 0, 0, 1 });
            std.mem.writeInt(u16, response[24..26], self.peer_port, .big);
        }
        try self.send(response[0..if (peers) 26 else @as(usize, 20)]);
    }

    fn send(self: *Tracker, bytes: []const u8) !void {
        const source = self.source orelse return error.MissingTrackerSource;
        const io = testing_io;
        try self.socket.sendTimeout(io, &source, bytes, network.deadline(io, 1000));
    }
};

fn get(comptime T: type, bytes: []const u8, offset: usize) T {
    return std.mem.readInt(T, bytes[offset..][0..@sizeOf(T)], .big);
}

const Peer = struct {
    listener: *Io.net.Server,
    test_context: *context.Context,
    shared: *Shared,
    options: Options,

    fn serve(self: Peer) !void {
        const io = testing_io;
        if (self.options.magnet) {
            if (self.options.metadata_wait) {
                try self.shared.periodic.waitTimeout(io, network.deadline(io, 5000));
            }
            try metadata.serve(
                io,
                self.listener,
                .valid,
                self.test_context.data.info[0..self.test_context.data.info_len],
                &self.shared.identity,
            );
        }
        if (self.options.resume_existing) return;
        try network.bounded(io, exchange, .{self}, 7000);
    }

    fn exchange(self: Peer) !void {
        const io = testing_io;
        const stream = try self.listener.accept(io);
        defer stream.close(io);
        const connection = network.Connection{
            .io = io,
            .stream = stream,
            .timeout = network.deadline(io, 6000),
        };
        var hello: [68]u8 = undefined;
        try connection.read_exact(&hello);
        try self.shared.identity.ready.waitTimeout(io, connection.timeout);
        try std.testing.expectEqualSlices(u8, &self.shared.identity.bytes, hello[48..68]);
        try std.testing.expectEqualSlices(u8, &self.test_context.data.info_hash, hello[28..48]);
        if (self.options.mode == .disconnect) return;
        @memset(hello[20..28], 0);
        @memset(hello[48..68], 'T');
        try connection.write_all(&hello);
        try connection.write_all("\x00\x00\x00\x02\x05\xc0\x00\x00\x00\x01\x01");
        try self.requests(connection);
    }

    fn requests(self: Peer, connection: network.Connection) !void {
        var bytes: [16397]u8 = undefined;
        for (0..32) |_| {
            const request = connection.read_frame(&bytes) catch |err| switch (err) {
                error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => return,
                else => return err,
            };
            if (request.len == 0 or request[0] != 6) continue;
            if (self.options.periodic) {
                try self.shared.periodic.waitTimeout(testing_io, connection.timeout);
            }
            try self.respond(connection, request);
        }
        return error.PeerFrameBudgetExhausted;
    }

    fn respond(self: Peer, connection: network.Connection, request: []const u8) !void {
        try std.testing.expectEqual(@as(usize, 13), request.len);
        const index = get(u32, request, 1);
        const begin = get(u32, request, 5);
        const length = get(u32, request, 9);
        if (index > 1 or length == 0 or length > 16384) return error.InvalidRequest;
        const start = @as(u64, index) * fixture.piece_len + begin;
        const end = @min((@as(u64, index) + 1) * fixture.piece_len, fixture.data_len);
        if (start > end or length > end - start) return error.InvalidRequest;
        var bytes: [16397]u8 = undefined;
        std.mem.writeInt(u32, bytes[0..4], length + 9, .big);
        bytes[4] = 7;
        @memcpy(bytes[5..13], request[1..9]);
        @memcpy(bytes[13..][0..length], self.test_context.data.data[@intCast(start)..][0..length]);
        if (self.options.mode == .corrupt) bytes[13] ^= 1;
        connection.write_all(bytes[0 .. 13 + length]) catch |err| {
            if (self.options.mode != .corrupt) return err;
            switch (err) {
                error.ConnectionResetByPeer, error.SocketUnconnected => return,
                else => return err,
            }
        };
    }
};

fn invoke(test_context: *context.Context, address: Io.net.IpAddress, options: Options) !void {
    var buffer: [256]u8 = undefined;
    const text = try std.fmt.bufPrint(&buffer, "{f}", .{address});
    const expected: ?[]const u8 = switch (options.mode) {
        .valid => null,
        .corrupt => "HashMismatch",
        .disconnect => "EndOfStream",
    };
    if (!options.magnet) {
        return context.expect_result(try test_context.invoke(&.{
            "get", "data.torrent", text, "download", "5000",
        }), expected);
    }
    const hash = std.fmt.bytesToHex(test_context.data.info_hash, .lower);
    var uri_buffer: [512]u8 = undefined;
    const uri = try std.fmt.bufPrint(
        &uri_buffer,
        "magnet:?xt=urn:btih:{s}&tr=udp://{s}",
        .{ hash, text },
    );
    try context.expect_result(try test_context.invoke(&.{
        if (options.resume_existing) "magnet-resume" else "magnet", uri, "download", "5000",
    }), expected);
}

fn transfer(options: Options) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    if (options.resume_existing) try test_context.write("download", &test_context.data.data);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 2 });
    defer listener.deinit(io);
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var shared: Shared = .{};
    var tracker = Tracker{
        .test_context = &test_context,
        .socket = &socket,
        .peer_port = listener.socket.address.getPort(),
        .options = options,
        .shared = &shared,
    };
    var tracker_worker = try io.concurrent(Tracker.serve, .{&tracker});
    defer _ = tracker_worker.cancel(io) catch {};
    var peer_worker = try io.concurrent(Peer.serve, .{Peer{
        .listener = &listener,
        .test_context = &test_context,
        .shared = &shared,
        .options = options,
    }});
    defer _ = peer_worker.cancel(io) catch {};
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    try invoke(&test_context, socket.address, options);
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - started_ms;
    try tracker_worker.await(io);
    try peer_worker.await(io);
    try std.testing.expect(shared.stopped);
    try std.testing.expectEqual(@as(u32, if (options.reject_periodic) 2 else 1), tracker.connects);
    if (options.periodic) try std.testing.expect(shared.periodic_count != 0);
    if (options.drop_stopped) try std.testing.expect(elapsed_ms < 3000);
    try test_context.expect_file(
        "download",
        if (options.mode == .valid) &test_context.data.data else "",
    );
}

test "integration download tracker: get reannounces before data then completes and stops" {
    try transfer(.{ .periodic = true });
}

test "integration download tracker: hash failure stops without announcing completion" {
    try transfer(.{ .mode = .corrupt });
}

test "integration download tracker: magnet retains tracker identity through metadata and flush" {
    try transfer(.{ .magnet = true });
}

test "integration download tracker: already complete resume never sends completed event" {
    try transfer(.{ .magnet = true, .resume_existing = true });
}

test "integration download tracker: lost stopped response has bounded cleanup" {
    try transfer(.{ .drop_stopped = true });
}

test "integration download tracker: disconnected peer stops without completion" {
    try transfer(.{ .mode = .disconnect });
}

test "integration download tracker: periodic rejection does not cancel verified download" {
    try transfer(.{ .periodic = true, .reject_periodic = true });
}

test "integration download tracker: metadata retrieval retains periodic announcements" {
    try transfer(.{ .magnet = true, .periodic = true, .metadata_wait = true });
}
