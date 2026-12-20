const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const pex = @import("../peer/pex.zig");
const publish = @import("../peer/pex_publish.zig");
const candidates = @import("peer_candidates.zig");

pub const outgoing_index = @import("seed_monitor.zig").peers_capacity_max;
pub const connections_max = outgoing_index + 1;

pub const Registration = struct {
    address: Io.net.IpAddress,
    info_hash: [20]u8,
    peer_id: [20]u8,
    local_peer_id: [20]u8,
    private_torrent: bool,
    transport: tcp.Transport,
    outgoing: bool,
    encrypted: bool = false,
};

const Peer = struct {
    address: Io.net.IpAddress,
    info_hash: [20]u8,
    peer_id: [20]u8,
    transport: tcp.Transport,
    outgoing: bool,
    encrypted: bool = false,
    holepunch: bool = false,
    listen_port: ?u16 = null,

    fn contact(self: Peer) ?publish.Contact {
        var flags = publish.link_flags(.{
            .utp = self.transport == .utp,
            .encrypted = self.encrypted,
            .holepunch = self.holepunch,
        });
        if (self.outgoing) return .{ .address = self.address, .flags = flags };
        flags &= ~publish.flag_connectable;
        const port = self.listen_port orelse return null;
        if (port == 0) return null;
        var address = self.address;
        address.setPort(port);
        return .{ .address = address, .flags = flags & ~publish.flag_utp };
    }
};

pub const Registry = struct {
    peers: [connections_max]?Peer = @splat(null),
    mutex: Io.Mutex = .init,
    listener: ?Io.net.IpAddress = null,

    pub fn set_listener(self: *Registry, io: Io, address: Io.net.IpAddress) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        self.listener = canonical(address);
    }

    pub fn connected(self: *Registry, io: Io, index: u8, options: Registration) !void {
        if (index >= connections_max) return error.InvalidPeerIndex;
        const address = canonical(options.address);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (options.private_torrent or address == null or
            std.mem.eql(u8, &options.peer_id, &options.local_peer_id))
        {
            self.peers[index] = null;
            return;
        }
        self.peers[index] = .{
            .address = address.?,
            .info_hash = options.info_hash,
            .peer_id = options.peer_id,
            .transport = options.transport,
            .outgoing = options.outgoing,
            .encrypted = options.encrypted,
        };
    }

    pub fn set_holepunch(self: *Registry, io: Io, index: u8, supported: bool) !void {
        if (index >= connections_max) return error.InvalidPeerIndex;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.peers[index]) |*peer| peer.holepunch = supported;
    }

    pub fn listen_port(self: *Registry, io: Io, index: u8, port: ?u16) !void {
        if (index >= connections_max) return error.InvalidPeerIndex;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.peers[index]) |*peer| peer.listen_port = port;
    }

    pub fn disconnected(self: *Registry, io: Io, index: u8) void {
        std.debug.assert(index < connections_max);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.peers[index] = null;
    }

    pub fn snapshot(self: *Registry, io: Io, recipient: u8) !publish.Snapshot {
        if (recipient >= connections_max) return error.InvalidPeerIndex;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        var result: publish.Snapshot = .{};
        const destination = self.peers[recipient] orelse return result;
        var count: usize = 0;
        for (self.peers, 0..) |entry, index| {
            if (index == recipient) continue;
            const peer = entry orelse continue;
            if (!std.mem.eql(u8, &peer.info_hash, &destination.info_hash) or
                std.mem.eql(u8, &peer.peer_id, &destination.peer_id)) continue;
            const contact = peer.contact() orelse continue;
            if (self.excluded(contact.address, destination, result)) continue;
            if (count == result.entries.len) break;
            result.entries[count] = contact;
            count += 1;
        }
        return result;
    }

    fn excluded(
        self: *const Registry,
        address: Io.net.IpAddress,
        recipient: Peer,
        snapshot_value: publish.Snapshot,
    ) bool {
        if (address.eql(&recipient.address) or snapshot_value.contains(address)) return true;
        if (self.listener) |listener| if (address.eql(&listener)) return true;
        if (recipient.contact()) |contact| if (address.eql(&contact.address)) return true;
        return candidates.local_address(address) and !candidates.local_address(recipient.address);
    }
};

pub const Destination = struct { registry: *Registry, index: u8, remote_id: u8 };

pub const Publisher = struct {
    state: publish.State = .{},

    pub fn due_ms(self: *const Publisher, io: Io, remote_id: u8, recheck_ms: u32) ?u64 {
        if (remote_id == 0) return null;
        const now_ms: u64 = @intCast(@max(Io.Clock.awake.now(io).toMilliseconds(), 0));
        const sent_ms: u64 = @intCast(@max(self.state.last_sent_ms orelse 0, 0));
        const next_ms = if (self.state.last_sent_ms == null) 0 else sent_ms +| publish.interval_ms;
        return @max(next_ms, now_ms +| recheck_ms);
    }

    pub fn send(
        self: *Publisher,
        io: Io,
        channel: tcp.Channel,
        destination: Destination,
    ) !void {
        if (destination.remote_id == 0) return;
        const snapshot_value = try destination.registry.snapshot(io, destination.index);
        var bytes: [publish.payload_bytes_max]u8 = undefined;
        const prepared = try self.state.prepare(
            snapshot_value,
            Io.Clock.awake.now(io).toMilliseconds(),
            &bytes,
        ) orelse return;
        try channel.send(.{ .extended = .{ .id = destination.remote_id, .payload = prepared.payload } });
        self.state = try prepared.sent(Io.Clock.awake.now(io).toMilliseconds());
    }
};

fn canonical(address: Io.net.IpAddress) ?Io.net.IpAddress {
    var result = address;
    if (result == .ip6) {
        const value = result.ip6;
        if (std.mem.allEqual(u8, value.bytes[0..10], 0) and
            value.bytes[10] == 255 and value.bytes[11] == 255)
        {
            if (value.interface.index != 0) return null;
            result = .{ .ip4 = .{ .bytes = value.bytes[12..16].*, .port = value.port } };
        }
    }
    pex.validate_address(result) catch return null;
    return result;
}

fn test_registration(text: []const u8, id: u8) !Registration {
    return .{
        .address = try Io.net.IpAddress.parseLiteral(text),
        .info_hash = @splat(1),
        .peer_id = @splat(id),
        .local_peer_id = @splat(99),
        .private_torrent = false,
        .transport = .tcp,
        .outgoing = false,
    };
}

test "v2 PEX publish: incoming TCP requires a listen port and outgoing uses verified endpoint" {
    const io = testing_io;
    var registry: Registry = .{};
    try registry.connected(io, 0, try test_registration("127.0.0.1:45000", 10));
    var outgoing = try test_registration("127.0.0.1:6881", 11);
    outgoing.outgoing = true;
    try registry.connected(io, outgoing_index, outgoing);
    try std.testing.expect((try registry.snapshot(io, outgoing_index)).entries[0] == null);
    try registry.listen_port(io, 0, 6882);
    const incoming = (try registry.snapshot(io, outgoing_index)).entries[0].?;
    try std.testing.expectEqual(@as(u16, 6882), incoming.address.getPort());
    try std.testing.expectEqual(@as(u8, 0), incoming.flags);
    const verified = (try registry.snapshot(io, 0)).entries[0].?;
    try std.testing.expectEqual(@as(u16, 6881), verified.address.getPort());
    try std.testing.expectEqual(@as(u8, 0x10), verified.flags);
    try registry.listen_port(io, 0, 0);
    try std.testing.expect((try registry.snapshot(io, outgoing_index)).entries[0] == null);
    registry.disconnected(io, outgoing_index);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
}

test "v2 PEX publish: hybrid wire swarms private torrents and own identities stay isolated" {
    const io = testing_io;
    var registry: Registry = .{};
    try registry.connected(io, 0, try test_registration("11.0.0.1:45000", 10));
    var peer = try test_registration("11.0.0.2:6881", 11);
    peer.outgoing = true;
    peer.info_hash = @splat(2);
    try registry.connected(io, outgoing_index, peer);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
    peer.info_hash = @splat(1);
    peer.private_torrent = true;
    try registry.connected(io, outgoing_index, peer);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
    peer.private_torrent = false;
    peer.peer_id = peer.local_peer_id;
    try registry.connected(io, outgoing_index, peer);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
    peer.peer_id = @splat(10);
    try registry.connected(io, outgoing_index, peer);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
}

test "v2 PEX publish: mapped local addresses cannot leak to a public recipient" {
    const io = testing_io;
    var registry: Registry = .{};
    try registry.connected(io, 0, try test_registration("11.0.0.1:45000", 10));
    var peer = try test_registration("[::ffff:127.0.0.1]:6881", 11);
    peer.outgoing = true;
    try registry.connected(io, outgoing_index, peer);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
    try registry.connected(io, 0, try test_registration("127.0.0.2:45000", 10));
    const contact = (try registry.snapshot(io, 0)).entries[0].?;
    try std.testing.expect(contact.address == .ip4);
    try std.testing.expectEqual(@as(u16, 6881), contact.address.getPort());
}

test "v2 PEX publish: duplicates own listener and recipient endpoint are excluded" {
    const io = testing_io;
    var registry: Registry = .{};
    try registry.connected(io, 0, try test_registration("127.0.0.1:45000", 10));
    var peer = try test_registration("127.0.0.1:6881", 11);
    peer.outgoing = true;
    try registry.connected(io, 1, peer);
    peer.peer_id = @splat(12);
    try registry.connected(io, outgoing_index, peer);
    const contacts = try registry.snapshot(io, 0);
    try std.testing.expect(contacts.entries[0] != null);
    try std.testing.expect(contacts.entries[1] == null);
    try registry.set_listener(io, peer.address);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
    registry.listener = null;
    try registry.listen_port(io, 0, 6881);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
}

test "v2 PEX publish: UDP source and TCP advertised port do not prove an incoming uTP listener" {
    const io = testing_io;
    var registry: Registry = .{};
    try registry.connected(io, 0, try test_registration("[::1]:45000", 10));
    var peer = try test_registration("[::1]:6881", 11);
    peer.transport = .utp;
    try registry.connected(io, outgoing_index, peer);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
    try registry.listen_port(io, outgoing_index, 6882);
    const tcp_contact = (try registry.snapshot(io, 0)).entries[0].?;
    try std.testing.expectEqual(@as(u8, 0), tcp_contact.flags);
    try std.testing.expectEqual(@as(u16, 6882), tcp_contact.address.getPort());
    peer.outgoing = true;
    try registry.connected(io, outgoing_index, peer);
    const contact = (try registry.snapshot(io, 0)).entries[0].?;
    try std.testing.expectEqual(@as(u8, 0x14), contact.flags);
    try std.testing.expectEqual(@as(u16, 6881), contact.address.getPort());
}

test "v2 PEX publish: disabled and failed writes preserve the advertised snapshot" {
    const io = testing_io;
    var registry: Registry = .{};
    try registry.connected(io, 0, try test_registration("127.0.0.1:45000", 10));
    var peer = try test_registration("127.0.0.1:6881", 11);
    peer.outgoing = true;
    try registry.connected(io, outgoing_index, peer);
    var publisher: Publisher = .{};
    var frame: [512]u8 = undefined;
    var empty: [0]u8 = .{};
    var failed_writer: Io.Writer = .fixed(&empty);
    var channel: tcp.Channel = .{
        .frame = &frame,
        .writer = &failed_writer,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
    var destination: Destination = .{ .registry = &registry, .index = 0, .remote_id = 0 };
    try publisher.send(io, channel, destination);
    try std.testing.expectEqualDeep(publish.State{}, publisher.state);
    destination.remote_id = 9;
    if (publisher.send(io, channel, destination)) |_| {
        return error.TestUnexpectedResult;
    } else |_| {}
    try std.testing.expectEqualDeep(publish.State{}, publisher.state);
    var output: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    channel.writer = &writer;
    try publisher.send(io, channel, destination);
    const wire = @import("../peer/message.zig");
    const message = (try wire.decode(writer.buffered(), channel.layout)).message.extended;
    try std.testing.expectEqual(@as(u8, 9), message.id);
    try std.testing.expect(publisher.state.last_sent_ms != null);
    try std.testing.expect(publisher.state.advertised.contains(peer.address));
    registry.disconnected(io, outgoing_index);
    const before = writer.buffered().len;
    try publisher.send(io, channel, destination);
    try std.testing.expectEqual(before, writer.buffered().len);
}

test "v2 PEX publish: incoming uTP may identify a different reusable TCP listen endpoint" {
    const io = testing_io;
    var registry: Registry = .{};
    try registry.connected(io, 0, try test_registration("[::1]:45000", 10));
    var peer = try test_registration("[::1]:6881", 11);
    peer.transport = .utp;
    try registry.connected(io, 1, peer);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
    try registry.listen_port(io, 1, 9000);
    const contact = (try registry.snapshot(io, 0)).entries[0] orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 9000), contact.address.getPort());
    try std.testing.expectEqual(@as(u8, 0), contact.flags);
    try registry.listen_port(io, 1, 0);
    try std.testing.expect((try registry.snapshot(io, 0)).entries[0] == null);
}

test "v2 PEX publish: uTP encryption and holepunch flags follow the v1 swarm contact bits" {
    const io = testing_io;
    var registry: Registry = .{};
    var incoming = try test_registration("127.0.0.1:45000", 10);
    incoming.transport = .utp;
    incoming.encrypted = true;
    try registry.connected(io, 0, incoming);
    var outgoing = try test_registration("127.0.0.1:6881", 11);
    outgoing.outgoing = true;
    outgoing.transport = .utp;
    try registry.connected(io, outgoing_index, outgoing);
    try registry.listen_port(io, 0, 45001);
    const listening = (try registry.snapshot(io, outgoing_index)).entries[0].?;
    try std.testing.expectEqual(@as(u16, 45001), listening.address.getPort());
    try std.testing.expectEqual(publish.flag_encryption, listening.flags);
    try registry.set_holepunch(io, 0, true);
    const punched = (try registry.snapshot(io, outgoing_index)).entries[0].?;
    try std.testing.expectEqual(@as(u8, 0x09), punched.flags);
    try registry.set_holepunch(io, outgoing_index, true);
    const verified = (try registry.snapshot(io, 0)).entries[0].?;
    try std.testing.expectEqual(@as(u8, 0x1c), verified.flags);
    try std.testing.expectEqual(@as(usize, std.math.maxInt(u8) + 1), connections_max);
}

test "v2 PEX publish: registry snapshots publish every other connected seed peer" {
    const io = testing_io;
    var registry: Registry = .{};
    const entries_len = @typeInfo(@FieldType(publish.Snapshot, "entries")).array.len;
    const count = @min(outgoing_index, entries_len + 1, pex.changes_max + 1);
    for (0..count) |index| {
        var registration = try test_registration("11.0.0.1:6881", @intCast(index + 1));
        registration.address = .{ .ip4 = .{
            .bytes = .{ 11, 0, 0, @intCast(index + 1) },
            .port = 6881,
        } };
        registration.outgoing = true;
        try registry.connected(io, @intCast(index), registration);
    }
    const snapshot = try registry.snapshot(io, 0);
    var published: usize = 0;
    for (snapshot.entries) |entry| published += @intFromBool(entry != null);
    try std.testing.expectEqual(@as(usize, count - 1), published);
    var bytes: [publish.payload_bytes_max]u8 = undefined;
    const prepared = (try (publish.State{}).prepare(snapshot, 0, &bytes)).?;
    var nodes: [32]@import("../bencode.zig").Node = undefined;
    const message = try pex.decode(prepared.payload, &nodes, .{});
    try std.testing.expectEqual(@as(usize, count - 1), message.added_count());
}
