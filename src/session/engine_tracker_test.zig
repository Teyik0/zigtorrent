const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const alerts = @import("alerts.zig");
const network_settings = @import("network_settings.zig");
const script = @import("../tracker/download_lifecycle_test.zig");
const http_gate = @import("../tracker/http_gate.zig");
const places_test = @import("../tracker/http_gate_test.zig");
const race_test = @import("../tracker/race_test.zig");
const reputation = @import("../tracker/reputation.zig");
const SlowHttpTracker = @import("../tracker/farewell_test.zig").SlowHttpTracker;

const Engine = engine_module.Engine;
const poll_ms = 20;
const polls_max = 400;
const info_hash_hex = "1111111111111111111111111111111111111111";
const info_hash: [20]u8 = @splat(0x11);
const dead_udp = "udp://127.0.0.1:1";
const announce_warning = "d8:intervali1800e5:peers0:10:tracker id3:abc" ++
    "15:warning message4:busye";
const announce_plain = "d8:intervali1800e5:peers0:e";
const scrape_body = "d5:filesd20:" ++ info_hash ++
    "d8:completei5e10:downloadedi6e10:incompletei7eeee";

const UdpTracker = struct {
    socket: Io.net.Socket,
    announces: std.atomic.Value(u32) = .init(0),
    scrapes: std.atomic.Value(u32) = .init(0),

    fn open(io: Io) !UdpTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    fn serve(self: *UdpTracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        while (true) {
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(15000) },
            });
            if (message.data.len < 16) continue;
            var reply: [32]u8 = @splat(0);
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            std.mem.writeInt(u32, reply[0..4], action, .big);
            @memcpy(reply[4..8], message.data[12..16]);
            const length: usize = switch (action) {
                0 => connect: {
                    std.mem.writeInt(u64, reply[8..16], 99, .big);
                    break :connect 16;
                },
                1 => announce: {
                    _ = self.announces.fetchAdd(1, .acq_rel);
                    std.mem.writeInt(u32, reply[8..12], 1800, .big);
                    break :announce 20;
                },
                2 => scrape: {
                    std.mem.writeInt(u32, reply[8..12], 5, .big);
                    std.mem.writeInt(u32, reply[12..16], 6, .big);
                    std.mem.writeInt(u32, reply[16..20], 7, .big);
                    _ = self.scrapes.fetchAdd(1, .acq_rel);
                    break :scrape 20;
                },
                else => continue,
            };
            try self.socket.sendTimeout(io, &message.from, reply[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }

    fn url(self: *const UdpTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "udp://{f}", .{self.socket.address});
    }
};

const Tuning = struct {
    auto_scrape_interval_s: ?u32 = null,
    min_announce_interval_s: ?u32 = null,
    transfers_limit: u16 = engine_module.transfers_max,
    race_head_start_ms: ?i64 = null,
    source_timeout_ms: u32 = 1000,
};

const Fixture = struct {
    engine: Engine,
    entries: [engine_module.tracker_list_max]engine_module.TrackerEntry,
    alerts: [alerts.pop_max]alerts.Alert,
    uri: [1024]u8,
    path: [engine_module.path_bytes_max]u8,
    started: u32,

    fn open(trackers: []const []const u8, directory: *std.testing.TmpDir) !*Fixture {
        return open_tuned(trackers, directory, .{});
    }

    fn open_tuned(
        trackers: []const []const u8,
        directory: *std.testing.TmpDir,
        tuning: Tuning,
    ) !*Fixture {
        const io = testing_io;
        const fixture = try std.testing.allocator.create(Fixture);
        fixture.path = @splat(0);
        errdefer std.testing.allocator.destroy(fixture);
        fixture.engine.prepare();
        try fixture.engine.init_with_options(.{ .transfers_limit = tuning.transfers_limit });
        errdefer fixture.engine.deinit();
        if (tuning.race_head_start_ms) |value| fixture.engine.tracker_race.head_start_ms = value;
        var settings = fixture.engine.session_settings();
        settings.alert_mask = alerts.mask_all;
        if (tuning.auto_scrape_interval_s) |value| settings.tracker.auto_scrape_interval_s = value;
        if (tuning.min_announce_interval_s) |value|
            settings.tracker.min_announce_interval_s = value;
        try fixture.engine.apply_settings(settings);
        var writer: Io.Writer = .fixed(&fixture.uri);
        try writer.writeAll("magnet:?xt=urn:btih:" ++ info_hash_hex);
        for (trackers) |tracker| {
            try writer.writeAll("&tr=");
            for (tracker) |byte| switch (byte) {
                ':' => try writer.writeAll("%3A"),
                '/' => try writer.writeAll("%2F"),
                '?' => try writer.writeAll("%3F"),
                '=' => try writer.writeAll("%3D"),
                else => try writer.writeByte(byte),
            };
        }
        const uri_len = writer.buffered().len;
        var root: [engine_module.path_bytes_max]u8 = undefined;
        const root_len = try directory.dir.realPath(io, &root);
        const path = try std.fmt.bufPrint(&fixture.path, "{s}/out", .{root[0..root_len]});
        fixture.started = try fixture.engine.start(.{
            .magnet = fixture.uri[0..uri_len],
            .output_path = path,
            .keep_discovering = true,
            .timeout_ms = 30000,
            .source_timeout_ms = tuning.source_timeout_ms,
        });
        return fixture;
    }

    fn add(self: *Fixture, tracker: []const u8, digit: u8) !u32 {
        var uri: [256]u8 = undefined;
        const digits: [40]u8 = @splat(digit);
        const magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&tr={s}", .{
            digits, tracker,
        });
        var root: [engine_module.path_bytes_max]u8 = undefined;
        const first = std.mem.sliceTo(&self.path, 0);
        const parent = std.fs.path.dirname(first).?;
        const path = try std.fmt.bufPrint(&root, "{s}/out{c}", .{ parent, digit });
        return self.engine.start(.{
            .magnet = magnet,
            .output_path = path,
            .keep_discovering = true,
            .timeout_ms = 30000,
            .source_timeout_ms = 1000,
        });
    }

    fn close(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self);
    }

    fn handle(self: *Fixture) u32 {
        return self.started;
    }

    fn listed(self: *Fixture, url: []const u8) !?*const engine_module.TrackerEntry {
        const entries = try self.engine.trackers(self.handle(), &self.entries);
        for (entries) |*entry| if (std.mem.eql(u8, entry.url_text(), url)) return entry;
        return null;
    }

    fn wait_entry(
        self: *Fixture,
        url: []const u8,
        comptime ready: fn (*const engine_module.TrackerEntry) bool,
    ) !*const engine_module.TrackerEntry {
        for (0..polls_max) |_| {
            if (try self.listed(url)) |entry| if (ready(entry)) return entry;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.TrackerEntryTimeout;
    }

    fn collect(self: *Fixture, kind: alerts.Kind, index: u8) !alerts.Alert {
        for (0..polls_max) |_| {
            const popped = try self.engine.pop_alerts(&self.alerts);
            for (popped.alerts) |alert| {
                if (alert.kind != kind) continue;
                const tracker_index = switch (alert.payload) {
                    .tracker => |value| value.tracker_index,
                    .scrape => |value| value.tracker_index,
                    else => continue,
                };
                if (tracker_index == index) return alert;
            }
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.AlertTimeout;
    }
};

fn working(entry: *const engine_module.TrackerEntry) bool {
    return entry.status.working and entry.status.entry.announces >= 1;
}

fn reannounced(entry: *const engine_module.TrackerEntry) bool {
    return entry.status.entry.announces >= 2;
}

fn scraped(entry: *const engine_module.TrackerEntry) bool {
    return entry.status.entry.scrape != null;
}

fn failed(entry: *const engine_module.TrackerEntry) bool {
    return entry.status.entry.failures >= 1;
}

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

test "engine trackers: tier failover warning tracker id scrape and runtime add over HTTP" {
    const io = testing_io;
    var primary = try script.ScriptHttpTracker.init(io, &.{
        announce_warning,
        announce_plain,
        scrape_body,
    });
    defer primary.server.deinit(io);
    var added = try script.ScriptHttpTracker.init(io, &.{announce_plain});
    defer added.server.deinit(io);
    var primary_future = try io.concurrent(script.ScriptHttpTracker.serve, .{ &primary, io });
    defer _ = primary_future.cancel(io) catch {};
    var primary_url_bytes: [64]u8 = undefined;
    const primary_url = try primary.url(&primary_url_bytes);
    var added_url_bytes: [64]u8 = undefined;
    const added_url = try added.url(&added_url_bytes);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try Fixture.open_tuned(&.{ dead_udp, primary_url }, &directory, .{
        .auto_scrape_interval_s = 0,
    });
    defer fixture.close();
    const settings = fixture.engine.session_settings();
    try std.testing.expectEqual(
        network_settings.min_announce_interval_s_default,
        settings.tracker.min_announce_interval_s,
    );
    const dead = try fixture.wait_entry(dead_udp, failed);
    try std.testing.expectEqual(@as(u8, 0), dead.status.tier);
    const entry = try fixture.wait_entry(primary_url, working);
    try std.testing.expectEqual(@as(u8, 1), entry.status.tier);
    try std.testing.expectEqualStrings("busy", entry.status.entry.message_bytes());
    try std.testing.expectEqualStrings("abc", entry.status.entry.tracker_id_bytes());
    const index = entry.status.tracker_index;
    const warning = try fixture.collect(.tracker_warning, index);
    try std.testing.expectEqualStrings("TrackerWarning", warning.error_name);
    var url_text: [256]u8 = undefined;
    var message_text: [64]u8 = undefined;
    const text = fixture.engine.tracker_text(fixture.handle(), index, &url_text, &message_text);
    try std.testing.expectEqualStrings(primary_url, text.?.url);
    try std.testing.expectEqualStrings("busy", text.?.message);
    _ = try fixture.engine.torrent_status(fixture.handle());
    _ = try fixture.engine.reannounce(fixture.handle());
    _ = try fixture.wait_entry(primary_url, reannounced);
    try std.testing.expect(contains(primary.request(1), "trackerid=abc"));
    try fixture.engine.scrape_tracker(fixture.handle(), index);
    const scraped_entry = try fixture.wait_entry(primary_url, scraped);
    try std.testing.expectEqual(@as(u32, 5), scraped_entry.status.entry.scrape.?.complete);
    try std.testing.expect(contains(primary.request(2), "GET /scrape?info_hash="));
    const reply = try fixture.collect(.scrape_reply, index);
    try std.testing.expectEqual(@as(u32, 7), reply.payload.scrape.incomplete);
    var added_future = try io.concurrent(script.ScriptHttpTracker.serve, .{ &added, io });
    defer _ = added_future.cancel(io) catch {};
    try std.testing.expect(try fixture.engine.add_tracker(fixture.handle(), added_url, 0));
    try std.testing.expect(!try fixture.engine.add_tracker(fixture.handle(), added_url, 0));
    const runtime = try fixture.wait_entry(added_url, working);
    try std.testing.expectEqual(@as(u8, 0), runtime.status.tier);
    try std.testing.expect(contains(added.request(0), "event=started"));
}

test "engine trackers: UDP scrape replies and replaced tiers promote the working tracker" {
    const io = testing_io;
    var remote = try UdpTracker.open(io);
    defer remote.socket.close(io);
    var future = try io.concurrent(UdpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [64]u8 = undefined;
    const url = try remote.url(&url_bytes);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try Fixture.open(&.{url}, &directory);
    defer fixture.close();
    const entry = try fixture.wait_entry(url, working);
    const index = entry.status.tracker_index;
    const status = try fixture.engine.torrent_status(fixture.handle());
    try std.testing.expect(status.next_announce_s > 1700);
    try fixture.engine.scrape_tracker(fixture.handle(), null);
    const scraped_entry = try fixture.wait_entry(url, scraped);
    try std.testing.expectEqual(@as(u32, 6), scraped_entry.status.entry.scrape.?.downloaded);
    const reply = try fixture.collect(.scrape_reply, index);
    try std.testing.expectEqual(@as(u32, 5), reply.payload.scrape.complete);
    const before = remote.announces.load(.acquire);
    try fixture.engine.replace_trackers(fixture.handle(), &.{
        .{ .url = dead_udp, .tier = 0 },
        .{ .url = url, .tier = 0 },
    });
    for (0..polls_max) |_| {
        const entries = try fixture.engine.trackers(fixture.handle(), &fixture.entries);
        if (remote.announces.load(.acquire) > before and entries.len == 2 and
            entries[0].status.working) break;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.PromotionTimeout;
    const entries = try fixture.engine.trackers(fixture.handle(), &fixture.entries);
    try std.testing.expectEqualStrings(url, entries[0].url_text());
    try std.testing.expectEqualStrings(dead_udp, entries[1].url_text());
    try std.testing.expect(entries[1].status.entry.failures >= 1);
}

fn wait_journal(remote: *const SlowHttpTracker, length: usize) !void {
    var bytes: [32]u8 = undefined;
    for (0..polls_max) |_| {
        if (remote.noted(&bytes).len >= length) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.TrackerEntryTimeout;
}

fn now_ms() i64 {
    return Io.Clock.awake.now(testing_io).toMilliseconds();
}

test "engine trackers: a silent tracker delays no removal and close waits for it once" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, null);
    defer remote.deinit(io);
    var future = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try Fixture.open_tuned(&.{url}, &directory, .{ .transfers_limit = 6 });
    var opened = true;
    defer if (opened) fixture.close();
    for ("23456") |digit| _ = try fixture.add(url, digit);
    try wait_journal(&remote, 6);
    const removal_ms = now_ms();
    try fixture.engine.remove(fixture.handle());
    try std.testing.expect(now_ms() - removal_ms < 900);
    const close_ms = now_ms();
    opened = false;
    fixture.close();
    try std.testing.expect(now_ms() - close_ms < 4000);
    var bytes: [32]u8 = undefined;
    try std.testing.expectEqualStrings("++++++------", remote.noted(&bytes));
}

test "engine trackers: an engine opened again announces to an HTTP tracker" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, 0);
    defer remote.deinit(io);
    var future = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try Fixture.open_tuned(&.{url}, &directory, .{ .transfers_limit = 6 });
    defer fixture.close();
    for ("23") |digit| {
        try wait_journal(&remote, if (digit == '2') 1 else 3);
        fixture.engine.http_gate.configure(io, 2);
        try fixture.engine.close();
        try fixture.engine.init_with_options(.{ .transfers_limit = 6 });
        try std.testing.expectEqual(http_gate.limit_default, fixture.engine.http_gate.limit);
        _ = try fixture.add(url, digit);
    }
    try wait_journal(&remote, 5);
    var bytes: [32]u8 = undefined;
    try std.testing.expectEqualStrings("+-+-+", remote.noted(&bytes));
}

fn wait_announced(remote: *const UdpTracker, count: u32) !void {
    for (0..polls_max) |_| {
        if (remote.announces.load(.acquire) >= count) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.TrackerEntryTimeout;
}

test "engine trackers: an engine opened again announces to UDP trackers" {
    const io = testing_io;
    var remotes = [_]UdpTracker{ try .open(io), try .open(io) };
    defer for (&remotes) |*remote| remote.socket.close(io);
    var first = try io.concurrent(UdpTracker.serve, .{ &remotes[0], io });
    defer _ = first.cancel(io) catch {};
    var second = try io.concurrent(UdpTracker.serve, .{ &remotes[1], io });
    defer _ = second.cancel(io) catch {};
    var url_bytes: [2][64]u8 = undefined;
    var urls: [2][]const u8 = undefined;
    for (&remotes, &url_bytes, &urls) |*remote, *bytes, *url| url.* = try remote.url(bytes);
    var pair_bytes: [160]u8 = undefined;
    const pair = try std.fmt.bufPrint(&pair_bytes, "{s}&tr={s}", .{ urls[0], urls[1] });
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try Fixture.open_tuned(&urls, &directory, .{ .transfers_limit = 6 });
    defer fixture.close();
    try wait_announced(&remotes[0], 1);
    for ("23") |digit| {
        try fixture.engine.close();
        const before = remotes[0].announces.load(.acquire);
        try fixture.engine.init_with_options(.{ .transfers_limit = 6 });
        try std.testing.expect(!fixture.engine.http_gate.closing.load(.acquire));
        _ = try fixture.add(pair, digit);
        try wait_announced(&remotes[0], before + 1);
    }
}

test "engine trackers: a pause ends the wait for a busy UDP tracker" {
    const io = testing_io;
    var remotes = [_]places_test.LiveUdpTracker{ try .init(io), try .init(io) };
    defer for (&remotes) |*remote| remote.deinit(io);
    for (&remotes) |*remote| remote.silent = true;
    var first = try io.concurrent(places_test.LiveUdpTracker.serve, .{ &remotes[0], io });
    defer _ = first.cancel(io) catch {};
    var second = try io.concurrent(places_test.LiveUdpTracker.serve, .{ &remotes[1], io });
    defer _ = second.cancel(io) catch {};
    var url_bytes: [2][128]u8 = undefined;
    var urls: [2][]const u8 = undefined;
    for (&remotes, &url_bytes, &urls) |*remote, *bytes, *url| url.* = try remote.url(bytes);
    var pair_bytes: [256]u8 = undefined;
    const pair = try std.fmt.bufPrint(&pair_bytes, "{s}&tr={s}", .{ urls[0], urls[1] });
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try Fixture.open_tuned(&.{}, &directory, .{ .transfers_limit = 6 });
    defer fixture.close();
    const gate = &fixture.engine.http_gate;
    const tracker = reputation.of_text(urls[0]).?;
    for (0..http_gate.limit_default / 12) |_| _ = try gate.enter_udp(io, tracker, 10);
    try std.testing.expectError(error.TrackerDeferred, gate.enter_udp(io, tracker, 10));
    const handle = try fixture.add(pair, '2');
    try io.sleep(.fromMilliseconds(200), .awake);
    _ = try fixture.engine.pause(handle);
    const asked = remotes[1].connects.load(.acquire);
    try io.sleep(.fromMilliseconds(1500), .awake);
    try std.testing.expectEqual(@as(u32, 0), remotes[0].connects.load(.acquire));
    try std.testing.expectEqual(asked, remotes[1].connects.load(.acquire));
    _ = try fixture.add(pair, '3');
    try io.sleep(.fromMilliseconds(200), .awake);
}

test "engine trackers: closing one engine leaves the announces of another one" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, 0);
    defer remote.deinit(io);
    var future = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    var directories = [_]std.testing.TmpDir{ std.testing.tmpDir(.{}), std.testing.tmpDir(.{}) };
    defer for (&directories) |*directory| directory.cleanup();
    const tuning: Tuning = .{ .transfers_limit = 6 };
    const kept = try Fixture.open_tuned(&.{url}, &directories[0], tuning);
    defer kept.close();
    const closed = try Fixture.open_tuned(&.{url}, &directories[1], tuning);
    defer closed.close();
    try wait_journal(&remote, 2);
    try closed.engine.close();
    _ = try kept.add(url, '2');
    try wait_journal(&remote, 4);
    var bytes: [32]u8 = undefined;
    try std.testing.expectEqualStrings("++-+", remote.noted(&bytes));
}

test "engine trackers: a close starts no announce of a torrent that waited for a place" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, null);
    defer remote.deinit(io);
    remote.started_delay_ms = 20_000;
    var future = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try Fixture.open_tuned(&.{url}, &directory, .{ .transfers_limit = 6 });
    var opened = true;
    defer if (opened) fixture.close();
    fixture.engine.http_gate.configure(io, 2);
    try wait_journal(&remote, 1);
    for ("23456") |digit| _ = try fixture.add(url, digit);
    try io.sleep(.fromMilliseconds(300), .awake);
    opened = false;
    fixture.close();
    var bytes: [32]u8 = undefined;
    try std.testing.expectEqualStrings("+-", remote.noted(&bytes));
}

test "engine trackers: a torrent added again announces started after its stopped arrived" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, 400);
    defer remote.deinit(io);
    var future = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try Fixture.open(&.{url}, &directory);
    defer fixture.close();
    try wait_journal(&remote, 1);
    try fixture.engine.remove(fixture.handle());
    _ = try fixture.add(url, '1');
    try wait_journal(&remote, 3);
    var bytes: [32]u8 = undefined;
    try std.testing.expectEqualStrings("+-+", remote.noted(&bytes));
}

const SimilarTorrent = struct {
    source: [256]u8 = undefined,
    source_len: usize = 0,
    uri: [96]u8 = undefined,
    uri_len: usize = 0,
    hash: [20]u8 = undefined,

    fn build(self: *SimilarTorrent, name: u8, similar: ?[20]u8) !void {
        var info: [160]u8 = undefined;
        var writer: Io.Writer = .fixed(&info);
        try writer.print("d6:lengthi1e4:name1:{c}12:piece lengthi16384e6:pieces20:", .{name});
        try writer.writeAll(&@as([20]u8, @splat(name)));
        if (similar) |hash| {
            try writer.writeAll("7:similarl20:");
            try writer.writeAll(&hash);
            try writer.writeByte('e');
        }
        try writer.writeByte('e');
        const bytes = writer.buffered();
        std.crypto.hash.Sha1.hash(bytes, &self.hash, .{});
        self.source_len = (try std.fmt.bufPrint(&self.source, "d4:info{s}e", .{bytes})).len;
        self.uri_len = (try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(self.hash, .lower),
        })).len;
    }
};

test "engine trackers: BEP 38 similar torrents match listed info hashes in both directions" {
    const io = testing_io;
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var plain: SimilarTorrent = .{};
    try plain.build('b', null);
    var hinted: SimilarTorrent = .{};
    try hinted.build('a', plain.hash);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try directory.dir.realPath(io, &root);
    var paths: [2][engine_module.path_bytes_max]u8 = undefined;
    var handles: [2]u32 = undefined;
    for ([_]*SimilarTorrent{ &plain, &hinted }, 0..) |torrent, index| {
        handles[index] = try engine.start(.{
            .magnet = torrent.uri[0..torrent.uri_len],
            .torrent = torrent.source[0..torrent.source_len],
            .output_path = try std.fmt.bufPrint(&paths[index], "{s}/{d}", .{
                root[0..root_len],
                index,
            }),
            .keep_discovering = true,
            .timeout_ms = 5000,
        });
    }
    var output: [engine_module.transfers_capacity_max]engine_module.SimilarTorrent = undefined;
    const from_hinted = try engine.similar_torrents(handles[1], &output);
    try std.testing.expectEqual(@as(usize, 1), from_hinted.len);
    try std.testing.expectEqual(handles[0], from_hinted[0].handle);
    try std.testing.expectEqual(engine_module.local_data.Reason.similar, from_hinted[0].reason);
    const from_plain = try engine.similar_torrents(handles[0], &output);
    try std.testing.expectEqual(@as(usize, 1), from_plain.len);
    try std.testing.expectEqual(handles[1], from_plain[0].handle);
}

fn hybrid_announced_torrent(output: []u8, url: []const u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    var root: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &root, .{});
    var piece: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &piece, .{});
    try writer.print("d8:announce{d}:{s}", .{ url.len, url });
    try writer.writeAll("4:infod9:file treed1:ad0:d6:lengthi3e11:pieces root32:");
    try writer.writeAll(&root);
    try writer.writeAll("eee5:filesld6:lengthi3e4:pathl1:aeee" ++
        "12:meta versioni2e4:name1:t12:piece lengthi16384e6:pieces20:");
    try writer.writeAll(&piece);
    try writer.writeAll("e12:piece layersdee");
    return writer.buffered();
}

const HashVersions = struct { v1: bool = false, v2: bool = false };

fn announced_versions(entries: []const engine_module.TrackerEntry, url: []const u8) HashVersions {
    var result: HashVersions = .{};
    for (entries) |*entry| {
        if (!std.mem.eql(u8, entry.url_text(), url) or !working(entry)) continue;
        if (entry.info_hash_v2) result.v2 = true else result.v1 = true;
    }
    return result;
}

test "engine trackers: hybrid seeds report the v1 and the v2 announce of each tracker" {
    const io = testing_io;
    var remote = try UdpTracker.open(io);
    defer remote.socket.close(io);
    var future = try io.concurrent(UdpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [64]u8 = undefined;
    const url = try remote.url(&url_bytes);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    try directory.dir.createDir(io, "seed", .default_dir);
    try directory.dir.writeFile(io, .{ .sub_path = "seed/a", .data = "abc" });
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.engine.prepare();
    try fixture.engine.init();
    defer fixture.engine.deinit();
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try directory.dir.realPath(io, &root);
    const path = try std.fmt.bufPrint(&fixture.path, "{s}/seed", .{root[0..root_len]});
    var source: [512]u8 = undefined;
    fixture.started = try fixture.engine.start_seed(.{
        .torrent = try hybrid_announced_torrent(&source, url),
        .source_path = path,
        .announce_trackers = true,
    });
    for (0..polls_max) |_| {
        const entries = try fixture.engine.trackers(fixture.handle(), &fixture.entries);
        const versions = announced_versions(entries, url);
        if (versions.v1 and versions.v2) break;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.TrackerEntryTimeout;
    try std.testing.expect(remote.announces.load(.acquire) >= 2);
    try fixture.engine.remove(fixture.handle());
}

const refused_url = "http://127.0.0.1:9/announce?key=1";

fn expect_refused(entry: *const engine_module.TrackerEntry, tier: u8) !void {
    try std.testing.expectEqualStrings("InvalidTrackerUrl", entry.status.entry.error_name());
    try std.testing.expectEqual(tier, entry.status.tier);
    try std.testing.expect(!entry.status.working);
}

test "engine trackers: a refused address is listed with its reason beside a working one" {
    const io = testing_io;
    var remote = try UdpTracker.open(io);
    defer remote.socket.close(io);
    var future = try io.concurrent(UdpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [64]u8 = undefined;
    const url = try remote.url(&url_bytes);
    for ([_][2][]const u8{ .{ refused_url, url }, .{ url, refused_url } }) |trackers| {
        var directory = std.testing.tmpDir(.{});
        defer directory.cleanup();
        const fixture = try Fixture.open(&trackers, &directory);
        defer fixture.close();
        const refused_first = trackers[0].ptr == refused_url.ptr;
        const entry = try fixture.wait_entry(url, working);
        try std.testing.expectEqual(@intFromBool(refused_first), entry.status.tier);
        const refused = try fixture.listed(refused_url) orelse return error.TrackerEntryTimeout;
        try expect_refused(refused, @intFromBool(!refused_first));
        const snapshot = try fixture.engine.snapshot(fixture.handle());
        try std.testing.expectEqual(engine_module.State.running, snapshot.state);
    }
}

const Announced = struct {
    source: [512]u8 = undefined,
    source_len: usize = 0,
    uri: [160]u8 = undefined,
    uri_len: usize = 0,

    fn build(self: *Announced, trackers: []const []const u8, private: bool) !void {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d13:announce-listl");
        for (trackers) |url| try writer.print("l{d}:{s}e", .{ url.len, url });
        try writer.writeAll("e4:info");
        const info_start = writer.end;
        var piece: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash("abc", &piece, .{});
        try writer.writeAll("d6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:");
        try writer.writeAll(&piece);
        if (private) try writer.writeAll("7:privatei1e");
        try writer.writeAll("e");
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(writer.buffered()[info_start..], &hash, .{});
        try writer.writeAll("e");
        self.source_len = writer.end;
        const uri = try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(hash, .lower),
        });
        self.uri_len = uri.len;
    }
};

fn expect_still_running(fixture: *Fixture) !void {
    for (0..75) |_| {
        const snapshot = try fixture.engine.snapshot(fixture.handle());
        try std.testing.expectEqual(engine_module.State.running, snapshot.state);
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
}

fn start_refused(private: bool, dynamic: bool) !void {
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.engine.prepare();
    try fixture.engine.init();
    defer fixture.engine.deinit();
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try directory.dir.realPath(testing_io, &root);
    const lists = [_][]const []const u8{
        &.{refused_url}, &.{ refused_url, dead_udp }, &.{ dead_udp, refused_url },
    };
    for (lists) |trackers| {
        var announced: Announced = .{};
        try announced.build(trackers, private);
        fixture.started = try fixture.engine.start(.{
            .magnet = announced.uri[0..announced.uri_len],
            .torrent = announced.source[0..announced.source_len],
            .output_path = try std.fmt.bufPrint(&fixture.path, "{s}/out", .{root[0..root_len]}),
            .dynamic_selection = dynamic,
            .defer_storage = dynamic,
        });
        const entries = try fixture.engine.trackers(fixture.handle(), &fixture.entries);
        try std.testing.expectEqual(trackers.len, entries.len);
        const refused = try fixture.listed(refused_url) orelse return error.TrackerEntryTimeout;
        try expect_refused(refused, @intFromBool(trackers[0].ptr != refused_url.ptr));
        if (trackers.len == 1) try expect_still_running(fixture);
        try fixture.engine.remove(fixture.handle());
        directory.dir.deleteTree(testing_io, "out") catch {};
    }
}

test "engine trackers: a torrent with a refused address starts" {
    for ([_]bool{ false, true }) |dynamic| try start_refused(false, dynamic);
}

test "engine trackers: a private torrent with a refused address starts" {
    for ([_]bool{ false, true }) |dynamic| try start_refused(true, dynamic);
}

test "engine trackers: a v2 magnet whose only address is refused starts" {
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.engine.prepare();
    try fixture.engine.init();
    defer fixture.engine.deinit();
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try directory.dir.realPath(testing_io, &root);
    fixture.started = try fixture.engine.start(.{
        .magnet = "magnet:?xt=urn:btmh:1220" ++ info_hash_hex ++ info_hash_hex[0..24] ++
            "&tr=http%3A%2F%2F127.0.0.1%3A9%2Fannounce%3Fkey%3D1",
        .output_path = try std.fmt.bufPrint(&fixture.path, "{s}/out", .{root[0..root_len]}),
    });
    try expect_still_running(fixture);
    const refused = try fixture.listed(refused_url) orelse return error.TrackerEntryTimeout;
    try expect_refused(refused, 0);
}

fn expect_raced(fixture: *Fixture, farm: *race_test.Farm, load: *race_test.Load) !void {
    const live = &farm.trackers[farm.opened - 1];
    for (0..polls_max * 2) |_| {
        if (live.started.load(.acquire) != 0) break;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.TrackerEntryTimeout;
    _ = try fixture.wait_entry(farm.urls[farm.opened - 1], working);
    const open_max = load.open_max.load(.acquire);
    try std.testing.expect(open_max >= 2);
    try std.testing.expect(open_max <= 3);
    for (farm.trackers[0..farm.opened], 0..) |*tracker, index| {
        errdefer std.debug.print("tracker {d}, silent {}, last two started {d} ms apart\n", .{
            index, tracker.silent.load(.acquire), tracker.started_gap_ms.load(.acquire),
        });
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
}

fn start_raced(with_torrent: bool) !void {
    const io = testing_io;
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var load: race_test.Load = .{};
    var farm = try race_test.Farm.init(4);
    defer farm.destroy(io);
    for (0..3) |_| try farm.add(io, &load, true, 0);
    try farm.add(io, null, false, 0);
    const listed: []const []const u8 = if (with_torrent) &.{} else farm.urls;
    const fixture = try Fixture.open_tuned(listed, &directory, .{
        .race_head_start_ms = 100,
        .source_timeout_ms = 3000,
    });
    defer fixture.close();
    if (with_torrent) {
        var announced: Announced = .{};
        try announced.build(farm.urls, false);
        var root: [engine_module.path_bytes_max]u8 = undefined;
        const root_len = try directory.dir.realPath(io, &root);
        var path: [engine_module.path_bytes_max]u8 = undefined;
        fixture.started = try fixture.engine.start(.{
            .magnet = announced.uri[0..announced.uri_len],
            .torrent = announced.source[0..announced.source_len],
            .output_path = try std.fmt.bufPrint(&path, "{s}/raced", .{root[0..root_len]}),
            .keep_discovering = true,
        });
    }
    try expect_raced(fixture, &farm, &load);
}

test "engine trackers: a magnet asks the next tracker while a silent one is waited for" {
    try start_raced(false);
}

test "engine trackers: a torrent download asks the next tracker while a silent one is waited for" {
    try start_raced(true);
}
