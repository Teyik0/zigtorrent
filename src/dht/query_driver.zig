const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const message = @import("message.zig");
const identity = @import("identity.zig");
const candidates_module = @import("candidates.zig");
const udp_send = @import("../net/udp_send.zig");

pub const Candidates = candidates_module.Candidates;
pub const nodes_max = candidates_module.nodes_max;
pub const closest_max = 8;
pub const packets_max = 512;
pub const query_bytes_max = 1536;
pub const seeds_max = 16;
pub const timeout_ms_max = 60000;

pub const Buffers = struct {
    packet: [message.packet_bytes_max]u8 = undefined,
    query: [query_bytes_max]u8 = undefined,
    parser_nodes: [message.packet_bytes_max / 2 + 1]bencode.Node = undefined,
    contacts: [nodes_max]message.Contact = undefined,
};

pub const Token = struct {
    bytes: [message.token_bytes_max]u8 = undefined,
    len: u16 = 0,
    valid: bool = false,

    pub fn store(self: *Token, bytes: []const u8) void {
        std.debug.assert(bytes.len <= message.token_bytes_max);
        @memcpy(self.bytes[0..bytes.len], bytes);
        self.len = @intCast(bytes.len);
        self.valid = bytes.len != 0;
    }

    pub fn slice(self: *const Token) []const u8 {
        return if (self.valid) self.bytes[0..self.len] else "";
    }
};

pub const Seeds = struct {
    bootstrap: ?Io.net.IpAddress = null,
    contacts: []const message.Contact = &.{},
};

pub const Timing = struct {
    deadline_ms: i64,
    timeout_ms: u32,
};

pub const Outcome = enum { done, failed, retry, ignored };

pub const Result = struct {
    outcome: Outcome,
    contacts: []const message.Contact = &.{},
};

pub const Reply = struct {
    index: u8,
    address: Io.net.IpAddress,
    parsed: message.Envelope,
    contacts: []message.Contact,
};

pub const Config = struct {
    node_id: [20]u8,
    target: [20]u8,
    timing: Timing,
    converge: bool,
    transaction_seed: u32,
};

pub const Finish = enum { complete, converged, deadline, packet_budget };

pub fn family(seeds: Seeds) !std.meta.Tag(Io.net.IpAddress) {
    if (seeds.bootstrap) |address| return std.meta.activeTag(address);
    if (seeds.contacts.len == 0) return error.DhtBootstrapRequired;
    return std.meta.activeTag(seeds.contacts[0].address);
}

pub fn validate(io: Io, timing: Timing, seeds: Seeds) !void {
    if (seeds.contacts.len > seeds_max) return error.TooManyDhtNodes;
    if (seeds.bootstrap) |address| try message.validate_address(address);
    if (seeds.bootstrap == null and seeds.contacts.len == 0) return error.DhtBootstrapRequired;
    try validate_timing(io, timing);
}

pub fn validate_timing(io: Io, timing: Timing) !void {
    if (timing.timeout_ms == 0 or timing.timeout_ms > timeout_ms_max) return error.InvalidTimeout;
    if (now_ms(io) >= timing.deadline_ms) return error.Timeout;
}

pub fn bind(io: Io, tag: std.meta.Tag(Io.net.IpAddress)) !Io.net.Socket {
    const local: Io.net.IpAddress = switch (tag) {
        .ip4 => .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
        .ip6 => .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } },
    };
    return local.bind(io, .{ .mode = .dgram, .protocol = .udp });
}

pub fn seed(candidates: *Candidates, seeds: Seeds, node_id: [20]u8, socket: Io.net.Socket) !void {
    const tag = std.meta.activeTag(socket.address);
    candidates.* = .{};
    if (seeds.bootstrap) |address| {
        if (std.meta.activeTag(address) != tag) return error.AddressFamilyUnsupported;
        try candidates.add(address, null);
    }
    for (seeds.contacts) |contact| {
        if (std.meta.activeTag(contact.address) != tag) continue;
        if (std.mem.eql(u8, &contact.id, &node_id)) continue;
        candidates.add(contact.address, contact.id) catch |err| {
            if (err == error.TooManyDhtNodes) break;
            if (err == error.InvalidDhtAddress or err == error.InvalidPort) continue;
            return err;
        };
    }
    if (candidates.len == 0) return error.DhtBootstrapRequired;
}

pub fn transaction_seed(io: Io, requested: ?u32) u32 {
    if (requested) |value| return value;
    var entropy: [4]u8 = undefined;
    io.random(&entropy);
    return std.mem.readInt(u32, &entropy, .big);
}

pub const Identity = struct {
    node_id: [20]u8,
    index: u8,
    address: Io.net.IpAddress,
    id: [20]u8,
};

pub fn accept_identity(candidates: *Candidates, options: Identity) bool {
    if (std.mem.eql(u8, &options.id, &options.node_id)) return false;
    const record = &candidates.records[options.index];
    if (record.id) |expected| {
        if (!std.mem.eql(u8, &expected, &options.id)) return false;
    }
    identity.validate(.{ .address = options.address, .id = options.id }) catch return false;
    record.id = options.id;
    return true;
}

pub fn converged(candidates: *const Candidates, target: [20]u8) bool {
    var best: ?u8 = null;
    for (candidates.records[0..candidates.len], 0..) |record, index| {
        if (record.status != .queued) continue;
        if (best) |previous| {
            if (!candidates_module.closer(record.id, candidates.records[previous].id, target))
                continue;
        }
        best = @intCast(index);
    }
    const queued = best orelse return false;
    const frontier = candidates.records[queued].id orelse return false;
    var closer_done: u8 = 0;
    for (candidates.records[0..candidates.len]) |record| {
        if (record.status != .done) continue;
        if (candidates_module.closer(record.id, frontier, target)) closer_done += 1;
    }
    return closer_done >= closest_max;
}

pub fn closest(
    candidates: *const Candidates,
    target: [20]u8,
    eligible: *const [nodes_max]bool,
    output: *[closest_max]u8,
) []const u8 {
    var count: usize = 0;
    for (candidates.records[0..candidates.len], 0..) |record, index| {
        if (record.status != .done or !eligible[index] or record.id == null) continue;
        var position: usize = 0;
        while (position < count and
            !candidates_module.closer(record.id, candidates.records[output[position]].id, target))
            position += 1;
        if (position == closest_max) continue;
        var cursor = @min(count, closest_max - 1);
        while (cursor > position) : (cursor -= 1) output[cursor] = output[cursor - 1];
        output[position] = @intCast(index);
        count = @min(count + 1, closest_max);
    }
    return output[0..count];
}

pub const Driver = struct {
    io: Io,
    socket: Io.net.Socket,
    config: Config,
    candidates: *Candidates,
    buffers: *Buffers,
    packets: u32 = 0,

    pub fn run(self: *Driver, handler: anytype) !Finish {
        const candidates = self.candidates;
        const finish_global_ms = self.config.timing.deadline_ms;
        while (now_ms(self.io) < finish_global_ms) {
            try self.io.checkCancel();
            candidates.expire(now_ms(self.io));
            const saturated = try self.fill(handler);
            if (candidates.active == 0) return if (saturated) .converged else .complete;
            if (self.packets >= packets_max) return .packet_budget;
            const finish_ms = candidates.next_deadline(finish_global_ms);
            const packet = self.socket.receiveTimeout(
                self.io,
                &self.buffers.packet,
                deadline(finish_ms),
            ) catch |err| {
                if (err == error.Timeout) continue;
                if (!peer_failure(err)) return err;
                self.packets += 1;
                continue;
            };
            self.packets += 1;
            if (packet.flags.trunc) continue;
            try self.receive(handler, packet.from, packet.data);
        }
        return .deadline;
    }

    fn fill(self: *Driver, handler: anytype) !bool {
        while (self.packets < packets_max) {
            if (self.config.converge and converged(self.candidates, self.config.target))
                return true;
            const index = try self.candidates.take(self.config.target, .{
                .now_ms = now_ms(self.io),
                .timeout_ms = self.config.timing.timeout_ms,
                .transaction_seed = self.config.transaction_seed,
            }) orelse return false;
            try self.send(handler, index);
        }
        return false;
    }

    fn send(self: *Driver, handler: anytype, index: u8) !void {
        const record = &self.candidates.records[index];
        const request = try handler.encode(index, record.transaction, &self.buffers.query) orelse {
            self.candidates.finish(index, false);
            return;
        };
        const timeout = deadline(@min(record.deadline_ms, self.config.timing.deadline_ms));
        self.packets += 1;
        udp_send.send(self.io, &self.socket, &record.address, request, timeout) catch |err| {
            if (!peer_failure(err)) return err;
            self.candidates.finish(index, false);
        };
    }

    fn receive(
        self: *Driver,
        handler: anytype,
        address: Io.net.IpAddress,
        source: []const u8,
    ) !void {
        const candidates = self.candidates;
        if (!candidates.expected_source(address)) return;
        const parsed = message.envelope(source, &self.buffers.parser_nodes) catch return;
        const index = candidates.matches(address, parsed.transaction) orelse return;
        const finish_ms = @min(
            candidates.records[index].deadline_ms,
            self.config.timing.deadline_ms,
        );
        if (now_ms(self.io) >= finish_ms) {
            candidates.finish(index, false);
            return;
        }
        const result = try handler.receive(.{
            .index = index,
            .address = address,
            .parsed = parsed,
            .contacts = &self.buffers.contacts,
        });
        switch (result.outcome) {
            .done => candidates.finish(index, true),
            .failed => candidates.finish(index, false),
            .retry => candidates.requeue(index),
            .ignored => return,
        }
        try self.learn(handler, result.contacts);
    }

    fn learn(self: *Driver, handler: anytype, contacts: []const message.Contact) !void {
        const tag = std.meta.activeTag(self.socket.address);
        for (contacts) |contact| {
            if (std.meta.activeTag(contact.address) != tag) continue;
            if (std.mem.eql(u8, &contact.id, &self.config.node_id)) continue;
            const slot = self.candidates.admit(contact, self.config.target) catch |err| {
                if (err == error.InvalidDhtAddress or err == error.InvalidPort) continue;
                return err;
            } orelse continue;
            handler.reset(slot);
        }
    }
};

pub fn decode_failure(err: anyerror) Outcome {
    return if (err == error.UnexpectedDhtMessage) .ignored else .failed;
}

pub fn peer_failure(err: anyerror) bool {
    return switch (err) {
        error.Timeout,
        error.ConnectionRefused,
        error.PortUnreachable,
        error.HostUnreachable,
        error.NetworkUnreachable,
        error.NetworkDown,
        error.MessageOversize,
        => true,
        else => false,
    };
}

pub fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

pub fn deadline(finish_ms: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}

fn test_id(byte: u8) [20]u8 {
    var id: [20]u8 = @splat(0);
    id[0] = byte;
    return id;
}

test "DHT query driver: convergence waits for eight closer responders than the frontier" {
    var candidates: Candidates = .{};
    for (0..10) |index| {
        try candidates.add(.{ .ip4 = .loopback(@intCast(2000 + index)) }, test_id(@intCast(index)));
    }
    try std.testing.expect(!converged(&candidates, @splat(0)));
    for (candidates.records[0..closest_max]) |*record| record.status = .done;
    try std.testing.expect(converged(&candidates, @splat(0)));
    candidates.records[9].id = null;
    try std.testing.expect(!converged(&candidates, @splat(0)));
    var eligible: [nodes_max]bool = @splat(true);
    eligible[0] = false;
    var output: [closest_max]u8 = undefined;
    const selected = closest(&candidates, @splat(0), &eligible, &output);
    try std.testing.expectEqual(@as(usize, 7), selected.len);
    try std.testing.expectEqual(@as(u8, 1), selected[0]);
    try std.testing.expectEqual(@as(u8, 7), selected[6]);
}

const RefusedQuery = struct {
    fn encode(_: *RefusedQuery, _: u8, _: [4]u8, _: []u8) !?[]const u8 {
        return "query";
    }
};

test "DHT query driver: a query refused for lack of system buffers waits for its deadline" {
    const testing = @import("../io/testing.zig");
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing.io(), .{ .period = 1 });
    defer refusal.uninstall();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const buffers = try std.testing.allocator.create(Buffers);
    defer std.testing.allocator.destroy(buffers);
    var candidates: Candidates = .{};
    try candidates.add(socket.address, null);
    var driver: Driver = .{
        .io = io,
        .socket = socket,
        .config = .{
            .node_id = @splat(1),
            .target = @splat(2),
            .timing = .{ .deadline_ms = now_ms(io) + 5000, .timeout_ms = 1000 },
            .converge = false,
            .transaction_seed = 0,
        },
        .candidates = &candidates,
        .buffers = buffers,
    };
    var handler: RefusedQuery = .{};
    try std.testing.expect(!try driver.fill(&handler));
    try std.testing.expectEqual(@as(u32, 1), refusal.refused_count());
    try std.testing.expectEqual(.active, candidates.records[0].status);
}

test "DHT query driver: identity acceptance rejects own and substituted node IDs" {
    var candidates: Candidates = .{};
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(3000) };
    try candidates.add(address, test_id(5));
    const options: Identity = .{
        .node_id = test_id(1),
        .index = 0,
        .address = address,
        .id = test_id(5),
    };
    try std.testing.expect(accept_identity(&candidates, options));
    var own = options;
    own.id = test_id(1);
    try std.testing.expect(!accept_identity(&candidates, own));
    var substituted = options;
    substituted.id = test_id(6);
    try std.testing.expect(!accept_identity(&candidates, substituted));
    var token: Token = .{};
    token.store("abc");
    try std.testing.expectEqualStrings("abc", token.slice());
    token.store("");
    try std.testing.expect(!token.valid);
}

test "DHT query driver: seeds require a bootstrap or same family contacts" {
    var candidates: Candidates = .{};
    const socket: Io.net.Socket = .{
        .handle = undefined,
        .address = .{ .ip4 = .loopback(1) },
    };
    try std.testing.expectError(
        error.DhtBootstrapRequired,
        seed(&candidates, .{}, @splat(0), socket),
    );
    const foreign = [_]message.Contact{.{ .id = test_id(2), .address = .{ .ip6 = .loopback(9) } }};
    try std.testing.expectError(
        error.DhtBootstrapRequired,
        seed(&candidates, .{ .contacts = &foreign }, @splat(0), socket),
    );
    const own = [_]message.Contact{
        .{ .id = test_id(3), .address = .{ .ip4 = .loopback(9) } },
        .{ .id = test_id(4), .address = .{ .ip4 = .loopback(10) } },
    };
    try seed(&candidates, .{ .contacts = &own }, test_id(3), socket);
    try std.testing.expectEqual(@as(u8, 1), candidates.len);
    try std.testing.expectError(error.DhtBootstrapRequired, family(.{}));
}
