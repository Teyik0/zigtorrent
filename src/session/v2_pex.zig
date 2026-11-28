const std = @import("std");
const bencode = @import("../bencode.zig");
const extension = @import("../peer/extension.zig");
const pex = @import("../peer/pex.zig");
const wire = @import("../peer/message.zig");

pub const local_id: u8 = 2;
pub const nodes_min = 2048;
pub const interval_ms: i64 = 60000;
pub const ReceiveOptions = struct { private_torrent: bool, now_ms: i64 };
pub const HandshakeOptions = struct {
    listen_port: ?u16 = null,
    private_torrent: bool,
    request_queue_max: ?u16 = null,
};

pub fn handshake(options: HandshakeOptions, output: []u8) !?[]const u8 {
    if (options.private_torrent) return null;
    return try extension.encode_handshake(.{
        .metadata_id = 0,
        .listen_port = options.listen_port,
        .pex_id = local_id,
        .request_queue_max = options.request_queue_max,
    }, output);
}

pub const State = struct {
    remote: extension.State = .{},
    last_pex_ms: ?i64 = null,

    pub fn receive(
        self: *State,
        message: wire.Extended,
        nodes: []bencode.Node,
        options: ReceiveOptions,
    ) !?pex.Message {
        if (options.private_torrent) return error.UnexpectedExtension;
        if (message.id != 0 and message.id != local_id) return null;
        if (nodes.len < nodes_min) return error.BufferTooSmall;
        const scratch = nodes[0..nodes_min];
        const memory = std.mem.sliceAsBytes(scratch);
        const state = std.mem.asBytes(self);
        if (overlaps(memory, state) or overlaps(memory, message.payload) or
            overlaps(state, message.payload)) return error.OverlappingBuffers;
        if (message.id == 0) {
            self.remote.apply(message.payload, scratch) catch return error.PexInvalidHandshake;
            return null;
        }
        if (self.remote.pex_id == 0) return error.PexNotNegotiated;
        try self.check_due(options.now_ms);
        return pex.decode(message.payload, scratch, .{ .initial = self.last_pex_ms == null }) catch
            return error.PexInvalidMessage;
    }

    pub fn commit(self: *State, now_ms: i64) !void {
        try self.check_due(now_ms);
        self.last_pex_ms = now_ms;
    }

    fn check_due(self: *const State, now_ms: i64) !void {
        if (now_ms < 0) return error.PexRateLimited;
        if (self.last_pex_ms) |last| {
            if (last < 0 or now_ms < last or now_ms - last < interval_ms)
                return error.PexRateLimited;
        }
    }
};

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

test "v2 pex: public mapping is directional and private admission is forbidden" {
    var output: [128]u8 = undefined;
    const hello = (try handshake(.{ .private_torrent = false }, &output)).?;
    try std.testing.expectEqualStrings("d1:md11:ut_metadatai0e6:ut_pexi2eee", hello);
    try std.testing.expect((try handshake(.{ .private_torrent = true }, &output)) == null);
    var nodes: [nodes_min]bencode.Node = undefined;
    var state: State = .{};
    const options: ReceiveOptions = .{ .private_torrent = false, .now_ms = 0 };
    const mapping = "d1:md6:ut_pexi7eee";
    const mapped = try state.receive(.{ .id = 0, .payload = mapping }, &nodes, options);
    try std.testing.expect(mapped == null);
    try std.testing.expectEqual(@as(u8, 7), state.remote.pex_id);
    const body = "d5:added6:\x0b\x00\x00\x01\x13\x88e";
    const ignored = try state.receive(.{ .id = 7, .payload = body }, &nodes, options);
    try std.testing.expect(ignored == null);
    const received = (try state.receive(.{ .id = local_id, .payload = body }, &nodes, options)).?;
    try std.testing.expectEqual(@as(usize, 1), received.added_count());
    try std.testing.expectEqual(@as(u16, 5000), (try received.added[0].get(0)).address.getPort());
    try std.testing.expect(state.last_pex_ms == null);
    try state.commit(0);
    try std.testing.expectEqual(@as(?i64, 0), state.last_pex_ms);
    const private = ReceiveOptions{ .private_torrent = true, .now_ms = 60000 };
    try std.testing.expectError(
        error.UnexpectedExtension,
        state.receive(.{ .id = 0, .payload = mapping }, &nodes, private),
    );
}

fn public_options(now_ms: i64) ReceiveOptions {
    return .{ .private_torrent = false, .now_ms = now_ms };
}

fn negotiate(state: *State, nodes: []bencode.Node) !void {
    _ = try state.receive(.{ .id = 0, .payload = "d1:md6:ut_pexi7eee" }, nodes, public_options(0));
}

test "v2 pex: remapping disabling and collisions preserve directional state and timer" {
    var nodes: [nodes_min]bencode.Node = undefined;
    var state: State = .{};
    try negotiate(&state, &nodes);
    try state.commit(0);
    const before = state;
    const duplicate = "d1:md11:ut_metadatai7e6:ut_pexi7eee";
    try std.testing.expectError(
        error.PexInvalidHandshake,
        state.receive(.{ .id = 0, .payload = duplicate }, &nodes, public_options(1)),
    );
    try std.testing.expectEqualDeep(before, state);
    _ = try state.receive(.{ .id = 0, .payload = "d1:md6:ut_pexi0eee" }, &nodes, public_options(1));
    try std.testing.expectEqual(@as(u8, 0), state.remote.pex_id);
    const body = wire.Extended{ .id = local_id, .payload = "d5:added0:e" };
    try std.testing.expectError(
        error.PexNotNegotiated,
        state.receive(body, &nodes, public_options(1)),
    );
    _ = try state.receive(.{ .id = 0, .payload = "d1:md6:ut_pexi9eee" }, &nodes, public_options(1));
    try std.testing.expectEqual(@as(u8, 9), state.remote.pex_id);
    try std.testing.expectError(
        error.PexRateLimited,
        state.receive(body, &nodes, public_options(interval_ms - 1)),
    );
    try std.testing.expect((try state.receive(body, &nodes, public_options(interval_ms))) != null);
    try state.commit(interval_ms);
    try std.testing.expectError(error.PexRateLimited, state.commit(interval_ms));
    try std.testing.expectError(error.PexRateLimited, state.commit(-1));
    try std.testing.expectError(error.PexRateLimited, state.commit(0));
    try state.commit(std.math.maxInt(i64));
    try std.testing.expectError(error.PexRateLimited, state.commit(0));
}

fn contacts_payload(count: usize, output: []u8) ![]const u8 {
    if (count > 65) return error.TooManyPexPeers;
    var writer: std.Io.Writer = .fixed(output);
    try writer.print("d5:added{d}:", .{count * 6});
    for (0..count) |index| {
        try writer.writeAll(&.{ 11, 0, 0, @as(u8, @intCast(index + 1)), 19, 136 });
    }
    try writer.writeByte('e');
    return writer.buffered();
}

test "v2 pex: initial and subsequent contact caps enforce the full minute boundary" {
    var nodes: [nodes_min]bencode.Node = undefined;
    var state: State = .{};
    try negotiate(&state, &nodes);
    var bytes: [512]u8 = undefined;
    const excessive = try contacts_payload(65, &bytes);
    var incoming = wire.Extended{ .id = local_id, .payload = excessive };
    try std.testing.expectError(
        error.PexInvalidMessage,
        state.receive(incoming, &nodes, public_options(0)),
    );
    try std.testing.expect(state.last_pex_ms == null);
    const initial = try contacts_payload(64, &bytes);
    incoming.payload = initial;
    const accepted = (try state.receive(incoming, &nodes, public_options(0))).?;
    try std.testing.expectEqual(@as(usize, 64), accepted.added_count());
    try state.commit(0);
    const later = try contacts_payload(51, &bytes);
    incoming.payload = later;
    try std.testing.expectError(
        error.PexInvalidMessage,
        state.receive(incoming, &nodes, public_options(interval_ms)),
    );
    try std.testing.expectEqual(@as(?i64, 0), state.last_pex_ms);
    const maximum = try contacts_payload(50, &bytes);
    incoming.payload = maximum;
    const received = (try state.receive(incoming, &nodes, public_options(interval_ms))).?;
    try std.testing.expectEqual(@as(usize, 50), received.added_count());
    try state.commit(interval_ms);
}

test "v2 pex: rejected pool admission cannot consume its minute or partially add peers" {
    const candidates = @import("peer_candidates.zig");
    var pool = try candidates.Pool.init(&.{.{ .ip4 = .loopback(5000) }}, 0);
    const source = pool.next().?;
    var state: State = .{};
    var nodes: [nodes_min]bencode.Node = undefined;
    try negotiate(&state, &nodes);
    var bytes: [512]u8 = undefined;
    const quota = candidates.source_peers_max;
    var incoming = wire.Extended{
        .id = local_id,
        .payload = try contacts_payload(quota + 1, &bytes),
    };
    const excessive = (try state.receive(incoming, &nodes, public_options(0))).?;
    const before = pool;
    try std.testing.expectError(
        error.PexSourceCapacityExceeded,
        pool.apply(source.index, excessive),
    );
    try std.testing.expectEqualDeep(before, pool);
    try std.testing.expect(state.last_pex_ms == null);
    incoming.payload = try contacts_payload(quota, &bytes);
    const accepted = (try state.receive(incoming, &nodes, public_options(0))).?;
    try std.testing.expect(try pool.apply(source.index, accepted));
    try state.commit(0);
    try std.testing.expectEqual(@as(u8, quota + 1), pool.len);
    try std.testing.expectEqual(@as(u8, quota), pool.records[source.index].source_count);
}

test "v2 pex: source ownership local address guard and flags remain enforced by the pool" {
    const candidates = @import("peer_candidates.zig");
    const initial: [2]std.Io.net.IpAddress = .{
        .{ .ip4 = .{ .bytes = .{ 8, 8, 8, 8 }, .port = 5000 } },
        .{ .ip4 = .{ .bytes = .{ 9, 9, 9, 9 }, .port = 5000 } },
    };
    var pool = try candidates.Pool.init(&initial, 0);
    const first = pool.next().?;
    const second = pool.next().?;
    var state: State = .{};
    var nodes: [nodes_min]bencode.Node = undefined;
    try negotiate(&state, &nodes);
    var bytes: [256]u8 = undefined;
    const local = pex.Peer{ .address = .{ .ip4 = .loopback(5001) }, .flags = 4 };
    var incoming = wire.Extended{
        .id = local_id,
        .payload = try pex.encode(.{ .added = &.{local} }, &bytes),
    };
    const rejected = (try state.receive(incoming, &nodes, public_options(0))).?;
    const before = pool;
    try std.testing.expectError(error.PexForbiddenAddress, pool.apply(first.index, rejected));
    try std.testing.expectEqualDeep(before, pool);
    try std.testing.expect(state.last_pex_ms == null);
    const peer = pex.Peer{ .address = .{ .ip4 = .{
        .bytes = .{ 11, 1, 2, 3 },
        .port = 5001,
    } }, .flags = 0x14 };
    incoming.payload = try pex.encode(.{ .added = &.{peer} }, &bytes);
    const accepted = (try state.receive(incoming, &nodes, public_options(0))).?;
    try std.testing.expectEqual(@as(u8, 0x14), (try accepted.added[0].get(0)).flags);
    try std.testing.expect(try pool.apply(first.index, accepted));
    try state.commit(0);
    const drop = try pex.encode(.{ .dropped = &.{peer} }, &bytes);
    const dropped = try pex.decode(drop, &nodes, .{});
    _ = try pool.apply(second.index, dropped);
    try std.testing.expectEqual(candidates.Status.queued, pool.records[2].status);
    _ = try pool.apply(first.index, dropped);
    try std.testing.expectEqual(candidates.Status.dropped, pool.records[2].status);
    pool.finish(first.index);
    try std.testing.expectError(error.InvalidPeerIndex, pool.apply(first.index, .{}));
}

test "v2 pex: full candidate capacity is atomic and retained source identity never recycles" {
    const candidates = @import("peer_candidates.zig");
    const quota = candidates.source_peers_max;
    const sources = candidates.pex_peers_max / quota;
    var initial: [candidates.peers_max - candidates.pex_peers_max]std.Io.net.IpAddress = undefined;
    for (&initial, 0..) |*address, index| address.* = .{ .ip4 = .{
        .bytes = .{ 9, 0, 0, @intCast(index + 1) },
        .port = 5000,
    } };
    var pool = try candidates.Pool.init(&initial, 0);
    var nodes: [nodes_min]bencode.Node = undefined;
    var bytes: [1024]u8 = undefined;
    for (0..sources) |source_index| {
        const source = pool.next().?;
        var peers: [quota]pex.Peer = undefined;
        for (&peers, 0..) |*peer, index| peer.* = .{ .address = .{ .ip4 = .{
            .bytes = .{ 11, 0, @intCast(source_index + 1), @intCast(index + 1) },
            .port = 5000,
        } }, .flags = 4 };
        var state: State = .{};
        try negotiate(&state, &nodes);
        const incoming = wire.Extended{
            .id = local_id,
            .payload = try pex.encode(.{ .added = &peers }, &bytes),
        };
        const message = (try state.receive(incoming, &nodes, public_options(0))).?;
        try std.testing.expect(try pool.apply(source.index, message));
        try state.commit(0);
    }
    try std.testing.expectEqual(@as(u8, candidates.peers_max), pool.len);
    try std.testing.expectEqual(@as(u8, candidates.pex_peers_max), pool.pex_len);
    const source = pool.next().?;
    var state: State = .{};
    try negotiate(&state, &nodes);
    const incoming = wire.Extended{ .id = local_id, .payload = try contacts_payload(1, &bytes) };
    const message = (try state.receive(incoming, &nodes, public_options(0))).?;
    const before = pool;
    try std.testing.expectError(error.TooManyPexPeers, pool.apply(source.index, message));
    try std.testing.expectEqualDeep(before, pool);
    try std.testing.expect(state.last_pex_ms == null);
}

test "v2 pex: hostile and truncated messages leave negotiation and timer unchanged" {
    var nodes: [nodes_min]bencode.Node = undefined;
    var state: State = .{};
    try negotiate(&state, &nodes);
    const before = state;
    const valid = "d5:added6:\x0b\x00\x00\x01\x13\x88e";
    for (0..valid.len) |length| {
        const incoming = wire.Extended{ .id = local_id, .payload = valid[0..length] };
        try std.testing.expectError(
            error.PexInvalidMessage,
            state.receive(incoming, &nodes, public_options(0)),
        );
        try std.testing.expectEqualDeep(before, state);
    }
    const contact = "\x0b\x00\x00\x01\x13\x88";
    const invalid = [_][]const u8{
        "de",
        "d5:added1:xe",
        "d5:added0:7:added.f1:xe",
        "d5:added12:" ++ contact ++ contact ++ "e",
        "d5:added6:" ++ contact ++ "7:dropped6:" ++ contact ++ "e",
    };
    for (invalid) |payload| {
        try std.testing.expectError(
            error.PexInvalidMessage,
            state.receive(.{ .id = local_id, .payload = payload }, &nodes, public_options(0)),
        );
        try std.testing.expectEqualDeep(before, state);
    }
    var oversized: [pex.payload_bytes_max + 1]u8 = @splat('a');
    try std.testing.expectError(
        error.PexInvalidMessage,
        state.receive(.{ .id = local_id, .payload = &oversized }, &nodes, public_options(0)),
    );
    var deep: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&deep);
    try writer.writeAll("d1:ml");
    try writer.splatByteAll('l', bencode.depth_max);
    try writer.splatByteAll('e', bencode.depth_max + 2);
    try std.testing.expectError(
        error.PexInvalidHandshake,
        state.receive(.{ .id = 0, .payload = writer.buffered() }, &nodes, public_options(0)),
    );
    try std.testing.expectEqualDeep(before, state);
}

test "v2 pex: caller node capacity and aliases fail before any state or input mutation" {
    var nodes: [nodes_min]bencode.Node = undefined;
    var state: State = .{};
    const incoming = wire.Extended{ .id = 0, .payload = "d1:md6:ut_pexi7eee" };
    const before = state;
    try std.testing.expectError(
        error.BufferTooSmall,
        state.receive(incoming, nodes[0 .. nodes_min - 1], public_options(0)),
    );
    try std.testing.expectEqualDeep(before, state);
    const aliased_input = std.mem.sliceAsBytes(&nodes)[0..incoming.payload.len];
    @memcpy(aliased_input, incoming.payload);
    try std.testing.expectError(
        error.OverlappingBuffers,
        state.receive(.{ .id = 0, .payload = aliased_input }, &nodes, public_options(0)),
    );
    try std.testing.expectEqualSlices(u8, incoming.payload, aliased_input);
    try std.testing.expectEqualDeep(before, state);
    const state_bytes = std.mem.asBytes(&state);
    try std.testing.expectError(
        error.OverlappingBuffers,
        state.receive(.{ .id = 0, .payload = state_bytes }, &nodes, public_options(0)),
    );
    try std.testing.expectEqualDeep(before, state);
    const shared_state: *State = @ptrCast(@alignCast(&nodes));
    shared_state.* = .{};
    try std.testing.expectError(
        error.OverlappingBuffers,
        shared_state.receive(incoming, &nodes, public_options(0)),
    );
    try std.testing.expectEqualDeep(State{}, shared_state.*);
}

fn expect_borrowed(source: []const u8, bytes: []const u8) !void {
    if (bytes.len == 0) return;
    const base = @intFromPtr(source.ptr);
    const first = @intFromPtr(bytes.ptr);
    try std.testing.expect(first >= base);
    const start = first - base;
    try std.testing.expect(start <= source.len and bytes.len <= source.len - start);
}

fn fuzz_receive(_: void, smith: *std.testing.Smith) !void {
    const candidates = @import("peer_candidates.zig");
    var bytes: [pex.payload_bytes_max + 1]u8 = undefined;
    var source: []const u8 = bytes[0..smith.slice(&bytes)];
    var id: u8 = switch (smith.index(4)) {
        0 => 0,
        1 => local_id,
        2 => 7,
        else => 255,
    };
    var expected: ?usize = null;
    if (smith.value(bool)) {
        expected = smith.index(18);
        source = try contacts_payload(expected.?, &bytes);
        id = local_id;
    }
    var state: State = .{ .remote = .{ .pex_id = 7 } };
    if (smith.value(bool)) state.last_pex_ms = 0;
    const now_ms: i64 = @intCast(smith.index(120001));
    const before = state;
    var nodes: [nodes_min]bencode.Node = undefined;
    const incoming = wire.Extended{ .id = id, .payload = source };
    const result = state.receive(incoming, &nodes, public_options(now_ms)) catch {
        try std.testing.expectEqualDeep(before, state);
        return;
    };
    try std.testing.expectEqual(before.last_pex_ms, state.last_pex_ms);
    const message = result orelse return;
    if (expected) |count| try std.testing.expectEqual(count, message.added_count());
    for (message.added ++ message.dropped) |contacts| {
        try expect_borrowed(source, contacts.bytes);
        try expect_borrowed(source, contacts.flags);
        try std.testing.expect(contacts.count() <= pex.peers_max);
    }
    var pool = try candidates.Pool.init(&.{.{ .ip4 = .loopback(5000) }}, 0);
    const owner = pool.next().?;
    const pool_before = pool;
    _ = pool.apply(owner.index, message) catch {
        try std.testing.expectEqualDeep(pool_before, pool);
        try std.testing.expectEqual(before.last_pex_ms, state.last_pex_ms);
        return;
    };
    try state.commit(now_ms);
    try std.testing.expectEqual(@as(?i64, now_ms), state.last_pex_ms);
    try std.testing.expect(pool.len <= candidates.peers_max);
    try std.testing.expect(pool.pex_len <= candidates.pex_peers_max);
    try std.testing.expect(pool.records[owner.index].source_count <= candidates.source_peers_max);
}

test "v2 pex: bounded fuzz preserves borrowed payloads and transactional pool admission" {
    try std.testing.fuzz({}, fuzz_receive, .{});
}

test "v2 pex: a published fifty peer ut_pex message is parsed and admitted from one source" {
    const candidates = @import("peer_candidates.zig");
    const publish = @import("../peer/pex_publish.zig");
    var snapshot: publish.Snapshot = .{};
    for (0..publish.changes_max) |index| snapshot.entries[index] = .{ .address = .{ .ip4 = .{
        .bytes = .{ 11, 0, @intCast(index / 200), @intCast(index % 200 + 1) },
        .port = 5000,
    } } };
    var bytes: [publish.payload_bytes_max]u8 = undefined;
    const prepared = (try (publish.State{}).prepare(snapshot, 0, &bytes)).?;
    var pool = try candidates.Pool.init(&.{.{ .ip4 = .loopback(5000) }}, 0);
    const source = pool.next().?;
    var state: State = .{};
    var nodes: [nodes_min]bencode.Node = undefined;
    try negotiate(&state, &nodes);
    const incoming = wire.Extended{ .id = local_id, .payload = prepared.payload };
    const message = (try state.receive(incoming, &nodes, public_options(0))).?;
    try std.testing.expectEqual(@as(usize, publish.changes_max), message.added_count());
    try std.testing.expect(try pool.apply(source.index, message));
    try state.commit(0);
    try std.testing.expectEqual(@as(u8, publish.changes_max), pool.pex_len);
    try std.testing.expectError(
        error.PexRateLimited,
        state.receive(incoming, &nodes, public_options(interval_ms - 1)),
    );
}
