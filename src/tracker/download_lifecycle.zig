const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const trust_bundle = @import("../crypto/trust_bundle.zig");
const Io = std.Io;
const udp = @import("udp.zig");
const client = @import("udp_client.zig");
const http_client = @import("http_client.zig");
const http_url_module = @import("http_url.zig");
const udp_options = @import("udp_options.zig");
const schedule_module = @import("schedule.zig");
const monitor_module = @import("monitor.zig");
const progress_module = @import("../session/progress.zig");
const peer_inbox_module = @import("../session/peer_inbox.zig");
const accounting = @import("download_accounting.zig");
const dns_policy = @import("dns_policy.zig");
const external_address = @import("external_address.zig");
const announce_network = @import("announce_network.zig");
const http_gate = @import("http_gate.zig");
const race = @import("race.zig");
const download_race = @import("download_race.zig");
const farewell = @import("farewell.zig");
const tiers = @import("tiers.zig");
const http_scrape = @import("http_scrape.zig");
const tracker_status = @import("tracker_status.zig");
const alerts = @import("../session/alerts.zig");
const runtime_admission = @import("runtime_admission.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");

pub const records_max = tiers.trackers_max;
pub const stop_budget_ms = 1000;
pub const num_want_default: i32 = 200;
pub const scrape_interval_ms_min: u32 = 60000;
pub const scrape_files_max = 8;
pub const Status = tracker_status.Status;
const policy_poll_ms = 25;

pub const Query = struct {
    address: Io.net.IpAddress,
    url_data: []const u8 = &.{},
    http_url: ?http_url_module.Http = null,
    port: u16,
    left_bytes: u64,
    num_want: i32 = 64,
    host: []const u8 = &.{},
    url: []const u8 = &.{},
    tier: u8 = 0,
    tracker_index: u8 = 0,
    place_wait_ms: ?i64 = null,
};

pub const Begun = struct { event: udp.Event, attempted_before: bool };

pub const Landing = struct {
    query: Query,
    begun: Begun,
    result: anyerror!udp.AnnounceResponse,
    hint: schedule_module.RetryHint,
};

pub const Record = struct {
    query: ?Query = null,
    session: ?client.Session = null,
    proxy_failed: bool = false,
    started: bool = false,
    started_attempted: bool = false,
    completed_sent: bool = false,
    start_refused: bool = false,
    working: bool = false,
    idle: bool = false,
    updating: bool = false,
    deferred: bool = false,
    delayed: bool = false,
    silence_ignored: bool = false,
    flying: bool = false,
    schedule: schedule_module.Schedule = .{},
    status: tracker_status.Entry = .{},

    fn attempted(self: *Record, event: udp.Event) void {
        if (event == .started) self.started_attempted = true;
        if (event == .completed) self.completed_sent = true;
    }

    fn scrape_candidate(self: *const Record) bool {
        if (self.flying) return false;
        if (!self.started or self.schedule.retired or self.status.scrape_unsupported) return false;
        return self.session != null or (self.query != null and self.query.?.http_url != null);
    }
};

pub const Workspace = struct {
    root_cache: trust_bundle.Cache = .{},
    mutex: Io.Mutex = .init,
    service_active: std.atomic.Value(bool) = .init(false),
    crowd: race.Crowd = .{},
    first: [records_max]download_race.Outcome = @splat(.none),
    records: [records_max]Record = undefined,
    records_used: u8 = 0,
    order: [records_max]u8 = undefined,
    order_len: u8 = 0,
    packet: [4096]u8 = undefined,
    peers: [http_client.peers_max]udp.Peer = undefined,
    scrape_stats: [1]udp.Scrape = undefined,
    scrape_files: [scrape_files_max]http_scrape.File = undefined,
    http: http_client.Workspace = undefined,
    published: [records_max]Status = undefined,
    added: [tracker_status.records_max]tracker_status.Added = undefined,
    resolved: [16]Io.net.IpAddress = undefined,
    resolvers: [3]Io.net.IpAddress = undefined,

    pub fn live_records(self: *Workspace) []Record {
        return self.records[0..self.records_used];
    }

    pub fn admit(self: *Workspace, query: Query) !*Record {
        for (self.live_records()) |*record| {
            const previous = record.query orelse continue;
            if (same_query(previous, query)) return record;
        }
        if (self.records_used == records_max) return error.TooManyTrackers;
        const record = &self.records[self.records_used];
        in_place.assign_defaults(Record, record);
        record.query = query;
        self.records_used += 1;
        return record;
    }

    fn clear_records(self: *Workspace, io: Io) void {
        for (self.live_records()) |*record| {
            if (record.session) |*session| session.deinit(io);
        }
        self.records_used = 0;
        self.order_len = 0;
        self.first = @splat(.none);
    }

    fn sync_order(self: *Workspace) void {
        for (self.live_records(), 0..) |*record, slot| {
            const query = record.query orelse continue;
            const ordered = self.order[0..self.order_len];
            if (std.mem.indexOfScalar(u8, ordered, @intCast(slot)) != null) continue;
            self.insert_order(@intCast(slot), query.tier);
        }
    }

    fn insert_order(self: *Workspace, slot: u8, tier: u8) void {
        std.debug.assert(self.order_len < records_max);
        var position: usize = self.order_len;
        while (position > 0) : (position -= 1) {
            const previous = self.records[self.order[position - 1]].query.?;
            if (previous.tier <= tier) break;
            self.order[position] = self.order[position - 1];
        }
        self.order[position] = slot;
        self.order_len += 1;
    }

    fn deferred_any(self: *Workspace) bool {
        for (self.live_records()) |*record| if (record.deferred) return true;
        return false;
    }

    fn promote(self: *Workspace, slot: u8) void {
        self.sync_order();
        const tier = self.records[slot].query.?.tier;
        var position: usize = 0;
        while (self.order[position] != slot) position += 1;
        while (position > 0) : (position -= 1) {
            const previous = self.records[self.order[position - 1]].query.?;
            if (previous.tier != tier or self.records[self.order[position - 1]].working) break;
            self.order[position] = self.order[position - 1];
        }
        self.order[position] = slot;
    }

    pub fn slot_of(self: *const Workspace, record: *const Record) u8 {
        const offset = @intFromPtr(record) - @intFromPtr(&self.records[0]);
        return @intCast(offset / @sizeOf(Record));
    }
};

pub const Service = struct {
    io: Io,
    workspace: *Workspace,
    peer_inbox: ?*@import("../session/peer_inbox.zig").Inbox = null,
    tls_root_der: []const u8 = &.{},
    monitor: *monitor_module.Monitor,
    progress: *progress_module.Progress,
    accounting: accounting.Scope = .progress,
    uploaded_bytes: ?*const std.atomic.Value(u64) = null,
    received_bytes: ?*const std.atomic.Value(u64) = null,
    info_hash: [20]u8,
    peer_id: [20]u8,
    key: u32,
    deadline_ms: i64,
    policy_deadline_ms: ?*const std.atomic.Value(i64) = null,
    timeout_ms: u32,
    dns_policy: ?*dns_policy.Resolver = null,
    external_address: ?*external_address.ExternalAddress = null,
    network: announce_network.Network = .{},
    fanout: ?tiers.Fanout = null,
    alert_sink: ?*const alerts.Sink = null,
    num_want: i32 = num_want_default,
    announce_interval_s_min: u32 = 0,
    scrape_interval_ms: u32 = 0,
    stop_timeout_ms: u32 = stop_budget_ms,
    listen_port: u16 = 0,
    announce_port: u16 = 0,
    udp_timing: client.Timing = .{},
    backoff_pct: u32 = schedule_module.backoff_pct_default,
    ip_filter: ?*ip_filter_module.Controller = null,
    private: bool = false,

    pub fn query(self: Service, query_options: Query) !udp.AnnounceResponse {
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        return self.query_locked(query_options);
    }

    pub fn query_copy(
        self: Service,
        query_options: Query,
        output: []udp.Peer,
    ) !udp.AnnounceResponse {
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        var response = try self.query_locked(query_options);
        if (response == .success) {
            const peers = response.success.peers;
            if (peers.len > output.len) return error.BufferTooSmall;
            if (@intFromPtr(output.ptr) <= @intFromPtr(peers.ptr)) {
                std.mem.copyForwards(udp.Peer, output[0..peers.len], peers);
            } else std.mem.copyBackwards(udp.Peer, output[0..peers.len], peers);
            response.success.peers = output[0..peers.len];
        }
        return response;
    }

    pub fn query_copy_until(
        self: Service,
        query_options: Query,
        output: []udp.Peer,
        finish_ms: i64,
    ) !udp.AnnounceResponse {
        var bounded = self;
        bounded.deadline_ms = @min(self.query_deadline(), finish_ms);
        bounded.policy_deadline_ms = null;
        return bounded.query_copy(query_options, output);
    }

    fn query_locked(self: Service, query_options: Query) !udp.AnnounceResponse {
        const effective = try self.effective_query(query_options);
        const record = try self.workspace.admit(effective);
        while (record.flying) {
            try self.workspace.crowd.wait(self.io, .none);
            try download_race.land_finished(self);
        }
        if (record.schedule.retired) return error.TrackerRetired;
        record.query = effective;
        return self.announce(record, effective, self.query_deadline());
    }

    pub fn effective_query(self: Service, query_options: Query) !Query {
        try self.validate();
        if (query_options.address.getPort() == 0 or query_options.port == 0) {
            return error.InvalidPort;
        }
        if (query_options.num_want < -1) return error.InvalidNumWant;
        if (query_options.http_url) |url| {
            try url.validate();
            if (url.secure and self.tls_root_der.len == 0) return error.TlsTrustRequired;
            if (url.port != query_options.address.getPort()) return error.InvalidTrackerAddress;
            if (query_options.url_data.len != 0) return error.InvalidTrackerUrl;
        } else _ = try udp_options.encoded_len(query_options.url_data.len);
        if (self.tracker_blocked(query_options.address)) return error.TrackerBlocked;
        var effective = query_options;
        effective.address.setPort(try self.policy_port(query_options));
        effective.left_bytes = switch (self.accounting) {
            .progress => query_options.left_bytes,
            else => self.announce_left(query_options.left_bytes),
        };
        return effective;
    }

    pub fn start(self: Service) !?Io.Future(void) {
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        try self.validate();
        var active = self.workspace.crowd.flying() != 0;
        for (self.workspace.live_records()) |*record| active = active or record.query != null;
        if (self.monitor.board) |board| active = active or board.has_pending();
        if (!active) return null;
        if (self.workspace.service_active.swap(true, .acq_rel)) return error.EngineBusy;
        return self.io.concurrent(run, .{self}) catch |err| {
            self.workspace.service_active.store(false, .release);
            self.monitor.failed(err) catch {};
            self.monitor.phase.store(.stopped, .release);
            return err;
        };
    }

    pub fn refresh_pending(self: Service, deadline_ms: i64) !void {
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        if (self.workspace.service_active.load(.acquire)) return;
        if (!self.monitor.take_reannounce()) return;
        for (self.workspace.live_records()) |*record| {
            if (record.query == null or record.schedule.retired or record.flying) continue;
            record.schedule.request(now_ms(self.io));
            const finish_ms = @min(deadline_ms, self.work_deadline());
            if (record.schedule.next_ms >= finish_ms) return error.Timeout;
            const delay_ms = record.schedule.next_ms -| now_ms(self.io);
            if (delay_ms > 0) {
                try self.sleep_unlocked(delay_ms);
                if (self.workspace.service_active.load(.acquire)) return;
                if (record.query == null or record.schedule.retired or record.flying) continue;
            }
            self.refresh_locked(record, finish_ms) catch |err| {
                if (err == error.Canceled) return err;
            };
        }
    }

    fn sleep_unlocked(self: Service, delay_ms: i64) !void {
        self.workspace.mutex.unlock(self.io);
        defer self.workspace.mutex.lockUncancelable(self.io);
        try self.io.sleep(.fromMilliseconds(delay_ms), .awake);
    }

    pub fn refresh_waiting(self: Service, deadline_ms: i64) !void {
        try self.validate();
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        if (self.workspace.service_active.load(.acquire)) return;
        _ = try self.tick_locked(@min(deadline_ms, self.work_deadline()));
    }

    pub fn statuses(self: Service, output: []Status) ![]Status {
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        return self.statuses_locked(output);
    }

    fn publish_locked(self: Service) void {
        const board = self.monitor.board orelse return;
        const listed = self.statuses_locked(&self.workspace.published) catch return;
        board.publish(self.io, listed);
    }

    fn statuses_locked(self: Service, output: []Status) ![]Status {
        self.workspace.sync_order();
        const order = self.workspace.order[0..self.workspace.order_len];
        if (output.len < order.len) return error.BufferTooSmall;
        for (order, output[0..order.len]) |slot, *status| {
            const record = &self.workspace.records[slot];
            const query_options = record.query.?;
            status.* = .{
                .url = query_options.url,
                .tier = query_options.tier,
                .tracker_index = query_options.tracker_index,
                .address = query_options.address,
                .next_announce_ms = record.schedule.next_ms,
                .min_announce_ms = record.schedule.manual_ms_min,
                .failed_rounds = record.schedule.failed_rounds,
                .retired = record.schedule.retired,
                .started = record.started,
                .completed_sent = record.completed_sent,
                .working = record.working,
                .updating = record.updating,
                .entry = record.status,
            };
        }
        return output[0..order.len];
    }

    pub fn next_announce_ms(self: Service) !?i64 {
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        var earliest: ?i64 = null;
        for (self.workspace.live_records()) |*record| {
            if (record.query == null or record.schedule.retired or record.idle) continue;
            if (record.flying) continue;
            earliest = @min(earliest orelse record.schedule.next_ms, record.schedule.next_ms);
        }
        return earliest;
    }

    pub fn scrape_now(self: Service, tracker_index: ?u8) !u32 {
        try self.validate();
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        return self.scrape_locked(tracker_index);
    }

    fn scrape_locked(self: Service, tracker_index: ?u8) !u32 {
        defer self.publish_locked();
        var scraped: u32 = 0;
        for (self.workspace.live_records()) |*record| {
            const query_options = record.query orelse continue;
            if (tracker_index) |index| if (query_options.tracker_index != index) continue;
            if (!record.scrape_candidate()) continue;
            if (try self.scrape_one(record)) scraped += 1;
        }
        return scraped;
    }

    fn scrape_wake_ms(self: Service) i64 {
        var wake_ms: i64 = std.math.maxInt(i64);
        if (self.scrape_interval_ms == 0) return wake_ms;
        for (self.workspace.live_records()) |*record| {
            if (record.scrape_candidate()) wake_ms = @min(wake_ms, record.status.scrape_next_ms);
        }
        return wake_ms;
    }

    fn scrape_due(self: Service, finish_ms: i64) !void {
        if (self.scrape_interval_ms == 0) return;
        for (self.workspace.live_records()) |*record| {
            if (now_ms(self.io) >= finish_ms) return;
            if (!record.scrape_candidate()) continue;
            if (now_ms(self.io) < record.status.scrape_next_ms) continue;
            _ = try self.scrape_one(record);
        }
    }

    fn scrape_one(self: Service, record: *Record) !bool {
        const result = self.scrape_record(record) catch |err| {
            if (err == error.Canceled) return err;
            if (err == error.ScrapeUnsupported) record.status.scrape_unsupported = true;
            const entry = &record.status;
            const delay_ms = schedule_module.scaled_backoff_delay_ms(
                entry.scrape_failed_rounds,
                self.backoff_pct,
            );
            entry.scrape_failed_rounds = @min(
                entry.scrape_failed_rounds +| 1,
                schedule_module.backoff_shift_max,
            );
            entry.scrape_failures +|= 1;
            entry.scrape_next_ms = now_ms(self.io) +| @max(delay_ms, self.scrape_interval_ms);
            self.alerting().scrape_failed(self.io, err, record.query.?.tracker_index);
            try self.monitor.scrape_failed();
            return false;
        };
        record.status.record_scrape(result.swarm);
        const interval_ms = @max(@as(i64, self.scrape_interval_ms), result.min_interval_ms);
        record.status.scrape_next_ms = now_ms(self.io) +| interval_ms;
        self.alerting().scraped(self.io, result.swarm, record.query.?.tracker_index);
        try self.monitor.scraped(result.swarm);
        return true;
    }

    const Scraped = struct { swarm: monitor_module.Swarm, min_interval_ms: i64 };

    fn scrape_record(self: Service, record: *Record) !Scraped {
        const query_options = record.query orelse return error.ScrapeUnsupported;
        const finish_ms = @min(now_ms(self.io) +| self.timeout_ms, self.work_deadline());
        if (finish_ms <= now_ms(self.io)) return error.Timeout;
        if (query_options.http_url) |url| return self.scrape_http(query_options, url, finish_ms);
        const session = if (record.session) |*session| session else return error.ScrapeUnsupported;
        const response = try session.scrape(self.io, .{
            .address = session.address,
            .info_hashes = &.{self.info_hash},
            .timeout_ms = self.timeout_ms,
            .deadline = timestamp_ms(finish_ms),
            .proxy = self.network.proxy,
        }, .{ .packet = &self.workspace.packet, .stats = &self.workspace.scrape_stats });
        const stats = switch (response) {
            .failure => return error.TrackerFailure,
            .success => |stats| stats,
        };
        if (stats.len != 1) return error.InvalidScrapeCount;
        return .{ .swarm = .{
            .complete = stats[0].seeders,
            .incomplete = stats[0].leechers,
            .downloaded = stats[0].completed,
            .observed_ms = now_ms(self.io),
        }, .min_interval_ms = 0 };
    }

    fn scrape_http(
        self: Service,
        query_options: Query,
        url: http_url_module.Http,
        finish_ms: i64,
    ) !Scraped {
        const scrape_options = try self.network.scrape_options(.{
            .address = query_options.address,
            .url = url,
            .info_hashes = &.{self.info_hash},
            .timeout_ms = self.timeout_ms,
            .deadline = timestamp_ms(finish_ms),
            .tls_root_der = self.tls_root_der,
            .tls_root_cache = &self.workspace.root_cache,
        });
        const response = try http_client.scrape(
            self.io,
            scrape_options,
            &self.workspace.http,
            &self.workspace.scrape_files,
        );
        const scraped = switch (response) {
            .failure => return error.TrackerFailure,
            .success => |scraped| scraped,
        };
        for (scraped.files) |file| {
            if (!std.mem.eql(u8, &file.info_hash, &self.info_hash)) continue;
            return .{ .swarm = .{
                .complete = file.seeders,
                .incomplete = file.leechers,
                .downloaded = file.completed,
                .observed_ms = now_ms(self.io),
            }, .min_interval_ms = @as(i64, scraped.min_request_interval_seconds) * 1000 };
        }
        return error.ScrapeTorrentMissing;
    }

    pub fn leave_to_seed(
        self: Service,
        seed: accounting.Seed,
        completion: *accounting.Completion,
    ) void {
        self.workspace.mutex.lockUncancelable(self.io);
        download_race.abandon(self);
        completion.owed = self.finished();
        for ([_]bool{ true, false }) |answered| {
            for (self.workspace.live_records()) |*record| {
                if (record.started == answered) self.leave_record(record, seed, completion);
            }
        }
        self.workspace.mutex.unlock(self.io);
        self.stop();
    }

    fn leave_record(
        self: Service,
        record: *Record,
        seed: accounting.Seed,
        completion: *accounting.Completion,
    ) void {
        const query_options = record.query orelse return;
        if (!record.started_attempted) return;
        if (!record.started and record.start_refused) return;
        const url = query_options.url;
        if (completion.of(self.info_hash, url) != null) return;
        const same_port = query_options.port == seed.port;
        const kept = seed.catalog.contains(url) and (same_port or !record.started);
        completion.hear(self.info_hash, url, .{
            .last = if (!kept) .closed else if (record.started) .answered else .started,
            .completed = !kept or record.completed_sent,
            .address = query_options.address,
            .tracker_id = record.status.tracker_id_bytes(),
        });
        if (!kept) return;
        record.started = false;
        record.started_attempted = false;
    }

    pub fn stop(self: Service) void {
        defer self.workspace.service_active.store(false, .release);
        const protection = self.io.swapCancelProtection(.blocked);
        defer _ = self.io.swapCancelProtection(protection);
        self.workspace.mutex.lockUncancelable(self.io);
        defer self.workspace.mutex.unlock(self.io);
        defer self.workspace.clear_records(self.io);
        download_race.abandon(self);
        self.monitor.take_landing();
        self.hand_over();
        const finish_ms = now_ms(self.io) + self.stop_timeout_ms;
        if (self.finished()) {
            for (self.workspace.live_records()) |*record| {
                if (record.started and !record.completed_sent)
                    self.final_event(record, .completed, finish_ms);
            }
        }
        for ([_]bool{ true, false }) |confirmed| {
            for (self.workspace.live_records()) |*record| {
                if (record.started == confirmed and record.started_attempted) {
                    self.final_event(record, .stopped, finish_ms);
                }
            }
        }
        if (self.monitor.phase.load(.acquire) != .disabled) {
            self.monitor.phase.store(.stopped, .release);
        }
    }

    fn hand_over(self: Service) void {
        const board = self.network.farewells() orelse return;
        if (self.stop_timeout_ms == 0) return;
        const completed = self.finished();
        for (self.workspace.live_records()) |*record| {
            if (!record.started_attempted) continue;
            var message = self.farewell_message(record) orelse continue;
            const heard = record.started or !record.start_refused;
            message.completed_first = completed and heard and !record.completed_sent;
            if (!board.send(self.io, message)) return;
            record.started = false;
            record.started_attempted = false;
            record.session = null;
        }
    }

    fn farewell_message(self: Service, record: *const Record) ?farewell.Message {
        var query_options = record.query orelse return null;
        query_options.left_bytes = self.announce_left(query_options.left_bytes);
        query_options.num_want = 0;
        const finish_ms = now_ms(self.io) + self.stop_timeout_ms;
        const request: farewell.Request = if (query_options.http_url) |url| request: {
            var options_http = self.http_options(query_options, url, .stopped, finish_ms);
            options_http.tracker_id = record.status.tracker_id_bytes();
            break :request .{ .http = options_http };
        } else request: {
            const reopened = self.network.udp_trackers_relayed() and !record.proxy_failed;
            if (record.session == null and !reopened) return null;
            break :request .{ .udp = .{
                .session = record.session,
                .options = self.options(query_options, .stopped, finish_ms),
                .hostname = query_options.host,
                .config = self.network.proxy,
            } };
        };
        return .{
            .request = request,
            .tracker = farewell.Key.of(self.info_hash, query_options.url).tracker,
            .budget_ms = self.stop_timeout_ms,
            .likely = record.started and record.working,
        };
    }

    fn policy_port(self: Service, query_options: Query) !u16 {
        const port = query_options.address.getPort();
        const resolver = self.dns_policy orelse return port;
        const host = if (query_options.http_url) |url| url.host else query_options.host;
        if (host.len == 0) return port;
        const use: announce_network.Use = if (query_options.http_url == null)
            .tracker_udp
        else
            .tracker_http;
        if (!self.network.local_lookup_allowed(use)) return port;
        if (query_options.http_url) |url| if (url.literal != null) return port;
        const decision = try resolver.decision(
            self.io,
            host,
            if (query_options.http_url == null) .udp else .tcp,
            port,
            .{ .timeout_ms = self.timeout_ms, .deadline_ms = self.query_deadline() },
        );
        const allowed = try decision.check();
        if (query_options.http_url != null and allowed.port != port) {
            return error.TrackerPolicyExcluded;
        }
        return allowed.port;
    }

    fn vote_external(self: Service, query_options: Query, response: udp.Announce) !void {
        const shared = self.external_address orelse return;
        const url = query_options.http_url orelse return;
        const ip = response.external_ip orelse return;
        shared.vote(self.io, url.host, ip) catch |err| {
            if (err == error.Canceled) return err;
        };
    }

    pub fn tracker_blocked(self: Service, address: Io.net.IpAddress) bool {
        const filter = self.ip_filter orelse return false;
        if (address_unspecified(address)) return false;
        return !filter.allows(self.io, address);
    }

    fn validate(self: Service) !void {
        if (self.tls_root_der.len > trust_bundle.bytes_max) return error.InputTooLarge;
        if (self.timeout_ms == 0 or self.timeout_ms > client.timeout_ms_max) {
            return error.InvalidTimeout;
        }
        if (self.stop_timeout_ms > client.timeout_ms_max) return error.InvalidTimeout;
        if (self.num_want < -1) return error.InvalidNumWant;
        if (self.scrape_interval_ms != 0 and self.scrape_interval_ms < scrape_interval_ms_min) {
            return error.InvalidScrapeInterval;
        }
    }

    fn run(self: Service) void {
        defer self.workspace.service_active.store(false, .release);
        if (self.monitor.board) |board| board.enter_consumer();
        defer if (self.monitor.board) |board| board.leave_consumer();
        self.loop() catch |err| {
            if (err != error.Canceled) self.monitor.failed(err) catch {};
        };
    }

    fn loop(self: Service) !void {
        while (true) {
            try self.io.checkCancel();
            const finish_ms = self.work_deadline();
            if (now_ms(self.io) >= finish_ms) {
                if (self.policy_deadline_ms == null) return;
                try self.io.sleep(.fromMilliseconds(policy_poll_ms), .awake);
                continue;
            }
            const next_ms = try self.tick(finish_ms);
            const delay_ms = @max(next_ms -| now_ms(self.io), 1);
            const wait_ms = if (self.policy_deadline_ms != null)
                @min(delay_ms, policy_poll_ms)
            else
                delay_ms;
            try self.monitor.wait_until(self.io, now_ms(self.io) +| wait_ms);
        }
    }

    fn tick(self: Service, finish_ms: i64) !i64 {
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        return self.tick_locked(finish_ms);
    }

    const Pass = enum { listed, delayed };

    fn tick_locked(self: Service, finish_ms: i64) !i64 {
        var next_ms = finish_ms;
        self.monitor.take_landing();
        try download_race.land_finished(self);
        try self.sync_board_locked(finish_ms);
        if (self.monitor.take_scrape()) |request| _ = try self.scrape_locked(request.tracker_index);
        const requested = self.monitor.take_reannounce();
        const fanout = self.fanout orelse tiers.Fanout{};
        var walks = [2]tiers.Walk{ .{ .fanout = fanout }, .{ .fanout = fanout } };
        self.workspace.sync_order();
        const order = self.workspace.order[0..self.workspace.order_len];
        for (self.workspace.live_records()) |*record| {
            record.delayed = false;
            if (record.query == null or !requested) continue;
            record.silence_ignored = true;
            record.schedule.request(now_ms(self.io));
        }
        for ([_]Pass{ .listed, .delayed }) |pass| for (order) |slot| {
            const record = &self.workspace.records[slot];
            const query_options = record.query orelse continue;
            if (pass == .delayed and !record.delayed) continue;
            if (record.flying) continue;
            if (now_ms(self.io) >= finish_ms) break;
            const walk = &walks[@intFromBool(query_options.address == .ip6)];
            const owed = self.completed_due(record);
            if (self.fanout != null and !owed and walk.step(query_options.tier) != .attempt) {
                record.idle = !record.schedule.retired;
                continue;
            }
            const idle = record.idle and !record.schedule.retired;
            if (idle or self.due_ms(record) <= now_ms(self.io)) {
                if (pass == .listed and self.delay_silent(record)) continue;
                const open_ms = download_race.open_ms(self, query_options.url) orelse break;
                if (now_ms(self.io) < open_ms) {
                    next_ms = @min(next_ms, open_ms);
                    break;
                }
                record.idle = false;
                record.silence_ignored = false;
                const asked = self.refresh_query(query_options);
                if (download_race.launch(self, record, asked, finish_ms)) continue;
                self.refresh_locked(record, finish_ms) catch |err| {
                    if (err == error.Canceled) return err;
                };
            }
            if (record.working) walk.succeeded(query_options.tier);
            next_ms = @min(next_ms, self.due_ms(record));
        };
        try self.scrape_due(finish_ms);
        return @min(next_ms, self.scrape_wake_ms());
    }

    fn due_ms(self: Service, record: *const Record) i64 {
        return if (self.completed_due(record)) std.math.minInt(i64) else record.schedule.next_ms;
    }

    fn completed_due(self: Service, record: *const Record) bool {
        const untried = record.started and !record.completed_sent and
            record.schedule.failed_rounds == 0 and !record.schedule.retired;
        return untried and self.finished();
    }

    fn finished(self: Service) bool {
        return accounting.completed(self.accounting, self.progress.snapshot());
    }

    fn delay_silent(self: Service, record: *Record) bool {
        if (record.silence_ignored) return false;
        record.delayed = self.network.silent(self.io, record.query.?.url);
        return record.delayed;
    }

    fn sync_board_locked(self: Service, finish_ms: i64) !void {
        const board = self.monitor.board orelse return;
        if (!board.has_pending()) return;
        const taken = board.take(self.io, &self.workspace.added);
        const template = self.template_query();
        if (taken.replace) {
            download_race.abandon(self);
            self.workspace.clear_records(self.io);
        }
        for (taken.added) |added| self.admit_added_locked(added, template, finish_ms) catch |err| {
            if (err == error.Canceled) return err;
            self.alerting().failed(self.io, &tracker_status.Entry{}, self.next_index(), err);
            self.monitor.failed(err) catch {};
        };
        self.publish_locked();
    }

    fn next_index(self: Service) u8 {
        var next: u8 = 0;
        for (self.workspace.live_records()) |*record| {
            const value = record.query orelse continue;
            next = @max(next, value.tracker_index +| 1);
        }
        return next;
    }

    fn template_query(self: Service) ?Query {
        for (self.workspace.live_records()) |*record| if (record.query) |value| return value;
        return null;
    }

    fn admit_added_locked(
        self: Service,
        added: tracker_status.Added,
        template: ?Query,
        finish_ms: i64,
    ) !void {
        const port = if (template) |value| value.port else self.listen_port;
        if (port == 0) return error.InvalidPort;
        const target = try runtime_admission.target(added.url, self.tls_root_der.len != 0);
        const address = try runtime_admission.resolve(self.io, target, .{
            .family = if (template) |value| std.meta.activeTag(value.address) else null,
            .timeout_ms = self.timeout_ms,
            .deadline_ms = @min(finish_ms, now_ms(self.io) +| self.timeout_ms),
        }, .{
            .packet = &self.workspace.packet,
            .addresses = &self.workspace.resolved,
            .resolvers = &self.workspace.resolvers,
        });
        const query_options: Query = .{
            .address = address,
            .url_data = target.url_data,
            .http_url = target.http,
            .port = port,
            .left_bytes = if (template) |value| value.left_bytes else 1,
            .num_want = self.num_want,
            .host = target.host,
            .url = added.url,
            .tier = added.tier,
            .tracker_index = self.next_index(),
        };
        if (query_options.num_want < -1) return error.InvalidNumWant;
        const record = try self.workspace.admit(query_options);
        record.schedule.request(now_ms(self.io));
    }

    fn work_deadline(self: Service) i64 {
        const deadline = self.policy_deadline_ms orelse return self.deadline_ms;
        const active = deadline.load(.acquire);
        return if (active == 0) now_ms(self.io) +| self.timeout_ms else active;
    }

    pub fn query_deadline(self: Service) i64 {
        return self.work_deadline();
    }

    fn refresh(self: Service, record: *Record, finish_ms: i64) !void {
        try self.workspace.mutex.lock(self.io);
        defer self.workspace.mutex.unlock(self.io);
        try self.refresh_locked(record, finish_ms);
    }

    fn refresh_locked(self: Service, record: *Record, finish_ms: i64) !void {
        const query_options = self.refresh_query(record.query orelse return);
        try self.deliver(record, try self.announce(record, query_options, finish_ms));
    }

    fn refresh_query(self: Service, listed: Query) Query {
        var query_options = listed;
        query_options.place_wait_ms = null;
        query_options.left_bytes = self.announce_left(query_options.left_bytes);
        query_options.num_want = if (self.peer_inbox != null and query_options.left_bytes != 0)
            self.num_want
        else
            0;
        return query_options;
    }

    pub fn deliver(self: Service, record: *Record, response: udp.AnnounceResponse) !void {
        if (response == .failure) return;
        const inbox = self.peer_inbox orelse return;
        for (response.success.peers) |peer| {
            inbox.push(self.io, client.peer_address(peer)) catch |err| {
                if (err == error.InvalidPort) continue;
                if (err == error.TooManyPeers) return;
                if (err != error.Canceled) try self.failed(record, err);
                return err;
            };
        }
    }

    fn announce(
        self: Service,
        record: *Record,
        query_options: Query,
        finish_ms: i64,
    ) !udp.AnnounceResponse {
        const begun = self.begin(record, query_options);
        defer self.monitor.phase.store(.waiting, .release);
        const result = self.ask_tracker(record, query_options, begun.event, finish_ms);
        try self.land(record, .{
            .query = query_options,
            .begun = begun,
            .result = result,
            .hint = self.retry_hint(query_options),
        });
        return result;
    }

    pub fn begin(self: Service, record: *Record, query_options: Query) Begun {
        self.monitor.phase.store(.announcing, .release);
        record.updating = true;
        self.publish_locked();
        return .{
            .event = self.announce_event(record, query_options.left_bytes),
            .attempted_before = record.started_attempted,
        };
    }

    pub fn ask_tracker(
        self: Service,
        record: *Record,
        query_options: Query,
        event: udp.Event,
        finish_ms: i64,
    ) !udp.AnnounceResponse {
        const waited_ms = if (event == .started) try self.wait_farewell(record) else 0;
        const tracker_index = if (record.query) |value| value.tracker_index else 0;
        self.alerting().announcing(self.io, tracker_index, @backingInt(event));
        return self.exchange(record, query_options, event, finish_ms + waited_ms);
    }

    pub fn land(self: Service, record: *Record, landing: Landing) !void {
        defer self.publish_locked();
        record.updating = false;
        const response = landing.result catch |err| {
            if (err == error.TrackerDeferred) {
                record.schedule.next_ms = now_ms(self.io) + schedule_module.manual_delay_ms_min;
            } else if (err != error.Canceled) try self.failed(record, err);
            return;
        };
        if (response == .success)
            return self.announced(record, landing.query, response.success);
        if (!record.started) {
            record.started_attempted = landing.begun.attempted_before;
            record.start_refused = true;
        }
        if (landing.begun.event == .completed) record.completed_sent = false;
        record.status.record_failure(error.TrackerFailure, response.failure);
        try self.failed_with_hint(record, error.TrackerFailure, landing.hint);
    }

    fn wait_farewell(self: Service, record: *Record) !i64 {
        const url = if (record.query) |value| value.url else return 0;
        record.deferred = false;
        return self.network.wait_farewell(self.io, .of(self.info_hash, url)) catch |err| {
            if (err != error.Timeout) return err;
            record.deferred = true;
            return error.TrackerDeferred;
        };
    }

    fn announced(
        self: Service,
        record: *Record,
        query_options: Query,
        response: udp.Announce,
    ) !void {
        record.started = true;
        record.working = true;
        record.status.record_success(response);
        if (self.scrape_interval_ms != 0) {
            const next_ms = now_ms(self.io) +| @as(i64, self.scrape_interval_ms);
            record.status.scrape_next_ms = @max(record.status.scrape_next_ms, next_ms);
        }
        try record.schedule.succeeded_interval(now_ms(self.io), .{
            .interval_seconds = response.interval_seconds,
            .min_interval_seconds = response.min_interval_seconds,
            .floor_seconds = self.announce_interval_s_min,
        });
        if (self.fanout != null and !self.workspace.deferred_any())
            self.workspace.promote(self.workspace.slot_of(record));
        try self.monitor.success();
        self.alerting().announced(self.io, &record.status, query_options.tracker_index);
        try self.vote_external(query_options, response);
    }

    fn alerting(self: Service) tracker_status.Alerting {
        return .{ .sink = self.alert_sink orelse self.monitor.alert_sink };
    }

    fn announce_event(self: Service, record: *const Record, left_bytes: u64) udp.Event {
        if (!record.started) return .started;
        if (!record.completed_sent and left_bytes == 0 and self.finished()) return .completed;
        return .none;
    }

    fn announce_left(self: Service, initial_left_bytes: u64) u64 {
        return accounting.remaining(self.accounting, self.progress.snapshot(), initial_left_bytes);
    }

    fn failed(self: Service, record: *Record, err: anyerror) !void {
        try self.failed_with_hint(record, err, .unspecified);
    }

    fn failed_with_hint(
        self: Service,
        record: *Record,
        err: anyerror,
        hint: schedule_module.RetryHint,
    ) !void {
        record.working = false;
        if (err != error.TrackerFailure) record.status.record_failure(err, &.{});
        const index = if (record.query) |value| value.tracker_index else 0;
        self.alerting().failed(self.io, &record.status, index, err);
        record.schedule.backoff_pct = self.backoff_pct;
        try record.schedule.failed_with_hint(now_ms(self.io), hint);
        try self.monitor.failed(err);
    }

    fn retry_hint(self: Service, query_options: Query) schedule_module.RetryHint {
        if (query_options.http_url == null) return .unspecified;
        return self.workspace.http.retry_hint;
    }

    fn exchange(
        self: Service,
        record: *Record,
        query_options: Query,
        event: udp.Event,
        finish_ms: i64,
    ) !udp.AnnounceResponse {
        if (now_ms(self.io) >= finish_ms) return error.Timeout;
        if (query_options.http_url) |url| {
            return self.exchange_http(record, query_options, url, event, finish_ms);
        }
        if (record.session) |*stale| if (stale.relay_lost(self.io)) {
            stale.deinit(self.io);
            record.session = null;
        };
        if (record.session == null) {
            record.session = client.Session.open_host(self.io, .{
                .address = query_options.address,
                .hostname = query_options.host,
                .config = self.network.proxy,
                .finish = timestamp_ms(finish_ms),
            }) catch |err| {
                if (err != error.Canceled) record.proxy_failed = true;
                return err;
            };
            record.proxy_failed = false;
        }
        const session = &record.session.?;
        session.timing = self.udp_timing;
        const sent: http_gate.Sent = .{
            .start_ms = now_ms(self.io),
            .timeout_ms = self.timeout_ms,
            .proxied = session.relay != null,
        };
        const response = session.announce(self.io, self.options(query_options, event, finish_ms), .{
            .packet = &self.workspace.packet,
            .peers = &self.workspace.peers,
        }) catch |err| {
            self.network.settle(self.io, query_options.url, sent, err);
            if (session.announce_attempted) record.attempted(event);
            const relay_doubtful = session.relay != null and err != error.Canceled;
            if (relay_doubtful or !record.started_attempted) {
                session.deinit(self.io);
                record.session = null;
            }
            return err;
        };
        self.network.settle(self.io, query_options.url, sent, null);
        if (session.announce_attempted) record.attempted(event);
        return response;
    }

    fn exchange_http(
        self: Service,
        record: *Record,
        query_options: Query,
        url: http_url_module.Http,
        event: udp.Event,
        finish_ms: i64,
    ) !udp.AnnounceResponse {
        self.workspace.http.announce_attempted = false;
        defer if (self.workspace.http.announce_attempted) record.attempted(event);
        var options_http = self.http_options(query_options, url, event, finish_ms);
        options_http.tracker_id = record.status.tracker_id_bytes();
        return http_client.announce(self.io, options_http, &self.workspace.http);
    }

    fn http_options(
        self: Service,
        query_options: Query,
        url: http_url_module.Http,
        event: udp.Event,
        finish_ms: i64,
    ) http_client.Options {
        const common = self.options(query_options, event, finish_ms);
        return self.network.announce_options(.{
            .address = common.address,
            .url = url,
            .tls_root_der = self.tls_root_der,
            .tls_root_cache = &self.workspace.root_cache,
            .info_hash = common.info_hash,
            .peer_id = common.peer_id,
            .key = self.key,
            .port = common.port,
            .event = common.event,
            .num_want = common.num_want,
            .left_bytes = common.left_bytes,
            .downloaded_bytes = common.downloaded_bytes,
            .uploaded_bytes = common.uploaded_bytes,
            .timeout_ms = common.timeout_ms,
            .deadline = common.deadline,
            .place_wait_ms = if (event == .started) query_options.place_wait_ms else null,
        });
    }

    fn options(
        self: Service,
        query_options: Query,
        event: udp.Event,
        finish_ms: i64,
    ) client.Options {
        const snapshot = self.progress.snapshot();
        return .{
            .address = query_options.address,
            .info_hash = self.info_hash,
            .peer_id = self.peer_id,
            .key = self.key,
            .port = if (self.announce_port != 0) self.announce_port else query_options.port,
            .url_data = query_options.url_data,
            .event = event,
            .num_want = query_options.num_want,
            .left_bytes = query_options.left_bytes,
            .downloaded_bytes = if (self.received_bytes) |counter|
                counter.load(.acquire)
            else
                snapshot.written_bytes,
            .uploaded_bytes = if (self.uploaded_bytes) |counter| counter.load(.acquire) else 0,
            .timeout_ms = self.timeout_ms,
            .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
            },
        };
    }

    fn final_event(self: Service, record: *Record, event: udp.Event, finish_ms: i64) void {
        if (now_ms(self.io) >= finish_ms) return;
        if (event == .completed and record.completed_sent) return;
        var query_options = record.query orelse return;
        if (query_options.http_url == null and record.session == null) return;
        query_options.left_bytes = self.announce_left(query_options.left_bytes);
        query_options.num_want = 0;
        const response = self.exchange(record, query_options, event, finish_ms) catch |err| {
            self.monitor.failed(err) catch {};
            return;
        };
        if (response == .failure) {
            self.monitor.failed(error.TrackerFailure) catch {};
        } else {
            self.monitor.success() catch {};
        }
    }
};

test {
    _ = @import("download_lifecycle_test.zig");
    _ = @import("proxied_stop_test.zig");
    _ = runtime_admission;
    _ = tracker_status;
}

fn address_unspecified(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
}

fn same_query(first: Query, second: Query) bool {
    if (!first.address.eql(&second.address) or first.port != second.port) return false;
    if (first.http_url) |url| {
        const other = second.http_url orelse return false;
        return url.eql(other);
    }
    return second.http_url == null and std.mem.eql(u8, first.url_data, second.url_data);
}

fn completion_ready(snapshot: progress_module.Snapshot) bool {
    return accounting.completed(.progress, snapshot);
}

fn remaining_bytes(snapshot: progress_module.Snapshot, initial_left_bytes: u64) u64 {
    return accounting.remaining(.progress, snapshot, initial_left_bytes);
}

fn timestamp_ms(value_ms: i64) Io.Clock.Timestamp {
    return .{ .clock = .awake, .raw = .fromNanoseconds(@as(i96, value_ms) * std.time.ns_per_ms) };
}

pub fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

const PolicyClock = struct {
    deadline: std.atomic.Value(i64) = .init(0),
    now_ms: i64 = 0,
    step: usize = 0,
    invalid_sleep: bool = false,

    fn now(context: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        const self: *PolicyClock = @ptrCast(@alignCast(context.?));
        return .fromNanoseconds(@as(i96, self.now_ms) * std.time.ns_per_ms);
    }

    fn check_cancel(_: ?*anyopaque) Io.Cancelable!void {}

    fn wait(context: ?*anyopaque, _: *const u32, _: u32, timeout: Io.Timeout) Io.Cancelable!void {
        const self: *PolicyClock = @ptrCast(@alignCast(context.?));
        const finish_ms = switch (timeout) {
            .deadline => |deadline| deadline.raw.toMilliseconds(),
            else => return error.Canceled,
        };
        try sleep(context, .{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(finish_ms - self.now_ms),
        } });
    }

    fn sleep(context: ?*anyopaque, timeout: Io.Timeout) Io.Cancelable!void {
        const self: *PolicyClock = @ptrCast(@alignCast(context.?));
        const delay_ms = switch (timeout) {
            .duration => |duration| duration.raw.toMilliseconds(),
            else => return error.Canceled,
        };
        if (delay_ms != policy_poll_ms) self.invalid_sleep = true;
        self.now_ms += policy_poll_ms;
        const deadlines = [_]i64{ 100, 40, 200, 0, 0 };
        if (self.step >= deadlines.len) return error.Canceled;
        self.deadline.store(deadlines[self.step], .release);
        self.step += 1;
        if (self.step == deadlines.len) return error.Canceled;
    }
};

test "download tracker: virtual clock retains idle and expired policies for later rearming" {
    var clock: PolicyClock = .{};
    var vtable = testing_io.vtable.*;
    vtable.now = PolicyClock.now;
    vtable.sleep = PolicyClock.sleep;
    vtable.futexWait = PolicyClock.wait;
    vtable.checkCancel = PolicyClock.check_cancel;
    const io = Io{ .userdata = &clock, .vtable = &vtable };
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var service = Service{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 1,
        .policy_deadline_ms = &clock.deadline,
        .timeout_ms = 1000,
    };
    try std.testing.expectError(error.Canceled, service.loop());
    try std.testing.expectEqual(@as(usize, 5), clock.step);
    try std.testing.expectEqual(@as(i64, 125), clock.now_ms);
    try std.testing.expect(!clock.invalid_sleep);
    try std.testing.expectEqual(@as(i64, 1125), service.work_deadline());
    try std.testing.expectEqual(@as(i64, 1125), service.query_deadline());
    clock.deadline.store(40, .release);
    try std.testing.expectEqual(@as(i64, 40), service.query_deadline());
    clock.deadline.store(200, .release);
    try std.testing.expectEqual(@as(i64, 200), service.query_deadline());
    service.policy_deadline_ms = null;
    try std.testing.expectEqual(@as(i64, 1), service.work_deadline());
    try service.loop();
    try std.testing.expectEqual(@as(usize, 5), clock.step);
}

test "download tracker: admission deduplicates address URLData and listening port" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    const initial = Query{
        .address = .{ .ip4 = .loopback(80) },
        .url_data = "/a?secret=value",
        .port = 6881,
        .left_bytes = 1,
    };
    const first = try workspace.admit(initial);
    try std.testing.expect(first == try workspace.admit(initial));
    var changed = initial;
    changed.url_data = "/a?secret=other";
    try std.testing.expect(first != try workspace.admit(changed));
    changed = initial;
    changed.port += 1;
    try std.testing.expect(first != try workspace.admit(changed));
    changed = initial;
    changed.address = .{ .ip6 = .loopback(80) };
    try std.testing.expect(first != try workspace.admit(changed));
    for (4..records_max) |index| {
        changed.address = .{ .ip4 = .loopback(@intCast(index + 100)) };
        _ = try workspace.admit(changed);
    }
    changed.address = .{ .ip4 = .loopback(999) };
    try std.testing.expectError(error.TooManyTrackers, workspace.admit(changed));
    try std.testing.expect(first == try workspace.admit(initial));
}

test "download tracker: completion requires flushed newly written data" {
    var progress: progress_module.Progress = .{};
    progress.metadata(32775, 2);
    progress.set_verified_bytes(32768);
    progress.transferring();
    progress.written(7);
    progress.flushing();
    try std.testing.expect(!completion_ready(progress.snapshot()));
    try std.testing.expectEqual(@as(u64, 0), remaining_bytes(progress.snapshot(), 1));
    progress.completed();
    try std.testing.expect(completion_ready(progress.snapshot()));
    progress.reset();
    progress.metadata(32775, 2);
    progress.set_verified_bytes(32775);
    progress.completed();
    try std.testing.expect(!completion_ready(progress.snapshot()));
    progress.reset();
    progress.metadata(0, 0);
    progress.completed();
    try std.testing.expect(!completion_ready(progress.snapshot()));
    progress.reset();
    try std.testing.expectEqual(@as(u64, 1), remaining_bytes(progress.snapshot(), 1));
}

test "download tracker: byte counters distinguish resumed data from downloads" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service = Service{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 10000,
        .timeout_ms = 1000,
    };
    progress.metadata(32775, 2);
    progress.set_verified_bytes(32768);
    progress.transferring();
    progress.written(7);
    const options = service.options(.{
        .address = .{ .ip4 = .loopback(80) },
        .port = 6881,
        .left_bytes = remaining_bytes(progress.snapshot(), 1),
    }, .none, 10000);
    try std.testing.expectEqual(@as(u64, 7), options.downloaded_bytes);
    try std.testing.expectEqual(@as(u64, 0), options.left_bytes);
    try std.testing.expectEqual(@as(u64, 0), options.uploaded_bytes);
    try std.testing.expectEqual(@as(u32, 3), options.key.?);
    var uploaded: std.atomic.Value(u64) = .init(9007199254740993);
    var counted = service;
    counted.uploaded_bytes = &uploaded;
    var received: std.atomic.Value(u64) = .init(65543);
    counted.received_bytes = &received;
    const uploaded_options = counted.options(.{
        .address = .{ .ip4 = .loopback(80) },
        .port = 6881,
        .left_bytes = 0,
    }, .stopped, 10000);
    try std.testing.expectEqual(@as(u64, 9007199254740993), uploaded_options.uploaded_bytes);
    try std.testing.expectEqual(@as(u64, 65543), uploaded_options.downloaded_bytes);
}

test "download tracker: invalid requests and empty task admission perform no socket I/O" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var service = Service{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(testing_io) + 1000,
        .timeout_ms = 1000,
    };
    try std.testing.expect((try service.start()) == null);
    var query_options = Query{
        .address = .{ .ip4 = .loopback(80) },
        .port = 0,
        .left_bytes = 1,
    };
    try std.testing.expectError(error.InvalidPort, service.query(query_options));
    query_options.port = 6881;
    query_options.num_want = -2;
    try std.testing.expectError(error.InvalidNumWant, service.query(query_options));
    query_options.num_want = 64;
    var oversized: [udp_options.url_data_bytes_max + 1]u8 = undefined;
    query_options.url_data = &oversized;
    try std.testing.expectError(error.UrlDataTooLarge, service.query(query_options));
    query_options.url_data = &.{};
    service.timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, service.query(query_options));
    try std.testing.expectError(error.InvalidTimeout, service.start());
    try std.testing.expectEqual(@as(usize, 0), workspace.live_records().len);
    service.stop();
    try std.testing.expectEqual(monitor_module.Phase.disabled, monitor.snapshot().phase);
}

test "download tracker: failed attempts retain bounded retry schedule and diagnostics" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service = Service{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(testing_io) + 1000,
        .timeout_ms = 1000,
    };
    const record = try workspace.admit(.{
        .address = .{ .ip4 = .loopback(1) },
        .port = 6881,
        .left_bytes = 1,
    });
    for (0..12) |_| try service.failed(record, error.Timeout);
    try std.testing.expectEqual(@as(u8, 8), record.schedule.failed_rounds);
    try std.testing.expectEqual(@as(u32, 12), monitor.snapshot().failures);
    try std.testing.expectEqualStrings("Timeout", monitor.snapshot().error_name);
    try record.schedule.succeeded(1000, 0);
    try std.testing.expectEqual(@as(u8, 0), record.schedule.failed_rounds);
    try std.testing.expectEqual(@as(i64, 2000), record.schedule.next_ms);
}

test "download tracker: a silent tracker does not delay the others and keeps its place" {
    const farewell_test = @import("farewell_test.zig");
    const script = @import("download_lifecycle_test.zig");
    const io = testing_io;
    const pair = try farewell_test.TrackerPair.create(io);
    defer pair.destroy(io);
    const harness = try script.Harness.create(io);
    defer harness.destroy();
    var service = harness.service(io);
    service.info_hash = farewell_test.hash_of(7);
    service.fanout = .{ .announce_to_all_trackers = true };
    service.network.limits.gate = &pair.gate;
    var urls: [2][128]u8 = undefined;
    for ([_]*farewell_test.SlowHttpTracker{ &pair.silent, &pair.live }, 0..) |tracker, index| {
        const url = try tracker.url_changed(&urls[index]);
        _ = try harness.workspace.admit(.{
            .address = tracker.server.socket.address,
            .http_url = try http_url_module.parse(url),
            .port = 6881,
            .left_bytes = 1,
            .url = url,
            .tracker_index = @intCast(index),
        });
    }
    try pair.send_stopped(io, 7);
    const records = harness.workspace.live_records();
    const finish_ms = now_ms(io) + 8000;
    while (!records[0].started or !records[1].started) {
        try std.testing.expect(now_ms(io) < finish_ms);
        _ = try service.tick(finish_ms);
        try io.sleep(.fromMilliseconds(20), .awake);
    }
    try pair.expect_live_first();
    const statuses = try service.statuses_locked(&harness.statuses);
    for (statuses, 0..) |status, index| {
        try std.testing.expectEqual(@as(u8, @intCast(index)), status.tracker_index);
        try std.testing.expectEqual(@as(u8, 0), status.failed_rounds);
        try std.testing.expectEqual(@as(u32, 0), status.entry.failures);
    }
}

test "download tracker: waiting for an HTTP place is not a failure and is tried again soon" {
    const places_test = @import("http_gate_test.zig");
    const script = @import("download_lifecycle_test.zig");
    const io = testing_io;
    var live = try places_test.LiveTracker.init(io);
    defer live.deinit(io);
    var live_task = try io.concurrent(places_test.LiveTracker.serve, .{ &live, io });
    defer _ = live_task.cancel(io) catch {};
    const harness = try script.Harness.create(io);
    defer harness.destroy();
    var gate: http_client.Gate = .{};
    gate.configure(io, 1);
    const held = try gate.enter(io, 1, .none);
    var service = harness.service(io);
    service.timeout_ms = 200;
    service.network.limits.gate = &gate;
    var url_bytes: [128]u8 = undefined;
    const url = try live.url(&url_bytes);
    const record = try harness.workspace.admit(.{
        .address = live.server.socket.address,
        .http_url = try http_url_module.parse(url),
        .port = 6881,
        .left_bytes = 1,
        .url = url,
    });
    const finish_ms = now_ms(io) + 8000;
    _ = try service.tick(finish_ms);
    try std.testing.expect(!record.started and !record.started_attempted);
    try std.testing.expectEqual(@as(u8, 0), record.schedule.failed_rounds);
    try std.testing.expectEqual(@as(u32, 0), record.status.failures);
    const retry_ms_max = now_ms(io) + schedule_module.manual_delay_ms_min;
    try std.testing.expect(record.schedule.next_ms <= retry_ms_max);
    gate.leave(io, held, .unanswered);
    while (!record.started) {
        try std.testing.expect(now_ms(io) < finish_ms);
        _ = try service.tick(finish_ms);
        try io.sleep(.fromMilliseconds(20), .awake);
    }
    try std.testing.expectEqual(@as(u32, 0), record.status.failures);
}

const RetryHttpTracker = struct {
    server: *Io.net.Server,
    bodies: []const []const u8,
    announces: u32 = 0,

    fn serve(self: *RetryHttpTracker, io: Io) !void {
        for (self.bodies) |body| {
            const stream = try @import("../net/tcp_deadline.zig").accept(io, self.server, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            defer stream.close(io);
            var request: [8192]u8 = undefined;
            _ = try http_test_request(io, stream, &request);
            self.announces += 1;
            var output: [256]u8 = undefined;
            const response = try std.fmt.bufPrint(
                &output,
                "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
                .{ body.len, body },
            );
            try http_test_write(io, stream, response);
        }
    }
};

test "download tracker: BEP 31 retry in delays and never retires an HTTP tracker" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var remote: RetryHttpTracker = .{ .server = &server, .bodies = &.{
        "d14:failure reason4:busy8:retry ini10ee",
        "d14:failure reason4:gone8:retry in5:nevere",
    } };
    var future = try io.concurrent(RetryHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service: Service = .{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(io) + 3000,
        .timeout_ms = 500,
    };
    var url_bytes: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce", .{server.socket.address});
    const options: Query = .{
        .address = server.socket.address,
        .http_url = try http_url_module.parse(url),
        .port = 6881,
        .left_bytes = 1,
    };
    const before_ms = now_ms(io);
    try std.testing.expect((try service.query(options)) == .failure);
    const record = &workspace.records[0];
    try std.testing.expect(record.schedule.next_ms >= before_ms + 10 * 60000);
    try std.testing.expect(!record.schedule.retired);
    try std.testing.expect((try service.query(options)) == .failure);
    try std.testing.expect(record.schedule.retired);
    try std.testing.expectError(error.TrackerRetired, service.query(options));
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 2), remote.announces);
    try std.testing.expect(!record.started_attempted);
    service.stop();
}

const AmbiguousTracker = struct {
    socket: Io.net.Socket,
    announces: u32 = 0,

    fn serve(self: *AmbiguousTracker, io: Io) !void {
        var bytes: [128]u8 = undefined;
        for (0..8) |_| {
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            const action = std.mem.readInt(u32, bytes[8..12], .big);
            var response: [20]u8 = @splat(0);
            @memcpy(response[4..8], bytes[12..16]);
            var length: usize = 20;
            if (action == 0) {
                try std.testing.expectEqual(@as(usize, 16), message.data.len);
                std.mem.writeInt(u64, response[8..16], 123, .big);
                length = 16;
            } else {
                try std.testing.expectEqual(@as(u32, 1), action);
                try std.testing.expectEqual(@as(usize, 98), message.data.len);
                const event = std.mem.readInt(u32, bytes[80..84], .big);
                try std.testing.expectEqual(@as(u32, if (self.announces < 2) 2 else 3), event);
                self.announces += 1;
                if (self.announces == 1) continue;
                std.mem.writeInt(u32, response[0..4], if (self.announces == 2) 3 else 1, .big);
                if (self.announces == 2) length = 8;
            }
            try self.socket.sendTimeout(io, &message.from, response[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
            if (self.announces == 3) return;
        }
        return error.PacketBudgetExhausted;
    }
};

test "download tracker: lost started then rejection still sends stopped" {
    const io = testing_io;
    var remote = AmbiguousTracker{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(AmbiguousTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var progress: progress_module.Progress = .{};
    var monitor: monitor_module.Monitor = .{};
    const service = Service{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(io) + 3000,
        .timeout_ms = 250,
    };
    defer service.stop();
    const options = Query{ .address = remote.socket.address, .port = 6881, .left_bytes = 1 };
    try std.testing.expectError(error.Timeout, service.query(options));
    try std.testing.expect(workspace.records[0].started_attempted);
    try std.testing.expect((try service.query(options)) == .failure);
    try std.testing.expect(workspace.records[0].started_attempted);
    service.stop();
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 3), remote.announces);
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().failures);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().announces);
}

test "download tracker: HTTP and UDP identities share one bounded admission pool" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var query_options: Query = .{
        .address = .{ .ip4 = .loopback(80) },
        .port = 6881,
        .left_bytes = 1,
    };
    const first = try workspace.admit(query_options);
    query_options.http_url = try http_url_module.parse("http://localhost/a?token=one");
    const http = try workspace.admit(query_options);
    try std.testing.expect(first != http);
    try std.testing.expect(http == try workspace.admit(query_options));
    query_options.http_url = try http_url_module.parse("http://LOCALHOST:80/a?token=one");
    try std.testing.expect(http == try workspace.admit(query_options));
    query_options.http_url = try http_url_module.parse("http://other/a?token=one");
    try std.testing.expect(http != try workspace.admit(query_options));
    query_options.http_url = try http_url_module.parse("http://localhost/a?token=two");
    try std.testing.expect(http != try workspace.admit(query_options));
    query_options.http_url = null;
    for (4..records_max) |index| {
        query_options.address = .{ .ip4 = .loopback(@intCast(1000 + index)) };
        _ = try workspace.admit(query_options);
    }
    query_options.address = .{ .ip4 = .loopback(999) };
    try std.testing.expectError(error.TooManyTrackers, workspace.admit(query_options));
}

test "download tracker: HTTP options preserve transfer identity events and exact byte counters" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var uploaded: std.atomic.Value(u64) = .init(9007199254740993);
    const service: Service = .{
        .io = testing_io,
        .workspace = &workspace,
        .tls_root_der = "root DER",
        .monitor = &monitor,
        .progress = &progress,
        .uploaded_bytes = &uploaded,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 10000,
        .timeout_ms = 1000,
    };
    progress.metadata(32775, 2);
    progress.set_verified_bytes(32768);
    progress.written(7);
    const url = try http_url_module.parse("https://127.0.0.1:80/a?token=value");
    const query_options: Query = .{
        .address = .{ .ip4 = .loopback(80) },
        .http_url = url,
        .port = 6881,
        .left_bytes = 0,
        .num_want = 0,
    };
    for ([_]udp.Event{ .started, .none, .completed, .stopped }) |event| {
        const options = service.http_options(query_options, url, event, 9000);
        try std.testing.expectEqual(@as(u64, 9007199254740993), options.uploaded_bytes);
        try std.testing.expectEqual(@as(u64, 7), options.downloaded_bytes);
        try std.testing.expectEqual(@as(u64, 0), options.left_bytes);
        try std.testing.expectEqual(@as(u16, 6881), options.port);
        try std.testing.expectEqual(@as(u32, 3), options.key);
        try std.testing.expectEqual(event, options.event);
        try std.testing.expect(options.url.secure);
        try std.testing.expectEqual(
            @intFromPtr(service.tls_root_der.ptr),
            @intFromPtr(options.tls_root_der.ptr),
        );
        try std.testing.expectEqual(@as(i32, 0), options.num_want);
        try std.testing.expectEqualSlices(u8, &service.peer_id, &options.peer_id);
        try std.testing.expectEqualSlices(u8, &service.info_hash, &options.info_hash);
        try std.testing.expect(options.url.eql(url));
        try std.testing.expectEqual(@as(i64, 9000), options.deadline.?.raw.toMilliseconds());
    }
}

test "download tracker: mismatched HTTP destination and mixed UDP fields fail before admission" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service: Service = .{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(testing_io) + 1000,
        .timeout_ms = 1000,
    };
    var query_options: Query = .{
        .address = .{ .ip4 = .loopback(81) },
        .http_url = try http_url_module.parse("http://localhost/a"),
        .port = 6881,
        .left_bytes = 1,
    };
    try std.testing.expectError(error.InvalidTrackerAddress, service.query(query_options));
    query_options.address = .{ .ip4 = .loopback(80) };
    query_options.url_data = "/udp-only";
    try std.testing.expectError(error.InvalidTrackerUrl, service.query(query_options));
    try std.testing.expectEqual(@as(usize, 0), workspace.live_records().len);
    try std.testing.expect((try service.start()) == null);
    try std.testing.expectEqual(monitor_module.Phase.disabled, monitor.snapshot().phase);
}

test "download tracker: network proxy denies UDP before sockets and shapes HTTP options" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var service: Service = .{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(testing_io) + 1000,
        .timeout_ms = 1000,
        .network = .{
            .proxy = .{ .address = .{ .ip4 = .loopback(1) }, .policy = .{ .kind = .socks5 } },
            .ssl_port = 4433,
            .obfuscated_urls = &.{"http://127.0.0.1/a"},
        },
    };
    try std.testing.expectError(error.SourceRouteDenied, service.query(.{
        .address = .{ .ip4 = .loopback(6969) },
        .port = 6881,
        .left_bytes = 1,
    }));
    for (workspace.live_records()) |record| try std.testing.expect(record.session == null);
    const url = try http_url_module.parse("http://127.0.0.1:80/a");
    const options = service.http_options(.{
        .address = .{ .ip4 = .loopback(80) },
        .http_url = url,
        .port = 6881,
        .left_bytes = 1,
    }, url, .started, now_ms(testing_io) + 1000);
    try std.testing.expect(options.obfuscated);
    try std.testing.expectEqual(@as(?u16, 4433), options.ssl_port);
    try std.testing.expect(options.proxy != null);
    service.network = .{};
    try std.testing.expect(!service.http_options(.{
        .address = .{ .ip4 = .loopback(80) },
        .http_url = url,
        .port = 6881,
        .left_bytes = 1,
    }, url, .started, now_ms(testing_io) + 1000).obfuscated);
}

const AmbiguousHttpTracker = struct {
    server: *Io.net.Server,
    announces: u32 = 0,

    fn serve(self: *AmbiguousHttpTracker, io: Io) !void {
        for (0..3) |index| {
            const stream = try @import("../net/tcp_deadline.zig").accept(io, self.server, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            defer stream.close(io);
            var request: [8192]u8 = undefined;
            const bytes = try http_test_request(io, stream, &request);
            const event = if (index < 2) "&event=started" else "&event=stopped";
            try std.testing.expect(std.mem.indexOf(u8, bytes, event) != null);
            self.announces += 1;
            if (index == 0) continue;
            const body = if (index == 1)
                "d14:failure reason8:rejectede"
            else
                "d8:intervali60e5:peers0:e";
            var output: [256]u8 = undefined;
            const response = try std.fmt.bufPrint(
                &output,
                "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
                .{ body.len, body },
            );
            try http_test_write(io, stream, response);
        }
    }
};

fn http_test_request(io: Io, stream: Io.net.Stream, output: []u8) ![]const u8 {
    var count: usize = 0;
    while (count < output.len) {
        var slices = [_][]u8{output[count..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) } });
        const received = try result.net_read;
        if (received.data_len == 0) return error.EndOfStream;
        count += received.data_len;
        if (std.mem.indexOf(u8, output[0..count], "\r\n\r\n") != null) return output[0..count];
    }
    return error.BufferTooSmall;
}

fn http_test_write(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var sent: usize = 0;
    while (sent < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[sent..]},
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) } });
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        sent += count;
    }
}

test "download tracker: HTTP lost started then rejection still sends stopped without UDP session" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var remote: AmbiguousHttpTracker = .{ .server = &server };
    var future = try io.concurrent(AmbiguousHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service: Service = .{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(io) + 3000,
        .timeout_ms = 500,
    };
    defer service.stop();
    var url_bytes: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce", .{server.socket.address});
    const options: Query = .{
        .address = server.socket.address,
        .http_url = try http_url_module.parse(url),
        .port = 6881,
        .left_bytes = 1,
    };
    try std.testing.expectError(error.HttpTruncatedResponse, service.query(options));
    try std.testing.expect(workspace.records[0].started_attempted);
    try std.testing.expect(workspace.records[0].session == null);
    try std.testing.expect((try service.query(options)) == .failure);
    try std.testing.expect(workspace.records[0].started_attempted);
    service.stop();
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 3), remote.announces);
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().failures);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().announces);
}

test "download tracker: HTTPS trust rejection precedes admission or network I/O" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service: Service = .{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 10000,
        .timeout_ms = 1000,
    };
    try std.testing.expectError(error.TlsTrustRequired, service.query(.{
        .address = .{ .ip4 = .loopback(443) },
        .http_url = try http_url_module.parse("https://127.0.0.1/announce"),
        .port = 6881,
        .left_bytes = 1,
    }));
    try std.testing.expectEqual(@as(usize, 0), workspace.live_records().len);
    const oversized: [trust_bundle.bytes_max + 1]u8 = @splat(0);
    var invalid = service;
    invalid.tls_root_der = &oversized;
    try std.testing.expectError(error.InputTooLarge, invalid.start());
}

const PolicyTracker = struct {
    const Sent = struct { at_ms: i64, finish_ms: i64, left_bytes: u64, event: u32 };
    deadline: std.atomic.Value(i64) = .init(0),
    progress: *progress_module.Progress,
    now_ms: i64 = 0,
    sent: [4]Sent = undefined,
    sent_count: usize = 0,
    transaction: u32 = 0,
    invalid: bool = false,

    fn now(context: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        const self: *PolicyTracker = @ptrCast(@alignCast(context.?));
        return .fromNanoseconds(@as(i96, self.now_ms) * std.time.ns_per_ms);
    }

    fn random(_: ?*anyopaque, output: []u8) void {
        @memset(output, 0);
    }

    fn check_cancel(context: ?*anyopaque) Io.Cancelable!void {
        const self: *PolicyTracker = @ptrCast(@alignCast(context.?));
        if (self.now_ms >= 4500) return error.Canceled;
    }

    fn wait(context: ?*anyopaque, _: *const u32, _: u32, timeout: Io.Timeout) Io.Cancelable!void {
        const self: *PolicyTracker = @ptrCast(@alignCast(context.?));
        const finish_ms = switch (timeout) {
            .deadline => |deadline| deadline.raw.toMilliseconds(),
            else => return error.Canceled,
        };
        try sleep(context, .{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(finish_ms - self.now_ms),
        } });
    }

    fn sleep(context: ?*anyopaque, timeout: Io.Timeout) Io.Cancelable!void {
        const self: *PolicyTracker = @ptrCast(@alignCast(context.?));
        const delay = switch (timeout) {
            .duration => |duration| duration.raw.toMilliseconds(),
            else => return error.Canceled,
        };
        if (delay != policy_poll_ms) self.invalid = true;
        self.now_ms += delay;
        if (self.now_ms == 1250) {
            self.deadline.store(2600, .release);
            self.progress.metadata(10, 3);
            self.progress.set_verified_bytes(5);
            self.progress.transferring();
        }
        if (self.now_ms == 3250) {
            self.deadline.store(0, .release);
            self.progress.completed();
        }
    }

    fn batch(
        context: ?*anyopaque,
        operations: *Io.Batch,
        timeout: Io.Timeout,
    ) Io.Batch.AwaitConcurrentError!void {
        const self: *PolicyTracker = @ptrCast(@alignCast(context.?));
        const finish = switch (timeout) {
            .deadline => |deadline| deadline.raw.toMilliseconds(),
            else => return error.Canceled,
        };
        if (finish != self.now_ms + 100) self.invalid = true;
        const operation = operations.storage[0].submission.operation;
        const result: Io.Operation.Result = switch (operation) {
            .net_send => |outgoing| try self.send(outgoing, finish),
            .net_receive => |incoming| try self.receive(incoming),
            else => return error.Canceled,
        };
        operations.storage[0] = .{ .completion = .{
            .node = .{ .next = .none },
            .result = result,
        } };
        operations.submitted = .{ .head = .none, .tail = .none };
        operations.completed = .{ .head = .fromIndex(0), .tail = .fromIndex(0) };
    }

    fn send(
        self: *PolicyTracker,
        operation: Io.Operation.NetSend,
        finish: i64,
    ) Io.Cancelable!Io.Operation.Result {
        if (operation.messages.len != 1 or self.sent_count == self.sent.len)
            return error.Canceled;
        const message = operation.messages[0];
        if (message.data_len != 98) return error.Canceled;
        const bytes = message.data_ptr[0..message.data_len];
        if (std.mem.readInt(u32, bytes[8..12], .big) != 1 or
            std.mem.readInt(u32, bytes[92..96], .big) != 0) self.invalid = true;
        self.transaction = std.mem.readInt(u32, bytes[12..16], .big);
        self.sent[self.sent_count] = .{
            .at_ms = self.now_ms,
            .finish_ms = finish,
            .left_bytes = std.mem.readInt(u64, bytes[64..72], .big),
            .event = std.mem.readInt(u32, bytes[80..84], .big),
        };
        self.sent_count += 1;
        return .{ .net_send = .{ null, 1 } };
    }

    fn receive(
        self: *PolicyTracker,
        operation: Io.Operation.NetReceive,
    ) Io.Cancelable!Io.Operation.Result {
        if (operation.data_buffer.len < 20 or operation.message_buffer.len != 1)
            return error.Canceled;
        const bytes = operation.data_buffer[0..20];
        @memset(bytes, 0);
        std.mem.writeInt(u32, bytes[0..4], 1, .big);
        std.mem.writeInt(u32, bytes[4..8], self.transaction, .big);
        std.mem.writeInt(u32, bytes[8..12], 1, .big);
        operation.message_buffer[0] = .{
            .from = .{ .ip4 = .loopback(80) },
            .data = bytes,
            .control = &.{},
            .flags = @bitCast(@as(u8, 0)),
        };
        return .{ .net_receive = .{ null, 1 } };
    }
};

test "download tracker: virtual UDP idle refresh preserves global bytes and expired suspension" {
    var progress: progress_module.Progress = .{};
    progress.metadata(10, 3);
    progress.set_verified_bytes(4);
    progress.written_bytes.store(4, .release);
    progress.completed();
    var clock: PolicyTracker = .{ .progress = &progress };
    var vtable = testing_io.vtable.*;
    vtable.now = PolicyTracker.now;
    vtable.sleep = PolicyTracker.sleep;
    vtable.futexWait = PolicyTracker.wait;
    vtable.random = PolicyTracker.random;
    vtable.checkCancel = PolicyTracker.check_cancel;
    vtable.batchAwaitConcurrent = PolicyTracker.batch;
    const io = Io{ .userdata = &clock, .vtable = &vtable };
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    const address = Io.net.IpAddress{ .ip4 = .loopback(80) };
    workspace.records_used = 1;
    workspace.records[0] = .{
        .query = .{ .address = address, .port = 6881, .left_bytes = 10 },
        .session = .{
            .socket = .{
                .handle = @import("../net/fake_socket.zig").handle(37),
                .address = .{ .ip4 = .loopback(1) },
            },
            .address = address,
            .key = 3,
            .connection = 123,
            .connection_received_ms = 0,
        },
        .started = true,
        .started_attempted = true,
        .schedule = .{ .next_ms = 1000 },
    };
    const service: Service = .{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .accounting = .{ .known = 10 },
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 1,
        .policy_deadline_ms = &clock.deadline,
        .timeout_ms = 100,
    };
    try std.testing.expectError(error.Canceled, service.loop());
    try std.testing.expect(!clock.invalid);
    try std.testing.expectEqual(@as(i64, 4500), clock.now_ms);
    try std.testing.expectEqual(@as(usize, 4), clock.sent_count);
    const times = [_]i64{ 1000, 2000, 3250, 4250 };
    const left = [_]u64{ 6, 5, 5, 5 };
    for (clock.sent, times, left) |sent, at_ms, left_bytes| {
        try std.testing.expectEqual(at_ms, sent.at_ms);
        try std.testing.expectEqual(at_ms + 100, sent.finish_ms);
        try std.testing.expectEqual(left_bytes, sent.left_bytes);
        try std.testing.expectEqual(@as(u32, 0), sent.event);
    }
    try std.testing.expectEqual(@as(i64, 5250), workspace.records[0].schedule.next_ms);
    try std.testing.expect(workspace.records[0].session.?.connection == 123);
    try std.testing.expectEqual(@as(u32, 4), monitor.snapshot().announces);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
    try std.testing.expectEqual(@as(u64, 10), progress.snapshot().total_bytes);
    try std.testing.expectEqual(@as(u64, 5), progress.snapshot().verified_bytes);
    try std.testing.expect(!accounting.completed(service.accounting, progress.snapshot()));
}

const completion_events = [_]udp.Event{
    .started, .none, .completed, .completed, .none, .stopped,
};

const CompletionUdpTracker = struct {
    socket: Io.net.Socket,
    announces: usize = 0,

    fn serve(self: *CompletionUdpTracker, io: Io) !void {
        var packet: [128]u8 = undefined;
        for (0..16) |_| {
            const message = try self.socket.receiveTimeout(io, &packet, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            if (message.data.len < 16) return error.InvalidTrackerPacket;
            const action = std.mem.readInt(u32, packet[8..12], .big);
            var response: [20]u8 = @splat(0);
            @memcpy(response[4..8], packet[12..16]);
            var length: usize = 16;
            if (action == 0) {
                std.mem.writeInt(u64, response[8..16], 123, .big);
            } else {
                try std.testing.expectEqual(@as(u32, 1), action);
                try std.testing.expectEqual(@as(usize, 98), message.data.len);
                if (self.announces >= completion_events.len) return error.TooManyAnnounces;
                const index = self.announces;
                self.announces += 1;
                try std.testing.expectEqual(
                    @backingInt(completion_events[index]),
                    std.mem.readInt(u32, packet[80..84], .big),
                );
                try std.testing.expectEqual(
                    @as(u64, if (index == 0) 6 else 0),
                    std.mem.readInt(u64, packet[64..72], .big),
                );
                try std.testing.expect(std.mem.allEqual(u8, packet[16..36], 1));
                try std.testing.expect(std.mem.allEqual(u8, packet[36..56], 2));
                if (index == 3) continue;
                std.mem.writeInt(u32, response[0..4], if (index == 2) 3 else 1, .big);
                if (index == 2) {
                    @memcpy(response[8..16], "rejected");
                } else {
                    std.mem.writeInt(u32, response[8..12], 1, .big);
                    length = 20;
                }
            }
            try self.socket.sendTimeout(io, &message.from, response[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
            if (self.announces == completion_events.len) return;
        }
        return error.PacketBudgetExhausted;
    }
};

const CompletionHttpTracker = struct {
    server: *Io.net.Server,
    announces: usize = 0,

    fn serve(self: *CompletionHttpTracker, io: Io) !void {
        for (completion_events, 0..) |event, index| {
            const connection = try @import("../net/tcp_deadline.zig").accept(io, self.server, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            defer connection.close(io);
            var request: [8192]u8 = undefined;
            const bytes = try http_test_request(io, connection, &request);
            var event_buffer: [32]u8 = undefined;
            if (event == .none) {
                try std.testing.expect(std.mem.indexOf(u8, bytes, "&event=") == null);
            } else {
                const expected = try std.fmt.bufPrint(
                    &event_buffer,
                    "&event={s}",
                    .{@tagName(event)},
                );
                try std.testing.expect(std.mem.indexOf(u8, bytes, expected) != null);
            }
            const left = if (index == 0) "&left=6" else "&left=0";
            try std.testing.expect(std.mem.indexOf(u8, bytes, left) != null);
            self.announces += 1;
            if (index == 3) continue;
            const body = if (index == 2)
                "d14:failure reason8:rejectede"
            else
                "d8:intervali1e12:min intervali120e5:peers0:e";
            var output: [256]u8 = undefined;
            const response = try std.fmt.bufPrint(
                &output,
                "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
                .{ body.len, body },
            );
            try http_test_write(io, connection, response);
        }
    }
};

fn exercise_completion(service: Service, query_options: Query, lost_error: anyerror) !void {
    const record = &service.workspace.records[0];
    const before_ms = now_ms(service.io);
    _ = try service.query(query_options);
    if (query_options.http_url != null) {
        try std.testing.expect(record.schedule.next_ms >= before_ms + 120000);
    }
    try std.testing.expect(!record.completed_sent);
    service.progress.set_verified_bytes(10);
    service.progress.flushing();
    try service.refresh(record, service.query_deadline());
    try std.testing.expect(!record.completed_sent);
    service.progress.completed();
    try service.refresh(record, service.query_deadline());
    try std.testing.expect(!record.completed_sent);
    try std.testing.expectEqual(@as(u8, 1), record.schedule.failed_rounds);
    try std.testing.expectError(lost_error, service.refresh(record, service.query_deadline()));
    try std.testing.expect(record.completed_sent);
    try std.testing.expectEqual(@as(u8, 2), record.schedule.failed_rounds);
    try service.refresh(record, service.query_deadline());
    try std.testing.expectEqual(@as(u8, 0), record.schedule.failed_rounds);
    try std.testing.expectEqual(@as(u32, 3), service.monitor.snapshot().announces);
    try std.testing.expectEqual(@as(u32, 2), service.monitor.snapshot().failures);
    service.stop();
    try std.testing.expectEqual(@as(u32, 4), service.monitor.snapshot().announces);
}

test "download tracker: UDP completion is resent after a refusal, not after a lost answer" {
    const io = testing_io;
    var remote = CompletionUdpTracker{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(CompletionUdpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var progress: progress_module.Progress = .{};
    progress.metadata(10, 3);
    progress.set_verified_bytes(4);
    progress.written_bytes.store(4, .release);
    progress.completed();
    var monitor: monitor_module.Monitor = .{};
    var policy: std.atomic.Value(i64) = .init(0);
    const service: Service = .{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .accounting = .{ .known = 10 },
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 1,
        .policy_deadline_ms = &policy,
        .timeout_ms = 500,
    };
    defer service.stop();
    try exercise_completion(service, .{
        .address = remote.socket.address,
        .port = 6881,
        .left_bytes = 10,
    }, error.Timeout);
    try future.await(io);
    try std.testing.expectEqual(completion_events.len, remote.announces);
}

test "download tracker: HTTP completion is resent after a refusal, not after a lost answer" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var remote: CompletionHttpTracker = .{ .server = &server };
    var future = try io.concurrent(CompletionHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var progress: progress_module.Progress = .{};
    progress.metadata(10, 3);
    progress.set_verified_bytes(4);
    progress.written_bytes.store(4, .release);
    progress.completed();
    var monitor: monitor_module.Monitor = .{};
    var policy: std.atomic.Value(i64) = .init(0);
    const service: Service = .{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .accounting = .{ .known = 10 },
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 1,
        .policy_deadline_ms = &policy,
        .timeout_ms = 500,
    };
    defer service.stop();
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "http://{f}/announce", .{server.socket.address});
    try exercise_completion(service, .{
        .address = server.socket.address,
        .http_url = try http_url_module.parse(url),
        .port = 6881,
        .left_bytes = 10,
    }, error.HttpTruncatedResponse);
    try future.await(io);
    try std.testing.expectEqual(completion_events.len, remote.announces);
}

test "download tracker: completion event requires global proof flush and newly written data" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var progress: progress_module.Progress = .{};
    var monitor: monitor_module.Monitor = .{};
    const service: Service = .{
        .io = testing_io,
        .workspace = &workspace,
        .progress = &progress,
        .monitor = &monitor,
        .accounting = .{ .known = 10 },
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 1,
        .timeout_ms = 500,
    };
    var record: Record = .{ .started = true };
    progress.metadata(4, 1);
    progress.set_verified_bytes(4);
    progress.written_bytes.store(4, .release);
    progress.completed();
    try std.testing.expectEqual(udp.Event.none, service.announce_event(&record, 0));
    progress.metadata(10, 3);
    progress.set_verified_bytes(10);
    progress.flushing();
    try std.testing.expectEqual(udp.Event.none, service.announce_event(&record, 0));
    progress.completed();
    try std.testing.expectEqual(udp.Event.none, service.announce_event(&record, 1));
    try std.testing.expectEqual(udp.Event.completed, service.announce_event(&record, 0));
    progress.written_bytes.store(0, .release);
    try std.testing.expectEqual(udp.Event.none, service.announce_event(&record, 0));
    progress.written_bytes.store(4, .release);
    var unknown = service;
    unknown.accounting = .unknown;
    try std.testing.expectEqual(udp.Event.none, unknown.announce_event(&record, 0));
    record.completed_sent = true;
    try std.testing.expectEqual(udp.Event.none, service.announce_event(&record, 0));
    record = .{};
    try std.testing.expectEqual(udp.Event.started, service.announce_event(&record, 0));
}

test "download tracker: synchronous refresh never steals an active worker request" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service: Service = .{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = -1,
        .timeout_ms = 1000,
    };
    monitor.phase.store(.waiting, .release);
    try monitor.request_reannounce(io);
    workspace.service_active.store(true, .release);
    try service.refresh_pending(-1);
    try std.testing.expect(monitor.reannounce_requested.isSet());
    workspace.service_active.store(false, .release);
    _ = try workspace.admit(.{
        .address = .{ .ip4 = .loopback(1) },
        .port = 6881,
        .left_bytes = 1,
    });
    try std.testing.expectError(error.Timeout, service.refresh_pending(-1));
    try std.testing.expect(!monitor.reannounce_requested.isSet());
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().announces);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
}

test "download tracker: completed workers release synchronous ownership before reuse" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service: Service = .{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = -1,
        .timeout_ms = 1000,
    };
    _ = try workspace.admit(.{
        .address = .{ .ip4 = .loopback(1) },
        .port = 6881,
        .left_bytes = 1,
    });
    for (0..2) |_| {
        var future = (try service.start()).?;
        future.await(io);
        try std.testing.expect(!workspace.service_active.load(.acquire));
    }
}

const CopyTracker = struct {
    socket: Io.net.Socket,
    announces: u16 = 0,
    leading_zero_port: bool = false,

    fn serve(self: *CopyTracker, io: Io) !void {
        var bytes: [128]u8 = undefined;
        for (0..4) |_| {
            const received = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            try std.testing.expect(received.data.len == 16 or received.data.len == 98);
            const action = std.mem.readInt(u32, bytes[8..12], .big);
            var response: [32]u8 = @splat(0);
            @memcpy(response[4..8], bytes[12..16]);
            var length: usize = 16;
            if (action == 0) {
                std.mem.writeInt(u64, response[8..16], 1234, .big);
            } else {
                try std.testing.expectEqual(@as(u32, 1), action);
                self.announces += 1;
                std.mem.writeInt(u32, response[0..4], 1, .big);
                std.mem.writeInt(u32, response[8..12], 3600, .big);
                length = 20;
                if (self.leading_zero_port) {
                    @memcpy(response[20..26], &[_]u8{ 10, 0, 0, 9, 0, 0 });
                    length = 26;
                }
                @memcpy(response[length..][0..4], &[_]u8{ 127, 0, 0, 1 });
                std.mem.writeInt(u16, response[length + 4 ..][0..2], 5000 + self.announces, .big);
                length += 6;
            }
            try self.socket.sendTimeout(io, &received.from, response[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
            if (self.announces == 2) return;
        }
        return error.PacketBudgetExhausted;
    }
};

test "download tracker: copied discovery response survives reuse of periodic peer buffers" {
    const io = testing_io;
    var remote: CopyTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
    };
    defer remote.socket.close(io);
    var server = try io.concurrent(CopyTracker.serve, .{ &remote, io });
    defer _ = server.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    defer for (workspace.live_records()) |*record| {
        if (record.session) |*session| session.deinit(io);
    };
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service: Service = .{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(io) + 3000,
        .timeout_ms = 1000,
    };
    const options: Query = .{ .address = remote.socket.address, .port = 6881, .left_bytes = 1 };
    var output: [2]udp.Peer = undefined;
    const first = try service.query_copy(options, &output);
    try std.testing.expect(first == .success);
    try std.testing.expectEqual(@as(usize, 1), first.success.peers.len);
    const second = try service.query(options);
    try std.testing.expect(second == .success);
    try std.testing.expectEqual(
        @as(u16, 5002),
        client.peer_address(second.success.peers[0]).getPort(),
    );
    try std.testing.expectEqual(
        @as(u16, 5001),
        client.peer_address(first.success.peers[0]).getPort(),
    );
    try server.await(io);
}

test "download tracker: a refreshed peer with port zero is skipped without failing the tracker" {
    const io = testing_io;
    var remote: CopyTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .leading_zero_port = true,
    };
    defer remote.socket.close(io);
    var server = try io.concurrent(CopyTracker.serve, .{ &remote, io });
    defer _ = server.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    defer for (workspace.live_records()) |*record| {
        if (record.session) |*session| session.deinit(io);
    };
    var inbox_records: peer_inbox_module.Records = undefined;
    var inbox: peer_inbox_module.Inbox = .{ .records = &inbox_records };
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service: Service = .{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(io) + 3000,
        .timeout_ms = 1000,
        .peer_inbox = &inbox,
    };
    _ = try workspace.admit(.{
        .address = remote.socket.address,
        .port = 6881,
        .left_bytes = 1,
    });
    try service.refresh(&workspace.records[0], now_ms(io) + 3000);
    var revision: u64 = 0;
    const delivered = (try inbox.next_since(io, &revision)) orelse return error.TestExpectedPeer;
    try std.testing.expect(delivered.eql(&.{ .ip4 = .loopback(5001) }));
    try std.testing.expectEqual(@as(?Io.net.IpAddress, null), try inbox.next_since(io, &revision));
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
}

test "download tracker: copied query deadline intersects policy without retaining bounds" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    defer for (workspace.live_records()) |*record| {
        if (record.session) |*session| session.deinit(io);
    };
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const finish_ms = now_ms(io) + 10000;
    var policy: std.atomic.Value(i64) = .init(finish_ms);
    const service: Service = .{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = finish_ms,
        .policy_deadline_ms = &policy,
        .timeout_ms = 1000,
    };
    const query: Query = .{ .address = .{ .ip4 = .loopback(1) }, .port = 6881, .left_bytes = 1 };
    var peers: [2]udp.Peer = undefined;
    try std.testing.expectError(error.Timeout, service.query_copy_until(query, &peers, 0));
    try std.testing.expectEqual(finish_ms, policy.load(.acquire));
    try std.testing.expect(workspace.records[0].session == null);
    policy.store(1, .release);
    try std.testing.expectError(error.Timeout, service.query_copy_until(query, &peers, finish_ms));
    try std.testing.expect(workspace.records[0].session == null);
    try std.testing.expectEqual(finish_ms, service.deadline_ms);
    try std.testing.expectEqual(@as(i64, 1), policy.load(.acquire));
}

test "download tracker: HTTP external ip answers vote for the shared BEP 24 address" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var remote: RetryHttpTracker = .{ .server = &server, .bodies = &.{
        "d11:external ip4:\xc0\x00\x02\x058:intervali60e5:peers0:e",
    } };
    var future = try io.concurrent(RetryHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var shared: external_address.ExternalAddress = .{};
    const service: Service = .{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(io) + 3000,
        .timeout_ms = 500,
        .external_address = &shared,
    };
    var url_bytes: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce", .{server.socket.address});
    const response = try service.query(.{
        .address = server.socket.address,
        .http_url = try http_url_module.parse(url),
        .port = 6881,
        .left_bytes = 1,
    });
    try std.testing.expect(response == .success);
    try future.await(io);
    const leader = (try shared.leader(io, .ipv4)).?;
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 5 }, &leader.address.ipv4);
    try std.testing.expectEqual(@as(u32, 1), leader.voters);
    for (workspace.live_records()) |*record| record.started_attempted = false;
    service.stop();
}

test "download tracker: opt-in BEP 34 policy gates admission and moves UDP ports" {
    const dns = @import("../net/dns.zig");
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var resolver: dns_policy.Resolver = .{ .server = .{ .ip4 = .loopback(9) } };
    const now = now_ms(testing_io);
    const Preference = @import("dns_preferences.zig").Preference;
    const listed = [_]Preference{.{ .protocol = .udp, .port = 6969 }};
    try resolver.cache.store(try dns.Name.init("udp.test"), .{ .ordered = &listed }, 600, now);
    try resolver.cache.store(try dns.Name.init("denied.test"), .deny_all, 600, now);
    var service = Service{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now + 1000,
        .timeout_ms = 1000,
        .dns_policy = &resolver,
    };
    const denied = Query{
        .address = .{ .ip4 = .loopback(80) },
        .host = "denied.test",
        .port = 6881,
        .left_bytes = 1,
    };
    try std.testing.expectError(error.TrackerDenied, service.query(denied));
    const moved = Query{
        .address = .{ .ip4 = .loopback(1337) },
        .host = "udp.test",
        .port = 6881,
        .left_bytes = 1,
    };
    try std.testing.expectEqual(@as(u16, 6969), try service.policy_port(moved));
    const http = try http_url_module.parse("http://udp.test:80/announce");
    var excluded = moved;
    excluded.address = .{ .ip4 = .loopback(80) };
    excluded.http_url = http;
    try std.testing.expectError(error.TrackerPolicyExcluded, service.query(excluded));
    try std.testing.expectEqual(@as(usize, 0), workspace.live_records().len);
    service.dns_policy = null;
    try std.testing.expectEqual(@as(u16, 80), try service.policy_port(denied));
}

test "download tracker: UDP failures ignore stale HTTP retry hints and use normal backoff" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    const service = Service{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 0,
        .timeout_ms = 1000,
    };
    workspace.http.retry_hint = .never;
    const query_options = Query{
        .address = .{ .ip4 = .loopback(80) },
        .port = 6881,
        .left_bytes = 1,
    };
    const hint = service.retry_hint(query_options);
    try std.testing.expect(hint == .unspecified);
    var record: Record = .{ .query = query_options };
    const before_ms = now_ms(testing_io);
    try service.failed_with_hint(&record, error.TrackerFailure, hint);
    try std.testing.expect(!record.schedule.retired);
    try std.testing.expect(record.schedule.next_ms >= before_ms + schedule_module.backoff_ms_min);
    try std.testing.expect(record.schedule.next_ms <= now_ms(testing_io) + 15000);
    try std.testing.expectEqualStrings("TrackerFailure", monitor.snapshot().error_name);
}

test "silent tracker: a download asks the next tier first" {
    const io = testing_io;
    const script = @import("download_lifecycle_test.zig");
    const body = "d8:intervali60e5:peers0:e";
    var primary = try script.ScriptHttpTracker.init(io, &.{body});
    defer primary.server.deinit(io);
    var primary_future = try io.concurrent(script.ScriptHttpTracker.serve, .{ &primary, io });
    defer _ = primary_future.cancel(io) catch {};
    var backup = try script.ScriptHttpTracker.init(io, &.{body});
    defer backup.server.deinit(io);
    var backup_future = try io.concurrent(script.ScriptHttpTracker.serve, .{ &backup, io });
    defer _ = backup_future.cancel(io) catch {};
    var primary_bytes: [128]u8 = undefined;
    var backup_bytes: [128]u8 = undefined;
    const primary_url = try primary.url(&primary_bytes);
    const backup_url = try backup.url(&backup_bytes);
    const harness = try script.Harness.create(io);
    defer harness.destroy();
    var service = harness.service(io);
    service.fanout = .{};
    var gate: http_gate.Gate = .{};
    service.network.limits.gate = &gate;
    _ = try harness.workspace.admit(.{
        .address = primary.server.socket.address,
        .http_url = try http_url_module.parse(primary_url),
        .port = 6881,
        .left_bytes = 1,
        .url = primary_url,
        .tier = 0,
        .tracker_index = 0,
    });
    _ = try harness.workspace.admit(.{
        .address = backup.server.socket.address,
        .http_url = try http_url_module.parse(backup_url),
        .port = 6881,
        .left_bytes = 1,
        .url = backup_url,
        .tier = 1,
        .tracker_index = 1,
    });
    try @import("http_gate_test.zig").mark_silent(&gate, io, primary_url);
    _ = try service.tick(now_ms(io) + 8000);
    try std.testing.expectEqual(@as(usize, 0), primary.served);
    try std.testing.expectEqual(@as(usize, 1), backup.served);
    try std.testing.expect(harness.workspace.records[1].started);
}

test "silent tracker: a download with one silent tracker asks it at once" {
    const io = testing_io;
    const script = @import("download_lifecycle_test.zig");
    var primary = try script.ScriptHttpTracker.init(io, &.{"d8:intervali60e5:peers0:e"});
    defer primary.server.deinit(io);
    var primary_future = try io.concurrent(script.ScriptHttpTracker.serve, .{ &primary, io });
    defer _ = primary_future.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try primary.url(&url_bytes);
    const harness = try script.Harness.create(io);
    defer harness.destroy();
    var service = harness.service(io);
    service.fanout = .{};
    var gate: http_gate.Gate = .{};
    service.network.limits.gate = &gate;
    const record = try harness.workspace.admit(.{
        .address = primary.server.socket.address,
        .http_url = try http_url_module.parse(url),
        .port = 6881,
        .left_bytes = 1,
        .url = url,
    });
    try @import("http_gate_test.zig").mark_silent(&gate, io, url);
    const start_ms = now_ms(io);
    _ = try service.tick(start_ms + 8000);
    try std.testing.expect(now_ms(io) - start_ms < 1000);
    try std.testing.expect(record.started);
    try std.testing.expectEqual(@as(usize, 1), primary.served);
}
