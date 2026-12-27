const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");
const metadata = @import("metadata_peer.zig");

const Mode = enum { fresh, resume_existing, cross_peer, unavailable, corrupt };
const Options = struct { mode: Mode = .fresh, ipv6: bool = false };
const Block = struct { index: u32, begin: u32, length: u32 };
const Record = struct {
    downloaded: u8 = 0,
    uploaded_bytes: usize = 0,
    have_zero: bool = false,
    resumed: bool = false,
    closed: bool = false,
};
const Peer = struct {
    listener: *Io.net.Server,
    test_context: *context.Context,
    identity: *metadata.Identity,
    record: *Record,
    mode: Mode,
    index: u1,
};
const Session = struct {
    connection: network.Connection,
    peer: Peer,
    pending: ?Block = null,
    unchoked: bool = false,
    requested_upload: bool = false,
    uploaded: bool = false,
    withdrawn: bool = false,

    fn requester(self: *const Session) bool {
        return self.peer.mode != .cross_peer or self.peer.index == 1;
    }

    fn read(self: *Session) !void {
        var bytes: [16397]u8 = undefined;
        for (0..128) |_| {
            const payload = self.connection.read_frame(&bytes) catch |err| switch (err) {
                error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => {
                    self.peer.record.closed = true;
                    return;
                },
                else => return err,
            };
            try self.receive(payload);
            try self.maybe_request_upload();
        }
        return error.FrameBudgetExhausted;
    }

    fn receive(self: *Session, payload: []const u8) !void {
        if (payload.len == 0) return;
        switch (payload[0]) {
            1 => {
                try std.testing.expectEqual(@as(usize, 1), payload.len);
                self.unchoked = true;
            },
            4 => {
                try std.testing.expectEqual(@as(usize, 5), payload.len);
                const index = std.mem.readInt(u32, payload[1..5], .big);
                if (index == 0) self.peer.record.have_zero = true;
            },
            5 => {
                try std.testing.expectEqualSlices(u8, "\x05\x80", payload);
                switch (self.peer.mode) {
                    .resume_existing => self.peer.record.resumed = true,
                    .cross_peer => self.peer.record.have_zero = true,
                    else => return error.UnexpectedBitfield,
                }
            },
            6 => try self.download_request(try request(payload)),
            7 => try self.upload_response(payload),
            20 => if (!withdraws(self.peer.mode) or payload.len < 2 or payload[1] != 0) {
                return error.UnexpectedExtension;
            },
            else => {},
        }
    }

    fn download_request(self: *Session, block: Block) !void {
        try validate_block(block);
        if (self.peer.mode == .resume_existing) {
            try std.testing.expectEqual(@as(u32, 1), block.index);
        }
        if (self.peer.mode == .cross_peer) {
            try std.testing.expectEqual(@as(u32, self.peer.index), block.index);
        }
        self.peer.record.downloaded |= @as(u8, 1) << @intCast(block.index);
        if (self.peer.mode == .unavailable) return;
        if (block.index == 0 or self.uploaded) {
            try send_block(self.connection, &self.peer.test_context.data, block);
            try self.maybe_withdraw(block);
            return;
        }
        try std.testing.expect(self.pending == null);
        self.pending = block;
    }

    fn maybe_withdraw(self: *Session, block: Block) !void {
        if (!withdraws(self.peer.mode) or self.withdrawn) return;
        if (block.index != 0 or block.begin + block.length != fixture.piece_len) return;
        self.withdrawn = true;
        try send(self.connection, "\x14\x03\x00\x00\x00\x00");
    }

    fn maybe_request_upload(self: *Session) !void {
        if (!self.requester() or self.requested_upload or !self.unchoked) return;
        const ready = self.peer.record.have_zero or self.peer.record.resumed;
        if (!ready and self.peer.mode != .unavailable) return;
        if (self.peer.mode == .corrupt) try corrupt_file(self.peer.test_context);
        const block = upload_block(self.peer.mode);
        var bytes: [13]u8 = undefined;
        bytes[0] = 6;
        std.mem.writeInt(u32, bytes[1..5], block.index, .big);
        std.mem.writeInt(u32, bytes[5..9], block.begin, .big);
        std.mem.writeInt(u32, bytes[9..13], block.length, .big);
        self.requested_upload = true;
        try send(self.connection, &bytes);
    }

    fn upload_response(self: *Session, payload: []const u8) !void {
        try std.testing.expect(self.requested_upload and !self.uploaded);
        try std.testing.expect(self.peer.mode != .unavailable and self.peer.mode != .corrupt);
        const block = upload_block(self.peer.mode);
        try std.testing.expectEqual(@as(usize, 9 + block.length), payload.len);
        try std.testing.expectEqual(block.index, std.mem.readInt(u32, payload[1..5], .big));
        try std.testing.expectEqual(block.begin, std.mem.readInt(u32, payload[5..9], .big));
        const expected = self.peer.test_context.data.data[block.begin..][0..block.length];
        try std.testing.expectEqualSlices(u8, expected, payload[9..]);
        self.peer.record.uploaded_bytes += block.length;
        self.uploaded = true;
        if (self.pending) |pending| {
            try send_block(self.connection, &self.peer.test_context.data, pending);
            self.pending = null;
        }
    }
};

fn withdraws(mode: Mode) bool {
    return mode == .fresh or mode == .corrupt;
}

fn send(connection: network.Connection, payload: []const u8) !void {
    var bytes: [16397]u8 = undefined;
    try connection.write_all(try network.frame(payload, &bytes));
}

fn request(payload: []const u8) !Block {
    try std.testing.expectEqual(@as(usize, 13), payload.len);
    return .{
        .index = std.mem.readInt(u32, payload[1..5], .big),
        .begin = std.mem.readInt(u32, payload[5..9], .big),
        .length = std.mem.readInt(u32, payload[9..13], .big),
    };
}

fn validate_block(block: Block) !void {
    try std.testing.expect(block.index < 2);
    try std.testing.expect(block.length > 0 and block.length <= 16384);
    const length: u32 = if (block.index == 0)
        fixture.piece_len
    else
        fixture.data_len - fixture.piece_len;
    try std.testing.expect(block.begin <= length);
    try std.testing.expect(block.length <= length - block.begin);
}

fn upload_block(mode: Mode) Block {
    return .{
        .index = 0,
        .begin = if (mode == .resume_existing) 16384 else 11,
        .length = if (mode == .cross_peer) 1024 else 16384,
    };
}

fn send_block(connection: network.Connection, data: *const fixture.Fixture, block: Block) !void {
    var bytes: [16393]u8 = undefined;
    bytes[0] = 7;
    std.mem.writeInt(u32, bytes[1..5], block.index, .big);
    std.mem.writeInt(u32, bytes[5..9], block.begin, .big);
    const start = @as(usize, block.index) * fixture.piece_len + block.begin;
    @memcpy(bytes[9..][0..block.length], data.data[start..][0..block.length]);
    try send(connection, bytes[0 .. 9 + block.length]);
}

fn corrupt_file(test_context: *context.Context) !void {
    const io = testing_io;
    const file = try test_context.directory.dir.openFile(io, "download", .{ .mode = .read_write });
    defer file.close(io);
    const byte = test_context.data.data[0] ^ 1;
    try file.writePositionalAll(io, &.{byte}, 0);
}

fn serve(peer: Peer) anyerror!void {
    const io = testing_io;
    if (peer.index == 0) {
        const data = &peer.test_context.data;
        try metadata.serve(io, peer.listener, .valid, data.info[0..data.info_len], peer.identity);
    }
    const stream = try peer.listener.accept(io);
    defer stream.close(io);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 5000),
    };
    var hello: [68]u8 = undefined;
    try connection.read_exact(&hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expectEqualSlices(u8, &peer.test_context.data.info_hash, hello[28..48]);
    @memset(hello[20..28], 0);
    if (withdraws(peer.mode)) hello[25] = 16;
    @memset(hello[48..68], @as(u8, 'A') + @as(u8, peer.index));
    try connection.write_all(&hello);
    if (withdraws(peer.mode)) try send(connection, "\x14\x00d1:md11:lt_donthavei3eee");
    const available: u8 = if (peer.mode == .cross_peer)
        (if (peer.index == 0) @as(u8, 0x80) else @as(u8, 0x40))
    else
        0xc0;
    try send(connection, &.{ 5, available });
    try send(connection, "\x01");
    try send(connection, "\x02");
    var session = Session{ .connection = connection, .peer = peer };
    try session.read();
}

fn run(options: Options) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    if (options.mode == .resume_existing) {
        try test_context.write("download", test_context.data.data[0..fixture.piece_len]);
    }
    const address: Io.net.IpAddress = if (options.ipv6)
        .{ .ip6 = .loopback(0) }
    else
        .{ .ip4 = .loopback(0) };
    var listeners: [2]Io.net.Server = undefined;
    var listeners_len: usize = 0;
    defer for (listeners[0..listeners_len]) |*listener| listener.deinit(io);
    var tasks: [2]Io.Future(anyerror!void) = undefined;
    var tasks_len: usize = 0;
    defer for (tasks[0..tasks_len]) |*task| {
        _ = task.cancel(io) catch {};
    };
    var records: [2]Record = .{ .{}, .{} };
    var identity: metadata.Identity = .{};
    var uri_buffer: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&uri_buffer);
    const digest = std.fmt.bytesToHex(test_context.data.info_hash, .lower);
    try writer.print("magnet:?xt=urn:btih:{s}", .{digest});
    const count: usize = if (options.mode == .cross_peer) 2 else 1;
    for (0..count) |index| {
        listeners[index] = address.listen(io, .{ .kernel_backlog = 2 }) catch |err| {
            if (options.ipv6) return error.SkipZigTest;
            return err;
        };
        listeners_len += 1;
        try writer.print("&x.pe={f}", .{listeners[index].socket.address});
        tasks[index] = try io.concurrent(serve, .{Peer{
            .listener = &listeners[index],
            .test_context = &test_context,
            .identity = &identity,
            .record = &records[index],
            .mode = options.mode,
            .index = @intCast(index),
        }});
        tasks_len += 1;
    }
    try invoke(&test_context, options.mode, writer.buffered());
    for (tasks[0..tasks_len]) |*task| try task.await(io);
    try verify(&test_context, records[0..count], options.mode);
}

fn invoke(test_context: *context.Context, mode: Mode, uri: []const u8) !void {
    const expected: ?[]const u8 = switch (mode) {
        .unavailable => "UploadPieceUnavailable",
        .corrupt => "UploadIntegrityMismatch",
        else => null,
    };
    const result = try test_context.invoke(&.{
        if (mode == .resume_existing) "magnet-resume" else "magnet", uri, "download", "5000",
    });
    try context.expect_result(result, expected);
}

fn verify(test_context: *context.Context, records: []const Record, mode: Mode) !void {
    if (mode != .unavailable and mode != .corrupt) {
        try test_context.expect_file("download", &test_context.data.data);
    }
    const record = records[if (mode == .cross_peer) 1 else 0];
    try std.testing.expect(record.closed);
    if (mode == .unavailable or mode == .corrupt) {
        try std.testing.expectEqual(@as(usize, 0), record.uploaded_bytes);
        return;
    }
    try std.testing.expectEqual(@as(usize, upload_block(mode).length), record.uploaded_bytes);
    try std.testing.expect(record.have_zero or record.resumed);
    try std.testing.expectEqual(mode == .resume_existing, record.resumed);
    if (mode == .cross_peer) {
        try std.testing.expectEqual(@as(u8, 1), records[0].downloaded);
        try std.testing.expectEqual(@as(u8, 2), records[1].downloaded);
    }
}

test "integration download upload: verified piece is served while another piece is pending" {
    try run(.{});
}

test "integration download upload: IPv6 data connection serves verified blocks" {
    try run(.{ .ipv6 = true });
}

test "integration download upload: resumed verified piece is served before new data arrives" {
    try run(.{ .mode = .resume_existing });
}

test "integration download upload: peer receives HAVE and data acquired from another peer" {
    try run(.{ .mode = .cross_peer });
}

test "integration download upload: unverified piece request returns no data" {
    try run(.{ .mode = .unavailable });
}

test "integration download upload: disk corruption after HAVE prevents upload and completion" {
    try run(.{ .mode = .corrupt });
}
