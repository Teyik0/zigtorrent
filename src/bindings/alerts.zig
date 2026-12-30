const std = @import("std");
const Io = std.Io;
const errors = @import("errors.zig");
const engine_module = @import("../session/engine.zig");
const alerts = engine_module.alerts;
const peer_stats = engine_module.peer_stats;

pub const header_bytes = 40;
pub const operation_pop_alerts = 85;
pub const operation_peer_info = 86;
pub const operation_torrent_status = 87;
pub const operation_session_stats = 88;
pub const operation_queue = 89;
pub const operation_post_alerts = 117;
pub const operation_first = operation_pop_alerts;
pub const operation_last = operation_queue;
pub const alert_header_bytes = 32;
pub const alert_record_bytes = 80;
pub const peer_header_bytes = 16;
pub const peer_record_bytes = 128;
pub const status_bytes = 168;
pub const stats_header_bytes = 16;
pub const stats_counters_count = @typeInfo(engine_module.SessionStats).@"struct".field_names.len;
pub const stats_bytes = stats_header_bytes + stats_counters_count * 8;
pub const queue_bytes = 24;
pub const post_bytes = 16;
pub const text_bytes_max = engine_module.tracker_status.url_bytes_max +
    engine_module.tracker_status.message_bytes_max;
pub const output_bytes_max = @max(
    alert_header_bytes + alerts.pop_max * (alert_record_bytes + text_bytes_max),
    peer_header_bytes + peer_stats.peers_capacity_max * peer_record_bytes,
);

pub const PostKind = enum(u32) { torrent_updates = 1, session_stats = 2, dht_stats = 3 };

pub fn is_operation(operation: u32) bool {
    if (operation == operation_post_alerts) return true;
    return operation >= operation_first and operation <= operation_last;
}

pub const Command = union(enum) {
    pop_alerts: u32,
    post_alerts: PostKind,
    peer_info,
    torrent_status,
    session_stats,
    queue: engine_module.QueueCommand,
};

pub const Request = struct {
    operation: u32,
    handle: u32,
    session: u32,
    command: Command,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len != header_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (!is_operation(operation)) return error.InvalidEngineOperation;
    const handle = read_u32(bytes, 8);
    const handled = operation == operation_peer_info or operation == operation_torrent_status or
        operation == operation_queue;
    if (handled != (handle != 0)) return error.InvalidEngineRequest;
    for ([_]usize{ 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    return .{
        .operation = operation,
        .handle = handle,
        .session = read_u32(bytes, 36),
        .command = try decode_command(operation, read_u32(bytes, 12), read_u32(bytes, 16)),
    };
}

fn decode_command(operation: u32, first: u32, second: u32) !Command {
    if (operation != operation_queue and second != 0) return error.InvalidEngineRequest;
    return switch (operation) {
        operation_pop_alerts => if (first > alerts.pop_max)
            error.InvalidEngineRequest
        else
            .{ .pop_alerts = if (first == 0) alerts.pop_max else first },
        operation_peer_info => if (first != 0) error.InvalidEngineRequest else .peer_info,
        operation_torrent_status => if (first != 0)
            error.InvalidEngineRequest
        else
            .torrent_status,
        operation_session_stats => if (first != 0)
            error.InvalidEngineRequest
        else
            .session_stats,
        operation_queue => .{ .queue = try decode_queue(first, second) },
        operation_post_alerts => .{ .post_alerts = switch (first) {
            1...3 => @fromBackingInt(first),
            else => return error.InvalidEngineRequest,
        } },
        else => error.InvalidEngineOperation,
    };
}

fn decode_queue(action: u32, value: u32) !engine_module.QueueCommand {
    return switch (action) {
        0 => if (value != 0) error.InvalidEngineRequest else .status,
        1 => if (value > 1) error.InvalidEngineRequest else .{ .set_auto_managed = value == 1 },
        2 => if (value > 3)
            error.InvalidEngineRequest
        else
            .{ .move = @fromBackingInt(@as(u2, @intCast(value))) },
        else => error.InvalidEngineRequest,
    };
}

pub const TextLookup = struct {
    engine: *engine_module.Engine,

    fn text(self: TextLookup, alert: alerts.Alert, output: []u8) ?engine_module.TrackerText {
        const index = switch (alert.payload) {
            .tracker => |value| value.tracker_index,
            .scrape => |value| value.tracker_index,
            else => return null,
        };
        switch (alert.kind) {
            .tracker_reply,
            .tracker_error,
            .tracker_warning,
            .tracker_announce,
            .trackerid,
            .scrape_reply,
            .scrape_failed,
            => {},
            else => return null,
        }
        const url_max = engine_module.tracker_status.url_bytes_max;
        return self.engine.tracker_text(alert.handle, index, output[0..url_max], output[url_max..]);
    }

    fn attach(
        self: TextLookup,
        alert: alerts.Alert,
        record: []u8,
        output: []u8,
        offset: usize,
    ) usize {
        if (alert.kind == .session_stats)
            return self.attach_counters(alert, record, output, offset);
        var scratch: [text_bytes_max]u8 = undefined;
        const found = self.text(alert, &scratch) orelse return 0;
        write_u32(record, 36, @intCast(offset));
        write_u32(record, 40, @intCast(found.url.len));
        write_u32(record, 44, @intCast(found.message.len));
        record[1] = 1;
        @memcpy(output[0..found.url.len], found.url);
        @memcpy(output[found.url.len..][0..found.message.len], found.message);
        return found.url.len + found.message.len;
    }

    fn attach_counters(
        self: TextLookup,
        alert: alerts.Alert,
        record: []u8,
        output: []u8,
        offset: usize,
    ) usize {
        const reference = switch (alert.payload) {
            .counters => |value| value,
            else => return 0,
        };
        var values: [alerts.counters_max]u64 = undefined;
        const found = self.engine.alert_counters(reference, &values) orelse return 0;
        return write_counters(record, output, offset, found);
    }
};

fn write_counters(record: []u8, output: []u8, offset: usize, values: []const u64) usize {
    std.debug.assert(values.len * 8 <= text_bytes_max);
    write_u32(record, 36, @intCast(offset));
    write_u32(record, 40, @intCast(values.len * 8));
    record[1] = 2;
    for (values, 0..) |value, index| write_u64(output, index * 8, value);
    return values.len * 8;
}

pub fn encode_alerts(
    output: []u8,
    session: u32,
    result: alerts.PopResult,
    lookup: ?TextLookup,
) []const u8 {
    const length = alert_header_bytes + result.alerts.len * alert_record_bytes;
    std.debug.assert(output.len >= alert_header_bytes + result.alerts.len *
        (alert_record_bytes + text_bytes_max));
    @memset(output[0..length], 0);
    @memcpy(output[0..4], "ZTA1");
    write_u32(output, 4, session);
    write_u32(output, 8, @intCast(result.alerts.len));
    write_u32(output, 12, result.pending);
    write_u64(output, 16, result.dropped_total);
    var tail: usize = 0;
    for (result.alerts, 0..) |alert, index| {
        const start = alert_header_bytes + index * alert_record_bytes;
        const record = output[start..][0..alert_record_bytes];
        encode_alert(record, alert);
        const resolver = lookup orelse continue;
        tail += resolver.attach(alert, record, output[length + tail ..], tail);
    }
    write_u32(output, 24, @intCast(tail));
    return output[0 .. length + tail];
}

fn error_code(name: []const u8) u32 {
    if (name.len == 0) return 0;
    return @backingInt(errors.from_name(name)) + 1;
}

fn encode_alert(record: []u8, alert: alerts.Alert) void {
    record[0] = @backingInt(alert.kind);
    write_u32(record, 4, alert.handle);
    std.mem.writeInt(i64, record[8..16], alert.timestamp_ms, .little);
    write_u32(record, 16, error_code(alert.error_name));
    switch (alert.payload) {
        .none => {},
        .piece, .nodes => |value| write_u32(record, 20, value),
        .file => |value| {
            record[1] = 1;
            write_u32(record, 20, value);
        },
        .state => |value| {
            fields(record, @backingInt(value.previous), @backingInt(value.current), 0);
        },
        .tracker => |value| {
            fields(record, value.num_peers, value.announces, value.failures);
            write_u32(record, 32, value.tracker_index);
            record[2] = value.event;
            write_u32(record, 48, value.seeds);
            write_u32(record, 52, value.leechers);
            write_u32(record, 56, value.interval_s);
        },
        .scrape => |value| {
            fields(record, value.complete, value.incomplete, value.downloaded);
            write_u32(record, 32, value.tracker_index);
        },
        .peer => |value| {
            fields(record, @backingInt(value.socket), @intFromBool(value.incoming), 0);
            endpoint(record[48..68], value.endpoint);
        },
        .blocked => |value| {
            fields(record, @backingInt(value.reason), value.count, 0);
            if (value.endpoint) |address| endpoint(record[48..68], address);
        },
        .resume_data => |value| write_u64(record, 32, value.length_bytes),
        .piece_read => |value| {
            write_u32(record, 20, value.piece);
            write_u64(record, 32, value.length_bytes);
        },
        .portmap => |value| fields(record, value.protocol, value.external_port, @backingInt(
            value.transport,
        )),
        .external_ip => |address| endpoint(record[48..68], address),
        .listen => |value| {
            write_u32(record, 20, @backingInt(value.socket));
            if (value.endpoint) |address| endpoint(record[48..68], address);
        },
        .performance => |value| write_u32(record, 20, @backingInt(value)),
        .stats => |value| {
            write_u32(record, 20, value.interval_ms);
            write_u64(record, 32, value.uploaded_bytes);
            write_u64(record, 40, value.downloaded_bytes);
        },
        .dropped => |value| {
            write_u64(record, 32, value.count);
            write_u64(record, 40, @truncate(value.kinds));
            write_u64(record, 48, @truncate(value.kinds >> 64));
        },
        .block => |value| {
            fields(record, value.piece, value.block, 0);
            if (value.endpoint) |address| endpoint(record[48..68], address);
        },
        .dht_item => |value| {
            fields(record, value.value_bytes, value.acknowledged, 0);
            std.mem.writeInt(i64, record[32..40], value.seq, .little);
        },
        .status => |value| encode_status_update(record, value),
        .counters => |value| fields(record, value.sequence, value.count, 0),
        .dht => |value| encode_dht_stats(record, value),
        .proxy => |value| fields(
            record,
            @backingInt(value.source),
            @backingInt(value.state),
            value.retries,
        ),
    }
}

fn encode_status_update(record: []u8, value: alerts.StatusUpdate) void {
    fields(record, @backingInt(value.state), value.flags, value.progress_ppm);
    write_u32(record, 32, value.download_rate_bytes_s);
    write_u32(record, 36, value.upload_rate_bytes_s);
    write_u32(record, 40, value.num_peers);
    write_u32(record, 44, value.num_seeds);
    write_u32(record, 48, @bitCast(value.queue_position));
    write_u64(record, 56, value.total_download_bytes);
    write_u64(record, 64, value.total_upload_bytes);
    write_u64(record, 72, value.total_wanted_done_bytes);
}

fn encode_dht_stats(record: []u8, value: alerts.DhtStats) void {
    fields(record, value.nodes_ip4, value.nodes_ip6, value.searches_active);
    write_u32(record, 32, value.torrents);
    write_u64(record, 40, value.messages_in);
    write_u64(record, 48, value.messages_out);
    write_u64(record, 56, value.bytes_in);
    write_u64(record, 64, value.bytes_out);
}

pub fn encode_post(output: []u8, session: u32, kind: PostKind, posted: u32) []const u8 {
    const bytes = output[0..post_bytes];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTK1");
    write_u32(bytes, 4, session);
    write_u32(bytes, 8, @backingInt(kind));
    write_u32(bytes, 12, posted);
    return bytes;
}

fn fields(record: []u8, first: u32, second: u32, third: u32) void {
    write_u32(record, 20, first);
    write_u32(record, 24, second);
    write_u32(record, 28, third);
}

fn endpoint(bytes: []u8, address: Io.net.IpAddress) void {
    switch (address) {
        .ip4 => |ip4| {
            bytes[0] = 4;
            @memcpy(bytes[4..8], &ip4.bytes);
        },
        .ip6 => |ip6| {
            bytes[0] = 6;
            @memcpy(bytes[4..20], &ip6.bytes);
        },
    }
    std.mem.writeInt(u16, bytes[2..4], address.getPort(), .little);
}

pub fn encode_peers(
    output: []u8,
    session: u32,
    handle: u32,
    peers: []const peer_stats.Info,
) []const u8 {
    const length = peer_header_bytes + peers.len * peer_record_bytes;
    std.debug.assert(output.len >= length);
    @memset(output[0..length], 0);
    @memcpy(output[0..4], "ZTP1");
    write_u32(output, 4, session);
    write_u32(output, 8, handle);
    write_u32(output, 12, @intCast(peers.len));
    for (peers, 0..) |*peer, index| {
        const start = peer_header_bytes + index * peer_record_bytes;
        const record = output[start..][0..peer_record_bytes];
        endpoint(record[0..20], peer.endpoint);
        record[1] = peer.source;
        record[20] = @backingInt(peer.connection);
        record[21] = peer.client_len;
        @memcpy(record[24..44], &peer.peer_id);
        write_u32(record, 44, peer.flags);
        write_u32(record, 48, peer.upload_rate_bytes_s);
        write_u32(record, 52, peer.download_rate_bytes_s);
        write_u32(record, 56, peer.pieces_count);
        write_u32(record, 60, peer.progress_ppm);
        write_u64(record, 64, peer.uploaded_bytes);
        write_u64(record, 72, peer.downloaded_bytes);
        std.mem.writeInt(i64, record[80..88], peer.connected_ms, .little);
        @memcpy(record[88..][0..peer.client_len], peer.client_name());
    }
    return output[0..length];
}

pub fn encode_status(
    output: []u8,
    session: u32,
    status: engine_module.TorrentStatus,
) []const u8 {
    const bytes = output[0..status_bytes];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTT1");
    write_u32(bytes, 4, session);
    write_u32(bytes, 8, status.handle);
    write_u32(bytes, 12, @backingInt(status.state));
    const flags = [_]bool{
        status.paused,  status.auto_managed, status.finished,
        status.seeding, status.has_metadata, status.seed_limit_reached,
    };
    var mask: u32 = 0;
    for (flags, 0..) |flag, index| mask |= @as(u32, @intFromBool(flag)) << @intCast(index);
    write_u32(bytes, 16, mask);
    write_u32(bytes, 20, error_code(status.error_name));
    const words = [_]u32{
        status.progress_ppm,
        status.piece_count,
        status.pieces_verified,
        status.download_rate_bytes_s,
        status.upload_rate_bytes_s,
        status.num_peers,
        status.num_seeds,
        @bitCast(status.num_complete),
        @bitCast(status.num_incomplete),
        @bitCast(status.distributed_full_copies),
        status.distributed_fraction_ppm,
        @bitCast(status.next_announce_s),
        @bitCast(status.queue_position),
        status.pieces_checked,
    };
    for (words, 0..) |word, index| write_u32(bytes, 24 + index * 4, word);
    const wide = [_]u64{
        status.total_wanted_bytes,         status.total_wanted_done_bytes,
        status.total_download_bytes,       status.total_upload_bytes,
        status.all_time_download_bytes,    status.all_time_upload_bytes,
        status.ratio_ppm,                  @bitCast(status.active_time_s),
        @bitCast(status.seeding_time_s),   @bitCast(status.added_time_s),
        @bitCast(status.completed_time_s),
    };
    for (wide, 0..) |word, index| write_u64(bytes, 80 + index * 8, word);
    return bytes;
}

pub fn encode_stats(output: []u8, session: u32, stats: engine_module.SessionStats) []const u8 {
    const bytes = output[0..stats_bytes];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTC1");
    write_u32(bytes, 4, session);
    write_u32(bytes, 8, stats_counters_count);
    inline for (@typeInfo(engine_module.SessionStats).@"struct".field_names, 0..) |name, index|
        write_u64(bytes, stats_header_bytes + index * 8, @field(stats, name));
    return bytes;
}

pub fn encode_queue(output: []u8, session: u32, status: engine_module.QueueStatus) []const u8 {
    const bytes = output[0..queue_bytes];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTQ1");
    write_u32(bytes, 4, session);
    write_u32(bytes, 8, status.handle);
    write_u32(bytes, 12, @intFromBool(status.auto_managed));
    write_u32(bytes, 16, @bitCast(status.queue_position));
    write_u32(bytes, 20, @intFromBool(status.seed_limit_reached));
    return bytes;
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn write_u64(bytes: []u8, offset: usize, value: u64) void {
    std.mem.writeInt(u64, bytes[offset..][0..8], value, .little);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn request(operation: u32, handle: u32, first: u32, second: u32) [header_bytes]u8 {
    var bytes: [header_bytes]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, operation);
    write_u32(&bytes, 8, handle);
    write_u32(&bytes, 12, first);
    write_u32(&bytes, 16, second);
    write_u32(&bytes, 36, 7);
    return bytes;
}

test "alert ABI: requests validate handles counts queue actions and reserved fields" {
    const pop = try decode(&request(operation_pop_alerts, 0, 0, 0));
    try std.testing.expectEqual(@as(u32, alerts.pop_max), pop.command.pop_alerts);
    try std.testing.expectEqual(@as(u32, 7), pop.session);
    const bounded = try decode(&request(85, 0, 3, 0));
    try std.testing.expectEqual(@as(u32, 3), bounded.command.pop_alerts);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&request(85, 0, 257, 0)));
    try std.testing.expectError(error.InvalidEngineRequest, decode(&request(85, 1, 0, 0)));
    try std.testing.expectError(error.InvalidEngineRequest, decode(&request(86, 0, 0, 0)));
    try std.testing.expectError(error.InvalidEngineRequest, decode(&request(88, 0, 1, 0)));
    const moved = try decode(&request(operation_queue, 4, 2, 2));
    try std.testing.expectEqual(engine_module.torrent_queue.Move.top, moved.command.queue.move);
    const managed = try decode(&request(operation_queue, 4, 1, 1));
    try std.testing.expect(managed.command.queue.set_auto_managed);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&request(89, 4, 2, 4)));
    try std.testing.expectError(error.InvalidEngineRequest, decode(&request(89, 4, 3, 0)));
    try std.testing.expectError(error.InvalidEngineOperation, decode(&request(90, 0, 0, 0)));
    const posted = try decode(&request(operation_post_alerts, 0, 2, 0));
    try std.testing.expectEqual(PostKind.session_stats, posted.command.post_alerts);
    for ([_]u32{ 0, 4 }) |kind| try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(&request(operation_post_alerts, 0, kind, 0)),
    );
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(&request(operation_post_alerts, 3, 1, 0)),
    );
    var reserved = request(88, 0, 0, 0);
    write_u32(&reserved, 24, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&reserved));
    try std.testing.expectError(error.InvalidEngineRequest, decode(reserved[0..39]));
}

test "alert ABI: records carry kind handle error payload and endpoint" {
    var output: [alert_header_bytes + 2 * (alert_record_bytes + text_bytes_max)]u8 = undefined;
    const records = [_]alerts.Alert{
        .{
            .kind = .peer_disconnected,
            .handle = 9,
            .timestamp_ms = 1234,
            .error_name = "ConnectionResetByPeer",
            .payload = .{ .peer = .{ .endpoint = .{ .ip4 = .loopback(6881) }, .socket = .utp } },
        },
        .{ .kind = .stats, .payload = .{ .stats = .{
            .interval_ms = 1000,
            .uploaded_bytes = 5,
            .downloaded_bytes = 1 << 40,
        } } },
    };
    const batch: alerts.PopResult = .{ .alerts = &records, .pending = 1, .dropped_total = 2 };
    const bytes = encode_alerts(&output, 3, batch, null);
    try std.testing.expectEqualStrings("ZTA1", bytes[0..4]);
    try std.testing.expectEqual(@as(u32, 2), read_u32(bytes, 8));
    try std.testing.expectEqual(@as(u32, 1), read_u32(bytes, 12));
    const first = bytes[alert_header_bytes..][0..alert_record_bytes];
    try std.testing.expectEqual(@as(u8, 17), first[0]);
    try std.testing.expectEqual(@as(u32, 9), read_u32(first, 4));
    const code = @backingInt(errors.from_name("ConnectionResetByPeer")) + 1;
    try std.testing.expectEqual(code, read_u32(first, 16));
    try std.testing.expectEqual(@as(u32, 3), read_u32(first, 20));
    try std.testing.expectEqual(@as(u8, 4), first[48]);
    try std.testing.expectEqual(@as(u16, 6881), std.mem.readInt(u16, first[50..52], .little));
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, first[52..56]);
    const second = bytes[alert_header_bytes + alert_record_bytes ..][0..alert_record_bytes];
    try std.testing.expectEqual(@as(u64, 1 << 40), std.mem.readInt(u64, second[40..48], .little));
}

test "alert ABI: status stats and queue encodings are fixed size and signed values survive" {
    var output: [output_bytes_max]u8 = undefined;
    const status: engine_module.TorrentStatus = .{
        .handle = 5,
        .state = .seeding,
        .paused = false,
        .auto_managed = false,
        .finished = false,
        .seeding = true,
        .has_metadata = false,
        .seed_limit_reached = false,
        .error_name = "",
        .progress_ppm = 0,
        .piece_count = 0,
        .pieces_verified = 0,
        .pieces_checked = 6,
        .total_wanted_bytes = 0,
        .total_wanted_done_bytes = 0,
        .download_rate_bytes_s = 0,
        .upload_rate_bytes_s = 0,
        .total_download_bytes = 0,
        .total_upload_bytes = 0,
        .all_time_download_bytes = 0,
        .all_time_upload_bytes = 77,
        .num_peers = 0,
        .num_seeds = 0,
        .num_complete = -1,
        .num_incomplete = 0,
        .distributed_full_copies = 0,
        .distributed_fraction_ppm = 0,
        .next_announce_s = 0,
        .ratio_ppm = 0,
        .active_time_s = 0,
        .seeding_time_s = 0,
        .added_time_s = 0,
        .completed_time_s = 0,
        .queue_position = -1,
    };
    const bytes = encode_status(&output, 1, status);
    try std.testing.expectEqual(@as(usize, status_bytes), bytes.len);
    try std.testing.expectEqual(@as(u32, 5), read_u32(bytes, 12));
    try std.testing.expectEqual(@as(u32, 8), read_u32(bytes, 16));
    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), read_u32(bytes, 52));
    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), read_u32(bytes, 72));
    try std.testing.expectEqual(@as(u32, 6), read_u32(bytes, 76));
    try std.testing.expectEqual(@as(u64, 77), std.mem.readInt(u64, bytes[120..128], .little));
    const stats = encode_stats(&output, 1, .{ .alerts_dropped = 4, .uptime_ms = 9 });
    try std.testing.expectEqual(@as(usize, stats_bytes), stats.len);
    const uptime = std.mem.readInt(u64, stats[stats_header_bytes + 24 * 8 ..][0..8], .little);
    try std.testing.expectEqual(@as(u64, 9), uptime);
    const queued = encode_queue(&output, 1, .{
        .handle = 2,
        .auto_managed = true,
        .queue_position = 3,
        .seed_limit_reached = false,
    });
    try std.testing.expectEqual(@as(u32, 3), read_u32(queued, 16));
}

test "alert ABI: state update dht stats tracker event and counters tail encode" {
    var output: [alert_header_bytes + 3 * (alert_record_bytes + text_bytes_max)]u8 = undefined;
    const records = [_]alerts.Alert{
        .{ .kind = .state_update, .handle = 2, .payload = .{ .status = .{
            .state = .downloading,
            .flags = 0b10_0001,
            .progress_ppm = 500_000,
            .num_peers = 4,
            .queue_position = -1,
            .total_wanted_done_bytes = 1 << 33,
        } } },
        .{ .kind = .dht_stats, .payload = .{ .dht = .{
            .nodes_ip4 = 8,
            .torrents = 2,
            .bytes_out = 1 << 34,
        } } },
        .{ .kind = .tracker_announce, .handle = 2, .payload = .{ .tracker = .{
            .tracker_index = 1,
            .event = 2,
            .seeds = 7,
            .interval_s = 1800,
        } } },
    };
    const bytes = encode_alerts(&output, 1, .{
        .alerts = &records,
        .pending = 0,
        .dropped_total = 0,
    }, null);
    const update = bytes[alert_header_bytes..][0..alert_record_bytes];
    try std.testing.expectEqual(@as(u8, 42), update[0]);
    try std.testing.expectEqual(@as(u32, 3), read_u32(update, 20));
    try std.testing.expectEqual(@as(u32, 0b10_0001), read_u32(update, 24));
    try std.testing.expectEqual(@as(u32, 4), read_u32(update, 40));
    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), read_u32(update, 48));
    try std.testing.expectEqual(@as(u64, 1 << 33), std.mem.readInt(u64, update[72..80], .little));
    const dht = bytes[alert_header_bytes + alert_record_bytes ..][0..alert_record_bytes];
    try std.testing.expectEqual(@as(u32, 8), read_u32(dht, 20));
    try std.testing.expectEqual(@as(u32, 2), read_u32(dht, 32));
    try std.testing.expectEqual(@as(u64, 1 << 34), std.mem.readInt(u64, dht[64..72], .little));
    const announce = bytes[alert_header_bytes + 2 * alert_record_bytes ..][0..alert_record_bytes];
    try std.testing.expectEqual(@as(u8, 2), announce[2]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(announce, 32));
    try std.testing.expectEqual(@as(u32, 7), read_u32(announce, 48));
    try std.testing.expectEqual(@as(u32, 1800), read_u32(announce, 56));
    var record: [alert_record_bytes]u8 = @splat(0);
    var tail: [32]u8 = undefined;
    const written = write_counters(&record, &tail, 16, &.{ 5, 1 << 40 });
    try std.testing.expectEqual(@as(usize, 16), written);
    try std.testing.expectEqual(@as(u8, 2), record[1]);
    try std.testing.expectEqual(@as(u32, 16), read_u32(&record, 36));
    try std.testing.expectEqual(@as(u32, 16), read_u32(&record, 40));
    try std.testing.expectEqual(@as(u64, 1 << 40), std.mem.readInt(u64, tail[8..16], .little));
    const ack = encode_post(&output, 6, .dht_stats, 1);
    try std.testing.expectEqualStrings("ZTK1", ack[0..4]);
    try std.testing.expectEqual(@as(u32, 3), read_u32(ack, 8));
}

test "alert ABI: block and DHT item payloads and the high dropped-kind word encode" {
    var output: [alert_header_bytes + 3 * (alert_record_bytes + text_bytes_max)]u8 = undefined;
    const records = [_]alerts.Alert{
        .{ .kind = .block_timeout, .payload = .{ .block = .{
            .endpoint = .{ .ip4 = .loopback(7000) },
            .piece = 4,
            .block = 9,
        } } },
        .{
            .kind = .dht_mutable_item,
            .payload = .{ .dht_item = .{ .seq = -3, .value_bytes = 12 } },
        },
        .{ .kind = .alerts_dropped, .payload = .{ .dropped = .{
            .count = 1,
            .kinds = alerts.Kind.udp_error.bit() | alerts.Kind.lsd_peer.bit(),
        } } },
    };
    const batch: alerts.PopResult = .{ .alerts = &records, .pending = 0, .dropped_total = 0 };
    const bytes = encode_alerts(&output, 1, batch, null);
    const block = bytes[alert_header_bytes..][0..alert_record_bytes];
    try std.testing.expectEqual(@as(u8, 54), block[0]);
    try std.testing.expectEqual(@as(u32, 4), read_u32(block, 20));
    try std.testing.expectEqual(@as(u32, 9), read_u32(block, 24));
    try std.testing.expectEqual(@as(u16, 7000), std.mem.readInt(u16, block[50..52], .little));
    const item = bytes[alert_header_bytes + alert_record_bytes ..][0..alert_record_bytes];
    try std.testing.expectEqual(@as(u32, 12), read_u32(item, 20));
    try std.testing.expectEqual(@as(i64, -3), std.mem.readInt(i64, item[32..40], .little));
    const dropped = bytes[alert_header_bytes + 2 * alert_record_bytes ..][0..alert_record_bytes];
    const low = std.mem.readInt(u64, dropped[40..48], .little);
    const high = std.mem.readInt(u64, dropped[48..56], .little);
    try std.testing.expectEqual(@as(u64, 1) << 50, low);
    try std.testing.expectEqual(@as(u64, 1) << 1, high);
}

test "alert ABI: proxy association payloads carry source state and retries" {
    var output: [alert_header_bytes + 1 * (alert_record_bytes + text_bytes_max)]u8 = undefined;
    const records = [_]alerts.Alert{.{
        .kind = .socks5,
        .error_name = "ProxyUdpAssociateFailed",
        .payload = .{ .proxy = .{ .source = .dht, .state = .retrying, .retries = 2 } },
    }};
    const batch: alerts.PopResult = .{ .alerts = &records, .pending = 0, .dropped_total = 0 };
    const bytes = encode_alerts(&output, 1, batch, null);
    const record = bytes[alert_header_bytes..][0..alert_record_bytes];
    try std.testing.expectEqual(@as(u8, 61), record[0]);
    try std.testing.expect(read_u32(record, 16) != 0);
    try std.testing.expectEqual(@as(u32, 1), read_u32(record, 20));
    try std.testing.expectEqual(@as(u32, 2), read_u32(record, 24));
    try std.testing.expectEqual(@as(u32, 2), read_u32(record, 28));
}
