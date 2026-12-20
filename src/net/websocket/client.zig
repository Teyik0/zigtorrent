const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
pub const wire = @import("wire.zig");
const tcp = @import("../tcp_deadline.zig");
const deadline_writer = @import("write_deadline.zig");
const tls = @import("../../tls/client.zig");
const chain = @import("../../crypto/chain.zig");
const addresses = @import("../utp/address.zig");
const Io = std.Io;
const write_chunk_bytes = 16384;
pub const frames_max = 8388608;
pub const bytes_max: u64 = 17179869184;
pub const Workspace = struct {
    incoming: [wire.header_bytes_max + wire.frame_bytes_max]u8 = undefined,
    outgoing: [write_chunk_bytes + 14]u8 = undefined,
    message: [wire.message_bytes_max]u8 = undefined,
    tls: tls.Workspace = undefined,
};
pub const Options = struct {
    url: wire.Url,
    address: Io.net.IpAddress,
    timeout: Io.Timeout,
    roots: chain.Certificates = .{ .bytes = &.{}, .spans = &.{} },
};
pub const State = enum { connecting, open, closing, closed };
const Transport = union(enum) { plain: Io.net.Stream, secure: tls.Connection };

pub const Connection = struct {
    io: Io,
    workspace: *Workspace,
    transport: ?Transport = null,
    receiver: wire.Receiver = .{},
    state: State = .connecting,
    incoming_start: u32 = 0,
    incoming_end: u32 = 0,
    frames_read: u32 = 0,
    frames_written: u32 = 0,
    bytes_read: u64 = 0,
    bytes_written: u64 = 0,
    pings_received: u32 = 0,
    pongs_received: u32 = 0,
    close_sent: bool = false,
    close_received: bool = false,
    peer_close_code: ?u16 = null,
    failure: ?anyerror = null,

    pub fn connect(io: Io, options: Options, workspace: *Workspace) !Connection {
        try options.url.validate();
        try addresses.validate_peer(options.address);
        if (options.address.getPort() != options.url.port)
            return error.InvalidTrackerAddress;
        if (options.url.secure and options.roots.spans.len == 0) return error.TlsTrustRequired;
        const timeout = try bounded_timeout(io, options.timeout);
        const transport = open_transport(io, options, workspace, timeout) catch |err| {
            clear_buffers(workspace);
            return err;
        };
        var result: Connection = .{ .io = io, .workspace = workspace, .transport = transport };
        errdefer result.cancel();
        try result.upgrade(options.url, timeout);
        result.state = .open;
        return result;
    }

    fn upgrade(self: *Connection, url: wire.Url, timeout: Io.Timeout) !void {
        var nonce: [16]u8 = undefined;
        self.io.random(&nonce);
        const request = try wire.upgrade_request(.{
            .url = url,
            .nonce = nonce,
        }, &self.workspace.outgoing);
        try self.write_raw(request, timeout);
        while (true) {
            const input = self.workspace.incoming[0..self.incoming_end];
            const count = wire.upgrade_response(input, nonce) catch |err| {
                if (err != error.WebSocketIncomplete) return err;
                try self.read_more(timeout);
                continue;
            };
            self.incoming_start = count;
            return;
        }
    }

    pub fn send(self: *Connection, message: wire.Message, timeout: Io.Timeout) !void {
        try self.check_open();
        const bound = try bounded_timeout(self.io, timeout);
        if (message.bytes.len > wire.message_bytes_max) return error.WebSocketMessageTooLarge;
        if (wire.overlap(message.bytes, &self.workspace.outgoing) or
            wire.overlap(message.bytes, std.mem.asBytes(self))) return error.WebSocketAliasedBuffer;
        if (message.kind == .text and !std.unicode.utf8ValidateSlice(message.bytes))
            return error.WebSocketInvalidUtf8;
        var offset: usize = 0;
        var first = true;
        while (first or offset < message.bytes.len) {
            const count = @min(write_chunk_bytes, message.bytes.len - offset);
            const opcode: wire.Opcode = if (first)
                (if (message.kind == .text) .text else .binary)
            else
                .continuation;
            self.write_frame(.{
                .opcode = opcode,
                .final = offset + count == message.bytes.len,
                .payload = message.bytes[offset..][0..count],
            }, bound) catch |err| return self.stop(err);
            first = false;
            offset += count;
        }
    }

    pub fn ping(self: *Connection, payload: []const u8, timeout: Io.Timeout) !void {
        try self.check_open();
        const bound = try bounded_timeout(self.io, timeout);
        if (payload.len > 125) return error.WebSocketInvalidControl;
        if (wire.overlap(payload, &self.workspace.outgoing) or
            wire.overlap(payload, std.mem.asBytes(self))) return error.WebSocketAliasedBuffer;
        self.write_frame(.{ .opcode = .ping, .final = true, .payload = payload }, bound) catch |err|
            return self.stop(err);
    }

    pub fn read(self: *Connection, timeout: Io.Timeout) !?wire.Message {
        if (self.state == .closed) return self.failure orelse error.WebSocketClosed;
        if (self.receiver.loaned) return error.WebSocketBorrowed;
        const bound = try bounded_timeout(self.io, timeout);
        return self.read_inner(bound) catch |err| {
            self.protocol_close(err, bound);
            return self.stop(err);
        };
    }

    fn read_inner(self: *Connection, timeout: Io.Timeout) !?wire.Message {
        for (0..wire.fragments_max * 2) |_| {
            const frame = try self.read_frame(timeout);
            const event = try self.receiver.accept(frame, &self.workspace.message) orelse continue;
            switch (event) {
                .message => |message| {
                    if (self.state == .open) return message;
                },
                .ping => |payload| {
                    self.pings_received += 1;
                    try self.write_frame(.{
                        .opcode = .pong,
                        .final = true,
                        .payload = payload,
                    }, timeout);
                },
                .pong => self.pongs_received += 1,
                .close => |payload| {
                    self.close_received = true;
                    self.peer_close_code = if (payload.len >= 2)
                        std.mem.readInt(u16, payload[0..2], .big)
                    else
                        null;
                    if (!self.close_sent) try self.send_close(payload, timeout);
                    try self.terminate(timeout);
                    return null;
                },
            }
            try self.receiver.release();
        }
        return error.WebSocketControlBudgetFull;
    }

    pub fn release(self: *Connection) !void {
        try self.receiver.release();
    }

    pub fn close(self: *Connection, options: struct {
        code: u16 = 1000,
        reason: []const u8 = "",
    }, timeout: Io.Timeout) !void {
        if (self.state == .closed) return;
        const bound = try bounded_timeout(self.io, timeout);
        if (options.reason.len > 123) return error.WebSocketInvalidClose;
        var payload: [125]u8 = undefined;
        std.mem.writeInt(u16, payload[0..2], options.code, .big);
        @memcpy(payload[2..][0..options.reason.len], options.reason);
        const bytes = payload[0 .. 2 + options.reason.len];
        try wire.validate_close(bytes);
        if (self.receiver.loaned) try self.receiver.release();
        self.send_close(bytes, bound) catch |err| return self.stop(err);
        for (0..wire.fragments_max * 2) |_| {
            _ = self.read(bound) catch |err| return self.stop(err);
            if (self.state == .closed) return;
            try self.receiver.release();
        }
        return self.stop(error.WebSocketControlBudgetFull);
    }

    fn send_close(self: *Connection, payload: []const u8, timeout: Io.Timeout) !void {
        if (self.close_sent) return;
        try self.write_frame(.{ .opcode = .close, .final = true, .payload = payload }, timeout);
        self.close_sent = true;
        self.state = .closing;
    }

    fn protocol_close(self: *Connection, err: anyerror, timeout: Io.Timeout) void {
        if (self.state == .closed or self.close_sent) return;
        const code: u16 = switch (err) {
            error.WebSocketInvalidUtf8 => 1007,
            error.WebSocketFrameTooLarge, error.WebSocketMessageTooLarge => 1009,
            error.WebSocketReservedBits,
            error.WebSocketMaskedServer,
            error.WebSocketOpcodeUnsupported,
            error.WebSocketNonCanonicalLength,
            error.WebSocketInvalidLength,
            error.WebSocketInvalidControl,
            error.WebSocketInvalidClose,
            error.WebSocketUnexpectedContinuation,
            error.WebSocketUnexpectedData,
            => 1002,
            error.WebSocketFragmentsFull, error.WebSocketControlBudgetFull => 1008,
            else => return,
        };
        var payload: [2]u8 = undefined;
        std.mem.writeInt(u16, &payload, code, .big);
        self.send_close(&payload, timeout) catch {};
    }

    fn terminate(self: *Connection, timeout: Io.Timeout) !void {
        defer self.cancel();
        if (self.transport) |*transport| switch (transport.*) {
            .secure => |*connection| {
                connection.options.timeout = timeout;
                try connection.shutdown();
            },
            .plain => {},
        };
    }

    pub fn cancel(self: *Connection) void {
        if (self.transport) |*transport| switch (transport.*) {
            .plain => |stream| stream.close(self.io),
            .secure => |*connection| connection.close(),
        };
        std.crypto.secureZero(u8, std.mem.asBytes(&self.transport));
        self.transport = null;
        self.receiver.cancel();
        self.incoming_start = 0;
        self.incoming_end = 0;
        clear_buffers(self.workspace);
        self.state = .closed;
    }

    fn stop(self: *Connection, err: anyerror) anyerror {
        if (self.failure == null) self.failure = err;
        self.cancel();
        return self.failure.?;
    }

    fn check_open(self: *const Connection) !void {
        if (self.failure) |err| return err;
        if (self.state != .open) return error.WebSocketClosed;
    }

    fn write_frame(self: *Connection, frame: wire.Frame, timeout: Io.Timeout) !void {
        if (self.frames_written == frames_max) return error.WebSocketFramesFull;
        var mask: [4]u8 = undefined;
        self.io.random(&mask);
        const bytes = try wire.encode_client(.{
            .frame = frame,
            .mask = mask,
        }, &self.workspace.outgoing);
        try self.write_raw(bytes, timeout);
        self.frames_written += 1;
    }

    fn read_frame(self: *Connection, timeout: Io.Timeout) !wire.Frame {
        if (self.frames_read == frames_max) return error.WebSocketFramesFull;
        while (true) {
            const input = self.workspace.incoming[self.incoming_start..self.incoming_end];
            const decoded = wire.decode_server(input) catch |err| {
                if (err != error.WebSocketIncomplete) return err;
                try self.read_more(timeout);
                continue;
            };
            self.incoming_start += decoded.consumed;
            self.frames_read += 1;
            return decoded.frame;
        }
    }

    fn read_more(self: *Connection, timeout: Io.Timeout) !void {
        if (self.incoming_start != 0) {
            const remaining = self.incoming_end - self.incoming_start;
            std.mem.copyForwards(
                u8,
                self.workspace.incoming[0..remaining],
                self.workspace.incoming[self.incoming_start..self.incoming_end],
            );
            self.incoming_start = 0;
            self.incoming_end = remaining;
        }
        if (self.incoming_end == self.workspace.incoming.len) return error.WebSocketFrameTooLarge;
        const output = self.workspace.incoming[self.incoming_end..];
        const count = try self.read_raw(output, timeout);
        if (count == 0) return error.WebSocketConnectionTruncated;
        self.incoming_end += @intCast(count);
    }

    fn read_raw(self: *Connection, output: []u8, timeout: Io.Timeout) !usize {
        const transport = if (self.transport) |*value| value else return error.WebSocketClosed;
        const count = switch (transport.*) {
            .plain => |stream| count: {
                var slices = [_][]u8{output};
                const result = try self.io.operateTimeout(.{ .net_read = .{
                    .socket_handle = stream.socket.handle,
                    .data = &slices,
                } }, timeout);
                break :count (try result.net_read).data_len;
            },
            .secure => |*connection| count: {
                connection.options.timeout = timeout;
                break :count try connection.read(output);
            },
        };
        if (count > bytes_max - self.bytes_read) return error.WebSocketBytesFull;
        self.bytes_read += count;
        return count;
    }

    fn write_raw(self: *Connection, bytes: []const u8, timeout: Io.Timeout) !void {
        if (bytes.len > bytes_max - self.bytes_written) return error.WebSocketBytesFull;
        const transport = if (self.transport) |*value| value else return error.WebSocketClosed;
        switch (transport.*) {
            .plain => |stream| {
                try deadline_writer.write(self.io, stream, bytes, timeout);
                self.bytes_written += bytes.len;
            },
            .secure => |*connection| {
                connection.options.timeout = timeout;
                try connection.write(bytes);
                self.bytes_written += bytes.len;
            },
        }
    }
};

fn open_transport(io: Io, options: Options, workspace: *Workspace, timeout: Io.Timeout) !Transport {
    if (options.url.secure) {
        const connection = try tls.Connection.connect(io, .{
            .address = options.address,
            .hostname = options.url.host,
            .roots = options.roots,
            .timeout = timeout,
            .write_transport = deadline_writer.write,
        }, &workspace.tls);
        return .{ .secure = connection };
    }
    return .{ .plain = try tcp.connect(io, options.address, timeout) };
}

fn clear_buffers(workspace: *Workspace) void {
    std.crypto.secureZero(u8, &workspace.incoming);
    std.crypto.secureZero(u8, &workspace.message);
    std.crypto.secureZero(u8, &workspace.outgoing);
}

fn bounded_timeout(io: Io, timeout: Io.Timeout) !Io.Timeout {
    const timestamp = timeout.toTimestamp(io) orelse return error.InvalidTimeout;
    if (timestamp.clock != .awake) return error.InvalidDeadline;
    const remaining = std.math.sub(
        i96,
        timestamp.raw.nanoseconds,
        Io.Clock.awake.now(io).nanoseconds,
    ) catch return error.InvalidDeadline;
    if (remaining <= 0) return error.Timeout;
    if (remaining > 60000 * std.time.ns_per_ms) return error.InvalidTimeout;
    return .{ .deadline = timestamp };
}

test "WebSocket: preflight trust deadlines and cancellation do not open resources" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.InvalidTimeout, Connection.connect(testing_io, .{
        .url = try wire.parse_url("ws://127.0.0.1:1/"),
        .address = .{ .ip4 = .loopback(1) },
        .timeout = .none,
    }, workspace));
    try std.testing.expectError(error.TlsTrustRequired, Connection.connect(testing_io, .{
        .url = try wire.parse_url("wss://127.0.0.1:1/"),
        .address = .{ .ip4 = .loopback(1) },
        .timeout = .none,
    }, workspace));
    try std.testing.expectError(error.InvalidTrackerAddress, Connection.connect(testing_io, .{
        .url = try wire.parse_url("ws://127.0.0.1:1/"),
        .address = .{ .ip4 = .loopback(2) },
        .timeout = .none,
    }, workspace));
    var connection: Connection = .{ .io = testing_io, .workspace = workspace };
    connection.cancel();
    connection.cancel();
    try std.testing.expectEqual(State.closed, connection.state);
    try std.testing.expect(connection.transport == null);
    try std.testing.expect(std.mem.allEqual(u8, &workspace.message, 0));
    try std.testing.expect(std.mem.allEqual(u8, &workspace.incoming, 0));
    try std.testing.expectError(error.WebSocketClosed, connection.send(.{
        .kind = .text,
        .bytes = "no output",
    }, .none));
    try std.testing.expectError(error.WebSocketClosed, connection.read(.none));
}
