const std = @import("std");
const wire = @import("net/websocket/wire.zig");
const stun = @import("net/stun/packet.zig");
const Io = std.Io;

pub const clients_max = 32;
pub const message_bytes_max = wire.message_bytes_max;
pub const json_bytes_max = 262144;
pub const header_lines_max = 64;
pub const frames_max = 65536;
pub const interval_s = 120;
const Value = std.json.Value;

pub const Counters = struct {
    accepted: std.atomic.Value(u32) = .init(0),
    registered: std.atomic.Value(u32) = .init(0),
    announces: std.atomic.Value(u32) = .init(0),
    offers_relayed: std.atomic.Value(u32) = .init(0),
    answers_relayed: std.atomic.Value(u32) = .init(0),
    closed: std.atomic.Value(u32) = .init(0),
    downloader_offers: std.atomic.Value(u32) = .init(0),
    offers_dropped: std.atomic.Value(u32) = .init(0),
};

const Client = struct {
    tracker: *Tracker,
    stream: Io.net.Stream,
    write_lock: Io.Mutex = .init,
    info_hash: [20]u8 = undefined,
    peer_id: [20]u8 = undefined,
    registered: bool = false,
    seeding: bool = false,
    failure: ?anyerror = null,
    incoming: [8192]u8 = undefined,
    message: [message_bytes_max]u8 = undefined,
    json: [json_bytes_max]u8 = undefined,
    scratch: [message_bytes_max]u8 = undefined,
    frame: [message_bytes_max + 16]u8 = undefined,
};

pub const Tracker = struct {
    io: Io,
    server: Io.net.Server,
    group: Io.Group = .init,
    lock: Io.Mutex = .init,
    clients: [clients_max]Client = undefined,
    client_count: u8 = 0,
    counters: Counters = .{},
    running: bool = false,
    prefer_downloaders: bool = false,
    offers_drop_first: u32 = 0,

    pub fn init(self: *Tracker, io: Io) !void {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.* = .{ .io = io, .server = try loopback.listen(io, .{}) };
    }

    pub fn start(self: *Tracker) !void {
        try self.group.concurrent(self.io, accept_loop, .{self});
        self.running = true;
    }

    pub fn stop(self: *Tracker) void {
        if (self.running) self.group.cancel(self.io);
        self.running = false;
        self.server.deinit(self.io);
    }

    pub fn address(self: *const Tracker) Io.net.IpAddress {
        return self.server.socket.address;
    }

    pub fn wait_registered(self: *Tracker, count: u32, timeout_ms: u32) !void {
        for (0..timeout_ms / 10 + 1) |_| {
            if (self.counters.registered.load(.acquire) >= count) return;
            try self.io.sleep(.fromMilliseconds(10), .awake);
        }
        return error.FixtureRegistrationTimeout;
    }

    pub fn registered_with(self: *Tracker, info_hash: [20]u8) bool {
        for (self.clients[0..self.client_count]) |*client| {
            if (!client.registered) continue;
            if (std.mem.eql(u8, &client.info_hash, &info_hash)) return true;
        }
        return false;
    }

    fn accept_loop(self: *Tracker) Io.Cancelable!void {
        while (self.client_count < clients_max) {
            const stream = self.server.accept(self.io) catch |err| {
                if (err == error.Canceled) return error.Canceled;
                continue;
            };
            const client = &self.clients[self.client_count];
            client.* = .{ .tracker = self, .stream = stream };
            self.client_count += 1;
            _ = self.counters.accepted.fetchAdd(1, .release);
            self.group.concurrent(self.io, serve, .{client}) catch {
                stream.close(self.io);
            };
        }
    }

    fn find(self: *Tracker, info_hash: [20]u8, peer_id: [20]u8) ?*Client {
        for (self.clients[0..self.client_count]) |*client| {
            if (!client.registered) continue;
            if (!std.mem.eql(u8, &client.info_hash, &info_hash)) continue;
            if (std.mem.eql(u8, &client.peer_id, &peer_id)) return client;
        }
        return null;
    }
};

fn serve(client: *Client) Io.Cancelable!void {
    const io = client.tracker.io;
    defer client.stream.close(io);
    defer _ = client.tracker.counters.closed.fetchAdd(1, .release);
    session(client) catch |err| {
        if (err == error.Canceled) return error.Canceled;
        client.failure = err;
    };
    client.registered = false;
}

fn session(client: *Client) !void {
    const io = client.tracker.io;
    var reader = client.stream.reader(io, &client.incoming);
    try upgrade(client, &reader.interface);
    var length: usize = 0;
    for (0..frames_max) |_| {
        var head: [2]u8 = undefined;
        try reader.interface.readSliceAll(&head);
        const opcode = head[0] & 0x0f;
        const payload_length = try frame_length(&reader.interface, head[1]);
        if (payload_length > client.message.len - length) return error.FixtureMessageTooLarge;
        var mask: [4]u8 = undefined;
        try reader.interface.readSliceAll(&mask);
        const payload = client.message[length..][0..payload_length];
        try reader.interface.readSliceAll(payload);
        for (payload, 0..) |*byte, index| byte.* ^= mask[index % 4];
        switch (opcode) {
            0, 1 => length += payload_length,
            8 => return send_frame(client, 8, payload),
            9 => try send_frame(client, 10, payload),
            10 => {},
            else => return error.FixtureOpcodeUnsupported,
        }
        if (head[0] & 0x80 == 0 or opcode > 1) continue;
        try handle(client, client.message[0..length]);
        length = 0;
    }
    return error.FixtureFrameBudget;
}

fn frame_length(reader: *Io.Reader, byte: u8) !usize {
    if (byte & 0x80 == 0) return error.FixtureUnmaskedFrame;
    const short = byte & 0x7f;
    if (short < 126) return short;
    if (short == 126) {
        var bytes: [2]u8 = undefined;
        try reader.readSliceAll(&bytes);
        return std.mem.readInt(u16, &bytes, .big);
    }
    var bytes: [8]u8 = undefined;
    try reader.readSliceAll(&bytes);
    return std.math.cast(usize, std.mem.readInt(u64, &bytes, .big)) orelse
        error.FixtureMessageTooLarge;
}

fn upgrade(client: *Client, reader: *Io.Reader) !void {
    var nonce: ?[16]u8 = null;
    for (0..header_lines_max) |_| {
        const line = std.mem.trimEnd(u8, try reader.takeDelimiterInclusive('\n'), "\r\n");
        if (line.len == 0) break;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (!std.ascii.eqlIgnoreCase(line[0..colon], "sec-websocket-key")) continue;
        const key = std.mem.trim(u8, line[colon + 1 ..], " \t");
        var decoded: [16]u8 = undefined;
        if (key.len != 24) return error.FixtureInvalidKey;
        try std.base64.standard.Decoder.decode(&decoded, key);
        nonce = decoded;
    } else return error.FixtureHeaderBudget;
    const accept = wire.accept_key(nonce orelse return error.FixtureMissingKey);
    var response: [256]u8 = undefined;
    const bytes = try std.fmt.bufPrint(&response, "HTTP/1.1 101 Switching Protocols\r\n" ++
        "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n", .{
        &accept,
    });
    try write_locked(client, bytes);
}

fn send_frame(client: *Client, opcode: u8, payload: []const u8) !void {
    try client.write_lock.lock(client.tracker.io);
    defer client.write_lock.unlock(client.tracker.io);
    const output = &client.frame;
    output[0] = 0x80 | opcode;
    var header: usize = 2;
    if (payload.len < 126) {
        output[1] = @intCast(payload.len);
    } else if (payload.len <= 65535) {
        output[1] = 126;
        std.mem.writeInt(u16, output[2..4], @intCast(payload.len), .big);
        header = 4;
    } else {
        output[1] = 127;
        std.mem.writeInt(u64, output[2..10], payload.len, .big);
        header = 10;
    }
    if (payload.len > output.len - header) return error.FixtureMessageTooLarge;
    @memcpy(output[header..][0..payload.len], payload);
    try write_raw(client, output[0 .. header + payload.len]);
}

fn write_locked(client: *Client, bytes: []const u8) !void {
    try client.write_lock.lock(client.tracker.io);
    defer client.write_lock.unlock(client.tracker.io);
    try write_raw(client, bytes);
}

fn write_raw(client: *Client, bytes: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var writer = client.stream.writer(client.tracker.io, &buffer);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

fn handle(client: *Client, text: []const u8) !void {
    var allocator_state: std.heap.FixedBufferAllocator = .init(&client.json);
    const root = try std.json.parseFromSliceLeaky(Value, allocator_state.allocator(), text, .{});
    if (root != .object) return error.FixtureInvalidMessage;
    const object = root.object;
    const action = object.get("action") orelse return error.FixtureInvalidMessage;
    if (action != .string or !std.mem.eql(u8, action.string, "announce"))
        return error.FixtureActionUnsupported;
    const info_hash = try binary(object.get("info_hash"));
    const peer_id = try binary(object.get("peer_id"));
    _ = client.tracker.counters.announces.fetchAdd(1, .release);
    try register(client, info_hash, peer_id, object);
    if (object.get("answer")) |answer| return relay_answer(client, object, answer);
    try respond(client, info_hash);
    const offers = object.get("offers") orelse return;
    if (offers != .array) return error.FixtureInvalidOffers;
    for (offers.array.items) |offer| try relay_offer(client, offer);
}

fn register(client: *Client, info_hash: [20]u8, peer_id: [20]u8, object: anytype) !void {
    const tracker = client.tracker;
    try tracker.lock.lock(tracker.io);
    defer tracker.lock.unlock(tracker.io);
    if (client.registered and !std.mem.eql(u8, &client.peer_id, &peer_id))
        return error.FixturePeerChanged;
    const stopped = if (object.get("event")) |event|
        event == .string and std.mem.eql(u8, event.string, "stopped")
    else
        false;
    if (object.get("left")) |left| client.seeding = left == .integer and left.integer == 0;
    if (stopped) {
        client.registered = false;
        return;
    }
    if (client.registered) return;
    client.info_hash = info_hash;
    client.peer_id = peer_id;
    client.registered = true;
    _ = tracker.counters.registered.fetchAdd(1, .release);
}

fn respond(client: *Client, info_hash: [20]u8) !void {
    var complete: u32 = 0;
    var incomplete: u32 = 0;
    const tracker = client.tracker;
    try tracker.lock.lock(tracker.io);
    for (tracker.clients[0..tracker.client_count]) |*other| {
        if (!other.registered or !std.mem.eql(u8, &other.info_hash, &info_hash)) continue;
        if (other.seeding) complete += 1 else incomplete += 1;
    }
    tracker.lock.unlock(tracker.io);
    var writer: Io.Writer = .fixed(&client.scratch);
    try writer.writeAll("{\"action\":\"announce\",\"info_hash\":");
    try write_binary(&writer, &info_hash);
    try writer.print(",\"interval\":{d},\"complete\":{d},\"incomplete\":{d}}}", .{
        interval_s, complete, incomplete,
    });
    try send_frame(client, 1, writer.buffered());
}

fn relay_offer(client: *Client, offer: Value) !void {
    if (offer != .object) return error.FixtureInvalidOffers;
    const offer_id = offer.object.get("offer_id") orelse return error.FixtureInvalidOffers;
    const signal = offer.object.get("offer") orelse return error.FixtureInvalidOffers;
    const tracker = client.tracker;
    if (tracker.counters.offers_dropped.load(.acquire) < tracker.offers_drop_first) {
        _ = tracker.counters.offers_dropped.fetchAdd(1, .acq_rel);
        return;
    }
    try tracker.lock.lock(tracker.io);
    var target: ?*Client = null;
    for (tracker.clients[0..tracker.client_count]) |*other| {
        if (other == client or !other.registered) continue;
        if (!std.mem.eql(u8, &other.info_hash, &client.info_hash)) continue;
        target = other;
        if (!tracker.prefer_downloaders or !other.seeding) break;
    }
    if (target) |other| if (!other.seeding) {
        _ = tracker.counters.downloader_offers.fetchAdd(1, .acq_rel);
    };
    tracker.lock.unlock(tracker.io);
    const receiver = target orelse return;
    try forward(client, receiver, .{ .kind = "offer", .signal = signal, .offer_id = offer_id });
    _ = tracker.counters.offers_relayed.fetchAdd(1, .release);
}

fn relay_answer(client: *Client, object: anytype, answer: Value) !void {
    const to_peer_id = try binary(object.get("to_peer_id"));
    const offer_id = object.get("offer_id") orelse return error.FixtureInvalidAnswer;
    const tracker = client.tracker;
    try tracker.lock.lock(tracker.io);
    const target = tracker.find(client.info_hash, to_peer_id);
    tracker.lock.unlock(tracker.io);
    const receiver = target orelse return;
    try forward(client, receiver, .{ .kind = "answer", .signal = answer, .offer_id = offer_id });
    _ = tracker.counters.answers_relayed.fetchAdd(1, .release);
}

const Forward = struct { kind: []const u8, signal: Value, offer_id: Value };

fn forward(client: *Client, receiver: *Client, message: Forward) !void {
    var writer: Io.Writer = .fixed(&client.scratch);
    try writer.writeAll("{\"action\":\"announce\",\"info_hash\":");
    try write_binary(&writer, &client.info_hash);
    try writer.writeAll(",\"peer_id\":");
    try write_binary(&writer, &client.peer_id);
    try writer.writeAll(",\"offer_id\":");
    try std.json.Stringify.value(message.offer_id, .{}, &writer);
    try writer.print(",\"{s}\":", .{message.kind});
    try std.json.Stringify.value(message.signal, .{}, &writer);
    try writer.writeAll("}");
    try send_frame(receiver, 1, writer.buffered());
}

fn binary(value: ?Value) ![20]u8 {
    const text = (value orelse return error.FixtureMissingIdentity);
    if (text != .string) return error.FixtureInvalidIdentity;
    var result: [20]u8 = undefined;
    var count: usize = 0;
    var view = try std.unicode.Utf8View.init(text.string);
    var iterator = view.iterator();
    while (iterator.nextCodepoint()) |codepoint| {
        if (codepoint > 255 or count == result.len) return error.FixtureInvalidIdentity;
        result[count] = @intCast(codepoint);
        count += 1;
    }
    if (count != result.len) return error.FixtureInvalidIdentity;
    return result;
}

fn write_binary(writer: *Io.Writer, bytes: []const u8) !void {
    try writer.writeAll("\"");
    for (bytes) |byte| try writer.print("\\u{x:0>4}", .{byte});
    try writer.writeAll("\"");
}

pub const Stun = struct {
    io: Io,
    socket: Io.net.Socket,
    mapped: ?Io.net.IpAddress,
    group: Io.Group = .init,
    answered: std.atomic.Value(u32) = .init(0),
    running: bool = false,

    pub fn init(self: *Stun, io: Io, mapped: ?Io.net.IpAddress) !void {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.* = .{
            .io = io,
            .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .mapped = mapped,
        };
    }

    pub fn start(self: *Stun) !void {
        try self.group.concurrent(self.io, run, .{self});
        self.running = true;
    }

    pub fn stop(self: *Stun) void {
        if (self.running) self.group.cancel(self.io);
        self.running = false;
        self.socket.close(self.io);
    }

    fn run(self: *Stun) Io.Cancelable!void {
        var input: [2048]u8 = undefined;
        for (0..frames_max) |_| {
            const packet = self.socket.receiveTimeout(self.io, &input, .none) catch |err| {
                if (err == error.Canceled) return error.Canceled;
                continue;
            };
            self.reply(packet.from, packet.data) catch continue;
            _ = self.answered.fetchAdd(1, .release);
        }
    }

    fn reply(self: *Stun, source: Io.net.IpAddress, bytes: []const u8) !void {
        var attributes: [stun.attributes_max]stun.Attribute = undefined;
        const request = try stun.parse(bytes, &attributes);
        if (request.header.class != .request) return error.FixtureStunClass;
        const mapped = self.mapped orelse source;
        var address_bytes: [20]u8 = undefined;
        const value = try stun.encode_xor_address(
            mapped,
            request.header.transaction,
            &address_bytes,
        );
        var output: [256]u8 = undefined;
        const response = try stun.encode(.{
            .header = .{ .class = .success, .transaction = request.header.transaction },
            .attributes = &.{.{ .kind = stun.xor_address_kind, .value = value }},
        }, &output);
        try self.socket.sendTimeout(self.io, &source, response, .none);
    }
};
