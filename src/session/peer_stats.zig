const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const alerts = @import("alerts.zig");
const peer_id = @import("../peer/peer_id.zig");

pub const peers_max = 64;
pub const peers_capacity_max = 510;
pub const client_bytes_max = 32;
pub const rate_window_ms = 1000;
pub const known_max = 200;
pub const relays_max = 16;
pub const compact4_bytes = 6;
pub const compact6_bytes = 18;

pub const Flags = struct {
    pub const interesting: u32 = 1 << 0;
    pub const choked: u32 = 1 << 1;
    pub const remote_interested: u32 = 1 << 2;
    pub const remote_choked: u32 = 1 << 3;
    pub const supports_extensions: u32 = 1 << 4;
    pub const outgoing_connection: u32 = 1 << 5;
    pub const handshake: u32 = 1 << 6;
    pub const connecting: u32 = 1 << 7;
    pub const on_parole: u32 = 1 << 9;
    pub const seed: u32 = 1 << 10;
    pub const optimistic_unchoke: u32 = 1 << 11;
    pub const snubbed: u32 = 1 << 12;
    pub const upload_only: u32 = 1 << 13;
    pub const endgame_mode: u32 = 1 << 14;
    pub const holepunched: u32 = 1 << 15;
    pub const i2p_socket: u32 = 1 << 16;
    pub const utp_socket: u32 = 1 << 17;
    pub const ssl_socket: u32 = 1 << 18;
    pub const rc4_encrypted: u32 = 1 << 19;
    pub const plaintext_encrypted: u32 = 1 << 20;
    pub const all: u32 = (1 << 21) - 1;
};

pub const Source = struct {
    pub const tracker: u8 = 1 << 0;
    pub const dht: u8 = 1 << 1;
    pub const pex: u8 = 1 << 2;
    pub const lsd: u8 = 1 << 3;
    pub const resume_data: u8 = 1 << 4;
    pub const incoming: u8 = 1 << 5;
};

pub const Connection = enum(u8) { standard_bittorrent = 0, web_seed = 1, http_seed = 2, rtc = 3 };

pub const Info = struct {
    endpoint: Io.net.IpAddress,
    peer_id: [20]u8 = @splat(0),
    client: [client_bytes_max]u8 = @splat(0),
    client_len: u8 = 0,
    flags: u32 = 0,
    source: u8 = 0,
    connection: Connection = .standard_bittorrent,
    uploaded_bytes: u64 = 0,
    downloaded_bytes: u64 = 0,
    upload_rate_bytes_s: u32 = 0,
    download_rate_bytes_s: u32 = 0,
    pieces_count: u32 = 0,
    progress_ppm: u32 = 0,
    connected_ms: i64 = 0,

    pub fn client_name(self: *const Info) []const u8 {
        return self.client[0..self.client_len];
    }

    pub fn incoming(self: *const Info) bool {
        return self.flags & Flags.outgoing_connection == 0;
    }
};

pub const Connect = struct {
    endpoint: Io.net.IpAddress,
    flags: u32 = 0,
    source: u8 = 0,
    connection: Connection = .standard_bittorrent,
    now_ms: i64,
};

pub const Update = struct {
    flags: u32,
    uploaded_bytes: u64,
    downloaded_bytes: u64,
    pieces_count: u32,
    piece_count: u32,
    now_ms: i64,
};

pub const Lease = struct { index: u16, generation: u32 };

pub const Swarm = struct {
    distributed_full_copies: i32 = -1,
    distributed_fraction_ppm: u32 = 0,
};

pub const Entry = struct {
    used: bool = false,
    generation: u32 = 0,
    info: Info = .{ .endpoint = .{ .ip4 = .loopback(0) } },
    sample_ms: i64 = 0,
    sample_uploaded: u64 = 0,
    sample_downloaded: u64 = 0,
};

pub const Counts = struct {
    peers: u32 = 0,
    seeds: u32 = 0,
    tcp: u32 = 0,
    utp: u32 = 0,
    ssl: u32 = 0,
    i2p: u32 = 0,
    down_interested: u32 = 0,
    up_interested: u32 = 0,
    up_unchoked: u32 = 0,
    down_unchoked: u32 = 0,
};

const SnubTransition = struct {
    kind: alerts.Kind,
    peer: @FieldType(alerts.Payload, "peer"),
};
pub const Compact = struct { peers: []const u8, peers6: []const u8 };

pub const Relay = struct {
    loopback: Io.net.IpAddress,
    remote: ?Io.net.IpAddress = null,
    connection: Connection = .rtc,
};

const head_alignment = @alignOf(u64);

pub const Storage = struct {
    entries: [peers_max]Entry = undefined,
    known: [known_max]Io.net.IpAddress = undefined,
    relays: [relays_max]?Relay = undefined,
};

pub const Table = struct {
    external: []Entry = &.{},
    storage: ?*Storage = null,
    sink: alerts.Sink = .{},
    swarm: Swarm align(head_alignment) = .{},
    mutex: Io.Mutex align(head_alignment) = .init,
    generation: u32 align(head_alignment) = 0,
    entries_used_max: u16 = 0,
    known_len: u16 = 0,
    known_next: u16 = 0,
    relays_next: u8 = 0,
    relays_used: u8 = 0,

    pub fn reset(self: *Table, sink: alerts.Sink) void {
        self.mutex = .init;
        for (self.entries()[0..self.entries_used_max]) |*entry| entry.used = false;
        self.entries_used_max = 0;
        self.sink = sink;
        self.swarm = .{};
        self.known_len = 0;
        self.known_next = 0;
        self.relays_used = 0;
        self.relays_next = 0;
    }

    pub fn expect_relay(self: *Table, io: Io, relay: Relay) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.relay_index_locked(relay.loopback) orelse index: {
            const next = self.relays_next;
            self.relays_next = @intCast((@as(usize, next) + 1) % relays_max);
            break :index next;
        };
        self.cold().relays[index] = relay;
        self.relays_used = @max(self.relays_used, @as(u8, @intCast(index + 1)));
    }

    pub fn forget_relay(self: *Table, io: Io, loopback: Io.net.IpAddress) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.relay_index_locked(loopback) orelse return;
        self.cold().relays[index] = null;
    }

    pub fn relay_expected(self: *Table, io: Io, loopback: Io.net.IpAddress) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.relay_index_locked(loopback) != null;
    }

    fn relay_index_locked(self: *const Table, loopback: Io.net.IpAddress) ?usize {
        if (self.relays_used == 0) return null;
        for (self.cold().relays[0..self.relays_used], 0..) |slot, index| {
            const relay = slot orelse continue;
            if (relay.loopback.eql(&loopback)) return index;
        }
        return null;
    }

    fn relayed_locked(self: *Table, connection: Connect) Connect {
        const index = self.relay_index_locked(connection.endpoint) orelse return connection;
        const relays = &self.cold().relays;
        const relay = relays[index].?;
        relays[index] = null;
        var result = connection;
        result.endpoint = relay.remote orelse connection.endpoint;
        result.connection = relay.connection;
        return result;
    }

    pub fn bind(self: *Table, storage: *Storage) void {
        self.storage = storage;
    }

    fn cold(self: *const Table) *Storage {
        return self.storage.?;
    }

    pub fn attach(self: *Table, external: []Entry) void {
        std.debug.assert(external.len <= peers_capacity_max);
        std.debug.assert(self.entries_used_max == 0);
        self.external = external;
    }

    pub fn capacity(self: *const Table) usize {
        return if (self.external.len != 0) self.external.len else peers_max;
    }

    pub fn entries(self: *Table) []Entry {
        return if (self.external.len != 0) self.external else &self.cold().entries;
    }

    pub fn remember(self: *Table, io: Io, endpoint: Io.net.IpAddress) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.remember_locked(endpoint);
    }

    fn remember_locked(self: *Table, endpoint: Io.net.IpAddress) void {
        if (endpoint.getPort() == 0) return;
        const known_entries = &self.cold().known;
        for (known_entries[0..self.known_len]) |known| if (known.eql(&endpoint)) return;
        known_entries[self.known_next] = endpoint;
        self.known_next = (self.known_next + 1) % known_max;
        if (self.known_len < known_max) self.known_len += 1;
    }

    pub fn compact(self: *Table, io: Io, output4: []u8, output6: []u8) Compact {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var length4: usize = 0;
        var length6: usize = 0;
        for (self.cold().known[0..self.known_len]) |endpoint| switch (endpoint) {
            .ip4 => |value| {
                if (output4.len - length4 < compact4_bytes) continue;
                @memcpy(output4[length4..][0..4], &value.bytes);
                std.mem.writeInt(u16, output4[length4 + 4 ..][0..2], value.port, .big);
                length4 += compact4_bytes;
            },
            .ip6 => |value| {
                if (output6.len - length6 < compact6_bytes) continue;
                @memcpy(output6[length6..][0..16], &value.bytes);
                std.mem.writeInt(u16, output6[length6 + 16 ..][0..2], value.port, .big);
                length6 += compact6_bytes;
            },
        };
        return .{ .peers = output4[0..length4], .peers6 = output6[0..length6] };
    }

    pub fn connect(self: *Table, io: Io, requested: Connect) !Lease {
        self.mutex.lockUncancelable(io);
        const connection = self.relayed_locked(requested);
        const lease = self.claim(connection) catch |err| {
            self.mutex.unlock(io);
            return err;
        };
        self.mutex.unlock(io);
        self.sink.post(io, .peer_connect, .{ .peer = .{
            .endpoint = connection.endpoint,
            .socket = if (connection.flags & Flags.utp_socket != 0) .utp else .tcp,
            .incoming = connection.flags & Flags.outgoing_connection == 0,
        } });
        return lease;
    }

    fn claim(self: *Table, connection: Connect) !Lease {
        const dialable = connection.connection == .standard_bittorrent;
        if (dialable and connection.flags & Flags.outgoing_connection != 0)
            self.remember_locked(connection.endpoint);
        const table = self.entries();
        const index = self.free_index(table) orelse return error.PeerTableFull;
        if (self.generation == std.math.maxInt(u32)) return error.GenerationExhausted;
        self.generation += 1;
        table[index] = .{
            .used = true,
            .generation = self.generation,
            .info = .{
                .endpoint = connection.endpoint,
                .flags = connection.flags & Flags.all,
                .source = connection.source,
                .connection = connection.connection,
                .connected_ms = connection.now_ms,
            },
            .sample_ms = connection.now_ms,
        };
        self.entries_used_max = @max(self.entries_used_max, @as(u16, @intCast(index + 1)));
        return .{ .index = @intCast(index), .generation = self.generation };
    }

    fn free_index(self: *const Table, table: []const Entry) ?usize {
        for (table[0..self.entries_used_max], 0..) |*entry, index| {
            if (!entry.used) return index;
        }
        if (self.entries_used_max == table.len) return null;
        return self.entries_used_max;
    }

    fn live_entry(self: *Table, lease: Lease) !*Entry {
        if (lease.index >= self.entries_used_max) return error.InvalidPeerLease;
        const entry = &self.entries()[lease.index];
        if (!entry.used or entry.generation != lease.generation) return error.InvalidPeerLease;
        return entry;
    }

    pub fn identify(
        self: *Table,
        io: Io,
        lease: Lease,
        id: *const [20]u8,
        extension_version: []const u8,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const entry = try self.live_entry(lease);
        entry.info.peer_id = id.*;
        entry.info.client_len = format_client(&entry.info.client, id, extension_version);
    }

    pub fn update(self: *Table, io: Io, lease: Lease, value: Update) !void {
        self.mutex.lockUncancelable(io);
        const transition = self.update_locked(lease, value) catch |err| {
            self.mutex.unlock(io);
            return err;
        };
        self.mutex.unlock(io);
        const event = transition orelse return;
        self.sink.post(io, event.kind, .{ .peer = event.peer });
    }

    fn update_locked(self: *Table, lease: Lease, value: Update) !?SnubTransition {
        const entry = try self.live_entry(lease);
        const info = &entry.info;
        const snubbed_before = info.flags & Flags.snubbed != 0;
        info.flags = value.flags & Flags.all;
        const snubbed_after = info.flags & Flags.snubbed != 0;
        const transition: ?SnubTransition = if (snubbed_before == snubbed_after) null else .{
            .kind = if (snubbed_after) .peer_snubbed else .peer_unsnubbed,
            .peer = .{
                .endpoint = info.endpoint,
                .socket = if (info.flags & Flags.utp_socket != 0) .utp else .tcp,
                .incoming = info.incoming(),
            },
        };
        sample_rates(entry, value);
        return transition;
    }

    fn sample_rates(entry: *Entry, value: Update) void {
        const info = &entry.info;
        info.uploaded_bytes = value.uploaded_bytes;
        info.downloaded_bytes = value.downloaded_bytes;
        info.pieces_count = @min(value.pieces_count, value.piece_count);
        info.progress_ppm = if (value.piece_count == 0) 0 else @intCast(
            @as(u64, info.pieces_count) * 1_000_000 / value.piece_count,
        );
        if (value.piece_count != 0 and info.pieces_count == value.piece_count)
            info.flags |= Flags.seed;
        const window = value.now_ms - entry.sample_ms;
        if (window < rate_window_ms) return;
        info.upload_rate_bytes_s = rate(value.uploaded_bytes, entry.sample_uploaded, window);
        info.download_rate_bytes_s = rate(value.downloaded_bytes, entry.sample_downloaded, window);
        entry.sample_ms = value.now_ms;
        entry.sample_uploaded = value.uploaded_bytes;
        entry.sample_downloaded = value.downloaded_bytes;
    }

    pub fn disconnect(self: *Table, io: Io, lease: Lease, reason: ?anyerror) void {
        self.mutex.lockUncancelable(io);
        const entry = self.live_entry(lease) catch {
            self.mutex.unlock(io);
            return;
        };
        entry.used = false;
        const endpoint = entry.info.endpoint;
        const socket: alerts.SocketType = if (entry.info.flags & Flags.utp_socket != 0)
            .utp
        else
            .tcp;
        const incoming = entry.info.incoming();
        self.mutex.unlock(io);
        const queue = self.sink.queue orelse return;
        const peer: alerts.Payload = .{ .peer = .{
            .endpoint = endpoint,
            .socket = socket,
            .incoming = incoming,
        } };
        const error_name = if (reason) |failure| @errorName(failure) else "";
        queue.post(io, .{
            .kind = .peer_disconnected,
            .handle = self.sink.handle,
            .error_name = error_name,
            .payload = peer,
        });
        const failure = reason orelse return;
        if (failure == error.EndOfStream or failure == error.Canceled) return;
        queue.post(io, .{
            .kind = .peer_error,
            .handle = self.sink.handle,
            .error_name = error_name,
            .payload = peer,
        });
    }

    pub fn ban(self: *Table, io: Io, endpoint: Io.net.IpAddress) void {
        self.sink.post(io, .peer_ban, .{ .peer = .{ .endpoint = endpoint } });
    }

    pub fn blocked(
        self: *Table,
        io: Io,
        endpoint: Io.net.IpAddress,
        reason: alerts.BlockReason,
    ) void {
        self.sink.post(io, .peer_blocked, .{ .blocked = .{
            .endpoint = endpoint,
            .reason = reason,
        } });
    }

    pub fn publish_swarm(self: *Table, io: Io, swarm: Swarm) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.swarm = swarm;
    }

    pub fn swarm_snapshot(self: *Table, io: Io) Swarm {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.swarm;
    }

    pub fn snapshot(self: *Table, io: Io, now_ms: i64, output: []Info) []Info {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var count: usize = 0;
        for (self.entries()[0..self.entries_used_max]) |*entry| {
            if (!entry.used or count == output.len) continue;
            output[count] = entry.info;
            if (now_ms - entry.sample_ms > 3 * rate_window_ms) {
                output[count].upload_rate_bytes_s = 0;
                output[count].download_rate_bytes_s = 0;
            }
            count += 1;
        }
        return output[0..count];
    }

    pub fn counts(self: *Table, io: Io) Counts {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var result: Counts = .{};
        for (self.entries()[0..self.entries_used_max]) |*entry| {
            if (!entry.used) continue;
            result.peers += 1;
            if (entry.info.flags & Flags.seed != 0) result.seeds += 1;
            if (entry.info.flags & Flags.utp_socket != 0) {
                result.utp += 1;
            } else result.tcp += 1;
            count_flags(&result, entry.info.flags);
        }
        return result;
    }
};

fn count_flags(result: *Counts, flags: u32) void {
    result.ssl += @intFromBool(flags & Flags.ssl_socket != 0);
    result.i2p += @intFromBool(flags & Flags.i2p_socket != 0);
    result.down_interested += @intFromBool(flags & Flags.interesting != 0);
    result.up_interested += @intFromBool(flags & Flags.remote_interested != 0);
    result.up_unchoked += @intFromBool(flags & Flags.choked == 0);
    result.down_unchoked += @intFromBool(flags & Flags.remote_choked == 0);
}

fn rate(current: u64, previous: u64, window_ms: i64) u32 {
    const delta = current -| previous;
    const per_second = delta * 1000 / @as(u64, @intCast(@max(window_ms, 1)));
    return @intCast(@min(per_second, std.math.maxInt(u32)));
}

pub fn format_client(
    output: *[client_bytes_max]u8,
    id: *const [20]u8,
    extension_version: []const u8,
) u8 {
    if (extension_version.len != 0) {
        const length = printable_prefix(extension_version, client_bytes_max);
        @memcpy(output[0..length], extension_version[0..length]);
        return @intCast(length);
    }
    const client = peer_id.parse(id);
    var writer: Io.Writer = .fixed(output);
    writer.writeAll(client.name[0..@min(client.name.len, client_bytes_max)]) catch
        return @intCast(writer.buffered().len);
    for (client.version(), 0..) |digit, index| {
        const separator: []const u8 = if (index == 0) " " else ".";
        writer.print("{s}{d}", .{ separator, digit }) catch break;
    }
    return @intCast(writer.buffered().len);
}

fn printable_prefix(text: []const u8, limit: usize) usize {
    var length: usize = 0;
    while (length < @min(text.len, limit)) : (length += 1) {
        if (text[length] < 0x20 or text[length] == 0x7f) break;
    }
    return length;
}

test "peer stats: connect update and disconnect publish snapshots counts and alerts" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(alerts.Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 64, alerts.mask_all);
    var storage: Storage = .{};
    var table: Table = .{ .storage = &storage };
    table.reset(.{ .queue = queue, .handle = 3 });
    const endpoint: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    const lease = try table.connect(io, .{
        .endpoint = endpoint,
        .flags = Flags.outgoing_connection | Flags.utp_socket,
        .source = Source.tracker | Source.dht,
        .now_ms = 1000,
    });
    try table.identify(io, lease, "-qB4650-abcdefghijkl", "");
    try table.update(io, lease, .{
        .flags = Flags.outgoing_connection | Flags.utp_socket | Flags.interesting,
        .uploaded_bytes = 0,
        .downloaded_bytes = 4096,
        .pieces_count = 4,
        .piece_count = 4,
        .now_ms = 3000,
    });
    var output: [peers_max]Info = undefined;
    const peers = table.snapshot(io, 3000, &output);
    try std.testing.expectEqual(@as(usize, 1), peers.len);
    try std.testing.expectEqualStrings("qBittorrent 4.6.5.0", peers[0].client_name());
    try std.testing.expectEqual(@as(u32, 2048), peers[0].download_rate_bytes_s);
    try std.testing.expectEqual(@as(u32, 1_000_000), peers[0].progress_ppm);
    try std.testing.expect(peers[0].flags & Flags.seed != 0);
    try std.testing.expect(!peers[0].incoming());
    const counts = table.counts(io);
    try std.testing.expectEqual(@as(u32, 1), counts.seeds);
    try std.testing.expectEqual(@as(u32, 1), counts.utp);
    const stale = table.snapshot(io, 9000, &output)[0];
    try std.testing.expectEqual(@as(u32, 0), stale.download_rate_bytes_s);
    try std.testing.expectEqual(@as(u32, 1), counts.down_interested);
    try std.testing.expectEqual(@as(u32, 1), counts.up_unchoked);
    for ([_]u32{ Flags.snubbed, Flags.snubbed, 0 }) |extra| try table.update(io, lease, .{
        .flags = Flags.outgoing_connection | Flags.utp_socket | extra,
        .uploaded_bytes = 0,
        .downloaded_bytes = 4096,
        .pieces_count = 4,
        .piece_count = 4,
        .now_ms = 9000,
    });
    table.disconnect(io, lease, error.ConnectionResetByPeer);
    table.disconnect(io, lease, null);
    try std.testing.expectError(error.InvalidPeerLease, table.update(io, lease, .{
        .flags = 0,
        .uploaded_bytes = 0,
        .downloaded_bytes = 0,
        .pieces_count = 0,
        .piece_count = 0,
        .now_ms = 0,
    }));
    var popped: [8]alerts.Alert = undefined;
    const events = queue.pop(io, &popped).alerts;
    var kinds: [8]alerts.Kind = undefined;
    for (events, 0..) |event, index| kinds[index] = event.kind;
    try std.testing.expectEqualSlices(alerts.Kind, &.{
        .peer_connect,      .peer_snubbed, .peer_unsnubbed,
        .peer_disconnected, .peer_error,
    }, kinds[0..events.len]);
    try std.testing.expectEqual(alerts.SocketType.utp, events[0].payload.peer.socket);
    try std.testing.expectEqual(alerts.SocketType.utp, events[1].payload.peer.socket);
    try std.testing.expectEqualStrings("ConnectionResetByPeer", events[3].error_name);
    try std.testing.expectEqualStrings("ConnectionResetByPeer", events[4].error_name);
    try std.testing.expectEqual(@as(u32, 3), events[4].handle);
}

test "peer stats: relayed WebRTC bridges report the remote origin as rtc once" {
    const io = testing_io;
    var storage: Storage = .{};
    var table: Table = .{ .storage = &storage };
    table.reset(.{});
    const bridge: Io.net.IpAddress = .{ .ip4 = .loopback(40001) };
    const remote: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 7 }, .port = 5555 } };
    try std.testing.expect(!table.relay_expected(io, bridge));
    table.expect_relay(io, .{ .loopback = bridge, .remote = remote });
    try std.testing.expect(table.relay_expected(io, bridge));
    _ = try table.connect(io, .{
        .endpoint = bridge,
        .flags = Flags.outgoing_connection,
        .now_ms = 0,
    });
    _ = try table.connect(io, .{
        .endpoint = bridge,
        .flags = Flags.outgoing_connection,
        .now_ms = 0,
    });
    try std.testing.expect(!table.relay_expected(io, bridge));
    const forgotten: Io.net.IpAddress = .{ .ip4 = .loopback(40002) };
    table.expect_relay(io, .{ .loopback = forgotten, .remote = remote });
    table.forget_relay(io, forgotten);
    _ = try table.connect(io, .{ .endpoint = forgotten, .now_ms = 0 });
    var output: [peers_max]Info = undefined;
    const peers = table.snapshot(io, 0, &output);
    try std.testing.expectEqual(@as(usize, 3), peers.len);
    try std.testing.expect(peers[0].endpoint.eql(&remote));
    try std.testing.expectEqual(Connection.rtc, peers[0].connection);
    try std.testing.expect(!peers[0].incoming());
    try std.testing.expect(peers[1].endpoint.eql(&bridge));
    try std.testing.expectEqual(Connection.standard_bittorrent, peers[1].connection);
    try std.testing.expectEqual(Connection.standard_bittorrent, peers[2].connection);
    var compact4: [compact4_bytes * 4]u8 = undefined;
    var compact6: [compact6_bytes]u8 = undefined;
    const known = table.compact(io, &compact4, &compact6);
    try std.testing.expectEqual(@as(usize, compact4_bytes), known.peers.len);
}

test "peer stats: table capacity is bounded and extension version wins over peer id" {
    const io = testing_io;
    var storage: Storage = .{};
    var table: Table = .{ .storage = &storage };
    table.reset(.{});
    var first: ?Lease = null;
    for (0..peers_max) |index| {
        const lease = try table.connect(io, .{
            .endpoint = .{ .ip4 = .loopback(@intCast(1000 + index)) },
            .now_ms = 0,
        });
        if (first == null) first = lease;
    }
    try std.testing.expectError(error.PeerTableFull, table.connect(io, .{
        .endpoint = .{ .ip4 = .loopback(1) },
        .now_ms = 0,
    }));
    table.disconnect(io, first.?, null);
    const reused = try table.connect(io, .{ .endpoint = .{ .ip4 = .loopback(2) }, .now_ms = 0 });
    try std.testing.expectEqual(first.?.index, reused.index);
    const stale_id = "-TR3000-000000000000";
    try std.testing.expectError(error.InvalidPeerLease, table.identify(io, first.?, stale_id, ""));
    try table.identify(io, reused, "-TR3000-000000000000", "libtorrent/2.1.2\x01junk");
    var output: [peers_max]Info = undefined;
    const peers = table.snapshot(io, 0, &output);
    try std.testing.expectEqual(@as(usize, peers_max), peers.len);
    var name: []const u8 = "";
    for (peers) |*peer| if (peer.endpoint.getPort() == 2) {
        name = peer.client_name();
    };
    try std.testing.expectEqualStrings("libtorrent/2.1.2", name);
    try std.testing.expect(peers[0].incoming());
}

test "peer stats: an attached table lists every connection up to its startup capacity" {
    const io = testing_io;
    const external = try std.testing.allocator.alloc(Entry, peers_max * 4);
    defer std.testing.allocator.free(external);
    var storage: Storage = .{};
    var table: Table = .{ .storage = &storage };
    table.attach(external);
    table.reset(.{});
    for (0..external.len) |index| _ = try table.connect(io, .{
        .endpoint = .{ .ip4 = .loopback(@intCast(1000 + index)) },
        .now_ms = 0,
    });
    try std.testing.expectError(error.PeerTableFull, table.connect(io, .{
        .endpoint = .{ .ip4 = .loopback(1) },
        .now_ms = 0,
    }));
    const output = try std.testing.allocator.alloc(Info, external.len);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqual(external.len, table.snapshot(io, 0, output).len);
    try std.testing.expectEqual(external.len, table.counts(io).peers);
    table.reset(.{});
    try std.testing.expectEqual(@as(u32, 0), table.counts(io).peers);
}

test "peer stats: known connectable peers export as bounded compact peers and peers6" {
    const io = testing_io;
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    const storage = try std.testing.allocator.create(Storage);
    defer std.testing.allocator.destroy(storage);
    @import("../io/in_place.zig").assign_defaults(Table, table);
    @import("../io/in_place.zig").assign_defaults(Storage, storage);
    table.bind(storage);
    const first: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 6881 } };
    const second: Io.net.IpAddress = .{ .ip6 = .{ .bytes = @splat(1), .port = 6882 } };
    const lease = try table.connect(io, .{
        .endpoint = first,
        .flags = Flags.outgoing_connection,
        .now_ms = 0,
    });
    table.disconnect(io, lease, null);
    _ = try table.connect(io, .{ .endpoint = .{ .ip4 = .loopback(40000) }, .now_ms = 0 });
    table.remember(io, second);
    table.remember(io, first);
    table.remember(io, .{ .ip4 = .loopback(0) });
    var bytes4: [12]u8 = undefined;
    var bytes6: [36]u8 = undefined;
    const exported = table.compact(io, &bytes4, &bytes6);
    try std.testing.expectEqualSlices(u8, &.{ 10, 0, 0, 1, 0x1a, 0xe1 }, exported.peers);
    try std.testing.expectEqual(@as(usize, 18), exported.peers6.len);
    const port6 = std.mem.readInt(u16, exported.peers6[16..18], .big);
    try std.testing.expectEqual(@as(u16, 6882), port6);
    for (0..known_max + 5) |index| table.remember(io, .{ .ip4 = .{
        .bytes = .{ 192, 0, 2, @intCast(index % 256) },
        .port = @intCast(1000 + index),
    } });
    try std.testing.expectEqual(@as(u16, known_max), table.known_len);
    try std.testing.expectEqual(@as(usize, 12), table.compact(io, &bytes4, &bytes6).peers.len);
}

test "peer stats: the table header stays small and its arrays live in bound storage" {
    try std.testing.expect(@sizeOf(Table) <= 512);
    var storage: Storage = .{};
    var table: Table = .{};
    table.bind(&storage);
    table.reset(.{});
    table.remember(testing_io, .{ .ip4 = .loopback(6881) });
    try std.testing.expectEqual(@as(u16, 1), table.known_len);
    try std.testing.expect(storage.known[0].eql(&.{ .ip4 = .loopback(6881) }));
}
