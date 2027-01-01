const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const udp = @import("udp.zig");
const http_response = @import("http_response.zig");
const monitor_module = @import("monitor.zig");
const alerts = @import("../session/alerts.zig");
const tracker_url = @import("url.zig");
const tiers = @import("tiers.zig");

pub const message_bytes_max = http_response.message_bytes_max;
pub const tracker_id_bytes_max = http_response.tracker_id_bytes_max;

pub const MessageKind = enum(u8) { none, warning, failure };

pub const Entry = struct {
    announces: u32 = 0,
    failures: u32 = 0,
    last_peers: u32 = 0,
    seeders: u32 = 0,
    leechers: u32 = 0,
    interval_seconds: u32 = 0,
    min_interval_seconds: u32 = 0,
    error_code: u16 = 0,
    message_kind: MessageKind = .none,
    message_len: u16 = 0,
    message: [message_bytes_max]u8 = undefined,
    tracker_id_len: u16 = 0,
    tracker_id: [tracker_id_bytes_max]u8 = undefined,
    tracker_id_received: bool = false,
    scrape: ?monitor_module.Swarm = null,
    scrapes: u32 = 0,
    scrape_failures: u32 = 0,
    scrape_next_ms: i64 = 0,
    scrape_failed_rounds: u8 = 0,
    scrape_unsupported: bool = false,

    pub fn record_success(self: *Entry, response: udp.Announce) void {
        std.debug.assert(response.peers.len <= std.math.maxInt(u32));
        self.announces +|= 1;
        self.last_peers = @intCast(response.peers.len);
        self.seeders = response.seeders;
        self.leechers = response.leechers;
        self.interval_seconds = response.interval_seconds;
        self.min_interval_seconds = response.min_interval_seconds;
        self.error_code = 0;
        self.tracker_id_received = response.tracker_id.len != 0;
        if (response.tracker_id.len != 0) {
            self.keep_tracker_id(response.tracker_id);
        }
        if (response.warning_message.len == 0) {
            self.set_message(.none, &.{});
        } else self.set_message(.warning, response.warning_message);
    }

    pub fn record_failure(self: *Entry, failure: anyerror, reason: []const u8) void {
        self.failures +|= 1;
        self.error_code = @intFromError(failure);
        self.set_message(if (reason.len == 0) .none else .failure, reason);
    }

    pub fn record_scrape(self: *Entry, swarm: monitor_module.Swarm) void {
        self.scrape = swarm;
        self.scrapes +|= 1;
        self.scrape_failed_rounds = 0;
    }

    pub fn keep_tracker_id(self: *Entry, tracker_id: []const u8) void {
        const length = @min(tracker_id.len, tracker_id_bytes_max);
        @memcpy(self.tracker_id[0..length], tracker_id[0..length]);
        self.tracker_id_len = @intCast(length);
    }

    pub fn tracker_id_bytes(self: *const Entry) []const u8 {
        return self.tracker_id[0..self.tracker_id_len];
    }

    pub fn message_bytes(self: *const Entry) []const u8 {
        return self.message[0..self.message_len];
    }

    pub fn error_name(self: *const Entry) []const u8 {
        if (self.error_code == 0) return "";
        return @errorName(@errorFromInt(self.error_code));
    }

    fn set_message(self: *Entry, kind: MessageKind, text: []const u8) void {
        const length = @min(text.len, message_bytes_max);
        @memcpy(self.message[0..length], text[0..length]);
        self.message_len = @intCast(length);
        self.message_kind = kind;
    }
};

pub const Status = struct {
    url: []const u8,
    tier: u8,
    tracker_index: u8,
    address: Io.net.IpAddress,
    next_announce_ms: i64,
    min_announce_ms: i64,
    failed_rounds: u8,
    retired: bool,
    started: bool,
    completed_sent: bool,
    working: bool,
    updating: bool,
    entry: Entry,

    pub fn next_announce_in_ms(self: *const Status, now_ms: i64) i64 {
        return @max(self.next_announce_ms -| now_ms, 0);
    }
};

pub const Alerting = struct {
    sink: ?*const alerts.Sink,

    pub fn announcing(self: Alerting, io: Io, tracker_index: u8, event: u32) void {
        const sink = self.sink orelse return;
        sink.post(io, .tracker_announce, .{ .tracker = .{
            .tracker_index = tracker_index,
            .event = @intCast(@min(event, std.math.maxInt(u8))),
        } });
    }

    pub fn announced(self: Alerting, io: Io, entry: *const Entry, tracker_index: u8) void {
        const sink = self.sink orelse return;
        const payload: alerts.Payload = .{ .tracker = .{
            .num_peers = entry.last_peers,
            .announces = entry.announces,
            .failures = entry.failures,
            .tracker_index = tracker_index,
            .seeds = entry.seeders,
            .leechers = entry.leechers,
            .interval_s = entry.interval_seconds,
        } };
        sink.post(io, .tracker_reply, payload);
        if (entry.tracker_id_received) sink.post(io, .trackerid, payload);
        if (entry.message_kind == .warning) {
            sink.post_error(io, .tracker_warning, error.TrackerWarning, payload);
        }
    }

    pub fn failed(
        self: Alerting,
        io: Io,
        entry: *const Entry,
        tracker_index: u8,
        failure: anyerror,
    ) void {
        const sink = self.sink orelse return;
        sink.post_error(io, .tracker_error, failure, .{ .tracker = .{
            .announces = entry.announces,
            .failures = entry.failures,
            .tracker_index = tracker_index,
            .seeds = entry.seeders,
            .leechers = entry.leechers,
            .interval_s = entry.interval_seconds,
        } });
    }

    pub fn scraped(self: Alerting, io: Io, swarm: monitor_module.Swarm, tracker_index: u8) void {
        const sink = self.sink orelse return;
        sink.post(io, .scrape_reply, .{ .scrape = .{
            .complete = swarm.complete,
            .incomplete = swarm.incomplete,
            .downloaded = swarm.downloaded,
            .tracker_index = tracker_index,
        } });
    }

    pub fn scrape_failed(self: Alerting, io: Io, failure: anyerror, tracker_index: u8) void {
        const sink = self.sink orelse return;
        sink.post_error(io, .scrape_failed, failure, .{ .scrape = .{
            .complete = 0,
            .incomplete = 0,
            .downloaded = 0,
            .tracker_index = tracker_index,
        } });
    }
};

pub const records_max = tiers.trackers_max;
pub const urls_bytes_max = tiers.urls_bytes_max;
pub const url_bytes_max = tracker_url.url_bytes_max;

pub const Published = struct {
    status: Status,
    url: [url_bytes_max]u8,
    url_len: u16,
    info_hash_v2: bool = false,

    pub fn url_text(self: *const Published) []const u8 {
        return self.url[0..self.url_len];
    }
};

pub const Added = tiers.Entry;

pub const Taken = struct { replace: bool, added: []const Added };

pub const Text = struct { url: []const u8, message: []const u8 };

pub const Board = struct {
    mutex: Io.Mutex = .init,
    pending_flag: std.atomic.Value(bool) = .init(false),
    published_len: u8 = 0,
    replaced: bool = false,
    bank: u1 = 0,
    bank_used: u8 = 0,
    pending_len: u8 = 0,
    replace_pending: bool = false,
    consumers: std.atomic.Value(u32) = .init(0),
    storage: *Storage = undefined,

    const Bank = struct {
        tiers: [records_max]u8 = undefined,
        ends: [records_max]u16 = undefined,
        urls: [urls_bytes_max]u8 = undefined,

        fn start(self: *const Bank, index: usize) usize {
            return if (index == 0) 0 else self.ends[index - 1];
        }

        fn entry(self: *const Bank, index: usize) Added {
            return .{
                .url = self.urls[self.start(index)..self.ends[index]],
                .tier = self.tiers[index],
            };
        }
    };

    pub const Storage = struct {
        published: [records_max]Status = undefined,
        published_urls: [urls_bytes_max]u8 = undefined,
        banks: [2]Bank = undefined,
    };

    pub fn attach(self: *Board, storage: *Storage) void {
        self.storage = storage;
    }

    pub fn enter_consumer(self: *Board) void {
        _ = self.consumers.fetchAdd(1, .acq_rel);
    }

    pub fn leave_consumer(self: *Board) void {
        const previous = self.consumers.fetchSub(1, .acq_rel);
        std.debug.assert(previous != 0);
    }

    pub fn consumed(self: *const Board) bool {
        return self.consumers.load(.acquire) != 0;
    }

    pub fn reset(self: *Board) void {
        self.mutex = .init;
        self.pending_flag.store(false, .release);
        self.published_len = 0;
        self.bank = 0;
        self.bank_used = 0;
        self.pending_len = 0;
        self.replace_pending = false;
        self.replaced = false;
    }

    pub fn requeue(self: *Board, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.pending_len = self.bank_used;
        self.replace_pending = self.replaced;
        self.pending_flag.store(self.pending_len != 0 or self.replaced, .release);
    }

    pub fn has_pending(self: *const Board) bool {
        return self.pending_flag.load(.acquire);
    }

    pub fn add(self: *Board, io: Io, url: []const u8, tier: u8) ![]const u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.add_locked(url, tier);
    }

    pub fn replace(
        self: *Board,
        io: Io,
        entries: []const Added,
        stored: *[records_max]Added,
    ) ![]const Added {
        if (entries.len > records_max) return error.TooManyTrackers;
        var urls_bytes: usize = 0;
        for (entries) |entry| {
            try validate_url(entry.url);
            urls_bytes += entry.url.len;
        }
        if (urls_bytes > urls_bytes_max) return error.TooManyTrackers;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.replace_pending) return error.TrackerUpdatePending;
        self.bank +%= 1;
        self.bank_used = 0;
        self.pending_len = 0;
        self.published_len = 0;
        self.replace_pending = true;
        self.replaced = true;
        self.pending_flag.store(true, .release);
        for (entries) |entry| _ = try self.add_locked(entry.url, entry.tier);
        return self.copy_pending(stored);
    }

    fn add_locked(self: *Board, url: []const u8, tier: u8) ![]const u8 {
        try validate_url(url);
        const bank = &self.storage.banks[self.bank];
        for (0..self.bank_used) |index| {
            const known = bank.entry(index).url;
            if (std.mem.eql(u8, known, url)) return known;
        }
        if (self.bank_used == records_max) return error.TooManyTrackers;
        const start = bank.start(self.bank_used);
        if (url.len > urls_bytes_max - start) return error.TooManyTrackers;
        const stored = bank.urls[start..][0..url.len];
        @memcpy(stored, url);
        bank.ends[self.bank_used] = @intCast(start + url.len);
        bank.tiers[self.bank_used] = tier;
        self.bank_used += 1;
        self.pending_len += 1;
        self.pending_flag.store(true, .release);
        return stored;
    }

    fn copy_pending(self: *const Board, output: *[records_max]Added) []const Added {
        std.debug.assert(self.pending_len <= self.bank_used);
        const bank = &self.storage.banks[self.bank];
        const first = self.bank_used - self.pending_len;
        for (output[0..self.pending_len], first..) |*added, index| added.* = bank.entry(index);
        return output[0..self.pending_len];
    }

    pub fn take(self: *Board, io: Io, output: *[records_max]Added) Taken {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const taken: Taken = .{
            .replace = self.replace_pending,
            .added = self.copy_pending(output),
        };
        self.pending_len = 0;
        self.replace_pending = false;
        self.pending_flag.store(false, .release);
        return taken;
    }

    pub fn publish(self: *Board, io: Io, statuses: []const Status) void {
        std.debug.assert(statuses.len <= records_max);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.replace_pending) return;
        const storage = self.storage;
        var count: usize = 0;
        var urls_bytes: usize = 0;
        for (statuses) |*status| {
            const source = status.url[0..@min(status.url.len, url_bytes_max)];
            const url = published_url(storage.published[0..count], source) orelse stored: {
                if (source.len > urls_bytes_max - urls_bytes) break;
                const copy = storage.published_urls[urls_bytes..][0..source.len];
                @memcpy(copy, source);
                urls_bytes += source.len;
                break :stored copy;
            };
            storage.published[count] = status.*;
            storage.published[count].url = url;
            count += 1;
        }
        self.published_len = @intCast(count);
    }

    fn published_url(published: []const Status, url: []const u8) ?[]const u8 {
        for (published) |*status| if (std.mem.eql(u8, status.url, url)) return status.url;
        return null;
    }

    pub fn read(self: *Board, io: Io, output: *[records_max]Published) []Published {
        return self.read_bounded(io, output);
    }

    pub fn read_bounded(self: *Board, io: Io, output: []Published) []Published {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const count = @min(self.published_len, output.len);
        for (self.storage.published[0..count], output[0..count]) |*status, *entry| {
            @memcpy(entry.url[0..status.url.len], status.url);
            entry.url_len = @intCast(status.url.len);
            entry.info_hash_v2 = false;
            entry.status = status.*;
            entry.status.url = entry.url_text();
        }
        return output[0..count];
    }

    pub fn next_announce_ms(self: *Board, io: Io) ?i64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var earliest_ms: ?i64 = null;
        for (self.storage.published[0..self.published_len]) |*status| {
            if (status.retired or !status.started) continue;
            if (status.next_announce_ms == std.math.maxInt(i64)) continue;
            earliest_ms = @min(earliest_ms orelse status.next_announce_ms, status.next_announce_ms);
        }
        return earliest_ms;
    }

    pub fn lookup(
        self: *Board,
        io: Io,
        tracker_index: u8,
        url_output: []u8,
        message_output: []u8,
    ) ?Text {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.storage.published[0..self.published_len]) |*status| {
            if (status.tracker_index != tracker_index) continue;
            const url_len = @min(status.url.len, url_output.len);
            @memcpy(url_output[0..url_len], status.url[0..url_len]);
            const message = status.entry.message_bytes();
            const message_len = @min(message.len, message_output.len);
            @memcpy(message_output[0..message_len], message[0..message_len]);
            return .{ .url = url_output[0..url_len], .message = message_output[0..message_len] };
        }
        return null;
    }
};

fn validate_url(url: []const u8) !void {
    if (url.len == 0 or url.len > url_bytes_max) return error.InvalidTrackerUrl;
    if (!std.unicode.utf8ValidateSlice(url) or std.mem.indexOfScalar(u8, url, 0) != null)
        return error.InvalidTrackerUrl;
}

test "tracker status: warnings failures and tracker id follow BEP 3 retention" {
    var entry: Entry = .{};
    entry.record_success(.{
        .interval_seconds = 60,
        .min_interval_seconds = 30,
        .leechers = 2,
        .seeders = 3,
        .peers = &.{},
        .warning_message = "busy",
        .tracker_id = "abc",
    });
    try std.testing.expectEqual(MessageKind.warning, entry.message_kind);
    try std.testing.expectEqualStrings("busy", entry.message_bytes());
    try std.testing.expectEqualStrings("abc", entry.tracker_id_bytes());
    entry.record_success(.{ .interval_seconds = 60, .leechers = 0, .seeders = 0, .peers = &.{} });
    try std.testing.expectEqual(MessageKind.none, entry.message_kind);
    try std.testing.expectEqualStrings("abc", entry.tracker_id_bytes());
    entry.record_failure(error.TrackerFailure, "denied");
    try std.testing.expectEqual(MessageKind.failure, entry.message_kind);
    try std.testing.expectEqualStrings("denied", entry.message_bytes());
    try std.testing.expectEqualStrings("TrackerFailure", entry.error_name());
    entry.record_failure(error.Timeout, "");
    try std.testing.expectEqual(MessageKind.none, entry.message_kind);
    try std.testing.expectEqual(@as(u32, 2), entry.announces);
    try std.testing.expectEqual(@as(u32, 2), entry.failures);
}

test "tracker status: alerts carry peers counts warnings and scrape results" {
    const queue = try std.testing.allocator.create(alerts.Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    try queue.configure(io, 16, alerts.mask_all);
    const sink: alerts.Sink = .{ .queue = queue, .handle = 4 };
    const alerting: Alerting = .{ .sink = &sink };
    var entry: Entry = .{};
    const peers = [_]udp.Peer{.{ .ipv4 = .{ .address = .{ 10, 0, 0, 1 }, .port = 1 } }};
    entry.record_success(.{
        .interval_seconds = 1,
        .leechers = 0,
        .seeders = 0,
        .peers = &peers,
        .warning_message = "w",
    });
    alerting.announced(io, &entry, 3);
    entry.record_failure(error.TrackerFailure, "x");
    alerting.failed(io, &entry, 3, error.TrackerFailure);
    const swarm: monitor_module.Swarm = .{
        .complete = 1,
        .incomplete = 2,
        .downloaded = 3,
        .observed_ms = 4,
    };
    alerting.scraped(io, swarm, 2);
    alerting.scrape_failed(io, error.ScrapeUnsupported, 2);
    var output: [8]alerts.Alert = undefined;
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 5), popped.alerts.len);
    try std.testing.expectEqual(alerts.Kind.tracker_reply, popped.alerts[0].kind);
    try std.testing.expectEqual(@as(u32, 1), popped.alerts[0].payload.tracker.num_peers);
    try std.testing.expectEqual(@as(u8, 3), popped.alerts[0].payload.tracker.tracker_index);
    try std.testing.expectEqual(@as(u32, 1), popped.alerts[0].payload.tracker.interval_s);
    try std.testing.expectEqual(@as(u8, 2), popped.alerts[4].payload.scrape.tracker_index);
    try std.testing.expectEqual(alerts.Kind.tracker_warning, popped.alerts[1].kind);
    try std.testing.expectEqual(alerts.Kind.tracker_error, popped.alerts[2].kind);
    try std.testing.expectEqualStrings("TrackerFailure", popped.alerts[2].error_name);
    try std.testing.expectEqual(@as(u32, 2), popped.alerts[3].payload.scrape.incomplete);
    try std.testing.expectEqual(alerts.Kind.scrape_failed, popped.alerts[4].kind);
    try std.testing.expectEqual(@as(u32, 4), popped.alerts[4].handle);
    alerting.announcing(io, 5, @backingInt(udp.Event.started));
    const announced = queue.pop(io, &output).alerts;
    try std.testing.expectEqual(alerts.Kind.tracker_announce, announced[0].kind);
    try std.testing.expectEqual(@as(u8, 5), announced[0].payload.tracker.tracker_index);
    try std.testing.expectEqual(@as(u8, 2), announced[0].payload.tracker.event);
    const disabled: Alerting = .{ .sink = null };
    disabled.announced(io, &entry, 0);
}

test "tracker board: runtime additions replacement banks and published copies are bounded" {
    const io = testing_io;
    const board = try std.testing.allocator.create(Board);
    defer std.testing.allocator.destroy(board);
    const storage = try std.testing.allocator.create(Board.Storage);
    defer std.testing.allocator.destroy(storage);
    board.attach(storage);
    board.reset();
    const stored = try board.add(io, "udp://127.0.0.1:1", 0);
    try std.testing.expectEqual(stored.ptr, (try board.add(io, "udp://127.0.0.1:1", 0)).ptr);
    try std.testing.expectError(error.InvalidTrackerUrl, board.add(io, "", 0));
    try std.testing.expect(board.has_pending());
    var added: [records_max]Added = undefined;
    const first = board.take(io, &added);
    try std.testing.expect(!first.replace);
    try std.testing.expectEqual(@as(usize, 1), first.added.len);
    try std.testing.expect(!board.has_pending());
    try std.testing.expectEqualStrings("udp://127.0.0.1:1", first.added[0].url);
    var kept: [records_max]Added = undefined;
    const replacement = [_]Added{.{ .url = "http://127.0.0.1:2/announce", .tier = 1 }};
    const replaced = try board.replace(io, &replacement, &kept);
    try std.testing.expectEqual(@as(usize, 1), replaced.len);
    try std.testing.expectError(error.TrackerUpdatePending, board.replace(io, &.{}, &kept));
    const second = board.take(io, &added);
    try std.testing.expect(second.replace);
    try std.testing.expectEqual(@as(u8, 1), second.added[0].tier);
    board.requeue(io);
    const replayed = board.take(io, &added);
    try std.testing.expect(replayed.replace);
    try std.testing.expectEqualStrings("http://127.0.0.1:2/announce", replayed.added[0].url);
    var status: Status = .{
        .url = "udp://x:1",
        .tier = 0,
        .tracker_index = 4,
        .address = .{ .ip4 = .loopback(1) },
        .next_announce_ms = 0,
        .min_announce_ms = 0,
        .failed_rounds = 0,
        .retired = false,
        .started = true,
        .completed_sent = false,
        .working = true,
        .updating = false,
        .entry = .{},
    };
    status.entry.record_success(.{
        .interval_seconds = 1,
        .leechers = 0,
        .seeders = 0,
        .peers = &.{},
        .warning_message = "slow",
    });
    board.publish(io, &.{status});
    var read_buffer: [records_max]Published = undefined;
    const read = board.read(io, &read_buffer);
    try std.testing.expectEqualStrings("udp://x:1", read[0].status.url);
    var url: [8]u8 = undefined;
    var message: [16]u8 = undefined;
    const text = board.lookup(io, 4, &url, &message).?;
    try std.testing.expectEqualStrings("udp://x:", text.url);
    try std.testing.expectEqualStrings("slow", text.message);
    try std.testing.expect(board.lookup(io, 5, &url, &message) == null);
    for (0..records_max - 1) |index| {
        var name: [32]u8 = undefined;
        const filler = try std.fmt.bufPrint(&name, "udp://127.0.0.1:{d}", .{index + 10});
        _ = try board.add(io, filler, 0);
    }
    try std.testing.expectError(error.TooManyTrackers, board.add(io, "udp://127.0.0.1:99", 0));
    const oversized: [records_max + 1]Added = @splat(.{ .url = "udp://a:1", .tier = 0 });
    try std.testing.expectError(error.TooManyTrackers, board.replace(io, &oversized, &kept));
}

test "tracker board: the URL budget rejects a replacement without dropping the current list" {
    const io = testing_io;
    const board = try std.testing.allocator.create(Board);
    defer std.testing.allocator.destroy(board);
    const storage = try std.testing.allocator.create(Board.Storage);
    defer std.testing.allocator.destroy(storage);
    board.attach(storage);
    board.reset();
    _ = try board.add(io, "udp://a:1", 0);
    const long: [url_bytes_max]u8 = @splat('u');
    var kept: [records_max]Added = undefined;
    const filled = urls_bytes_max / url_bytes_max;
    const oversized: [filled + 1]Added = @splat(.{ .url = &long, .tier = 0 });
    try std.testing.expectError(error.TooManyTrackers, board.replace(io, &oversized, &kept));
    var added: [records_max]Added = undefined;
    const taken = board.take(io, &added);
    try std.testing.expect(!taken.replace);
    try std.testing.expectEqualStrings("udp://a:1", taken.added[0].url);
    var urls: [filled][url_bytes_max]u8 = undefined;
    for (&urls, 0..) |*url, index| {
        url.* = long;
        url[0] = 'a' + @as(u8, @intCast(index));
        if (index + 1 == filled) break;
        _ = try board.add(io, url, @intCast(index));
    }
    try std.testing.expectError(error.TooManyTrackers, board.add(io, &urls[filled - 1], 0));
    _ = try board.add(io, "udp://b:1", 7);
    const appended = board.take(io, &added);
    try std.testing.expectEqual(@as(usize, filled), appended.added.len);
    try std.testing.expectEqualStrings("udp://b:1", appended.added[filled - 1].url);
    try std.testing.expectEqual(@as(u8, 7), appended.added[filled - 1].tier);
}

test "tracker board: addresses of one tracker share its published URL bytes" {
    const io = testing_io;
    const board = try std.testing.allocator.create(Board);
    defer std.testing.allocator.destroy(board);
    const storage = try std.testing.allocator.create(Board.Storage);
    defer std.testing.allocator.destroy(storage);
    board.attach(storage);
    board.reset();
    const distinct = urls_bytes_max / url_bytes_max;
    var urls: [distinct][url_bytes_max]u8 = @splat(@splat('u'));
    var statuses: [2 * distinct]Status = undefined;
    for (&urls, 0..) |*url, index| {
        url[0] = 'a' + @as(u8, @intCast(index));
        for (0..2) |address| statuses[2 * index + address] = .{
            .url = url,
            .tier = @intCast(index),
            .tracker_index = @intCast(2 * index + address),
            .address = .{ .ip4 = .loopback(1) },
            .next_announce_ms = 0,
            .min_announce_ms = 0,
            .failed_rounds = 0,
            .retired = false,
            .started = true,
            .completed_sent = false,
            .working = true,
            .updating = false,
            .entry = .{},
        };
    }
    board.publish(io, &statuses);
    const output = try std.testing.allocator.create([records_max]Published);
    defer std.testing.allocator.destroy(output);
    const read = board.read(io, output);
    try std.testing.expectEqual(statuses.len, read.len);
    for (read, 0..) |*entry, index|
        try std.testing.expectEqualStrings(&urls[index / 2], entry.status.url);
}

test "tracker status: a tracker id in the response posts trackerid after tracker_reply" {
    const queue = try std.testing.allocator.create(alerts.Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    const io = testing_io;
    try queue.configure(io, 16, alerts.mask_all);
    const sink: alerts.Sink = .{ .queue = queue, .handle = 2 };
    const alerting: Alerting = .{ .sink = &sink };
    var entry: Entry = .{};
    entry.record_success(.{
        .interval_seconds = 1,
        .leechers = 0,
        .seeders = 0,
        .peers = &.{},
        .tracker_id = "id-1",
    });
    alerting.announced(io, &entry, 1);
    entry.record_success(.{ .interval_seconds = 1, .leechers = 0, .seeders = 0, .peers = &.{} });
    alerting.announced(io, &entry, 1);
    var output: [8]alerts.Alert = undefined;
    const popped = queue.pop(io, &output);
    try std.testing.expectEqual(@as(usize, 3), popped.alerts.len);
    try std.testing.expectEqual(alerts.Kind.trackerid, popped.alerts[1].kind);
    try std.testing.expectEqual(@as(u8, 1), popped.alerts[1].payload.tracker.tracker_index);
    try std.testing.expectEqualStrings("id-1", entry.tracker_id_bytes());
}
