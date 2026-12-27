const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const tcp = @import("../net/tcp.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const mse = @import("../net/mse/root.zig");
const utp = @import("../net/utp/stream.zig");
const wire = @import("../peer/message.zig");
const state = @import("../peer/state.zig");
const extension = @import("../peer/extension.zig");
const handshake = @import("../peer/handshake.zig");
const incoming_tcp = @import("incoming_tcp.zig");
const upload_rates = @import("upload_rates.zig");
const peer_hooks = @import("peer_hooks.zig");
const relay_origins = @import("relay_origins.zig");

pub const peers_max = @import("../torrent/scheduler.zig").swarm_peers_max;
pub const settle_ms_max = 2000;

pub const Utp = struct {
    stream: utp.Stream,
    encryption: ?*mse.duplex.Duplex = null,
};

pub const Link = union(enum) {
    tcp: tcp_peer.Connection,
    routed: incoming_tcp.Accepted,
    utp: Utp,
};

pub const Peer = struct {
    link: Link,
    address: Io.net.IpAddress,
    outgoing: bool,
    remote_info_hash: [20]u8,
    remote_peer_id: [20]u8,
    remote: extension.State,
    peer: state.Peer,
    uploads: upload_rates.Queue,
    stats: peer_hooks.Peer,
    uploaded_total_bytes: u64,
    downloaded_total_bytes: u64,
    protocol_v2: bool = true,

    pub fn remote_handshake(self: *const Peer) handshake.Handshake {
        return .{ .info_hash = self.remote_info_hash, .peer_id = self.remote_peer_id };
    }

    pub const Adoption = struct {
        layout: wire.Layout,
        available: []u8,
        pending: []?state.Pending,
    };

    pub fn adopt(self: *const Peer, adoption: Adoption) !state.Peer {
        if (adoption.layout.piece_count != self.peer.layout.piece_count)
            return error.InvalidLayout;
        const length = self.peer.layout.bitfield_bytes_len();
        if (adoption.available.len < length or self.peer.available.len != length)
            return error.InvalidLayout;
        @memcpy(adoption.available[0..length], self.peer.available);
        var peer = self.peer;
        peer.layout = adoption.layout;
        peer.available = adoption.available[0..length];
        peer.adopt_pending(adoption.pending);
        return peer;
    }

    pub fn origin(self: *const Peer) ?relay_origins.Origin {
        return switch (self.link) {
            .routed => |accepted| accepted.remote_override,
            else => null,
        };
    }

    pub fn utp_transport(self: *const Peer) bool {
        return self.link == .utp;
    }

    pub const ChannelOptions = struct {
        frame: []u8,
        layout: wire.Layout,
        timeout: Io.Timeout,
        timeout_ms: u32,
    };

    pub fn channel(self: *Peer, io: Io, options: ChannelOptions) tcp.Channel {
        var result: tcp.Channel = .{ .frame = options.frame, .layout = options.layout };
        switch (self.link) {
            .tcp => |connection| {
                result.network = .{ .io = io, .stream = connection.stream, .timeout = .none };
                result.ip_filter_lease = connection.filter_lease;
                result.encryption = connection.channel_encryption();
            },
            .routed => |*accepted| {
                result.network = .{ .io = io, .stream = accepted.stream, .timeout = .none };
                result.ip_filter_lease = accepted.filter_lease;
                result.encryption = accepted.channel_encryption();
            },
            .utp => |*link| {
                link.stream.finish_us = null;
                link.stream.operation_finish_us = null;
                link.stream.operation_timeout_ms = options.timeout_ms;
                link.stream.close_on_eof = true;
                result.utp = &link.stream;
                result.utp_timeout = options.timeout;
                result.encryption = link.encryption;
            },
        }
        result.fast_enabled = self.peer.fast_enabled;
        result.set_timeout(options.timeout);
        return result;
    }

    pub fn close(self: *Peer, io: Io) void {
        switch (self.link) {
            .tcp => |*connection| connection.close(io),
            .routed => |accepted| accepted.close(io),
            .utp => |*link| {
                if (link.encryption) |duplex| duplex.clear();
                link.stream.deinit();
            },
        }
    }
};

const SlotState = enum(u8) { free, stored, adopted };

fn keep_encryption(encryption: ?*mse.duplex.Duplex, kept: anytype) void {
    if (encryption) |duplex| kept.add(std.mem.asBytes(duplex));
}

pub const Counts = struct { stored: u32, adopted: u32, closed: u32 };

pub const Stash = struct {
    mutex: Io.Mutex = .init,
    peers: [peers_max]Peer = undefined,
    available: [peers_max][tcp.pieces_max / 8]u8 = undefined,
    states: [peers_max]SlotState = @splat(.free),
    stored_total: u32 = 0,
    adopted_total: u32 = 0,
    closed_total: u32 = 0,

    pub fn reset(self: *Stash) void {
        in_place.assign_defaults(Stash, self);
    }

    pub fn put(self: *Stash, io: Io, peer: Peer) !void {
        if (peer.link == .utp) if (peer.link.utp.stream.multiplexed) |handle| {
            handle.owner.clear_lifetime(handle, io) catch return error.HandoffUnavailable;
        };
        if (peer.peer.available.len > tcp.pieces_max / 8) return error.InvalidLayout;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (&self.states, &self.peers, &self.available) |*slot, *entry, *available| {
            if (slot.* != .free) continue;
            entry.* = peer;
            const owned = available[0..peer.peer.available.len];
            @memcpy(owned, peer.peer.available);
            entry.peer.available = owned;
            slot.* = .stored;
            self.stored_total +|= 1;
            return;
        }
        return error.HandoffFull;
    }

    pub fn take(self: *Stash, io: Io) ?*Peer {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (&self.states, &self.peers) |*slot, *entry| {
            if (slot.* != .stored) continue;
            slot.* = .adopted;
            self.adopted_total +|= 1;
            return entry;
        }
        return null;
    }

    pub fn release(self: *Stash, io: Io, peer: *Peer) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (&self.states, &self.peers) |*slot, *entry| {
            if (entry != peer) continue;
            std.debug.assert(slot.* == .adopted);
            slot.* = .free;
        }
    }

    pub fn keep_memory(self: *Stash, io: Io, kept: anytype) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (&self.states, &self.peers) |slot, *entry| {
            if (slot == .free) continue;
            switch (entry.link) {
                .tcp => |connection| keep_encryption(connection.encryption, kept),
                .routed => {},
                .utp => |link| {
                    kept.add(std.mem.asBytes(link.stream.workspace));
                    keep_encryption(link.encryption, kept);
                },
            }
        }
    }

    pub fn close_stored(self: *Stash, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (&self.states, &self.peers) |*slot, *entry| {
            if (slot.* != .stored) continue;
            entry.stats.disconnect(io, error.HandoffRefused);
            entry.close(io);
            slot.* = .free;
            self.closed_total +|= 1;
        }
    }

    pub fn recycle_adopted(self: *Stash, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (&self.states) |*slot| {
            if (slot.* == .adopted) slot.* = .free;
        }
    }

    pub fn counts(self: *Stash, io: Io) Counts {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return .{
            .stored = self.stored_total,
            .adopted = self.adopted_total,
            .closed = self.closed_total,
        };
    }
};

pub fn settled_receiver(receiver: *wire.Receiver, unread_bytes: usize) bool {
    if (receiver.ready) receiver.release();
    return unread_bytes == 0 and receiver.buffered_bytes == 0;
}

test "seed handoff: stash stores bounded peers, adopts each once and closes the rest" {
    const io = testing_io;
    const stash = try std.testing.allocator.create(Stash);
    defer std.testing.allocator.destroy(stash);
    stash.reset();
    try std.testing.expect(stash.take(io) == null);
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var available: [1]u8 = .{0};
    var pending: [0]?state.Pending = .{};
    const layout: wire.Layout = .{
        .piece_count = 1,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    };
    for (0..2) |_| {
        const address = listener.socket.address;
        const stream = try address.connect(io, .{ .mode = .stream, .protocol = .tcp });
        try stash.put(io, .{
            .link = .{ .tcp = .{ .stream = stream } },
            .address = listener.socket.address,
            .outgoing = true,
            .remote_info_hash = @splat(1),
            .remote_peer_id = @splat(2),
            .remote = .{},
            .peer = try state.Peer.init(layout, &available, &pending),
            .uploads = .{},
            .stats = .{},
            .uploaded_total_bytes = 0,
            .downloaded_total_bytes = 0,
        });
    }
    available[0] = 0xff;
    const adopted = stash.take(io) orelse return error.TestUnexpectedResult;
    var adopted_available: [1]u8 = undefined;
    const peer = try adopted.adopt(.{
        .layout = layout,
        .available = &adopted_available,
        .pending = &pending,
    });
    try std.testing.expectEqual(@as(u8, 0), peer.available[0]);
    adopted.close(io);
    stash.close_stored(io);
    try std.testing.expect(stash.take(io) == null);
    const counts = stash.counts(io);
    try std.testing.expectEqual(@as(u32, 2), counts.stored);
    try std.testing.expectEqual(@as(u32, 1), counts.adopted);
    try std.testing.expectEqual(@as(u32, 1), counts.closed);
}
