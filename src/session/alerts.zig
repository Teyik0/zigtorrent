const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const association_state = @import("../net/proxy/association_state.zig");

pub const capacity_max = 4096;
pub const queue_size_default = 2000;
pub const pop_max = 256;
pub const counters_max = 64;
pub const counters_ring_max = 8;
pub const kinds_max = 128;

pub const Category = enum(u5) {
    error_notification = 0,
    peer = 1,
    port_mapping = 2,
    storage = 3,
    tracker = 4,
    connect = 5,
    status = 6,
    ip_block = 8,
    performance_warning = 9,
    dht = 10,
    stats = 11,
    session_log = 13,
    torrent_log = 14,
    peer_log = 15,
    incoming_request = 16,
    dht_log = 17,
    dht_operation = 18,
    port_mapping_log = 19,
    picker_log = 20,
    file_progress = 21,
    piece_progress = 22,
    upload = 23,
    block_progress = 24,

    pub fn bit(self: Category) u32 {
        return @as(u32, 1) << @backingInt(self);
    }
};

pub const mask_all: u32 = mask_of(std.enums.values(Category));
pub const mask_default: u32 = Category.error_notification.bit();

pub fn mask_of(categories: []const Category) u32 {
    var mask: u32 = 0;
    for (categories) |category| mask |= category.bit();
    return mask;
}

pub const Kind = enum(u8) {
    add_torrent = 1,
    torrent_finished = 2,
    torrent_paused = 3,
    torrent_resumed = 4,
    torrent_removed = 5,
    torrent_error = 6,
    state_changed = 7,
    piece_finished = 8,
    hash_failed = 9,
    file_completed = 10,
    tracker_reply = 11,
    tracker_error = 12,
    tracker_warning = 13,
    scrape_reply = 14,
    scrape_failed = 15,
    peer_connect = 16,
    peer_disconnected = 17,
    peer_ban = 18,
    peer_blocked = 19,
    save_resume_data = 20,
    save_resume_data_failed = 21,
    metadata_received = 22,
    metadata_failed = 23,
    dht_bootstrap = 24,
    portmap = 25,
    portmap_error = 26,
    external_ip = 27,
    listen_succeeded = 28,
    listen_failed = 29,
    performance = 30,
    stats = 31,
    alerts_dropped = 32,
    torrent_checked = 33,
    dht_reply = 34,
    file_error = 35,
    read_piece = 36,
    storage_moved = 37,
    storage_moved_failed = 38,
    file_renamed = 39,
    file_rename_failed = 40,
    file_prio = 41,
    state_update = 42,
    session_stats = 43,
    dht_stats = 44,
    tracker_announce = 45,
    peer_error = 46,
    peer_snubbed = 47,
    peer_unsnubbed = 48,
    torrent_need_cert = 49,
    lsd_peer = 50,
    incoming_connection = 51,
    block_finished = 52,
    block_downloading = 53,
    block_timeout = 54,
    unwanted_block = 55,
    url_seed = 56,
    trackerid = 57,
    fastresume_rejected = 58,
    lsd_error = 59,
    i2p = 60,
    socks5 = 61,
    dht_put = 62,
    dht_mutable_item = 63,
    dht_immutable_item = 64,
    udp_error = 65,

    comptime {
        for (std.enums.values(Kind)) |kind| std.debug.assert(@backingInt(kind) < kinds_max);
    }

    pub fn categories(self: Kind) u32 {
        return switch (self) {
            .torrent_error, .metadata_failed, .file_error => mask_of(&.{
                .error_notification, .status,
            }),
            .tracker_error, .tracker_warning, .scrape_failed => mask_of(&.{
                .error_notification, .tracker,
            }),
            .save_resume_data_failed,
            .storage_moved_failed,
            .file_rename_failed,
            => mask_of(&.{ .error_notification, .storage }),
            .storage_moved, .file_renamed, .file_prio => Category.storage.bit(),
            .session_stats, .dht_stats => 0,
            .tracker_announce => Category.tracker.bit(),
            .peer_error, .peer_snubbed, .peer_unsnubbed, .lsd_peer => Category.peer.bit(),
            .incoming_connection => Category.peer.bit(),
            .block_finished, .block_downloading => Category.block_progress.bit(),
            .block_timeout => mask_of(&.{ .block_progress, .peer }),
            .unwanted_block => Category.peer.bit(),
            .url_seed => mask_of(&.{ .peer, .error_notification }),
            .fastresume_rejected => mask_of(&.{ .error_notification, .status }),
            .lsd_error, .i2p, .socks5, .udp_error => Category.error_notification.bit(),
            .dht_put, .dht_mutable_item, .dht_immutable_item => Category.dht.bit(),
            .portmap_error => mask_of(&.{ .error_notification, .port_mapping }),
            .listen_failed => mask_of(&.{ .error_notification, .status }),
            .alerts_dropped => Category.error_notification.bit(),
            .piece_finished => Category.piece_progress.bit(),
            .file_completed => Category.file_progress.bit(),
            .tracker_reply, .scrape_reply => Category.tracker.bit(),
            .dht_reply => mask_of(&.{ .dht, .tracker }),
            .peer_connect, .peer_disconnected => Category.connect.bit(),
            .peer_ban => Category.peer.bit(),
            .peer_blocked => Category.ip_block.bit(),
            .save_resume_data, .read_piece => Category.storage.bit(),
            .dht_bootstrap => Category.dht.bit(),
            .portmap => Category.port_mapping.bit(),
            .performance => Category.performance_warning.bit(),
            .stats => Category.stats.bit(),
            else => Category.status.bit(),
        };
    }

    pub fn bit(self: Kind) u128 {
        return @as(u128, 1) << @intCast(@backingInt(self));
    }
};

pub const TorrentState = enum(u8) {
    checking_files = 1,
    downloading_metadata = 2,
    downloading = 3,
    finished = 4,
    seeding = 5,
    checking_resume_data = 7,
};

pub const SocketType = enum(u8) { tcp = 0, utp = 3 };
pub const PortmapTransport = enum(u8) { natpmp = 0, upnp = 1, pcp = 2 };
pub const BlockReason = enum(u8) {
    ip_filter = 0,
    port_filter = 1,
    i2p_mixed = 2,
    privileged_ports = 3,
    utp_disabled = 4,
    tcp_disabled = 5,
    invalid_local_interface = 6,
};

pub const PerformanceWarning = enum(u8) {
    outstanding_disk_buffer_limit_reached = 0,
    outstanding_request_limit_reached = 1,
    upload_limit_too_low = 2,
    download_limit_too_low = 3,
    send_buffer_watermark_too_low = 4,
    too_many_optimistic_unchoke_slots = 5,
    too_high_disk_queue_limit = 6,
    aio_limit_reached = 7,
    too_few_outgoing_ports = 9,
    too_few_file_descriptors = 10,
};

pub const StatusUpdate = struct {
    state: TorrentState,
    flags: u8 = 0,
    progress_ppm: u32 = 0,
    download_rate_bytes_s: u32 = 0,
    upload_rate_bytes_s: u32 = 0,
    num_peers: u32 = 0,
    num_seeds: u32 = 0,
    queue_position: i32 = -1,
    total_download_bytes: u64 = 0,
    total_upload_bytes: u64 = 0,
    total_wanted_done_bytes: u64 = 0,
};

pub const DhtStats = struct {
    nodes_ip4: u32 = 0,
    nodes_ip6: u32 = 0,
    searches_active: u32 = 0,
    torrents: u32 = 0,
    messages_in: u64 = 0,
    messages_out: u64 = 0,
    bytes_in: u64 = 0,
    bytes_out: u64 = 0,
};

pub const CounterRef = struct { sequence: u32, count: u32 };

pub const Payload = union(enum) {
    none,
    piece: u32,
    file: u32,
    state: struct { previous: TorrentState, current: TorrentState },
    tracker: struct {
        num_peers: u32 = 0,
        announces: u32 = 0,
        failures: u32 = 0,
        tracker_index: u8 = 0,
        event: u8 = 0,
        seeds: u32 = 0,
        leechers: u32 = 0,
        interval_s: u32 = 0,
    },
    scrape: struct { complete: u32, incomplete: u32, downloaded: u32, tracker_index: u8 = 0 },
    peer: struct { endpoint: Io.net.IpAddress, socket: SocketType = .tcp, incoming: bool = false },
    blocked: struct { endpoint: ?Io.net.IpAddress = null, reason: BlockReason, count: u32 = 1 },
    resume_data: struct { length_bytes: u64 },
    piece_read: struct { piece: u32, length_bytes: u64 },
    nodes: u32,
    portmap: struct { protocol: u8, external_port: u16 = 0, transport: PortmapTransport },
    external_ip: Io.net.IpAddress,
    listen: struct { endpoint: ?Io.net.IpAddress, socket: SocketType },
    performance: PerformanceWarning,
    stats: struct { interval_ms: u32, uploaded_bytes: u64, downloaded_bytes: u64 },
    dropped: struct { count: u64, kinds: u128 },
    block: struct { endpoint: ?Io.net.IpAddress = null, piece: u32, block: u32 },
    dht_item: struct { seq: i64 = 0, value_bytes: u32 = 0, acknowledged: u32 = 0 },
    status: StatusUpdate,
    counters: CounterRef,
    dht: DhtStats,
    proxy: ProxyAssociation,
};

pub const ProxyAssociation = struct {
    source: association_state.Source,
    state: association_state.State,
    retries: u32 = 0,
};

pub const Alert = struct {
    kind: Kind,
    handle: u32 = 0,
    timestamp_ms: i64 = 0,
    error_name: []const u8 = "",
    payload: Payload = .none,
};

pub const PopResult = struct {
    alerts: []const Alert,
    pending: u32,
    dropped_total: u64,
};

pub const Queue = struct {
    mutex: Io.Mutex = .init,
    records: [capacity_max]Alert = undefined,
    head: u32 = 0,
    len: u32 = 0,
    size_limit: u32 = queue_size_default,
    mask: std.atomic.Value(u32) = .init(mask_default),
    dropped_total: u64 = 0,
    dropped_pending: u64 = 0,
    dropped_kinds: u128 = 0,
    posted_total: u64 = 0,
    tally: [kinds_max]std.atomic.Value(u64) = @splat(.init(0)),
    counters_ring: [counters_ring_max][counters_max]u64 = undefined,
    counters_sequence: u32 = 0,
    counters_outstanding: u32 = 0,

    pub fn reset(self: *Queue) void {
        self.mutex = .init;
        self.head = 0;
        self.len = 0;
        self.size_limit = queue_size_default;
        self.mask.store(mask_default, .release);
        self.dropped_total = 0;
        self.dropped_pending = 0;
        self.dropped_kinds = 0;
        self.posted_total = 0;
        for (&self.tally) |*value| value.store(0, .release);
        self.counters_sequence = 0;
        self.counters_outstanding = 0;
    }

    pub fn configure(self: *Queue, io: Io, size_limit: u32, mask: u32) !void {
        if (size_limit == 0 or size_limit > capacity_max) return error.InvalidAlertQueueSize;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.size_limit = size_limit;
        self.mask.store(mask, .release);
        while (self.len > size_limit) self.drop_oldest();
    }

    pub fn wants(self: *const Queue, kind: Kind) bool {
        return self.mask.load(.acquire) & kind.categories() != 0;
    }

    pub fn total(self: *const Queue, kind: Kind) u64 {
        return self.tally[@backingInt(kind)].load(.acquire);
    }

    pub fn post(self: *Queue, io: Io, alert: Alert) void {
        self.count(alert.kind);
        if (!self.wants(alert.kind)) return;
        self.enqueue(io, alert);
    }

    pub fn post_requested(self: *Queue, io: Io, alert: Alert) void {
        self.count(alert.kind);
        self.enqueue(io, alert);
    }

    pub fn post_counters(self: *Queue, io: Io, values: []const u64) void {
        std.debug.assert(values.len <= counters_max);
        self.count(.session_stats);
        const now_ms = Io.Clock.real.now(io).toMilliseconds();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.counters_outstanding == counters_ring_max) {
            self.drop_new(.session_stats);
            return;
        }
        const sequence = if (self.counters_sequence == std.math.maxInt(u32))
            1
        else
            self.counters_sequence + 1;
        const pushed = self.push_locked(.{
            .kind = .session_stats,
            .timestamp_ms = now_ms,
            .payload = .{ .counters = .{ .sequence = sequence, .count = @intCast(values.len) } },
        });
        if (!pushed) return;
        self.counters_sequence = sequence;
        @memcpy(self.counters_ring[sequence % counters_ring_max][0..values.len], values);
        self.counters_outstanding += 1;
    }

    pub fn counters_of(
        self: *Queue,
        io: Io,
        reference: CounterRef,
        output: []u64,
    ) ?[]const u64 {
        if (reference.sequence == 0 or reference.count > counters_max) return null;
        if (reference.count > output.len) return null;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.counters_sequence -% reference.sequence >= counters_ring_max) return null;
        const stored = &self.counters_ring[reference.sequence % counters_ring_max];
        @memcpy(output[0..reference.count], stored[0..reference.count]);
        return output[0..reference.count];
    }

    fn count(self: *Queue, kind: Kind) void {
        _ = self.tally[@backingInt(kind)].fetchAdd(1, .acq_rel);
    }

    fn enqueue(self: *Queue, io: Io, alert: Alert) void {
        var record = alert;
        if (record.timestamp_ms == 0) record.timestamp_ms = Io.Clock.real.now(io).toMilliseconds();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        _ = self.push_locked(record);
    }

    fn push_locked(self: *Queue, record: Alert) bool {
        if (self.len >= self.size_limit) {
            self.drop_new(record.kind);
            return false;
        }
        self.records[(self.head + self.len) % capacity_max] = record;
        self.len += 1;
        self.posted_total +|= 1;
        return true;
    }

    fn drop_new(self: *Queue, kind: Kind) void {
        self.dropped_total +|= 1;
        self.dropped_pending +|= 1;
        self.dropped_kinds |= kind.bit();
    }

    fn drop_oldest(self: *Queue) void {
        std.debug.assert(self.len > 0);
        const kind = self.records[self.head].kind;
        self.drop_new(kind);
        self.release_counters(kind);
        self.head = (self.head + 1) % capacity_max;
        self.len -= 1;
    }

    fn release_counters(self: *Queue, kind: Kind) void {
        if (kind != .session_stats) return;
        std.debug.assert(self.counters_outstanding > 0);
        self.counters_outstanding -= 1;
    }

    pub fn pop(self: *Queue, io: Io, output: []Alert) PopResult {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var count_popped: usize = 0;
        while (count_popped < output.len and self.len > 0) : (count_popped += 1) {
            output[count_popped] = self.records[self.head];
            self.release_counters(self.records[self.head].kind);
            self.head = (self.head + 1) % capacity_max;
            self.len -= 1;
        }
        if (self.dropped_pending != 0 and count_popped < output.len) {
            output[count_popped] = .{
                .kind = .alerts_dropped,
                .timestamp_ms = Io.Clock.real.now(io).toMilliseconds(),
                .payload = .{ .dropped = .{
                    .count = self.dropped_pending,
                    .kinds = self.dropped_kinds,
                } },
            };
            count_popped += 1;
            self.dropped_pending = 0;
            self.dropped_kinds = 0;
        }
        return .{
            .alerts = output[0..count_popped],
            .pending = self.len + @intFromBool(self.dropped_pending != 0),
            .dropped_total = self.dropped_total,
        };
    }

    pub fn counters(self: *Queue, io: Io) struct { posted: u64, dropped: u64, queued: u32 } {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return .{ .posted = self.posted_total, .dropped = self.dropped_total, .queued = self.len };
    }
};

pub const Sink = struct {
    queue: ?*Queue = null,
    handle: u32 = 0,

    pub fn wants(self: *const Sink, kind: Kind) bool {
        const queue = self.queue orelse return false;
        return queue.wants(kind);
    }

    pub fn post(self: *const Sink, io: Io, kind: Kind, payload: Payload) void {
        const queue = self.queue orelse return;
        queue.post(io, .{ .kind = kind, .handle = self.handle, .payload = payload });
    }

    pub fn post_error(
        self: *const Sink,
        io: Io,
        kind: Kind,
        failure: anyerror,
        payload: Payload,
    ) void {
        const queue = self.queue orelse return;
        queue.post(io, .{
            .kind = kind,
            .handle = self.handle,
            .error_name = @errorName(failure),
            .payload = payload,
        });
    }
};

test "alerts: mask filters categories and default keeps only errors" {
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    queue.post(io, .{ .kind = .piece_finished, .payload = .{ .piece = 1 } });
    queue.post(io, .{ .kind = .torrent_error, .error_name = "FileLengthMismatch" });
    var output: [4]Alert = undefined;
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 1), popped.alerts.len);
    try std.testing.expectEqual(Kind.torrent_error, popped.alerts[0].kind);
    try std.testing.expect(popped.alerts[0].timestamp_ms != 0);
    try queue.configure(io, 8, Category.piece_progress.bit());
    try std.testing.expect(queue.wants(.piece_finished));
    try std.testing.expect(!queue.wants(.torrent_error));
    try std.testing.expect(!queue.wants(.add_torrent));
    try queue.configure(io, 8, mask_all);
    try std.testing.expect(queue.wants(.stats));
    try std.testing.expect(queue.wants(.peer_blocked));
    try std.testing.expectError(error.InvalidAlertQueueSize, queue.configure(io, 0, 0));
    try std.testing.expectError(
        error.InvalidAlertQueueSize,
        queue.configure(io, capacity_max + 1, 0),
    );
}

test "alerts: overflow drops new alerts counts them and reports alerts_dropped once" {
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    try queue.configure(io, 3, mask_all);
    for (0..5) |index| queue.post(io, .{
        .kind = .piece_finished,
        .handle = 7,
        .payload = .{ .piece = @intCast(index) },
    });
    queue.post(io, .{ .kind = .hash_failed, .payload = .{ .piece = 9 } });
    var small: [2]Alert = undefined;
    const first = queue.pop(io, &small);
    try std.testing.expectEqual(@as(usize, 2), first.alerts.len);
    try std.testing.expectEqual(@as(u32, 0), first.alerts[0].payload.piece);
    try std.testing.expectEqual(@as(u32, 2), first.pending);
    try std.testing.expectEqual(@as(u64, 3), first.dropped_total);
    var output: [8]Alert = undefined;
    const second = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 2), second.alerts.len);
    try std.testing.expectEqual(@as(u32, 2), second.alerts[0].payload.piece);
    const dropped = second.alerts[1];
    try std.testing.expectEqual(Kind.alerts_dropped, dropped.kind);
    try std.testing.expectEqual(@as(u64, 3), dropped.payload.dropped.count);
    const kinds = Kind.piece_finished.bit() | Kind.hash_failed.bit();
    try std.testing.expectEqual(kinds, dropped.payload.dropped.kinds);
    try std.testing.expectEqual(@as(u32, 0), second.pending);
    try std.testing.expectEqual(@as(usize, 0), queue.pop(io, &output).alerts.len);
    const totals = queue.counters(io);
    try std.testing.expectEqual(@as(u64, 3), totals.posted);
    try std.testing.expectEqual(@as(u64, 3), totals.dropped);
}

test "alerts: ring wraps at capacity and shrinking the limit evicts oldest first" {
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    try queue.configure(io, capacity_max, mask_all);
    var output: [pop_max]Alert = undefined;
    for (0..capacity_max + 10) |index| {
        queue.post(io, .{ .kind = .piece_finished, .payload = .{ .piece = @intCast(index) } });
        if (index % 3 == 0) _ = queue.pop(io, output[0..1]);
    }
    const before = queue.counters(io).queued;
    try queue.configure(io, 4, mask_all);
    try std.testing.expectEqual(@as(u32, 4), queue.counters(io).queued);
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 5), popped.alerts.len);
    try std.testing.expectEqual(
        @as(u32, capacity_max + 9),
        popped.alerts[3].payload.piece,
    );
    try std.testing.expectEqual(Kind.alerts_dropped, popped.alerts[4].kind);
    try std.testing.expectEqual(@as(u64, before - 4), popped.alerts[4].payload.dropped.count);
}

test "alerts: sink without a queue is inert and with a queue stamps its handle" {
    const io = testing_io;
    const inert: Sink = .{};
    inert.post(io, .hash_failed, .{ .piece = 1 });
    try std.testing.expect(!inert.wants(.hash_failed));
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 8, mask_all);
    const sink: Sink = .{ .queue = queue, .handle = 42 };
    sink.post_error(io, .tracker_error, error.ConnectionRefused, .{ .tracker = .{} });
    var output: [2]Alert = undefined;
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(u32, 42), popped.alerts[0].handle);
    try std.testing.expectEqualStrings("ConnectionRefused", popped.alerts[0].error_name);
}

pub const pieces_tracked_max = 65536;
pub const files_tracked_max = 4096;
pub const rate_window_ms = 1000;
pub const stats_interval_ms = 1000;

pub const FileSpan = struct { first_piece: u32, end_piece: u32 };

pub const TrackerCounters = struct {
    announces: u32 = 0,
    failures: u32 = 0,
    error_name: []const u8 = "",
    scrapes: u32 = 0,
    scrape_failures: u32 = 0,
    complete: u32 = 0,
    incomplete: u32 = 0,
    downloaded: u32 = 0,
    dht_announces: u32 = 0,
};

pub const Observation = struct {
    now_ms: i64,
    state: TorrentState,
    finished: bool,
    failed: bool,
    error_name: []const u8 = "",
    metadata_ready: bool,
    announce_pieces: bool,
    verified: []const std.atomic.Value(u8),
    piece_count: u32,
    tracker: TrackerCounters = .{},
    tracker_direct: bool = false,
    pieces_direct: bool = false,
    direct_alerts_pending: bool = false,
    metadata_alerted: ?*std.atomic.Value(bool) = null,
    failure_direct: bool = false,
    uploaded_bytes: u64 = 0,
    downloaded_bytes: u64 = 0,
    download_limit_bytes_s: i32 = 0,
    upload_limit_bytes_s: i32 = 0,
};

pub fn claim_once(flag: *std.atomic.Value(bool)) bool {
    return flag.cmpxchgStrong(false, true, .acq_rel, .acquire) == null;
}

pub const Rates = struct { upload_bytes_s: u32 = 0, download_bytes_s: u32 = 0 };

pub const SeenBits = [pieces_tracked_max / 8]u8;

pub const Watch = struct {
    seen_bits: *SeenBits = undefined,
    seen_dirty: bool = true,
    files_done: [files_tracked_max / 8]u8 = undefined,
    state: TorrentState = .downloading_metadata,
    finished: bool = false,
    failed: bool = false,
    metadata_ready: bool = false,
    tracker: TrackerCounters = .{},
    sample_ms: i64 = 0,
    sample_uploaded: u64 = 0,
    sample_downloaded: u64 = 0,
    rates: Rates = .{},
    stats_ms: i64 = 0,
    stats_uploaded: u64 = 0,
    stats_downloaded: u64 = 0,
    tick_ms: i64 = 0,
    saturated_download: bool = false,
    saturated_upload: bool = false,
    new_pieces: bool = false,

    pub fn reset(self: *Watch, now_ms: i64, metadata_ready: bool) void {
        if (self.seen_dirty) @memset(self.seen_bits, 0);
        self.seen_dirty = false;
        @memset(&self.files_done, 0);
        self.state = .downloading_metadata;
        self.finished = false;
        self.failed = false;
        self.metadata_ready = metadata_ready;
        self.tracker = .{};
        self.sample_ms = now_ms;
        self.sample_uploaded = 0;
        self.sample_downloaded = 0;
        self.rates = .{};
        self.stats_ms = now_ms;
        self.stats_uploaded = 0;
        self.stats_downloaded = 0;
        self.tick_ms = now_ms;
        self.saturated_download = false;
        self.saturated_upload = false;
        self.new_pieces = false;
    }

    pub fn elapsed_ms(self: *Watch, now_ms: i64) i64 {
        const elapsed = @max(now_ms - self.tick_ms, 0);
        self.tick_ms = now_ms;
        return elapsed;
    }

    pub fn observe(
        self: *Watch,
        io: Io,
        sink: *const Sink,
        current: Observation,
        files: []const FileSpan,
    ) void {
        if (current.metadata_ready and !self.metadata_ready) {
            self.metadata_ready = true;
            const claimed = if (current.metadata_alerted) |flag| claim_once(flag) else true;
            if (claimed) sink.post(io, .metadata_received, .none);
        }
        self.observe_pieces(io, sink, current);
        const announce_files = current.announce_pieces and !current.pieces_direct;
        if (self.new_pieces) self.observe_files(io, sink, files, announce_files);
        self.observe_lifecycle(io, sink, current);
        self.observe_tracker(io, sink, current.tracker, current.tracker_direct);
        self.observe_rates(io, sink, current);
    }

    fn observe_lifecycle(self: *Watch, io: Io, sink: *const Sink, current: Observation) void {
        if (current.state != self.state) {
            sink.post(io, .state_changed, .{ .state = .{
                .previous = self.state,
                .current = current.state,
            } });
            self.state = current.state;
        }
        const finish_settled = current.finished and !current.direct_alerts_pending;
        if (finish_settled and !self.finished) sink.post(io, .torrent_finished, .none);
        if (finish_settled or !current.finished) self.finished = current.finished;
        const report_failure = current.failed and !self.failed and !current.failure_direct;
        if (report_failure) if (sink.queue) |queue| {
            if (!current.metadata_ready) queue.post(io, .{
                .kind = .metadata_failed,
                .handle = sink.handle,
                .error_name = current.error_name,
            });
            queue.post(io, .{
                .kind = if (is_file_error(current.error_name)) .file_error else .torrent_error,
                .handle = sink.handle,
                .error_name = current.error_name,
            });
        };
        self.failed = current.failed;
    }

    fn observe_pieces(self: *Watch, io: Io, sink: *const Sink, current: Observation) void {
        const count = @min(current.piece_count, pieces_tracked_max);
        const bytes = (count + 7) / 8;
        for (0..@min(bytes, current.verified.len)) |byte_index| {
            const now = current.verified[byte_index].load(.acquire);
            if (now == 0) continue;
            const added = now & ~self.seen_bits[byte_index];
            if (added == 0) continue;
            self.seen_dirty = true;
            self.seen_bits[byte_index] |= added;
            self.new_pieces = true;
            if (!current.announce_pieces or current.pieces_direct) continue;
            for (0..8) |bit_index| {
                const mask = @as(u8, 0x80) >> @intCast(bit_index);
                const piece: u32 = @intCast(byte_index * 8 + bit_index);
                if (added & mask != 0 and piece < count) sink.post(io, .piece_finished, .{
                    .piece = piece,
                });
            }
        }
    }

    fn observe_files(
        self: *Watch,
        io: Io,
        sink: *const Sink,
        files: []const FileSpan,
        announce: bool,
    ) void {
        self.new_pieces = false;
        for (files[0..@min(files.len, files_tracked_max)], 0..) |span, index| {
            const mask = @as(u8, 0x80) >> @intCast(index % 8);
            if (self.files_done[index / 8] & mask != 0) continue;
            if (!self.span_verified(span)) continue;
            self.files_done[index / 8] |= mask;
            if (announce) sink.post(io, .file_completed, .{ .file = @intCast(index) });
        }
    }

    fn span_verified(self: *const Watch, span: FileSpan) bool {
        if (span.end_piece > pieces_tracked_max) return false;
        var piece = span.first_piece;
        while (piece < span.end_piece) : (piece += 1) {
            const mask = @as(u8, 0x80) >> @intCast(piece % 8);
            if (self.seen_bits[piece / 8] & mask == 0) return false;
        }
        return true;
    }

    fn observe_tracker(
        self: *Watch,
        io: Io,
        sink: *const Sink,
        current: TrackerCounters,
        direct: bool,
    ) void {
        const previous = self.tracker;
        self.tracker = current;
        if (!direct) post_counters(io, sink, previous, current);
        if (current.dht_announces > previous.dht_announces)
            sink.post(io, .dht_reply, .{ .tracker = .{ .announces = current.dht_announces } });
    }

    fn post_counters(
        io: Io,
        sink: *const Sink,
        previous: TrackerCounters,
        current: TrackerCounters,
    ) void {
        if (current.announces > previous.announces) sink.post(io, .tracker_reply, .{
            .tracker = .{ .announces = current.announces, .failures = current.failures },
        });
        if (current.failures > previous.failures) if (sink.queue) |queue| queue.post(io, .{
            .kind = .tracker_error,
            .handle = sink.handle,
            .error_name = current.error_name,
            .payload = .{ .tracker = .{
                .announces = current.announces,
                .failures = current.failures,
            } },
        });
        if (current.scrapes > previous.scrapes) sink.post(io, .scrape_reply, .{ .scrape = .{
            .complete = current.complete,
            .incomplete = current.incomplete,
            .downloaded = current.downloaded,
        } });
        if (current.scrape_failures > previous.scrape_failures)
            sink.post(io, .scrape_failed, .none);
    }

    fn observe_rates(self: *Watch, io: Io, sink: *const Sink, current: Observation) void {
        const window = current.now_ms - self.sample_ms;
        if (window >= rate_window_ms) {
            self.rates = .{
                .upload_bytes_s = rate(current.uploaded_bytes, self.sample_uploaded, window),
                .download_bytes_s = rate(current.downloaded_bytes, self.sample_downloaded, window),
            };
            self.sample_ms = current.now_ms;
            self.sample_uploaded = current.uploaded_bytes;
            self.sample_downloaded = current.downloaded_bytes;
            self.observe_limits(io, sink, current);
        }
        const interval = current.now_ms - self.stats_ms;
        if (interval < stats_interval_ms) return;
        if (sink.wants(.stats)) sink.post(io, .stats, .{ .stats = .{
            .interval_ms = @intCast(@min(interval, std.math.maxInt(u32))),
            .uploaded_bytes = current.uploaded_bytes -| self.stats_uploaded,
            .downloaded_bytes = current.downloaded_bytes -| self.stats_downloaded,
        } });
        self.stats_ms = current.now_ms;
        self.stats_uploaded = current.uploaded_bytes;
        self.stats_downloaded = current.downloaded_bytes;
    }

    fn observe_limits(self: *Watch, io: Io, sink: *const Sink, current: Observation) void {
        const download = saturated(self.rates.download_bytes_s, current.download_limit_bytes_s);
        const upload = saturated(self.rates.upload_bytes_s, current.upload_limit_bytes_s);
        if (download and !self.saturated_download)
            sink.post(io, .performance, .{ .performance = .download_limit_too_low });
        if (upload and !self.saturated_upload)
            sink.post(io, .performance, .{ .performance = .upload_limit_too_low });
        self.saturated_download = download;
        self.saturated_upload = upload;
    }
};

fn rate(current: u64, previous: u64, window_ms: i64) u32 {
    const delta = current -| previous;
    const per_second = delta * 1000 / @as(u64, @intCast(@max(window_ms, 1)));
    return @intCast(@min(per_second, std.math.maxInt(u32)));
}

fn saturated(rate_bytes_s: u32, limit_bytes_s: i32) bool {
    if (limit_bytes_s <= 0) return false;
    const limit: u64 = @intCast(limit_bytes_s);
    return @as(u64, rate_bytes_s) * 100 >= limit * 95;
}

pub fn is_file_error(name: []const u8) bool {
    const file_errors = [_][]const u8{
        "FileLengthMismatch", "AccessDenied",       "FileNotFound",       "NoSpaceLeft",
        "DiskQuota",          "InputOutput",        "ReadOnlyFileSystem", "IsDir",
        "NotDir",             "StorageFlushFailed",
    };
    for (file_errors) |candidate| if (std.mem.eql(u8, candidate, name)) return true;
    return false;
}

pub const PortmapState = struct {
    external_ports: [3][2]u16 = @splat(@splat(0)),
    failures: [3][]const u8 = @splat(""),
    ipv6_external_ports: [2]u16 = @splat(0),
    ipv6_failure: []const u8 = "",
    external_address6: ?[16]u8 = null,
};

const PortmapLane = struct {
    transport: PortmapTransport,
    external_ports: [2]u16,
    failure: []const u8,
};

pub const SessionObservation = struct {
    dht_contacts: u32 = 0,
    ip_denied: u64 = 0,
    port_denied: u64 = 0,
    external_ip: ?Io.net.IpAddress = null,
    portmap: PortmapState = .{},
    listen_failure: []const u8 = "",
    lsd_failure: []const u8 = "",
    i2p_failure: []const u8 = "",
    socks5_failure: []const u8 = "",
    udp_errors: u64 = 0,
    proxy_dht: association_state.Status = .{},
    proxy_utp: association_state.Status = .{},
};

pub const SessionWatch = struct {
    previous: SessionObservation = .{},

    pub fn reset(self: *SessionWatch) void {
        self.previous = .{};
    }

    pub fn observe(
        self: *SessionWatch,
        io: Io,
        sink: *const Sink,
        current: SessionObservation,
    ) void {
        const previous = self.previous;
        self.previous = current;
        if (current.dht_contacts != 0 and previous.dht_contacts == 0)
            sink.post(io, .dht_bootstrap, .{ .nodes = current.dht_contacts });
        if (current.ip_denied > previous.ip_denied) sink.post(io, .peer_blocked, .{ .blocked = .{
            .reason = .ip_filter,
            .count = saturate_u32(current.ip_denied - previous.ip_denied),
        } });
        if (current.port_denied > previous.port_denied) sink.post(io, .peer_blocked, .{
            .blocked = .{
                .reason = .port_filter,
                .count = saturate_u32(current.port_denied - previous.port_denied),
            },
        });
        if (current.external_ip) |address| {
            const changed = if (previous.external_ip) |old| !old.eql(&address) else true;
            if (changed) sink.post(io, .external_ip, .{ .external_ip = address });
        }
        if (current.listen_failure.len != 0 and previous.listen_failure.len == 0)
            if (sink.queue) |queue| queue.post(io, .{
                .kind = .listen_failed,
                .error_name = current.listen_failure,
                .payload = .{ .listen = .{ .endpoint = null, .socket = .tcp } },
            });
        observe_portmaps(io, sink, previous.portmap, current.portmap);
        observe_failure(io, sink, .lsd_error, previous.lsd_failure, current.lsd_failure);
        observe_failure(io, sink, .i2p, previous.i2p_failure, current.i2p_failure);
        observe_failure(io, sink, .socks5, previous.socks5_failure, current.socks5_failure);
        if (current.udp_errors > previous.udp_errors)
            sink.post_error(io, .udp_error, error.UdpNetworkError, .none);
        observe_association(io, sink, .dht, previous.proxy_dht, current.proxy_dht);
        observe_association(io, sink, .utp, previous.proxy_utp, current.proxy_utp);
    }
};

fn observe_association(
    io: Io,
    sink: *const Sink,
    source: association_state.Source,
    previous: association_state.Status,
    current: association_state.Status,
) void {
    const failed_again = current.retries > previous.retries;
    const entered_retry = current.state == .retrying and previous.state != .retrying;
    const bounced = current.state == .up and previous.state == .up and failed_again;
    if (entered_retry or bounced) post_association_failure(io, sink, source, current);
    const recovered = current.state == .up and (previous.state == .retrying or bounced);
    if (recovered) post_association(io, sink, .socks5, "", .{
        .source = source,
        .state = .up,
        .retries = association_state.retries_u32(current),
    });
}

fn post_association_failure(
    io: Io,
    sink: *const Sink,
    source: association_state.Source,
    current: association_state.Status,
) void {
    const failure = current.last_error orelse error.ProxyUdpAssociateFailed;
    const kind: Kind = if (failure == error.AssociationClosed) .udp_error else .socks5;
    post_association(io, sink, kind, @errorName(failure), .{
        .source = source,
        .state = .retrying,
        .retries = association_state.retries_u32(current),
    });
}

fn post_association(
    io: Io,
    sink: *const Sink,
    kind: Kind,
    error_name: []const u8,
    association: ProxyAssociation,
) void {
    const queue = sink.queue orelse return;
    queue.post(io, .{
        .kind = kind,
        .handle = sink.handle,
        .error_name = error_name,
        .payload = .{ .proxy = association },
    });
}

fn observe_failure(
    io: Io,
    sink: *const Sink,
    kind: Kind,
    previous: []const u8,
    current: []const u8,
) void {
    if (current.len == 0 or std.mem.eql(u8, previous, current)) return;
    const queue = sink.queue orelse return;
    queue.post(io, .{ .kind = kind, .error_name = current });
}

fn observe_portmaps(io: Io, sink: *const Sink, previous: PortmapState, current: PortmapState) void {
    for (0..3) |provider| {
        const transport: PortmapTransport = @fromBackingInt(@intCast(provider));
        observe_portmap_lane(io, sink, .{
            .transport = transport,
            .external_ports = previous.external_ports[provider],
            .failure = previous.failures[provider],
        }, .{
            .transport = transport,
            .external_ports = current.external_ports[provider],
            .failure = current.failures[provider],
        });
    }
    observe_portmap_lane(io, sink, .{
        .transport = .pcp,
        .external_ports = previous.ipv6_external_ports,
        .failure = previous.ipv6_failure,
    }, .{
        .transport = .pcp,
        .external_ports = current.ipv6_external_ports,
        .failure = current.ipv6_failure,
    });
}

fn observe_portmap_lane(
    io: Io,
    sink: *const Sink,
    previous: PortmapLane,
    current: PortmapLane,
) void {
    for (current.external_ports, previous.external_ports, 0..) |port, old, protocol| {
        if (port != 0 and port != old) sink.post(io, .portmap, .{ .portmap = .{
            .protocol = @intCast(protocol),
            .external_port = port,
            .transport = current.transport,
        } });
    }
    if (current.failure.len == 0 or std.mem.eql(u8, current.failure, previous.failure)) return;
    const queue = sink.queue orelse return;
    queue.post(io, .{
        .kind = .portmap_error,
        .error_name = current.failure,
        .payload = .{ .portmap = .{ .protocol = 0, .transport = current.transport } },
    });
}

fn saturate_u32(value: u64) u32 {
    return @intCast(@min(value, std.math.maxInt(u32)));
}

fn verified_bits(comptime bytes: usize, value: [bytes]u8) [bytes]std.atomic.Value(u8) {
    var result: [bytes]std.atomic.Value(u8) = undefined;
    for (&result, value) |*slot, byte| slot.* = .init(byte);
    return result;
}

fn drain_kinds(queue: *Queue, output: []Kind) []Kind {
    var alerts_buffer: [32]Alert = undefined;
    const popped = queue.pop(testing_io, &alerts_buffer).alerts;
    for (popped, 0..) |alert, index| output[index] = alert.kind;
    return output[0..popped.len];
}

test "alerts watch: pieces files state and finish are ordered and checked pieces stay silent" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 64, mask_all);
    const watch = try std.testing.allocator.create(Watch);
    defer std.testing.allocator.destroy(watch);
    var seen_bits: SeenBits = undefined;
    watch.seen_bits = &seen_bits;
    watch.seen_dirty = true;
    watch.reset(0, false);
    const sink: Sink = .{ .queue = queue, .handle = 1 };
    const files = [_]FileSpan{
        .{ .first_piece = 0, .end_piece = 1 },
        .{ .first_piece = 1, .end_piece = 3 },
    };
    var bits = verified_bits(1, .{0x80});
    var base: Observation = .{
        .now_ms = 10,
        .state = .checking_files,
        .finished = false,
        .failed = false,
        .metadata_ready = true,
        .announce_pieces = false,
        .verified = &bits,
        .piece_count = 3,
    };
    watch.observe(io, &sink, base, &files);
    var kinds: [32]Kind = undefined;
    const opened = drain_kinds(queue, &kinds);
    try std.testing.expectEqualSlices(Kind, &.{ .metadata_received, .state_changed }, opened);
    bits[0].store(0xe0, .release);
    base.state = .finished;
    base.finished = true;
    base.announce_pieces = true;
    watch.observe(io, &sink, base, &files);
    try std.testing.expectEqualSlices(Kind, &.{
        .piece_finished, .piece_finished, .file_completed, .state_changed, .torrent_finished,
    }, drain_kinds(queue, &kinds));
    bits[0].store(0, .release);
    watch.observe(io, &sink, base, &files);
    bits[0].store(0xe0, .release);
    watch.observe(io, &sink, base, &files);
    try std.testing.expectEqual(@as(usize, 0), drain_kinds(queue, &kinds).len);
}

test "alerts watch: tracker scrape dht failure stats and limit saturation are reported once" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 64, mask_all);
    const watch = try std.testing.allocator.create(Watch);
    defer std.testing.allocator.destroy(watch);
    var seen_bits: SeenBits = undefined;
    watch.seen_bits = &seen_bits;
    watch.seen_dirty = true;
    watch.reset(0, true);
    const sink: Sink = .{ .queue = queue, .handle = 2 };
    var bits = verified_bits(1, .{0});
    var current: Observation = .{
        .now_ms = 2000,
        .state = .downloading,
        .finished = false,
        .failed = false,
        .metadata_ready = true,
        .announce_pieces = true,
        .verified = &bits,
        .piece_count = 1,
        .tracker = .{
            .announces = 1,
            .failures = 1,
            .error_name = "ConnectionRefused",
            .scrapes = 1,
            .complete = 4,
            .dht_announces = 1,
        },
        .downloaded_bytes = 2000,
        .download_limit_bytes_s = 1000,
    };
    watch.observe(io, &sink, current, &.{});
    var alerts_buffer: [16]Alert = undefined;
    const popped = queue.pop(io, &alerts_buffer).alerts;
    const expected = [_]Kind{
        .state_changed, .tracker_reply, .tracker_error, .scrape_reply, .dht_reply,
        .performance,   .stats,
    };
    try std.testing.expectEqual(expected.len, popped.len);
    for (expected, popped) |kind, alert| try std.testing.expectEqual(kind, alert.kind);
    try std.testing.expectEqualStrings("ConnectionRefused", popped[2].error_name);
    try std.testing.expectEqual(@as(u32, 4), popped[3].payload.scrape.complete);
    const warning = popped[5].payload.performance;
    try std.testing.expectEqual(PerformanceWarning.download_limit_too_low, warning);
    try std.testing.expectEqual(@as(u64, 2000), popped[6].payload.stats.downloaded_bytes);
    try std.testing.expectEqual(@as(u32, 1000), watch.rates.download_bytes_s);
    current.now_ms = 4000;
    current.downloaded_bytes = 4000;
    current.failed = true;
    current.error_name = "NoSpaceLeft";
    watch.observe(io, &sink, current, &.{});
    const second = queue.pop(io, &alerts_buffer).alerts;
    try std.testing.expectEqual(@as(usize, 2), second.len);
    try std.testing.expectEqual(Kind.file_error, second[0].kind);
    try std.testing.expectEqual(Kind.stats, second[1].kind);
    try std.testing.expectEqual(@as(i64, 4000), watch.elapsed_ms(4000));
}

test "alerts watch: a failure before metadata posts metadata_failed then torrent_error" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 16, mask_all);
    const watch = try std.testing.allocator.create(Watch);
    defer std.testing.allocator.destroy(watch);
    var seen_bits: SeenBits = undefined;
    watch.seen_bits = &seen_bits;
    watch.seen_dirty = true;
    watch.reset(0, false);
    const sink: Sink = .{ .queue = queue, .handle = 3 };
    var bits = verified_bits(1, .{0});
    watch.observe(io, &sink, .{
        .now_ms = 10,
        .state = .downloading_metadata,
        .finished = false,
        .failed = true,
        .error_name = "Timeout",
        .metadata_ready = false,
        .announce_pieces = false,
        .verified = &bits,
        .piece_count = 0,
    }, &.{});
    var output: [8]Alert = undefined;
    const popped = queue.pop(io, &output).alerts;
    try std.testing.expectEqual(@as(usize, 2), popped.len);
    try std.testing.expectEqual(Kind.metadata_failed, popped[0].kind);
    try std.testing.expectEqualStrings("Timeout", popped[0].error_name);
    try std.testing.expectEqual(Kind.torrent_error, popped[1].kind);
    try std.testing.expect(queue.wants(.read_piece) and Kind.read_piece.categories() ==
        Category.storage.bit());
}

test "alerts session watch: dht bootstrap blocks external ip listen and port mapping" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 64, mask_all);
    var watch: SessionWatch = .{};
    const sink: Sink = .{ .queue = queue };
    var current: SessionObservation = .{
        .dht_contacts = 3,
        .ip_denied = 2,
        .external_ip = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 7 }, .port = 0 } },
        .listen_failure = "AddressInUse",
    };
    current.portmap.external_ports[0][1] = 6881;
    current.portmap.failures[1] = "GatewayUnreachable";
    watch.observe(io, &sink, current);
    var alerts_buffer: [16]Alert = undefined;
    const popped = queue.pop(io, &alerts_buffer).alerts;
    const expected = [_]Kind{
        .dht_bootstrap, .peer_blocked, .external_ip, .listen_failed, .portmap, .portmap_error,
    };
    try std.testing.expectEqual(expected.len, popped.len);
    for (expected, popped) |kind, alert| try std.testing.expectEqual(kind, alert.kind);
    try std.testing.expectEqual(@as(u32, 2), popped[1].payload.blocked.count);
    try std.testing.expectEqual(@as(u16, 6881), popped[4].payload.portmap.external_port);
    try std.testing.expectEqual(PortmapTransport.upnp, popped[5].payload.portmap.transport);
    watch.observe(io, &sink, current);
    try std.testing.expectEqual(@as(usize, 0), queue.pop(io, &alerts_buffer).alerts.len);
}

test "alerts session watch: IPv6 PCP lane posts portmap and portmap_error as pcp" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 16, mask_all);
    var watch: SessionWatch = .{};
    const sink: Sink = .{ .queue = queue };
    var current: SessionObservation = .{};
    current.portmap.ipv6_external_ports[0] = 26881;
    current.portmap.ipv6_failure = "PortMappingProbeTimeout";
    watch.observe(io, &sink, current);
    var alerts_buffer: [8]Alert = undefined;
    const popped = queue.pop(io, &alerts_buffer).alerts;
    try std.testing.expectEqual(@as(usize, 2), popped.len);
    try std.testing.expectEqual(Kind.portmap, popped[0].kind);
    try std.testing.expectEqual(@as(u16, 26881), popped[0].payload.portmap.external_port);
    try std.testing.expectEqual(PortmapTransport.pcp, popped[0].payload.portmap.transport);
    try std.testing.expectEqual(Kind.portmap_error, popped[1].kind);
    try std.testing.expectEqual(PortmapTransport.pcp, popped[1].payload.portmap.transport);
    watch.observe(io, &sink, current);
    try std.testing.expectEqual(@as(usize, 0), queue.pop(io, &alerts_buffer).alerts.len);
}

test "alerts watch: direct tracker alerts suppress counter replays but keep DHT replies" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 16, mask_all);
    const watch = try std.testing.allocator.create(Watch);
    defer std.testing.allocator.destroy(watch);
    var seen_bits: SeenBits = undefined;
    watch.seen_bits = &seen_bits;
    watch.seen_dirty = true;
    watch.reset(0, true);
    const sink: Sink = .{ .queue = queue, .handle = 3 };
    var bits = verified_bits(1, .{0});
    watch.observe(io, &sink, .{
        .now_ms = 0,
        .state = .downloading_metadata,
        .finished = false,
        .failed = false,
        .metadata_ready = true,
        .announce_pieces = false,
        .verified = &bits,
        .piece_count = 1,
        .tracker = .{ .announces = 2, .failures = 1, .scrapes = 1, .dht_announces = 1 },
        .tracker_direct = true,
    }, &.{});
    var output: [8]Alert = undefined;
    const popped = queue.pop(io, &output).alerts;
    try std.testing.expectEqual(@as(usize, 1), popped.len);
    try std.testing.expectEqual(Kind.dht_reply, popped[0].kind);
}

test "alerts: session stats counters ring bounds outstanding snapshots" {
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    try std.testing.expectEqual(@as(u32, 0), Kind.session_stats.categories());
    try std.testing.expect(!queue.wants(.dht_stats));
    for (0..counters_ring_max + 2) |index| {
        const values = [_]u64{ index, index * 2, 7 };
        queue.post_counters(io, &values);
    }
    try std.testing.expectEqual(@as(u64, counters_ring_max + 2), queue.total(.session_stats));
    var output: [counters_ring_max + 4]Alert = undefined;
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, counters_ring_max + 1), popped.alerts.len);
    var values: [counters_max]u64 = undefined;
    for (popped.alerts[0..counters_ring_max], 0..) |alert, index| {
        try std.testing.expectEqual(Kind.session_stats, alert.kind);
        const reference = alert.payload.counters;
        try std.testing.expectEqual(@as(u32, 3), reference.count);
        const stored = queue.counters_of(io, reference, &values).?;
        try std.testing.expectEqualSlices(u64, &.{ index, index * 2, 7 }, stored);
    }
    const dropped = popped.alerts[counters_ring_max];
    try std.testing.expectEqual(Kind.alerts_dropped, dropped.kind);
    try std.testing.expectEqual(Kind.session_stats.bit(), dropped.payload.dropped.kinds);
    try std.testing.expectEqual(@as(?[]const u64, null), queue.counters_of(
        io,
        .{ .sequence = 0, .count = 1 },
        &values,
    ));
    try std.testing.expectEqual(@as(?[]const u64, null), queue.counters_of(
        io,
        .{ .sequence = 1, .count = counters_max + 1 },
        &values,
    ));
    queue.post_counters(io, &.{42});
    const next = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 1), next.alerts.len);
    const latest = queue.counters_of(io, next.alerts[0].payload.counters, &values).?;
    try std.testing.expectEqualSlices(u64, &.{42}, latest);
}

test "alerts: tally counts masked posts and shrinking releases counter snapshots" {
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    queue.post(io, .{ .kind = .piece_finished, .payload = .{ .piece = 3 } });
    queue.post(io, .{ .kind = .hash_failed, .payload = .{ .piece = 3 } });
    try std.testing.expectEqual(@as(u64, 1), queue.total(.piece_finished));
    try std.testing.expectEqual(@as(u64, 1), queue.total(.hash_failed));
    try std.testing.expectEqual(@as(u32, 0), queue.counters(io).queued);
    try queue.configure(io, 8, mask_all);
    for (0..counters_ring_max) |_| queue.post_counters(io, &.{1});
    try queue.configure(io, 1, mask_all);
    try std.testing.expectEqual(@as(u32, 1), queue.counters_outstanding);
    try queue.configure(io, 8, mask_all);
    queue.post_counters(io, &.{2});
    try std.testing.expectEqual(@as(u32, 2), queue.counters_outstanding);
    try std.testing.expect(Kind.storage_moved_failed.categories() & mask_default != 0);
    try std.testing.expect(Kind.peer_snubbed.categories() == Category.peer.bit());
}

test "alerts watch: direct pieces and failures are tracked without duplicate posts" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 64, mask_all);
    const watch = try std.testing.allocator.create(Watch);
    defer std.testing.allocator.destroy(watch);
    var seen_bits: SeenBits = undefined;
    watch.seen_bits = &seen_bits;
    watch.seen_dirty = true;
    watch.reset(0, true);
    const sink: Sink = .{ .queue = queue, .handle = 1 };
    const files = [_]FileSpan{.{ .first_piece = 0, .end_piece = 2 }};
    var bits = verified_bits(1, .{0xc0});
    watch.observe(io, &sink, .{
        .now_ms = 10,
        .state = .downloading,
        .finished = false,
        .failed = true,
        .error_name = "NoSpaceLeft",
        .metadata_ready = true,
        .announce_pieces = true,
        .pieces_direct = true,
        .failure_direct = true,
        .verified = &bits,
        .piece_count = 2,
    }, &files);
    var kinds: [32]Kind = undefined;
    try std.testing.expectEqualSlices(Kind, &.{.state_changed}, drain_kinds(queue, &kinds));
    try std.testing.expect(watch.files_done[0] & 0x80 != 0);
}

test "alerts watch: torrent_finished waits for direct piece alerts in flight" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 64, mask_all);
    const watch = try std.testing.allocator.create(Watch);
    defer std.testing.allocator.destroy(watch);
    var seen_bits: SeenBits = undefined;
    watch.seen_bits = &seen_bits;
    watch.seen_dirty = true;
    watch.reset(0, true);
    const sink: Sink = .{ .queue = queue, .handle = 1 };
    const files = [_]FileSpan{.{ .first_piece = 0, .end_piece = 1 }};
    var bits = verified_bits(1, .{0x80});
    var observation: Observation = .{
        .now_ms = 10,
        .state = .downloading,
        .finished = true,
        .failed = false,
        .metadata_ready = true,
        .announce_pieces = true,
        .pieces_direct = true,
        .direct_alerts_pending = true,
        .verified = &bits,
        .piece_count = 1,
    };
    watch.observe(io, &sink, observation, &files);
    var kinds: [32]Kind = undefined;
    try std.testing.expectEqualSlices(Kind, &.{.state_changed}, drain_kinds(queue, &kinds));
    observation.direct_alerts_pending = false;
    watch.observe(io, &sink, observation, &files);
    try std.testing.expectEqualSlices(Kind, &.{.torrent_finished}, drain_kinds(queue, &kinds));
    watch.observe(io, &sink, observation, &files);
    try std.testing.expectEqualSlices(Kind, &.{}, drain_kinds(queue, &kinds));
}

test "alerts: kinds above 63 keep their categories and appear in the dropped mask" {
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    try queue.configure(io, 1, mask_of(&.{ .block_progress, .dht }));
    try std.testing.expect(queue.wants(.block_finished));
    try std.testing.expect(queue.wants(.dht_immutable_item));
    try std.testing.expect(!queue.wants(.incoming_connection));
    const block: Payload = .{ .block = .{ .piece = 1, .block = 2 } };
    queue.post(io, .{ .kind = .block_finished, .payload = block });
    queue.post(io, .{ .kind = .dht_immutable_item, .payload = .{ .dht_item = .{} } });
    var output: [4]Alert = undefined;
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 2), popped.alerts.len);
    try std.testing.expectEqual(Kind.alerts_dropped, popped.alerts[1].kind);
    const dropped = popped.alerts[1].payload.dropped;
    try std.testing.expectEqual(Kind.dht_immutable_item.bit(), dropped.kinds);
}

test "alerts session watch: service failures post lsd_error i2p socks5 and udp_error once" {
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    try queue.configure(io, 16, mask_all);
    var watch: SessionWatch = .{};
    const sink: Sink = .{ .queue = queue };
    const failing: SessionObservation = .{
        .lsd_failure = "AddressInUse",
        .i2p_failure = "SamUnavailable",
        .socks5_failure = "ProxyUdpAssociateFailed",
        .udp_errors = 2,
    };
    watch.observe(io, &sink, failing);
    watch.observe(io, &sink, failing);
    var output: [8]Alert = undefined;
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 4), popped.alerts.len);
    try std.testing.expectEqual(Kind.lsd_error, popped.alerts[0].kind);
    try std.testing.expectEqualStrings("AddressInUse", popped.alerts[0].error_name);
    try std.testing.expectEqual(Kind.i2p, popped.alerts[1].kind);
    try std.testing.expectEqual(Kind.socks5, popped.alerts[2].kind);
    try std.testing.expectEqual(Kind.udp_error, popped.alerts[3].kind);
}

test "alerts session watch: proxy associations post refusal loss and recovery with source" {
    const queue = try std.testing.allocator.create(Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    try queue.configure(io, 16, mask_all);
    var watch: SessionWatch = .{};
    const sink: Sink = .{ .queue = queue };
    const refused: association_state.Status = .{
        .state = .retrying,
        .last_error = error.ProxyUdpAssociateFailed,
        .retries = 2,
    };
    watch.observe(io, &sink, .{ .proxy_dht = refused });
    watch.observe(io, &sink, .{ .proxy_dht = .{ .state = .retrying, .retries = 3 } });
    watch.observe(io, &sink, .{ .proxy_dht = .{ .state = .up, .retries = 3 } });
    watch.observe(io, &sink, .{
        .proxy_dht = .{ .state = .up, .retries = 3 },
        .proxy_utp = .{ .state = .retrying, .last_error = error.AssociationClosed, .retries = 1 },
    });
    var output: [8]Alert = undefined;
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 3), popped.alerts.len);
    try std.testing.expectEqual(Kind.socks5, popped.alerts[0].kind);
    try std.testing.expectEqualStrings("ProxyUdpAssociateFailed", popped.alerts[0].error_name);
    const first = popped.alerts[0].payload.proxy;
    try std.testing.expectEqual(association_state.Source.dht, first.source);
    try std.testing.expectEqual(association_state.State.retrying, first.state);
    try std.testing.expectEqual(@as(u32, 2), first.retries);
    try std.testing.expectEqual(Kind.socks5, popped.alerts[1].kind);
    try std.testing.expectEqualStrings("", popped.alerts[1].error_name);
    try std.testing.expectEqual(association_state.State.up, popped.alerts[1].payload.proxy.state);
    try std.testing.expectEqual(Kind.udp_error, popped.alerts[2].kind);
    const lost = popped.alerts[2].payload.proxy;
    try std.testing.expectEqual(association_state.Source.utp, lost.source);
}
