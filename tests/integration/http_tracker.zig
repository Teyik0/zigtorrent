const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const metadata = @import("metadata_peer.zig");
const tcp = @import("tcp_peer.zig");
const fixture = @import("fixture.zig");
const seed = @import("seed.zig");
const process = @import("process.zig");

const Mode = enum { length, chunked, eof, status, truncated, ambiguous, lost };
const Options = struct { mode: Mode = .length, ipv6: bool = false, partial: bool = false };
const Tracker = struct {
    listener: *Io.net.Server,
    peer: Io.net.IpAddress,
    state: *context.Context,
    identity: *metadata.Identity,
    mode: Mode,
    partial: bool,
    seed: bool = false,
    periodic: Io.Event = .unset,
    announces: u32 = 0,
    completed: bool = false,
    stopped: bool = false,
    key: ?u32 = null,
    port: ?u16 = null,

    fn run(self: *Tracker) !void {
        try network.bounded(testing_io, loop, .{self}, 7000);
    }

    fn loop(self: *Tracker) !void {
        const io = testing_io;
        for (0..8) |_| {
            const stream = try self.listener.accept(io);
            defer stream.close(io);
            const connection: network.Connection = .{
                .io = io,
                .stream = stream,
                .timeout = network.deadline(io, 5000),
            };
            var bytes: [8192]u8 = undefined;
            const request = try read_request(connection, &bytes);
            try self.observe(request);
            try self.respond(connection);
            if (self.stopped) return;
        }
        return error.HttpAnnounceBudget;
    }

    fn observe(self: *Tracker, request: []const u8) !void {
        try std.testing.expect(std.mem.startsWith(u8, request, "GET /announce?passkey=a%2Bb&"));
        try std.testing.expect(std.mem.indexOf(u8, request, " HTTP/1.1\r\n") != null);
        var host: [96]u8 = undefined;
        const expected_host = try std.fmt.bufPrint(&host, "Host: {f}\r\n", .{
            self.listener.socket.address,
        });
        try std.testing.expect(std.mem.indexOf(u8, request, expected_host) != null);
        try std.testing.expect(std.mem.indexOf(u8, request, "Connection: close\r\n") != null);
        var hash: [20]u8 = undefined;
        var peer_id: [20]u8 = undefined;
        try decode_binary(try parameter(request, "info_hash"), &hash);
        try decode_binary(try parameter(request, "peer_id"), &peer_id);
        try std.testing.expectEqualSlices(u8, &self.state.data.info_hash, &hash);
        try self.identity.observe(&peer_id);
        const key = try number(u32, request, "key");
        const port = try number(u16, request, "port");
        if (self.key) |previous| try std.testing.expectEqual(previous, key);
        if (self.port) |previous| try std.testing.expectEqual(previous, port);
        try std.testing.expect(port != 0);
        self.key = key;
        self.port = port;
        try std.testing.expectEqualStrings("1", try parameter(request, "compact"));
        try std.testing.expectEqual(@as(u64, 0), try number(u64, request, "uploaded"));
        const event = parameter(request, "event") catch |err| switch (err) {
            error.MissingParameter => "",
            else => return err,
        };
        if (self.announces == 0) {
            try std.testing.expectEqualStrings("started", event);
            try std.testing.expectEqual(
                @as(u64, if (self.seed) 0 else 1),
                try number(u64, request, "left"),
            );
            try std.testing.expectEqual(@as(u64, 0), try number(u64, request, "downloaded"));
        } else try self.observe_final(request, event);
        self.announces += 1;
    }

    fn observe_final(self: *Tracker, request: []const u8, event: []const u8) !void {
        if (event.len == 0) {
            try std.testing.expect(self.seed);
            self.periodic.set(testing_io);
        } else if (std.mem.eql(u8, event, "completed")) {
            try std.testing.expect(
                !self.seed and !self.partial and !self.completed and !self.stopped,
            );
            self.completed = true;
            try self.state.expect_file("download", &self.state.data.data);
        } else {
            try std.testing.expectEqualStrings("stopped", event);
            try std.testing.expect(!self.stopped);
            self.stopped = true;
        }
        if (self.mode == .status or self.mode == .truncated or
            self.mode == .ambiguous or self.mode == .lost) return;
        const written: u64 = if (self.seed) 0 else if (self.partial) 7233 else fixture.data_len;
        const left: u64 = if (self.partial) fixture.piece_len else 0;
        try std.testing.expectEqual(written, try number(u64, request, "downloaded"));
        try std.testing.expectEqual(left, try number(u64, request, "left"));
        try std.testing.expectEqual(@as(i32, 0), try number(i32, request, "numwant"));
    }

    fn respond(self: *Tracker, connection: network.Connection) !void {
        if (self.mode == .lost and self.announces == 1) return;
        switch (self.mode) {
            .status => return connection.write_all(
                "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\n\r\n",
            ),
            .truncated => return connection.write_all(
                "HTTP/1.1 200 OK\r\nContent-Length: 900\r\n\r\nd",
            ),
            .ambiguous => return connection.write_all(
                "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n" ++
                    "Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
            ),
            else => {},
        }
        var body: [128]u8 = undefined;
        const payload = try response_body(self.peer, self.seed, &body);
        var header: [128]u8 = undefined;
        switch (self.mode) {
            .length, .lost => {
                const text = try std.fmt.bufPrint(
                    &header,
                    "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n" ++
                        "Connection: close\r\n\r\n",
                    .{payload.len},
                );
                try connection.write_all(text);
                try connection.write_all(payload);
            },
            .chunked => try chunked(connection, payload),
            .eof => {
                try connection.write_all("HTTP/1.0 200 OK\r\n\r\n");
                try connection.write_all(payload);
            },
            else => return error.InvalidMode,
        }
    }
};

fn read_request(connection: network.Connection, buffer: []u8) ![]const u8 {
    var length: usize = 0;
    while (length < buffer.len) {
        try connection.read_exact(buffer[length..][0..1]);
        length += 1;
        if (length >= 4 and std.mem.eql(u8, buffer[length - 4 .. length], "\r\n\r\n")) {
            return buffer[0..length];
        }
    }
    return error.HttpRequestTooLarge;
}

fn parameter(request: []const u8, name: []const u8) ![]const u8 {
    const query = std.mem.indexOfScalar(u8, request, '?') orelse return error.MissingQuery;
    const end = std.mem.indexOfScalarPos(u8, request, query, ' ') orelse return error.BadQuery;
    var fields = std.mem.splitScalar(u8, request[query + 1 .. end], '&');
    while (fields.next()) |field| {
        const equal = std.mem.indexOfScalar(u8, field, '=') orelse return error.BadQuery;
        if (std.mem.eql(u8, field[0..equal], name)) return field[equal + 1 ..];
    }
    return error.MissingParameter;
}

fn number(comptime Type: type, request: []const u8, name: []const u8) !Type {
    return std.fmt.parseInt(Type, try parameter(request, name), 10);
}

fn decode_binary(source: []const u8, output: *[20]u8) !void {
    try std.testing.expectEqual(@as(usize, 60), source.len);
    for (output, 0..) |*byte, index| {
        const offset = index * 3;
        try std.testing.expectEqual(@as(u8, '%'), source[offset]);
        const high = try std.fmt.charToDigit(source[offset + 1], 16);
        const low = try std.fmt.charToDigit(source[offset + 2], 16);
        byte.* = high * 16 + low;
    }
}

fn response_body(peer: Io.net.IpAddress, short_interval: bool, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll(if (short_interval) "d8:intervali1e" else "d8:intervali1800e");
    switch (peer) {
        .ip4 => |value| {
            try writer.writeAll("5:peers6:");
            try writer.writeAll(&value.bytes);
        },
        .ip6 => |value| {
            try writer.writeAll("5:peers0:6:peers618:");
            try writer.writeAll(&value.bytes);
        },
    }
    var port: [2]u8 = undefined;
    std.mem.writeInt(u16, &port, peer.getPort(), .big);
    try writer.writeAll(&port);
    try writer.writeByte('e');
    return writer.buffered();
}

fn chunked(connection: network.Connection, body: []const u8) !void {
    try connection.write_all("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n");
    for (body) |byte| {
        const fragment: [6]u8 = .{ '1', '\r', '\n', byte, '\r', '\n' };
        try connection.write_all(&fragment);
    }
    try connection.write_all("0\r\n\r\n");
}

fn peer_run(state: *context.Context, server: *Io.net.Server, info: []const u8) !void {
    try metadata.serve(testing_io, server, .valid, info, null);
    try tcp.serve(testing_io, server, .valid, &state.data);
}

fn partial_info(state: *context.Context, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d5:filesld6:lengthi32768e4:pathl5:firstee");
    try writer.writeAll("d6:lengthi7233e4:pathl6:secondeee4:name6:bundle");
    try writer.writeAll("12:piece lengthi32768e6:pieces40:");
    const original = state.data.info[0..state.data.info_len];
    try writer.writeAll(original[original.len - 41 .. original.len - 1]);
    try writer.writeByte('e');
    std.crypto.hash.Sha1.hash(writer.buffered(), &state.data.info_hash, .{});
    return writer.buffered();
}

fn listen(address: Io.net.IpAddress, ipv6: bool) !Io.net.Server {
    return address.listen(testing_io, .{ .kernel_backlog = 8 }) catch |err| switch (err) {
        error.AddressFamilyUnsupported, error.AddressUnavailable => {
            if (ipv6) return error.SkipZigTest;
            return err;
        },
        else => return err,
    };
}

fn run(options: Options) !void {
    const io = testing_io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const address: Io.net.IpAddress = if (options.ipv6)
        .{ .ip6 = .loopback(0) }
    else
        .{ .ip4 = .loopback(0) };
    var peer = try listen(address, options.ipv6);
    defer peer.deinit(io);
    var good = try listen(address, options.ipv6);
    defer good.deinit(io);
    var bad = try listen(address, options.ipv6);
    defer bad.deinit(io);
    var info_buffer: [512]u8 = undefined;
    const info = if (options.partial)
        try partial_info(&state, &info_buffer)
    else
        state.data.info[0..state.data.info_len];
    var serving = try io.concurrent(peer_run, .{ &state, &peer, info });
    defer _ = serving.cancel(io) catch {};
    var identity: metadata.Identity = .{};
    var tracker = Tracker{
        .listener = &good,
        .peer = peer.socket.address,
        .state = &state,
        .identity = &identity,
        .mode = .length,
        .partial = options.partial,
    };
    const fallback = options.mode == .status or options.mode == .truncated or
        options.mode == .ambiguous or options.mode == .lost;
    if (!fallback) tracker.mode = options.mode;
    var tracking = try io.concurrent(Tracker.run, .{&tracker});
    defer _ = tracking.cancel(io) catch {};
    var rejected = Tracker{
        .listener = &bad,
        .peer = peer.socket.address,
        .state = &state,
        .identity = &identity,
        .mode = options.mode,
        .partial = options.partial,
    };
    var rejecting = if (fallback) try io.concurrent(Tracker.run, .{&rejected}) else null;
    defer if (rejecting) |*task| {
        _ = task.cancel(io) catch {};
    };
    var uri: [1024]u8 = undefined;
    const text = try uri_for(&state, .{
        .primary = if (fallback) bad.socket.address else good.socket.address,
        .secondary = if (fallback) good.socket.address else null,
        .partial = options.partial,
    }, &uri);
    const result = try state.invoke(&.{ "magnet", text, "download", "5000" });
    context.expect_result(result, null) catch |err| {
        std.debug.print("HTTP fixture CLI stderr: {s}\n", .{result.stderr});
        return err;
    };
    try serving.await(io);
    try tracking.await(io);
    if (rejecting) |*task| try task.await(io);
    try std.testing.expect(tracker.stopped and tracker.completed == !options.partial);
    if (fallback) try std.testing.expect(rejected.stopped and !rejected.completed);
    if (options.partial) {
        try state.expect_file("download/second", state.data.data[fixture.piece_len..]);
    } else try state.expect_file("download", &state.data.data);
}

const UriOptions = struct {
    primary: Io.net.IpAddress,
    secondary: ?Io.net.IpAddress,
    partial: bool,
};

fn uri_for(state: *context.Context, options: UriOptions, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.print("magnet:?xt=urn:btih:{x}&tr=http://{f}/announce?passkey=a%252Bb", .{
        state.data.info_hash, options.primary,
    });
    if (options.secondary) |address| {
        try writer.print("&tr=http://{f}/announce?passkey=a%252Bb", .{address});
    }
    if (options.partial) try writer.writeAll("&so=1");
    return writer.buffered();
}

test "integration HTTP tracker: content length discovers peers and announces completion" {
    try run(.{});
}

test "integration HTTP tracker: fragmented chunked body is decoded for every lifecycle event" {
    try run(.{ .mode = .chunked });
}

test "integration HTTP tracker: close delimited body is accepted" {
    try run(.{ .mode = .eof });
}

test "integration HTTP tracker: IPv6 Host and peers6 retain their address family" {
    try run(.{ .ipv6 = true });
}

test "integration HTTP tracker: non success status falls back and still attempts stopped" {
    try run(.{ .mode = .status });
}

test "integration HTTP tracker: truncated body falls back without leaking the connection" {
    try run(.{ .mode = .truncated });
}

test "integration HTTP tracker: ambiguous transfer framing is isolated before fallback" {
    try run(.{ .mode = .ambiguous });
}

test "integration HTTP tracker: completed selection retains missing bytes and skips completed" {
    try run(.{ .partial = true });
}

fn seed_lifecycle() !void {
    const io = testing_io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try listen(address, false);
    defer listener.deinit(io);
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "http://{f}/announce?passkey=a%2Bb", .{
        listener.socket.address,
    });
    var torrent: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&torrent);
    try writer.print("d8:announce{d}:{s}4:info", .{ url.len, url });
    try writer.writeAll(state.data.info[0..state.data.info_len]);
    try writer.writeByte('e');
    try state.write("data.torrent", writer.buffered());
    try state.write("source", &state.data.data);
    var child = try state.spawn(&.{
        "seed-trackers", "data.torrent", "127.0.0.1:0", "source", "7000", "1", "1",
    });
    defer child.kill(io);
    var line: [128]u8 = undefined;
    const bound = try context.ready(&child, &line);
    var identity: metadata.Identity = .{};
    var tracker = Tracker{
        .listener = &listener,
        .peer = bound,
        .state = &state,
        .identity = &identity,
        .mode = .length,
        .partial = false,
        .seed = true,
        .port = bound.getPort(),
    };
    var tracking = try io.concurrent(Tracker.run, .{&tracker});
    defer _ = tracking.cancel(io) catch {};
    try tracker.periodic.waitTimeout(io, network.deadline(io, 5000));
    const connection = try seed.connect(bound, &state.data);
    connection.stream.close(io);
    const result = try process.finish(io, &child, 5000, &state.stdout, &state.stderr);
    try context.expect_result(result, null);
    try tracking.await(io);
    try std.testing.expect(tracker.stopped and !tracker.completed and tracker.announces >= 3);
    try state.expect_file("source", &state.data.data);
}

test "integration HTTP tracker: seeding announces actual port periodic state and stopped" {
    try seed_lifecycle();
}

test "integration HTTP tracker: lost started response falls back and still cleans up registration" {
    try run(.{ .mode = .lost });
}
