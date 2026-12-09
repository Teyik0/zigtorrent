const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const alerts = @import("alerts.zig");
const peer_stats = @import("peer_stats.zig");
const peer_state = @import("../peer/state.zig");
const in_place = @import("../io/in_place.zig");
const resume_controls = @import("resume_controls.zig");

pub const update_interval_ms = 1000;

pub const Hooks = struct {
    alert_sink: ?*const alerts.Sink = null,
    peer_stats: ?*peer_stats.Table = null,
    bans: ?*resume_controls.Bans = null,

    pub fn hash_failed(self: Hooks, io: Io, piece_index: u32) void {
        const sink = self.alert_sink orelse return;
        sink.post(io, .hash_failed, .{ .piece = piece_index });
    }

    pub fn request_limit_reached(self: Hooks, io: Io) void {
        const sink = self.alert_sink orelse return;
        sink.post(io, .performance, .{ .performance = .outstanding_request_limit_reached });
    }

    pub fn tracker_warning(self: Hooks, io: Io, failure: anyerror) void {
        const sink = self.alert_sink orelse return;
        sink.post_error(io, .tracker_warning, failure, .{ .tracker = .{} });
    }

    pub fn banned(self: Hooks, io: Io, endpoint: Io.net.IpAddress) void {
        if (self.bans) |bans| _ = bans.ban(io, endpoint) catch {};
        const table = self.peer_stats orelse return;
        table.ban(io, endpoint);
    }

    pub fn filtered(self: Hooks, io: Io, endpoint: Io.net.IpAddress, failure: anyerror) void {
        if (failure != error.IpAddressBlocked) return;
        const table = self.peer_stats orelse return;
        table.blocked(io, endpoint, .ip_filter);
    }

    pub fn publish_rarity(self: Hooks, io: Io, counts: []const u8, local: []const u8) void {
        const table = self.peer_stats orelse return;
        table.publish_swarm(io, distributed(counts, local));
    }
};

pub fn distributed(counts: []const u8, local: []const u8) peer_stats.Swarm {
    if (counts.len == 0) return .{};
    var minimum: u32 = std.math.maxInt(u32);
    for (counts, 0..) |count, index| minimum = @min(minimum, copies(count, local, index));
    var above: u64 = 0;
    for (counts, 0..) |count, index| above += @intFromBool(copies(count, local, index) > minimum);
    return .{
        .distributed_full_copies = @intCast(@min(minimum, std.math.maxInt(i32))),
        .distributed_fraction_ppm = @intCast(above * 1_000_000 / counts.len),
    };
}

fn copies(count: u8, local: []const u8, index: usize) u32 {
    const byte = index / 8;
    if (byte >= local.len) return count;
    const bit: u8 = @as(u8, 0x80) >> @intCast(index % 8);
    return @as(u32, count) + @intFromBool(local[byte] & bit != 0);
}

pub const Origin = struct {
    endpoint: Io.net.IpAddress,
    utp: bool,
    outgoing: bool,
    encrypted: bool = false,
    rc4: bool = false,
    holepunched: bool = false,
    ssl: bool = false,
    i2p: bool = false,
    rtc: bool = false,
    source: u8 = 0,
};

pub const Totals = struct {
    uploaded_bytes: u64,
    downloaded_bytes: u64,
};

pub const Peer = struct {
    table: ?*peer_stats.Table = null,
    lease: ?peer_stats.Lease = null,
    base_flags: u32 = 0,
    next_update_ms: i64 = 0,
    request_limit_posted: bool = false,
    remote_peer_id: [20]u8 = @splat(0),

    pub fn connect(self: *Peer, io: Io, hooks: Hooks, origin: Origin) void {
        std.debug.assert(self.lease == null);
        const table = hooks.peer_stats orelse return;
        const time_ms = now_ms(io);
        self.base_flags = origin_flags(origin);
        self.lease = table.connect(io, .{
            .endpoint = origin.endpoint,
            .flags = self.base_flags | peer_stats.Flags.handshake,
            .source = origin.source,
            .connection = if (origin.rtc) .rtc else .standard_bittorrent,
            .now_ms = time_ms,
        }) catch return;
        self.table = table;
        self.next_update_ms = time_ms;
    }

    pub fn identify(self: *Peer, io: Io, id: *const [20]u8, extension_version: []const u8) void {
        const table = self.table orelse return;
        const lease = self.lease orelse return;
        self.remote_peer_id = id.*;
        table.identify(io, lease, id, extension_version) catch {};
    }

    pub fn identify_version(self: *Peer, io: Io, extension_version: []const u8) void {
        if (extension_version.len == 0) return;
        const id = self.remote_peer_id;
        self.identify(io, &id, extension_version);
    }

    pub fn update(self: *Peer, io: Io, peer: *const peer_state.Peer, totals: Totals) void {
        const time_ms = now_ms(io);
        if (time_ms < self.next_update_ms) return;
        self.force_update(io, peer, totals, time_ms);
    }

    pub fn force_update(
        self: *Peer,
        io: Io,
        peer: *const peer_state.Peer,
        totals: Totals,
        time_ms: i64,
    ) void {
        const table = self.table orelse return;
        const lease = self.lease orelse return;
        self.next_update_ms = time_ms + update_interval_ms;
        table.update(io, lease, .{
            .flags = self.base_flags | state_flags(peer),
            .uploaded_bytes = totals.uploaded_bytes,
            .downloaded_bytes = totals.downloaded_bytes,
            .pieces_count = pieces_count(peer.available),
            .piece_count = peer.layout.piece_count,
            .now_ms = time_ms,
        }) catch {};
    }

    pub fn request_limit(self: *Peer, io: Io, hooks: Hooks) void {
        if (self.request_limit_posted) return;
        self.request_limit_posted = true;
        hooks.request_limit_reached(io);
    }

    pub fn disconnect(self: *Peer, io: Io, reason: ?anyerror) void {
        const table = self.table orelse return;
        const lease = self.lease orelse return;
        table.disconnect(io, lease, reason);
        self.lease = null;
        self.table = null;
    }
};

fn origin_flags(origin: Origin) u32 {
    const Flags = peer_stats.Flags;
    var flags: u32 = 0;
    if (origin.utp) flags |= Flags.utp_socket;
    if (origin.outgoing) flags |= Flags.outgoing_connection;
    if (origin.holepunched) flags |= Flags.holepunched;
    if (origin.ssl) flags |= Flags.ssl_socket;
    if (origin.i2p) flags |= Flags.i2p_socket;
    if (origin.encrypted) {
        flags |= if (origin.rc4) Flags.rc4_encrypted else Flags.plaintext_encrypted;
    }
    return flags;
}

pub fn state_flags(peer: *const peer_state.Peer) u32 {
    const Flags = peer_stats.Flags;
    var flags: u32 = 0;
    if (peer.local_interested) flags |= Flags.interesting;
    if (peer.local_choking) flags |= Flags.choked;
    if (peer.remote_interested) flags |= Flags.remote_interested;
    if (peer.remote_choking) flags |= Flags.remote_choked;
    if (peer.extensions_enabled) flags |= Flags.supports_extensions;
    if (peer.remote_upload_only) flags |= Flags.upload_only;
    return flags;
}

fn pieces_count(available: []const u8) u32 {
    var count: u32 = 0;
    for (available) |byte| count += @popCount(byte);
    return count;
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

test "peer hooks: distributed copies count local pieces and fraction above the minimum" {
    const counts = [_]u8{ 1, 2, 1, 3 };
    const local = [_]u8{0b1000_0000};
    const swarm = distributed(&counts, &local);
    try std.testing.expectEqual(@as(i32, 1), swarm.distributed_full_copies);
    try std.testing.expectEqual(@as(u32, 750_000), swarm.distributed_fraction_ppm);
    try std.testing.expectEqual(@as(i32, -1), distributed(&.{}, &.{}).distributed_full_copies);
}

test "peer hooks: lifecycle without a table is inert and with a table publishes flags" {
    const io = testing_io;
    var inert: Peer = .{};
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    inert.connect(io, .{}, .{ .endpoint = loopback, .utp = false, .outgoing = true });
    inert.disconnect(io, null);
    const table = try std.testing.allocator.create(peer_stats.Table);
    defer std.testing.allocator.destroy(table);
    const table_storage = try std.testing.allocator.create(peer_stats.Storage);
    defer std.testing.allocator.destroy(table_storage);
    in_place.assign_defaults(peer_stats.Table, table);
    in_place.assign_defaults(peer_stats.Storage, table_storage);
    table.bind(table_storage);
    table.reset(.{});
    var available = [_]u8{0xc0};
    var pending: [1]?peer_state.Pending = .{null};
    var state = try peer_state.Peer.init(.{
        .piece_count = 2,
        .piece_length_bytes = 16384,
        .last_piece_length_bytes = 16384,
    }, &available, &pending);
    state.available[0] = 0xc0;
    state.local_interested = true;
    var tracked: Peer = .{};
    tracked.connect(io, .{ .peer_stats = table }, .{
        .endpoint = .{ .ip4 = .loopback(6881) },
        .utp = true,
        .outgoing = true,
        .encrypted = true,
        .rc4 = true,
    });
    tracked.identify(io, "-ZT0001-abcdefghijkl", "");
    tracked.force_update(io, &state, .{ .uploaded_bytes = 5, .downloaded_bytes = 7 }, 0);
    var output: [peer_stats.peers_max]peer_stats.Info = undefined;
    const peers = table.snapshot(io, 0, &output);
    try std.testing.expectEqual(@as(usize, 1), peers.len);
    const Flags = peer_stats.Flags;
    const expected = Flags.utp_socket | Flags.outgoing_connection | Flags.rc4_encrypted |
        Flags.interesting | Flags.choked | Flags.remote_choked | Flags.seed;
    try std.testing.expectEqual(expected, peers[0].flags);
    try std.testing.expectEqual(@as(u64, 7), peers[0].downloaded_bytes);
    try std.testing.expectEqualStrings("ZigTorrent 0.0.0.1", peers[0].client_name());
    tracked.disconnect(io, error.EndOfStream);
    try std.testing.expectEqual(@as(usize, 0), table.snapshot(io, 0, &output).len);
}

test {
    _ = @import("peer_hooks_test.zig");
}

test "peer hooks: a smart ban records the endpoint in the torrent ban table" {
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    const hooks: Hooks = .{ .bans = &bans };
    const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 5 }, .port = 6881 } };
    hooks.banned(testing_io, address);
    hooks.banned(testing_io, address);
    try std.testing.expect(bans.banned(address));
    try std.testing.expectEqual(@as(usize, 1), bans.count());
    const unbound: Hooks = .{};
    unbound.banned(testing_io, address);
}
