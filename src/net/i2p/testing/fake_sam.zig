const std = @import("std");
const Io = std.Io;
const sam = @import("../sam.zig");
const destination = @import("../destination.zig");

pub const private_text = "PRIVATEKEYMATERIAL~-==";
pub const slots_max = 4;
const destination_len = destination.destination_bytes_min + 4;
const named_index = slots_max;
const pump_bytes = 4096;
const acceptor_polls_max = 400;

pub const Fault = enum {
    none,
    noversion,
    duplicated_id,
    i2p_error,
    invalid_key,
    truncated,
    garbage,
    cant_reach_peer,
    timeout,
    connect_invalid_key,
};

const Slot = struct {
    id: [64]u8 = undefined,
    id_len: usize = 0,
    acceptor: ?Io.net.Stream = null,
};

pub const Bridge = struct {
    io: Io,
    server: Io.net.Server,
    fault: Fault,
    mutex: Io.Mutex = .init,
    slots: [slots_max]Slot = @splat(.{}),
    slots_len: usize = 0,
    destinations: [slots_max + 1][destination_len]u8 = undefined,
    listener: Io.Group = .init,
    handlers: Io.Group = .init,
    stopping: std.atomic.Value(bool) = .init(false),

    pub fn init(io: Io, fault: Fault) !Bridge {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var result: Bridge = .{
            .io = io,
            .server = try loopback.listen(io, .{ .kernel_backlog = 8 }),
            .fault = fault,
        };
        for (&result.destinations, 0..) |*bytes, index| {
            _ = try destination.test_destination(@intCast(index * 40 + 3), bytes);
        }
        return result;
    }

    pub fn start(self: *Bridge) !void {
        try self.listener.concurrent(self.io, serve, .{self});
    }

    pub fn address(self: *const Bridge) Io.net.IpAddress {
        return self.server.socket.address;
    }

    pub fn destination_of(self: *const Bridge, index: usize) []const u8 {
        return &self.destinations[index];
    }

    pub fn named_destination(self: *const Bridge) []const u8 {
        return &self.destinations[named_index];
    }

    pub fn deinit(self: *Bridge) void {
        self.stopping.store(true, .release);
        self.wake_listener();
        self.listener.cancel(self.io);
        self.handlers.cancel(self.io);
        for (&self.slots) |*slot| {
            if (slot.acceptor) |stream| stream.close(self.io);
            slot.acceptor = null;
        }
        self.server.deinit(self.io);
    }

    fn wake_listener(self: *Bridge) void {
        const options: Io.net.IpAddress.ConnectOptions = .{ .mode = .stream, .protocol = .tcp };
        const stream = self.server.socket.address.connect(self.io, options) catch return;
        stream.close(self.io);
    }

    fn serve(self: *Bridge) Io.Cancelable!void {
        while (true) {
            const stream = self.server.accept(self.io) catch return;
            if (self.stopping.load(.acquire)) {
                stream.close(self.io);
                return;
            }
            self.handlers.concurrent(self.io, handle, .{ self, stream }) catch {
                stream.close(self.io);
                return;
            };
        }
    }

    fn handle(self: *Bridge, stream: Io.net.Stream) Io.Cancelable!void {
        var connection: Connection = .{ .bridge = self, .stream = stream };
        const owned = connection.run() catch true;
        if (owned) stream.close(self.io);
    }

    fn register(self: *Bridge, id: []const u8) !usize {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.slots_len == slots_max or id.len > 64) return error.TestBridgeFull;
        const index = self.slots_len;
        @memcpy(self.slots[index].id[0..id.len], id);
        self.slots[index].id_len = id.len;
        self.slots_len += 1;
        return index;
    }

    fn find_id(self: *Bridge, id: []const u8) !?usize {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        for (self.slots[0..self.slots_len], 0..) |slot, index| {
            if (std.mem.eql(u8, slot.id[0..slot.id_len], id)) return index;
        }
        return null;
    }

    fn park(self: *Bridge, index: usize, stream: Io.net.Stream) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.slots[index].acceptor != null) return error.TestAlreadyAccepting;
        self.slots[index].acceptor = stream;
    }

    fn take_acceptor(self: *Bridge, index: usize) !?Io.net.Stream {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const stream = self.slots[index].acceptor;
        self.slots[index].acceptor = null;
        return stream;
    }
};

const Connection = struct {
    bridge: *Bridge,
    stream: Io.net.Stream,
    line: sam.LineBuffer = .{},
    slot: ?usize = null,

    fn run(self: *Connection) !bool {
        const fault = self.bridge.fault;
        const greeting = try self.read_line();
        if (!std.mem.startsWith(u8, greeting, "HELLO VERSION")) return true;
        switch (fault) {
            .noversion => return self.reply("HELLO REPLY RESULT=NOVERSION\n"),
            .truncated => return true,
            .garbage => return self.reply("WHAT IS THIS\n"),
            else => try self.write("HELLO REPLY RESULT=OK VERSION=3.1\n"),
        }
        while (true) {
            const command = self.read_line() catch return true;
            const parsed = try sam.Reply.parse(command);
            if (std.mem.eql(u8, parsed.topic, "SESSION")) {
                try self.session_create(&parsed);
            } else if (std.mem.eql(u8, parsed.topic, "NAMING")) {
                try self.naming_lookup(&parsed);
            } else if (std.mem.eql(u8, parsed.topic, "DEST")) {
                return self.dest_generate();
            } else if (std.mem.eql(u8, parsed.kind, "ACCEPT")) {
                return self.stream_accept(&parsed);
            } else if (std.mem.eql(u8, parsed.kind, "CONNECT")) {
                return self.stream_connect(&parsed);
            } else return true;
        }
    }

    fn reply(self: *Connection, bytes: []const u8) !bool {
        try self.write(bytes);
        return true;
    }

    fn session_create(self: *Connection, parsed: *const sam.Reply) !void {
        switch (self.bridge.fault) {
            .duplicated_id => return self.write("SESSION STATUS RESULT=DUPLICATED_ID\n"),
            .invalid_key => return self.write("SESSION STATUS RESULT=INVALID_KEY\n"),
            .i2p_error => return self.write(
                "SESSION STATUS RESULT=I2P_ERROR MESSAGE=\"tunnel build failed\"\n",
            ),
            else => {},
        }
        if (!std.mem.eql(u8, parsed.get("STYLE") orelse "", "STREAM")) return error.TestBadCommand;
        if (!std.mem.eql(u8, parsed.get("inbound.quantity") orelse "", "3")) {
            return error.TestBadCommand;
        }
        self.slot = try self.bridge.register(try parsed.require("ID"));
        try self.write("SESSION STATUS RESULT=OK DESTINATION=" ++ private_text ++ "\n");
    }

    fn naming_lookup(self: *Connection, parsed: *const sam.Reply) !void {
        const name = try parsed.require("NAME");
        const index = if (std.mem.eql(u8, name, "ME"))
            self.slot orelse return error.TestNoSession
        else if (std.mem.eql(u8, name, "peer.i2p"))
            named_index
        else
            return self.write("NAMING REPLY RESULT=KEY_NOT_FOUND NAME=missing.i2p\n");
        try self.write("NAMING REPLY RESULT=OK NAME=");
        try self.write(name);
        try self.write(" VALUE=");
        try self.write_destination(index);
        try self.write("\n");
    }

    fn dest_generate(self: *Connection) !bool {
        try self.write("DEST REPLY PUB=");
        try self.write_destination(named_index);
        try self.write(" PRIV=" ++ private_text ++ "\n");
        return true;
    }

    fn stream_accept(self: *Connection, parsed: *const sam.Reply) !bool {
        if (self.bridge.fault == .timeout) return self.reply("STREAM STATUS RESULT=TIMEOUT\n");
        const index = try self.bridge.find_id(try parsed.require("ID")) orelse
            return self.reply("STREAM STATUS RESULT=INVALID_ID\n");
        try self.write("STREAM STATUS RESULT=OK\n");
        try self.bridge.park(index, self.stream);
        return false;
    }

    fn stream_connect(self: *Connection, parsed: *const sam.Reply) !bool {
        switch (self.bridge.fault) {
            .cant_reach_peer => return self.reply("STREAM STATUS RESULT=CANT_REACH_PEER\n"),
            .timeout => return self.reply("STREAM STATUS RESULT=TIMEOUT\n"),
            .connect_invalid_key => return self.reply("STREAM STATUS RESULT=INVALID_KEY\n"),
            else => {},
        }
        const source = try self.bridge.find_id(try parsed.require("ID")) orelse
            return self.reply("STREAM STATUS RESULT=INVALID_ID\n");
        var bytes: [destination.destination_bytes_max]u8 = undefined;
        const target = try destination.decode_i2p_base64(try parsed.require("DESTINATION"), &bytes);
        const index = self.find_destination(target) orelse
            return self.reply("STREAM STATUS RESULT=CANT_REACH_PEER\n");
        const acceptor = try self.wait_acceptor(index) orelse
            return self.reply("STREAM STATUS RESULT=CANT_REACH_PEER\n");
        defer acceptor.close(self.bridge.io);
        try self.write("STREAM STATUS RESULT=OK\n");
        var peer: Connection = .{ .bridge = self.bridge, .stream = acceptor };
        try peer.write_destination(source);
        try peer.write(" FROM_PORT=0 TO_PORT=0\n");
        try relay(self.bridge.io, self.stream, acceptor);
        return true;
    }

    fn find_destination(self: *Connection, target: []const u8) ?usize {
        for (self.bridge.destinations[0..slots_max], 0..) |bytes, index| {
            if (std.mem.eql(u8, &bytes, target)) return index;
        }
        return null;
    }

    fn wait_acceptor(self: *Connection, index: usize) !?Io.net.Stream {
        for (0..acceptor_polls_max) |_| {
            if (try self.bridge.take_acceptor(index)) |stream| return stream;
            try self.bridge.io.sleep(.fromMilliseconds(5), .awake);
        }
        return null;
    }

    fn write_destination(self: *Connection, index: usize) !void {
        var text: [destination.destination_text_bytes_max]u8 = undefined;
        const bytes = &self.bridge.destinations[index];
        try self.write(try destination.encode_i2p_base64(bytes, &text));
    }

    fn write(self: *Connection, bytes: []const u8) !void {
        try write_all(self.bridge.io, self.stream, bytes);
    }

    fn read_line(self: *Connection) ![]const u8 {
        self.line.len = 0;
        while (true) {
            var byte: [1]u8 = undefined;
            if (try read_some(self.bridge.io, self.stream, &byte) == 0) return error.EndOfStream;
            if (try self.line.push(byte[0])) |complete| return complete;
        }
    }
};

fn read_some(io: Io, stream: Io.net.Stream, output: []u8) !usize {
    var slices = [_][]u8{output};
    const result = try io.operate(.{ .net_read = .{
        .socket_handle = stream.socket.handle,
        .data = &slices,
    } });
    return (try result.net_read).data_len;
}

fn write_all(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operate(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
            .header = &.{},
        } });
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn pump(io: Io, source: Io.net.Stream, target: Io.net.Stream) Io.Cancelable!void {
    var buffer: [pump_bytes]u8 = undefined;
    while (true) {
        const count = read_some(io, source, &buffer) catch break;
        if (count == 0) break;
        write_all(io, target, buffer[0..count]) catch break;
    }
    target.shutdown(io, .send) catch {};
}

fn relay(io: Io, first: Io.net.Stream, second: Io.net.Stream) !void {
    var group: Io.Group = .init;
    defer group.cancel(io);
    try group.concurrent(io, pump, .{ io, second, first });
    try pump(io, first, second);
    try group.await(io);
}
