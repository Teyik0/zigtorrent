const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const metadata = @import("metadata_peer.zig");
const tcp = @import("tcp_peer.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");

const File = struct { length: usize, path: []const []const u8 };
const Layout = enum { aligned, crossing, reserved };
const aligned = [_]File{
    .{ .length = 32768, .path = &.{"first"} },
    .{ .length = 7233, .path = &.{"second"} },
    .{ .length = 0, .path = &.{"empty"} },
};
const crossing = [_]File{
    .{ .length = 5000, .path = &.{"a"} },
    .{ .length = 7000, .path = &.{ "nested", "b" } },
    .{ .length = 0, .path = &.{"empty"} },
    .{ .length = 28001, .path = &.{ "nested", "c" } },
};
const reserved = [_]File{
    .{ .length = 32768, .path = &.{".zigtorrent.parts"} },
    .{ .length = 7233, .path = &.{"second"} },
};
const State = struct {
    context: context.Context,
    info: [2048]u8,
    info_len: usize,

    fn init(self: *State, layout: Layout) !void {
        try self.context.init();
        errdefer self.context.deinit();
        const files: []const File = switch (layout) {
            .aligned => &aligned,
            .crossing => &crossing,
            .reserved => &reserved,
        };
        var writer: Io.Writer = .fixed(&self.info);
        try writer.writeAll("d5:filesl");
        for (files) |file| {
            try writer.print("d6:lengthi{d}e4:pathl", .{file.length});
            for (file.path) |part| try writer.print("{d}:{s}", .{ part.len, part });
            try writer.writeAll("ee");
        }
        try writer.writeAll("e4:name6:bundle12:piece lengthi32768e6:pieces40:");
        for (0..2) |index| {
            var hash: [20]u8 = undefined;
            const begin = index * fixture.piece_len;
            const end = @min(begin + fixture.piece_len, fixture.data_len);
            std.crypto.hash.Sha1.hash(self.context.data.data[begin..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeByte('e');
        self.info_len = writer.end;
        std.crypto.hash.Sha1.hash(writer.buffered(), &self.context.data.info_hash, .{});
    }

    fn deinit(self: *State) void {
        self.context.deinit();
    }
};
const Options = struct {
    selection: []const u8,
    mask: u8 = 0,
    resume_existing: bool = false,
    expected_error: ?[]const u8 = null,
};

fn serve(state: *State, listener: *Io.net.Server, mask: u8, record: *tcp.Observations) !void {
    const io = testing_io;
    try metadata.serve(io, listener, .valid, state.info[0..state.info_len], null);
    if (mask != 0) try tcp.serve_observed(io, listener, .valid, &state.context.data, record);
}

fn transfer(state: *State, options: Options) !void {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 2 });
    defer listener.deinit(io);
    var record: tcp.Observations = .{};
    var worker = try io.concurrent(serve, .{ state, &listener, options.mask, &record });
    defer _ = worker.cancel(io) catch {};
    var uri: [1024]u8 = undefined;
    const hash = std.fmt.bytesToHex(state.context.data.info_hash, .lower);
    const text = try std.fmt.bufPrint(
        &uri,
        "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}&so={s}",
        .{ hash, listener.socket.address.getPort(), options.selection },
    );
    const result = try state.context.invoke(&.{
        if (options.resume_existing) "magnet-resume" else "magnet", text, "download", "4000",
    });
    try context.expect_result(result, options.expected_error);
    try worker.await(io);
    try std.testing.expectEqual(options.mask, record.pieces);
    const requests: usize = @as(usize, @intFromBool(options.mask & 1 != 0)) * 2 +
        @intFromBool(options.mask & 2 != 0);
    try std.testing.expectEqual(requests, record.count);
}

fn absent(state: *State, path: []const u8) !void {
    try std.testing.expectError(
        error.FileNotFound,
        state.context.directory.dir.access(testing_io, path, .{}),
    );
}

fn verify_crossing(state: *State) !void {
    try state.context.expect_file("download/nested/b", state.context.data.data[5000..12000]);
    try absent(state, "download/a");
    try absent(state, "download/empty");
    try absent(state, "download/nested/c");
    var bytes: [fixture.data_len + 128]u8 = undefined;
    const sidecar = try state.context.directory.dir.readFile(
        testing_io,
        "download/.zigtorrent.parts",
        &bytes,
    );
    try std.testing.expectEqual(@as(usize, 32 + fixture.piece_len), sidecar.len);
    try std.testing.expectEqualStrings("ZTP1", sidecar[0..4]);
    try std.testing.expectEqualSlices(u8, &state.context.data.info_hash, sidecar[4..24]);
    try std.testing.expectEqual(
        @as(u64, fixture.data_len),
        std.mem.readInt(u64, sidecar[24..32], .big),
    );
    try std.testing.expectEqualSlices(u8, state.context.data.data[0..5000], sidecar[32..5032]);
    try std.testing.expectEqualSlices(
        u8,
        state.context.data.data[12000..32768],
        sidecar[12032..32800],
    );
}

fn corrupt_byte(state: *State, path: []const u8, offset: u64) !void {
    const io = testing_io;
    const file = try state.context.directory.dir.openFile(io, path, .{ .mode = .read_write });
    defer file.close(io);
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 1), try file.readPositionalAll(io, &byte, offset));
    byte[0] ^= 1;
    try file.writePositionalAll(io, &byte, offset);
}

test "integration selection: aligned file requests only its final piece" {
    var state: State = undefined;
    try state.init(.aligned);
    defer state.deinit();
    try transfer(&state, .{ .selection = "1", .mask = 2 });
    try state.context.expect_file("download/second", state.context.data.data[32768..]);
    try absent(&state, "download/first");
    try absent(&state, "download/empty");
}

test "integration selection: crossing piece retains excluded bytes only in the sidecar" {
    var state: State = undefined;
    try state.init(.crossing);
    defer state.deinit();
    try transfer(&state, .{ .selection = "1", .mask = 1 });
    try verify_crossing(&state);
}

test "integration selection: empty selected file completes without a data connection" {
    var state: State = undefined;
    try state.init(.aligned);
    defer state.deinit();
    try transfer(&state, .{ .selection = "2" });
    try state.context.expect_file("download/empty", "");
    try absent(&state, "download/first");
    try absent(&state, "download/second");
}

test "integration selection: complete selected resume needs metadata but no data connection" {
    var state: State = undefined;
    try state.init(.crossing);
    defer state.deinit();
    try transfer(&state, .{ .selection = "1", .mask = 1 });
    try transfer(&state, .{ .selection = "1", .resume_existing = true });
    try verify_crossing(&state);
}

test "integration selection: corrupt selected file repairs only the selected crossing piece" {
    var state: State = undefined;
    try state.init(.crossing);
    defer state.deinit();
    try transfer(&state, .{ .selection = "1", .mask = 1 });
    try corrupt_byte(&state, "download/nested/b", 3);
    try transfer(&state, .{ .selection = "1", .mask = 1, .resume_existing = true });
    try verify_crossing(&state);
}

test "integration selection: corrupt sidecar bytes invalidate the whole crossing piece" {
    var state: State = undefined;
    try state.init(.crossing);
    defer state.deinit();
    try transfer(&state, .{ .selection = "1", .mask = 1 });
    try corrupt_byte(&state, "download/.zigtorrent.parts", 32 + 123);
    try transfer(&state, .{ .selection = "1", .mask = 1, .resume_existing = true });
    try verify_crossing(&state);
}

test "integration selection: excluded existing files remain unchanged during resume" {
    var state: State = undefined;
    try state.init(.crossing);
    defer state.deinit();
    try state.context.directory.dir.createDirPath(testing_io, "download");
    try state.context.write("download/a", "excluded existing data must survive");
    try transfer(&state, .{ .selection = "1", .mask = 1, .resume_existing = true });
    try state.context.expect_file("download/a", "excluded existing data must survive");
    try state.context.expect_file("download/nested/b", state.context.data.data[5000..12000]);
    try absent(&state, "download/nested/c");
}

test "integration selection: inclusive full range uses the ordinary file layout" {
    var state: State = undefined;
    try state.init(.crossing);
    defer state.deinit();
    try transfer(&state, .{ .selection = "0-3", .mask = 3 });
    try state.context.expect_file("download/a", state.context.data.data[0..5000]);
    try state.context.expect_file("download/nested/b", state.context.data.data[5000..12000]);
    try state.context.expect_file("download/empty", "");
    try state.context.expect_file("download/nested/c", state.context.data.data[12000..]);
    try absent(&state, "download/.zigtorrent.parts");
}

test "integration selection: metadata bounds reject absent file indices before output" {
    var state: State = undefined;
    try state.init(.aligned);
    defer state.deinit();
    try transfer(&state, .{ .selection = "3", .expected_error = "InvalidFileIndex" });
    try absent(&state, "download");
}

test "integration selection: sidecar path collision is rejected before output" {
    var state: State = undefined;
    try state.init(.reserved);
    defer state.deinit();
    try transfer(&state, .{ .selection = "1", .expected_error = "ConflictingPaths" });
    try absent(&state, "download");
}

test "integration selection: malformed selectors fail before peer connection or output" {
    var state: State = undefined;
    try state.init(.aligned);
    defer state.deinit();
    const hash = std.fmt.bytesToHex(state.context.data.info_hash, .lower);
    const selectors = [_][]const u8{
        "", "bad", "0-", "-1", "2-1", "0,,1", "0-99999999999999999999",
    };
    for (selectors) |selector| {
        var uri: [1024]u8 = undefined;
        const text = try std.fmt.bufPrint(
            &uri,
            "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:1&so={s}",
            .{ hash, selector },
        );
        try context.expect_result(try state.context.invoke(&.{
            "magnet", text, "download", "1000",
        }), "InvalidParameter");
        try absent(&state, "download");
    }
}

const Tracker = struct {
    state: *State,
    socket: *Io.net.Socket,
    peer_port: u16,
    source: ?Io.net.IpAddress = null,
    started: bool = false,
    stopped: bool = false,

    fn serve(self: *Tracker) !void {
        const io = testing_io;
        var bytes: [256]u8 = undefined;
        for (0..8) |_| {
            const packet = try self.socket.receiveTimeout(io, &bytes, network.deadline(io, 6000));
            try std.testing.expect(!packet.flags.trunc);
            if (self.source) |source| try std.testing.expect(source.eql(&packet.from));
            self.source = packet.from;
            if (packet.data.len == 16) {
                try std.testing.expectEqual(@as(u64, 0x41727101980), get(u64, packet.data, 0));
                try std.testing.expectEqual(@as(u32, 0), get(u32, packet.data, 8));
                var response: [16]u8 = @splat(0);
                @memcpy(response[4..8], packet.data[12..16]);
                std.mem.writeInt(u64, response[8..16], 123, .big);
                try self.send(&response);
            } else {
                try self.announce(packet.data);
                if (self.stopped) return;
            }
        }
        return error.TrackerPacketBudgetExhausted;
    }

    fn announce(self: *Tracker, bytes: []const u8) !void {
        try std.testing.expectEqual(@as(usize, 98), bytes.len);
        try std.testing.expectEqual(@as(u64, 123), get(u64, bytes, 0));
        try std.testing.expectEqual(@as(u32, 1), get(u32, bytes, 8));
        try std.testing.expectEqualSlices(u8, &self.state.context.data.info_hash, bytes[16..36]);
        const event = get(u32, bytes, 80);
        if (!self.started) {
            try std.testing.expectEqual(@as(u32, 2), event);
            try std.testing.expectEqual(@as(u64, 0), get(u64, bytes, 56));
            try std.testing.expectEqual(@as(u64, 1), get(u64, bytes, 64));
            try std.testing.expectEqual(@as(i32, 64), get(i32, bytes, 92));
            self.started = true;
        } else {
            try std.testing.expectEqual(@as(u32, 3), event);
            try std.testing.expectEqual(@as(u64, 7233), get(u64, bytes, 56));
            try std.testing.expectEqual(@as(u64, 32768), get(u64, bytes, 64));
            try std.testing.expectEqual(@as(i32, 0), get(i32, bytes, 92));
            try self.state.context.expect_file(
                "download/second",
                self.state.context.data.data[32768..],
            );
            try absent(self.state, "download/first");
            self.stopped = true;
        }
        try std.testing.expectEqual(@as(u64, 0), get(u64, bytes, 72));
        var response: [26]u8 = @splat(0);
        std.mem.writeInt(u32, response[0..4], 1, .big);
        @memcpy(response[4..8], bytes[12..16]);
        std.mem.writeInt(u32, response[8..12], 1800, .big);
        @memcpy(response[20..24], &[_]u8{ 127, 0, 0, 1 });
        std.mem.writeInt(u16, response[24..26], self.peer_port, .big);
        try self.send(response[0..if (event == 2) 26 else @as(usize, 20)]);
    }

    fn send(self: *Tracker, bytes: []const u8) !void {
        const io = testing_io;
        const source = self.source orelse return error.MissingTrackerSource;
        try self.socket.sendTimeout(io, &source, bytes, network.deadline(io, 1000));
    }
};

fn get(comptime T: type, bytes: []const u8, offset: usize) T {
    return std.mem.readInt(T, bytes[offset..][0..@sizeOf(T)], .big);
}

test "integration selection: partial completion keeps tracker left without announcing completed" {
    const io = testing_io;
    var state: State = undefined;
    try state.init(.aligned);
    defer state.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 2 });
    defer listener.deinit(io);
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var tracker: Tracker = .{
        .state = &state,
        .socket = &socket,
        .peer_port = listener.socket.address.getPort(),
    };
    var tracker_worker = try io.concurrent(Tracker.serve, .{&tracker});
    defer _ = tracker_worker.cancel(io) catch {};
    var record: tcp.Observations = .{};
    var peer_worker = try io.concurrent(serve, .{ &state, &listener, @as(u8, 2), &record });
    defer _ = peer_worker.cancel(io) catch {};
    const hash = std.fmt.bytesToHex(state.context.data.info_hash, .lower);
    var uri: [1024]u8 = undefined;
    const text = try std.fmt.bufPrint(
        &uri,
        "magnet:?xt=urn:btih:{s}&tr=udp://127.0.0.1:{d}&so=1",
        .{ hash, socket.address.getPort() },
    );
    try context.expect_result(try state.context.invoke(&.{
        "magnet", text, "download", "4000",
    }), null);
    try peer_worker.await(io);
    try tracker_worker.await(io);
    try std.testing.expect(tracker.started and tracker.stopped);
    try std.testing.expectEqual(@as(u8, 2), record.pieces);
    try std.testing.expectEqual(@as(usize, 1), record.count);
    try state.context.expect_file("download/second", state.context.data.data[32768..]);
    try absent(&state, "download/first");
}

fn serve_interrupted(state: *State, listener: *Io.net.Server, record: *tcp.Observations) !void {
    const io = testing_io;
    try metadata.serve(io, listener, .valid, state.info[0..state.info_len], null);
    try tcp.serve_observed(io, listener, .crash, &state.context.data, record);
}

test "integration selection: killed crossing transfer resumes only the missing selected piece" {
    const io = testing_io;
    var state: State = undefined;
    try state.init(.crossing);
    defer state.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 2 });
    defer listener.deinit(io);
    var record: tcp.Observations = .{ .withdraw_verified = true };
    var worker = try io.concurrent(serve_interrupted, .{ &state, &listener, &record });
    defer _ = worker.cancel(io) catch {};
    var uri: [1024]u8 = undefined;
    const hash = std.fmt.bytesToHex(state.context.data.info_hash, .lower);
    const text = try std.fmt.bufPrint(
        &uri,
        "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}&so=3",
        .{ hash, listener.socket.address.getPort() },
    );
    var child = try state.context.spawn(&.{ "magnet", text, "download", "4000" });
    defer child.kill(io);
    try record.ready.waitTimeout(io, network.deadline(io, 5000));
    child.kill(io);
    record.release.set(io);
    try worker.await(io);
    try std.testing.expectEqual(@as(u8, 1), record.pieces);
    try state.context.expect_file("download/nested/c", state.context.data.data[12000..32768]);
    try absent(&state, "download/a");
    try absent(&state, "download/nested/b");
    try absent(&state, "download/empty");
    try transfer(&state, .{ .selection = "3", .mask = 2, .resume_existing = true });
    try state.context.expect_file("download/nested/c", state.context.data.data[12000..]);
    try absent(&state, "download/a");
    try absent(&state, "download/nested/b");
    try absent(&state, "download/empty");
}
