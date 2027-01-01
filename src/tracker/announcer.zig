const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const trust_bundle = @import("../crypto/trust_bundle.zig");
const Io = std.Io;
const tiers = @import("tiers.zig");
const tracker_url = @import("url.zig");
const udp = @import("udp.zig");
const client = @import("udp_client.zig");
const http_client = @import("http_client.zig");
const http_url = @import("http_url.zig");
const http_scrape = @import("http_scrape.zig");
const dns_policy = @import("dns_policy.zig");
const dns_preferences = @import("dns_preferences.zig");
const external_address = @import("external_address.zig");
const job_pool = @import("../io/job_pool.zig");
const discovery = @import("../session/discovery.zig");
const monitor_module = @import("monitor.zig");
const schedule_module = @import("schedule.zig");
const announce_network = @import("announce_network.zig");
const http_gate = @import("http_gate.zig");
const race = @import("race.zig");
const reputation = @import("reputation.zig");
const farewell = @import("farewell.zig");
const accounting = @import("download_accounting.zig");
const tracker_status = @import("tracker_status.zig");
const alerts = @import("../session/alerts.zig");

pub const stop_budget_ms = 1000;
pub const unlisted_wait_ms = 60_000;
pub const admission_poll_ms = 1000;
pub const scrape_interval_ms_min: u32 = 60000;
pub const announce_interval_s_min_default = schedule_module.announce_interval_s_min_default;
pub const scrape_files_max = 8;

const Record = struct {
    completed_owed: bool = false,
    handed_over: bool = false,
    start_refused: bool = false,
    url: []const u8 = &.{},
    session: ?client.Session = null,
    http_address: ?Io.net.IpAddress = null,
    udp_address: ?Io.net.IpAddress = null,
    proxy_failed: bool = false,
    started: bool = false,
    started_attempted: bool = false,
    retired: bool = false,
    postponed: bool = false,
    delayed: bool = false,
    answered: bool = false,
    rank: u8 = 0,
    retry_after_ms: i64 = 0,
    failed_rounds: u8 = 0,
    scrape_next_ms: i64 = 0,
    scrape_failed_rounds: u8 = 0,
    scrape_unsupported: bool = false,
    status: tracker_status.Entry = .{},

    fn unconfirmed(self: *const Record) bool {
        return self.handed_over and !self.answered;
    }

    fn next_event(self: *const Record) udp.Event {
        if (!self.started) return .started;
        return if (self.completed_owed) .completed else .none;
    }

    fn attempted(self: *Record, event: udp.Event) void {
        self.started_attempted = true;
        if (event == .completed) self.completed_owed = false;
    }

    fn refused(self: *Record, event: udp.Event, attempted_before: bool) void {
        if (event == .started) {
            self.started_attempted = attempted_before;
            self.start_refused = true;
        }
        if (event == .completed) self.completed_owed = true;
    }

    fn ends_completed(self: *const Record) bool {
        return self.completed_owed and (self.started or !self.start_refused);
    }

    fn owed_retry_ms(self: *const Record) ?i64 {
        if (self.retired or !self.handed_over or !self.ends_completed()) return null;
        return if (self.retry_after_ms == 0) null else self.retry_after_ms;
    }

    fn scrape_candidate(self: *const Record) bool {
        return self.url.len != 0 and self.started and !self.retired and
            !self.scrape_unsupported and (self.session != null or self.http_address != null);
    }
};

pub const Handle = union(enum) {
    future: Io.Future(void),
    job: *Running,

    pub fn cancel(self: *Handle, io: Io) void {
        switch (self.*) {
            .future => |*future| future.cancel(io),
            .job => |running| running.cancel(io),
        }
    }
};

pub const Running = struct {
    task: Task,
    resolver: discovery.Source,
    schedule: schedule_module.Schedule = .{},
    entry: *job_pool.Entry = undefined,
    started: bool = false,
    stopped: bool = false,

    fn step(context: *anyopaque, entry: *job_pool.Entry, io: Io) job_pool.Outcome {
        const self: *Running = @ptrCast(@alignCast(context));
        self.task.monitor.job.store(entry, .release);
        if (self.started) self.task.take_reannounce(&self.schedule);
        self.started = true;
        const wake_ms = self.task.iterate(&self.resolver, &self.schedule) catch |err| {
            if (err == error.Canceled) return .{ .parked_until_ms = job_pool.never_ms };
            self.task.monitor.failed(err) catch {};
            self.stop();
            return .finished;
        };
        if (self.task.monitor.wake_pending()) return .{ .parked_until_ms = now_ms(io) };
        return .{ .parked_until_ms = wake_ms };
    }

    fn cancel(self: *Running, io: Io) void {
        self.entry.cancel(io);
        self.stop();
    }

    fn stop(self: *Running) void {
        if (self.stopped) return;
        self.stopped = true;
        self.task.stop();
        if (self.task.monitor.board) |board| board.leave_consumer();
        self.task.monitor.job.store(null, .release);
    }
};

const head_alignment = 16;

pub const Workspace = struct {
    running: Running = undefined,
    root_cache: trust_bundle.Cache = .{},
    catalog: tiers.Catalog = .{},
    records: [tiers.trackers_max]Record = undefined,
    completion: accounting.Completion = .{},
    records_used: u8 align(head_alignment) = 0,
    silence_ignored: bool align(head_alignment) = false,
    resolver: discovery.Workspace = undefined,
    scrape_stats: [1]udp.Scrape = undefined,
    scrape_files: [scrape_files_max]http_scrape.File = undefined,
    published: [tiers.trackers_max]tracker_status.Status = undefined,
    added: [tracker_status.records_max]tracker_status.Added = undefined,

    pub fn reset_records(self: *Workspace) void {
        self.records_used = 0;
    }

    pub fn live_records(self: *Workspace) []Record {
        return self.records[0..self.records_used];
    }
};

const Target = struct {
    host: []const u8,
    literal: ?Io.net.IpAddress,
    protocol: dns_preferences.Protocol,
    port: u16,
};

const Scraped = struct { swarm: monitor_module.Swarm, min_interval_ms: i64 };

pub const Task = struct {
    io: Io,
    workspace: *Workspace,
    tls_root_der: []const u8 = &.{},
    monitor: *monitor_module.Monitor,
    uploaded_bytes: *const std.atomic.Value(u64),
    downloaded_bytes: ?*const std.atomic.Value(u64) = null,
    left_bytes: u64 = 0,
    info_hash: [20]u8,
    peer_id: [20]u8,
    address: Io.net.IpAddress,
    timeout_ms: u32 = 3000,
    key: u32,
    fanout: tiers.Fanout = .{},
    place_wait_ms: ?i64 = null,
    dns_policy: ?*dns_policy.Resolver = null,
    scrape_interval_ms: u32 = 0,
    announce_interval_s_min: u32 = announce_interval_s_min_default,
    external_address: ?*external_address.ExternalAddress = null,
    network: announce_network.Network = .{},
    alert_sink: ?*const alerts.Sink = null,
    ip_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    private: bool = false,
    jobs: ?*job_pool.Pool = null,

    pub fn start(self: Task) !?Handle {
        if (self.tls_root_der.len > trust_bundle.bytes_max) return error.InputTooLarge;
        try self.network.validate();
        if (self.timeout_ms == 0 or self.timeout_ms > 60000) return error.InvalidTimeout;
        if (self.scrape_interval_ms != 0 and self.scrape_interval_ms < scrape_interval_ms_min) {
            return error.InvalidScrapeInterval;
        }
        if (self.workspace.catalog.len == 0 and self.monitor.board == null) return null;
        self.workspace.root_cache = .{};
        self.workspace.silence_ignored = false;
        var entropy: [32]u8 = undefined;
        self.io.random(&entropy);
        self.workspace.catalog.shuffle(entropy);
        if (self.fanout.prefer_udp) self.workspace.catalog.prefer_udp(.{});
        self.monitor.phase.store(.announcing, .release);
        if (self.start_job()) |handle| return handle;
        const future = self.io.concurrent(run, .{self}) catch |err| {
            self.monitor.failed(err) catch {};
            self.monitor.phase.store(.stopped, .release);
            return err;
        };
        return .{ .future = future };
    }

    fn start_job(self: Task) ?Handle {
        const pool = self.jobs orelse return null;
        const running = &self.workspace.running;
        running.* = .{ .task = self, .resolver = self.tracker_resolver() };
        if (self.monitor.board) |board| board.enter_consumer();
        running.entry = pool.add(self.io, .{ .context = running, .step = Running.step }) catch {
            if (self.monitor.board) |board| board.leave_consumer();
            return null;
        };
        return .{ .job = running };
    }

    fn tracker_resolver(self: Task) discovery.Source {
        return .{
            .workspace = &self.workspace.resolver,
            .network = self.network,
            .network_admitted = true,
        };
    }

    fn run(self: Task) void {
        if (self.monitor.board) |board| board.enter_consumer();
        defer if (self.monitor.board) |board| board.leave_consumer();
        defer self.stop();
        self.loop() catch |err| {
            if (err != error.Canceled) self.monitor.failed(err) catch {};
        };
    }

    fn loop(self: Task) !void {
        var resolver = self.tracker_resolver();
        var schedule: schedule_module.Schedule = .{};
        while (true) {
            const wake_ms = try self.iterate(&resolver, &schedule);
            try self.monitor.wait_until(self.io, wake_ms);
            self.take_reannounce(&schedule);
        }
    }

    fn take_reannounce(self: Task, schedule: *schedule_module.Schedule) void {
        if (!self.monitor.take_reannounce()) return;
        self.clear_retry_backoff();
        self.workspace.silence_ignored = true;
        schedule.request(now_ms(self.io));
    }

    fn iterate(
        self: Task,
        resolver: *discovery.Source,
        schedule: *schedule_module.Schedule,
    ) !i64 {
        try self.io.checkCancel();
        self.sync_board(schedule);
        const listed = self.workspace.catalog.len != 0;
        const admitted = self.network.announce_admitted();
        if (listed and admitted and now_ms(self.io) >= schedule.next_ms) {
            self.monitor.phase.store(.announcing, .release);
            try self.complete_round(resolver, schedule);
        } else if (listed and admitted and now_ms(self.io) >= self.owed_wake_ms()) {
            self.monitor.phase.store(.announcing, .release);
            _ = try self.round_of(resolver, .owed);
        }
        try self.scrape_due();
        if (self.monitor.take_scrape()) |request| try self.scrape_requested(request);
        self.publish(schedule.next_ms);
        self.monitor.phase.store(.waiting, .release);
        if (!admitted) return now_ms(self.io) + admission_poll_ms;
        if (!listed) return now_ms(self.io) + unlisted_wait_ms;
        return @min(schedule.next_ms, self.scrape_wake_ms(), self.owed_wake_ms());
    }

    fn owed_wake_ms(self: Task) i64 {
        var earliest_ms: i64 = std.math.maxInt(i64);
        for (self.workspace.live_records()) |*value| {
            earliest_ms = @min(earliest_ms, value.owed_retry_ms() orelse continue);
        }
        return earliest_ms;
    }

    fn clear_retry_backoff(self: Task) void {
        for (self.workspace.live_records()) |*value| value.retry_after_ms = 0;
    }

    fn complete_round(
        self: Task,
        resolver: *discovery.Source,
        schedule: *schedule_module.Schedule,
    ) !void {
        if (try self.round(resolver)) |interval| return self.succeeded(schedule, interval);
        try schedule.failed(now_ms(self.io));
        schedule.next_ms = self.retry_wake_ms();
    }

    fn succeeded(self: Task, schedule: *schedule_module.Schedule, interval: u32) !void {
        return schedule.succeeded_interval(now_ms(self.io), .{
            .interval_seconds = interval,
            .floor_seconds = self.announce_interval_s_min,
        });
    }

    fn retry_wake_ms(self: Task) i64 {
        var earliest_ms: i64 = std.math.maxInt(i64);
        const catalog = &self.workspace.catalog;
        for (catalog.entries[0..catalog.len]) |entry| {
            const value = self.find_record(entry.url) orelse {
                earliest_ms = now_ms(self.io);
                continue;
            };
            if (!value.retired) earliest_ms = @min(earliest_ms, value.retry_after_ms);
        }
        if (earliest_ms == std.math.maxInt(i64)) return earliest_ms;
        return @max(earliest_ms, now_ms(self.io) +| schedule_module.manual_delay_ms_min);
    }

    fn round(self: Task, resolver: *discovery.Source) !?u32 {
        return self.round_of(resolver, .all);
    }

    fn round_of(self: Task, resolver: *discovery.Source, asked: Asked) !?u32 {
        try self.order_by_policy();
        for (self.workspace.live_records()) |*value| {
            value.postponed = false;
            value.delayed = false;
            value.answered = false;
        }
        defer self.workspace.silence_ignored = false;
        var contest: Contest = .{ .walk = .{ .fanout = self.fanout }, .asked = asked };
        defer self.abandon(&contest);
        for ([_]Pass{ .listed, .postponed }) |pass| {
            contest.pass = pass;
            try self.announce_listed(resolver, &contest);
        }
        while (contest.crowd.flying() != 0) {
            try contest.crowd.wait(self.io, .none);
            try self.land_finished(&contest);
        }
        return contest.interval;
    }

    const Asked = enum { all, owed };
    const Pass = enum { listed, postponed };

    const Contest = struct {
        walk: tiers.Walk,
        asked: Asked,
        pass: Pass = .listed,
        interval: ?u32 = null,
        crowd: race.Crowd = .{},
    };

    fn announce_listed(self: Task, resolver: *discovery.Source, contest: *Contest) !void {
        const catalog = &self.workspace.catalog;
        const pass = contest.pass;
        for (0..catalog.len) |index| {
            const entry = catalog.entries[index];
            const due = self.completed_due(entry.url);
            if (!due and (contest.asked == .owed or contest.walk.step(entry.tier) == .stop))
                continue;
            const value = try self.record(entry.url);
            if (pass == .postponed and !value.postponed and !value.delayed) continue;
            if (value.retired or now_ms(self.io) < value.retry_after_ms) continue;
            if (pass == .listed and self.delay_silent(value)) continue;
            if (!try self.await_turn(contest, entry, due)) continue;
            if (!try self.farewell_sent(value, pass)) continue;
            value.rank = @intCast(index);
            const event = @backingInt(value.next_event());
            self.alerting().announcing(self.io, self.slot_of(value), event);
            var asking = self;
            if (pass == .listed and !self.private and catalog.len > 1)
                asking.place_wait_ms = race.head_start_ms_default;
            if (asking.launch(contest, value)) continue;
            const result = asking.announce(resolver, entry.url);
            try self.land(contest, value, result, self.retry_hint(entry.url));
        }
    }

    fn await_turn(self: Task, contest: *Contest, entry: tiers.Entry, due: bool) !bool {
        const crowd = &contest.crowd;
        const tracker = reputation.of_text(entry.url);
        while (true) {
            try self.land_finished(contest);
            if (!due and contest.walk.step(entry.tier) != .attempt) return false;
            const flying = crowd.flying();
            if (flying == 0) return true;
            const open = flying < race.crowd_max and !crowd.holds(tracker);
            if (open and now_ms(self.io) >= crowd.start_ms) return true;
            try crowd.wait(self.io, if (open)
                .{ .deadline = timestamp_ms(crowd.start_ms) }
            else
                .none);
        }
    }

    fn launch(self: Task, contest: *Contest, value: *Record) bool {
        if (self.private or self.workspace.catalog.len == 1) return false;
        const gate = self.network.limits.gate orelse return false;
        const table = gate.race orelse return false;
        const tracker = reputation.of_text(value.url) orelse return false;
        if (gate.proven(self.io, tracker)) return false;
        const attempt = table.claim(self.io) orelse return false;
        attempt.tracker = tracker;
        attempt.slot = self.slot_of(value);
        const workspace = table.workspace(attempt);
        workspace.root_cache = .{};
        workspace.records[0] = value.*;
        workspace.records_used = 1;
        var copy = self;
        copy.workspace = workspace;
        contest.crowd.start(self.io, attempt, fly, .{ copy, attempt }) catch {
            table.release(self.io, attempt);
            return false;
        };
        value.session = null;
        const together = self.fanout.announce_to_all_tiers and self.fanout.announce_to_all_trackers;
        const head_start_ms: i64 = if (together) 0 else table.head_start_ms;
        contest.crowd.start_ms = now_ms(self.io) + head_start_ms;
        return true;
    }

    fn fly(self: Task, attempt: *race.Attempt) void {
        var resolver = self.tracker_resolver();
        attempt.interval = self.announce(&resolver, self.workspace.records[0].url);
        attempt.finish(self.io);
    }

    fn land_finished(self: Task, contest: *Contest) !void {
        while (contest.crowd.take_finished(self.io)) |attempt| {
            const result = attempt.interval;
            const value = &self.workspace.records[attempt.slot];
            const hint = self.retake(attempt);
            try self.land(contest, value, result, hint);
        }
    }

    fn abandon(self: Task, contest: *Contest) void {
        while (contest.crowd.take_canceled(self.io)) |attempt| _ = self.retake(attempt);
    }

    fn retake(self: Task, attempt: *race.Attempt) schedule_module.RetryHint {
        const table = self.network.limits.gate.?.race.?;
        const workspace = table.workspace(attempt);
        const value = &self.workspace.records[attempt.slot];
        value.* = workspace.records[0];
        const hint: schedule_module.RetryHint = if (is_http(value.url))
            workspace.resolver.http.retry_hint
        else
            .unspecified;
        table.release(self.io, attempt);
        return hint;
    }

    fn land(
        self: Task,
        contest: *Contest,
        value: *Record,
        result: anyerror!u32,
        hint: schedule_module.RetryHint,
    ) !void {
        const announced = result catch |err| {
            if (err == error.Canceled) return err;
            contest.crowd.start_ms = 0;
            if (err == error.TrackerDeferred) return self.defer_waiting(value, contest.pass);
            if (err != error.TrackerFailure) value.status.record_failure(err, &.{});
            self.alerting().failed(self.io, &value.status, self.slot_of(value), err);
            self.defer_record(value, hint);
            return self.monitor.failed(err);
        };
        value.failed_rounds = 0;
        value.retry_after_ms = 0;
        value.answered = true;
        self.alerting().announced(self.io, &value.status, self.slot_of(value));
        try self.monitor.success();
        const tier = try self.promote(value);
        contest.walk.succeeded(@max(tier, contest.walk.succeeded_tier orelse tier));
        contest.interval = @min(contest.interval orelse announced, announced);
    }

    fn promote(self: Task, value: *const Record) !u8 {
        const catalog = &self.workspace.catalog;
        const entries = catalog.entries[0..catalog.len];
        const index = for (entries, 0..) |entry, index| {
            if (std.mem.eql(u8, entry.url, value.url)) break index;
        } else return error.InvalidTrackerIndex;
        const tier = entries[index].tier;
        if (self.postponed_any()) return tier;
        for (entries) |entry| {
            if (entry.tier != tier) continue;
            const other = self.find_record(entry.url) orelse continue;
            if (other.answered and other.rank < value.rank) return tier;
        }
        try catalog.promote(index);
        return tier;
    }

    fn delay_silent(self: Task, value: *Record) bool {
        if (self.workspace.silence_ignored) return false;
        value.delayed = self.network.silent(self.io, value.url);
        return value.delayed;
    }

    fn defer_waiting(self: Task, value: *Record, pass: Pass) void {
        value.delayed = pass == .listed;
        if (pass == .listed) return;
        value.retry_after_ms = now_ms(self.io) +| schedule_module.manual_delay_ms_min;
    }

    fn postponed_any(self: Task) bool {
        for (self.workspace.live_records()) |*value| if (value.postponed) return true;
        return false;
    }

    fn farewell_sent(self: Task, value: *Record, pass: Pass) !bool {
        if (value.started) return true;
        const key: farewell.Key = .of(self.info_hash, value.url);
        if (pass == .postponed) {
            if (self.network.farewells()) |board| try board.wait_sent(self.io, key);
            return true;
        }
        _ = self.network.wait_farewell(self.io, key) catch |err| {
            if (err != error.Timeout) return err;
            value.postponed = true;
            return false;
        };
        return true;
    }

    fn alerting(self: Task) tracker_status.Alerting {
        return .{ .sink = self.alert_sink orelse self.monitor.alert_sink };
    }

    fn slot_of(self: Task, value: *const Record) u8 {
        const offset = @intFromPtr(value) - @intFromPtr(&self.workspace.records[0]);
        return @intCast(offset / @sizeOf(Record));
    }

    fn sync_board(self: Task, schedule: *schedule_module.Schedule) void {
        const board = self.monitor.board orelse return;
        if (!board.has_pending()) return;
        const taken = board.take(self.io, &self.workspace.added);
        const catalog = &self.workspace.catalog;
        if (taken.replace) {
            for (self.workspace.live_records()) |*value| {
                if (value.session) |*session| session.deinit(self.io);
            }
            self.workspace.reset_records();
            catalog.len = 0;
        }
        for (taken.added) |added| {
            var known = false;
            for (catalog.entries[0..catalog.len]) |entry| {
                known = known or std.mem.eql(u8, entry.url, added.url);
            }
            if (known) continue;
            catalog.append(added.url, added.tier) catch |err| {
                self.alerting().failed(self.io, &tracker_status.Entry{}, 0, err);
                continue;
            };
        }
        schedule.request(now_ms(self.io));
        self.publish(schedule.next_ms);
    }

    fn publish(self: Task, next_ms: i64) void {
        const board = self.monitor.board orelse return;
        const catalog = &self.workspace.catalog;
        const blank: Record = .{};
        for (catalog.entries[0..catalog.len], 0..) |entry, index| {
            const found = self.find_record(entry.url);
            const value = found orelse &blank;
            const zero: Io.net.IpAddress = .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } };
            const address = value.udp_address orelse value.http_address;
            self.workspace.published[index] = .{
                .url = entry.url,
                .tier = entry.tier,
                .tracker_index = if (found) |existing| self.slot_of(existing) else 0xff,
                .address = address orelse zero,
                .next_announce_ms = value.owed_retry_ms() orelse
                    @max(next_ms, value.retry_after_ms),
                .min_announce_ms = 0,
                .failed_rounds = value.failed_rounds,
                .retired = value.retired,
                .started = value.started,
                .completed_sent = false,
                .working = value.started and value.failed_rounds == 0,
                .updating = false,
                .entry = value.status,
            };
        }
        board.publish(self.io, self.workspace.published[0..catalog.len]);
    }

    fn scrape_requested(self: Task, request: monitor_module.ScrapeRequest) !void {
        for (self.workspace.live_records()) |*value| {
            if (request.tracker_index) |index| if (self.slot_of(value) != index) continue;
            if (!value.scrape_candidate()) continue;
            try self.scrape_one(value);
        }
    }

    fn retry_hint(self: Task, url: []const u8) schedule_module.RetryHint {
        if (!is_http(url)) return .unspecified;
        return self.workspace.resolver.http.retry_hint;
    }

    fn find_record(self: Task, url: []const u8) ?*Record {
        for (self.workspace.live_records()) |*value| {
            if (value.url.len != 0 and std.mem.eql(u8, value.url, url)) return value;
        }
        return null;
    }

    fn deferred(self: Task, url: []const u8) bool {
        const value = self.find_record(url) orelse return false;
        return value.retired or now_ms(self.io) < value.retry_after_ms;
    }

    fn defer_record(self: Task, value: *Record, hint: schedule_module.RetryHint) void {
        const delay_ms = switch (hint) {
            .never => {
                value.retired = true;
                return;
            },
            .unspecified => schedule_module.backoff_delay_ms(value.failed_rounds),
            .minutes => |minutes| schedule_module.retry_in_delay_ms(minutes),
        };
        value.failed_rounds = @min(value.failed_rounds +| 1, schedule_module.backoff_shift_max);
        value.retry_after_ms = now_ms(self.io) +| delay_ms;
    }

    fn record(self: Task, url: []const u8) !*Record {
        if (self.find_record(url)) |value| return value;
        for (self.workspace.live_records()) |*value| {
            if (value.url.len == 0) {
                value.url = url;
                self.adopt_completion(value);
                return value;
            }
        }
        const workspace = self.workspace;
        if (workspace.records_used == workspace.records.len) return error.TooManyTrackers;
        const value = &workspace.records[workspace.records_used];
        value.* = .{ .url = url };
        self.adopt_completion(value);
        workspace.records_used += 1;
        return value;
    }

    fn adopt_completion(self: Task, value: *Record) void {
        const completion = &self.workspace.completion;
        value.completed_owed = completion.owed;
        const heard = completion.of(self.info_hash, value.url) orelse return;
        value.completed_owed = completion.owed and !heard.completed;
        if (heard.last == .closed) return;
        value.handed_over = true;
        value.started = heard.last == .answered;
        value.started_attempted = true;
        value.status.keep_tracker_id(heard.tracker_id);
        if (is_http(value.url))
            value.http_address = heard.address
        else
            value.udp_address = heard.address;
    }

    fn adopt_handed_over(self: Task) void {
        const catalog = &self.workspace.catalog;
        for (catalog.entries[0..catalog.len]) |entry| {
            if (self.workspace.completion.of(self.info_hash, entry.url) == null) continue;
            const value = self.record(entry.url) catch return;
            if (!value.handed_over or is_http(value.url) or value.session != null) continue;
            if (self.network.udp_trackers_relayed()) continue;
            value.session = client.Session.open_host(self.io, .{
                .address = value.udp_address orelse continue,
                .config = self.network.proxy,
                .finish = timestamp_ms(now_ms(self.io) + stop_budget_ms),
            }) catch null;
        }
    }

    fn completed_due(self: Task, url: []const u8) bool {
        if (self.find_record(url)) |value| return value.ends_completed() and value.handed_over;
        var value: Record = .{ .url = url };
        self.adopt_completion(&value);
        return value.ends_completed() and value.handed_over;
    }

    fn order_by_policy(self: Task) !void {
        const resolver = self.dns_policy orelse return;
        var ranks: [tiers.trackers_max]tiers.Rank = undefined;
        const catalog = &self.workspace.catalog;
        for (catalog.entries[0..catalog.len], 0..) |entry, index| {
            ranks[index] = self.policy_rank(resolver, entry.url) catch |err| rank: {
                if (err == error.Canceled) return err;
                break :rank .{ .group = index, .rank = std.math.maxInt(u32) };
            };
        }
        try catalog.order_groups(&ranks);
    }

    fn policy_rank(self: Task, resolver: *dns_policy.Resolver, url: []const u8) !tiers.Rank {
        const target = try policy_target(url);
        const group = external_address.host_key(target.host);
        if (target.literal != null) return .{ .group = group, .rank = 0 };
        if (!self.network.local_lookup_allowed(network_use(target))) {
            return .{ .group = group, .rank = 0 };
        }
        const decision = try resolver.decision(
            self.io,
            target.host,
            target.protocol,
            target.port,
            self.policy_options(),
        );
        const rank: u32 = switch (decision) {
            .allowed => |allowed| @intCast(@min(allowed.rank, std.math.maxInt(u32) - 1)),
            .denied, .excluded => std.math.maxInt(u32),
        };
        return .{ .group = group, .rank = rank };
    }

    fn policy_options(self: Task) dns_policy.Options {
        return .{ .timeout_ms = self.timeout_ms, .deadline_ms = now_ms(self.io) + self.timeout_ms };
    }

    fn policy_port(self: Task, target: Target) !u16 {
        const resolver = self.dns_policy orelse return target.port;
        if (target.literal != null) return target.port;
        if (!self.network.local_lookup_allowed(network_use(target))) return target.port;
        const decision = try resolver.decision(
            self.io,
            target.host,
            target.protocol,
            target.port,
            self.policy_options(),
        );
        return (try decision.check()).port;
    }

    fn announce(self: Task, resolver: *discovery.Source, url: []const u8) !u32 {
        const interval_seconds = try self.announce_once(resolver, url);
        const value = try self.record(url);
        if (value.next_event() != .completed) return interval_seconds;
        var patient = self;
        patient.place_wait_ms = null;
        return patient.announce_once(resolver, url) catch |err| {
            if (err == error.Canceled) return err;
            return interval_seconds;
        };
    }

    fn announce_once(self: Task, resolver: *discovery.Source, url: []const u8) !u32 {
        self.workspace.resolver.http.retry_hint = .unspecified;
        const secure = std.ascii.startsWithIgnoreCase(url, "https://");
        if (secure and self.tls_root_der.len == 0) return error.UnsupportedTrackerScheme;
        if (secure or std.ascii.startsWithIgnoreCase(url, "http://")) {
            return self.announce_http(resolver, url);
        }
        const parsed = try tracker_url.parse_udp(url);
        const value = try self.record(url);
        const port = try self.policy_port(try policy_target(url));
        const finish_ms = now_ms(self.io) + self.timeout_ms;
        if (value.session) |*session| {
            if (session.relay_lost(self.io) or session.address.getPort() != port) {
                session.deinit(self.io);
                value.session = null;
            }
        }
        if (value.session == null) {
            const addresses = try resolver.resolve_tracker(self.io, .{
                .host = parsed.host,
                .port = port,
                .literal = if (parsed.literal) |literal| with_port(literal, port) else null,
            }, .tracker_udp, self.context(finish_ms));
            value.session = client.Session.open_host(self.io, .{
                .address = try self.tracker_address(value, addresses),
                .hostname = parsed.host,
                .config = self.network.proxy,
                .finish = timestamp_ms(finish_ms),
            }) catch |err| {
                if (err != error.Canceled) value.proxy_failed = true;
                return err;
            };
            value.proxy_failed = false;
            value.udp_address = value.session.?.address;
        }
        try self.admit_tracker(value.session.?.address);
        return self.announce_udp(value, parsed, finish_ms);
    }

    fn admit_tracker(self: Task, address: Io.net.IpAddress) !void {
        const filter = self.ip_filter orelse return;
        const unspecified = switch (address) {
            .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
            .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        };
        if (unspecified) return;
        if (!filter.allows(self.io, address)) return error.TrackerBlocked;
    }

    fn announce_udp(self: Task, value: *Record, parsed: tracker_url.Udp, finish_ms: i64) !u32 {
        const attempted_before = value.started_attempted;
        const event = value.next_event();
        const sent: http_gate.Sent = .{
            .start_ms = now_ms(self.io),
            .timeout_ms = self.timeout_ms,
            .proxied = value.session.?.relay != null,
        };
        const response = value.session.?.announce(self.io, self.options(
            value.session.?.address,
            parsed,
            event,
            finish_ms,
        ), self.buffers()) catch |err| {
            self.network.settle(self.io, value.url, sent, err);
            if (value.session.?.announce_attempted) value.attempted(event);
            const relay_doubtful = value.session.?.relay != null and err != error.Canceled;
            if (relay_doubtful or !value.started_attempted) {
                value.session.?.deinit(self.io);
                value.session = null;
            }
            return err;
        };
        self.network.settle(self.io, value.url, sent, null);
        if (value.session.?.announce_attempted) value.attempted(event);
        if (response == .failure) {
            value.refused(event, attempted_before);
            value.status.record_failure(error.TrackerFailure, response.failure);
            return error.TrackerFailure;
        }
        value.started = true;
        value.status.record_success(response.success);
        self.announced_swarm(value);
        return response.success.regular_interval_seconds();
    }

    fn announce_http(self: Task, resolver: *discovery.Source, url: []const u8) !u32 {
        const parsed = try http_url.parse(url);
        const value = try self.record(url);
        _ = try self.policy_port(try policy_target(url));
        const finish_ms = now_ms(self.io) + self.timeout_ms;
        if (value.http_address == null or value.unconfirmed()) {
            const addresses = try self.resolve_http(resolver, parsed, finish_ms);
            value.http_address = try self.tracker_address(value, addresses);
        }
        try self.admit_tracker(value.http_address.?);
        const attempted_before = value.started_attempted;
        const event = value.next_event();
        const workspace = &self.workspace.resolver.http;
        workspace.announce_attempted = false;
        var request = self.http_options(
            value.http_address.?,
            parsed,
            event,
            finish_ms,
        );
        request.tracker_id = value.status.tracker_id_bytes();
        const response = http_client.announce(self.io, request, workspace) catch |err| {
            if (workspace.announce_attempted) value.attempted(event);
            return err;
        };
        if (workspace.announce_attempted) value.attempted(event);
        if (response == .failure) {
            value.refused(event, attempted_before);
            value.status.record_failure(error.TrackerFailure, response.failure);
            return error.TrackerFailure;
        }
        value.started = true;
        value.status.record_success(response.success);
        self.announced_swarm(value);
        if (response.success.external_ip) |ip| try self.vote_external(parsed.host, ip);
        return response.success.regular_interval_seconds();
    }

    fn announced_swarm(self: Task, value: *Record) void {
        if (self.scrape_interval_ms == 0) return;
        const next_ms = now_ms(self.io) +| @as(i64, self.scrape_interval_ms);
        value.scrape_next_ms = @max(value.scrape_next_ms, next_ms);
    }

    fn vote_external(self: Task, host: []const u8, ip: udp.ExternalIp) !void {
        const shared = self.external_address orelse return;
        shared.vote(self.io, host, ip) catch |err| {
            if (err == error.Canceled) return err;
        };
    }

    fn context(self: Task, finish_ms: i64) discovery.Context {
        return .{
            .listening_address = if (self.address.getPort() == 0) null else self.address,
            .info_hash = self.info_hash,
            .peer_id = self.peer_id,
            .key = self.key,
            .deadline_ms = finish_ms,
            .operation_timeout_ms = self.timeout_ms,
            .left_bytes = self.left_bytes,
        };
    }

    fn resolve_http(
        self: Task,
        resolver: *discovery.Source,
        parsed: http_url.Http,
        finish_ms: i64,
    ) ![]const Io.net.IpAddress {
        return resolver.resolve_tracker(self.io, .{
            .host = parsed.host,
            .port = parsed.port,
            .literal = parsed.literal,
        }, .tracker_http, self.context(finish_ms));
    }

    fn scrape_wake_ms(self: Task) i64 {
        var wake_ms: i64 = std.math.maxInt(i64);
        if (self.scrape_interval_ms == 0) return wake_ms;
        for (self.workspace.live_records()) |*value| {
            if (value.scrape_candidate()) wake_ms = @min(wake_ms, value.scrape_next_ms);
        }
        return wake_ms;
    }

    fn scrape_due(self: Task) !void {
        if (self.scrape_interval_ms == 0) return;
        for (self.workspace.live_records()) |*value| {
            if (!value.scrape_candidate() or now_ms(self.io) < value.scrape_next_ms) continue;
            try self.scrape_one(value);
        }
    }

    fn scrape_one(self: Task, value: *Record) !void {
        const index = self.slot_of(value);
        const scraped = self.scrape_record(value) catch |err| {
            if (err == error.Canceled) return err;
            if (err == error.ScrapeUnsupported) value.scrape_unsupported = true;
            self.defer_scrape(value);
            self.alerting().scrape_failed(self.io, err, index);
            try self.monitor.scrape_failed();
            return;
        };
        value.scrape_failed_rounds = 0;
        const interval_ms = @max(@as(i64, self.scrape_interval_ms), scraped.min_interval_ms);
        value.scrape_next_ms = now_ms(self.io) +| interval_ms;
        value.status.record_scrape(scraped.swarm);
        self.alerting().scraped(self.io, scraped.swarm, index);
        try self.monitor.scraped(scraped.swarm);
    }

    fn defer_scrape(self: Task, value: *Record) void {
        const delay_ms = schedule_module.backoff_delay_ms(value.scrape_failed_rounds);
        const failed_rounds = value.scrape_failed_rounds +| 1;
        value.scrape_failed_rounds = @min(failed_rounds, schedule_module.backoff_shift_max);
        value.scrape_next_ms = now_ms(self.io) +| @max(delay_ms, self.scrape_interval_ms);
    }

    fn scrape_record(self: Task, value: *Record) !Scraped {
        const finish_ms = now_ms(self.io) + self.timeout_ms;
        const deadline: Io.Clock.Timestamp = .{
            .clock = .awake,
            .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
        };
        if (value.http_address) |address| return self.scrape_http(value.url, address, deadline);
        const session = if (value.session) |*session| session else return error.ScrapeUnsupported;
        const response = try session.scrape(self.io, .{
            .address = session.address,
            .info_hashes = &.{self.info_hash},
            .timeout_ms = self.timeout_ms,
            .deadline = deadline,
            .proxy = self.network.proxy,
        }, .{ .packet = &self.workspace.resolver.packet, .stats = &self.workspace.scrape_stats });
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
        self: Task,
        url: []const u8,
        address: Io.net.IpAddress,
        deadline: Io.Clock.Timestamp,
    ) !Scraped {
        const scrape_options = try self.network.scrape_options(.{
            .address = address,
            .url = try http_url.parse(url),
            .info_hashes = &.{self.info_hash},
            .timeout_ms = self.timeout_ms,
            .deadline = deadline,
            .tls_root_der = self.tls_root_der,
            .tls_root_cache = &self.workspace.root_cache,
        });
        const response = try http_client.scrape(
            self.io,
            scrape_options,
            &self.workspace.resolver.http,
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

    fn http_options(
        self: Task,
        address: Io.net.IpAddress,
        parsed: http_url.Http,
        event: udp.Event,
        finish_ms: i64,
    ) http_client.Options {
        return self.network.announce_options(.{
            .address = address,
            .url = parsed,
            .tls_root_der = self.tls_root_der,
            .tls_root_cache = &self.workspace.root_cache,
            .info_hash = self.info_hash,
            .peer_id = self.peer_id,
            .left_bytes = self.left_bytes,
            .downloaded_bytes = if (self.downloaded_bytes) |value| value.load(.acquire) else 0,
            .uploaded_bytes = self.uploaded_bytes.load(.acquire),
            .port = self.address.getPort(),
            .num_want = 0,
            .event = event,
            .key = self.key,
            .timeout_ms = self.timeout_ms,
            .deadline = timestamp_ms(finish_ms),
            .place_wait_ms = self.place_wait_ms,
        });
    }

    fn tracker_address(
        self: Task,
        value: *Record,
        addresses: []const Io.net.IpAddress,
    ) !Io.net.IpAddress {
        const previous = value.http_address orelse value.udp_address;
        if (value.unconfirmed()) if (previous) |known| {
            for (addresses) |address| if (address.eql(&known)) return known;
            value.started = false;
        };
        return self.matching_address(addresses);
    }

    fn matching_address(self: Task, addresses: []const Io.net.IpAddress) !Io.net.IpAddress {
        for (addresses) |address| {
            if (std.meta.activeTag(address) == std.meta.activeTag(self.address)) return address;
        }
        return error.AddressFamilyUnsupported;
    }

    fn options(
        self: Task,
        address: Io.net.IpAddress,
        parsed: tracker_url.Udp,
        event: udp.Event,
        finish_ms: i64,
    ) client.Options {
        return .{
            .address = address,
            .info_hash = self.info_hash,
            .peer_id = self.peer_id,
            .left_bytes = self.left_bytes,
            .downloaded_bytes = if (self.downloaded_bytes) |value| value.load(.acquire) else 0,
            .uploaded_bytes = self.uploaded_bytes.load(.acquire),
            .port = self.address.getPort(),
            .num_want = 0,
            .event = event,
            .key = self.key,
            .url_data = parsed.url_data,
            .timeout_ms = self.timeout_ms,
            .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
            },
        };
    }

    fn buffers(self: Task) client.Buffers {
        return .{
            .packet = &self.workspace.resolver.packet,
            .peers = &self.workspace.resolver.udp_peers,
        };
    }

    pub fn stop(self: Task) void {
        const protection = self.io.swapCancelProtection(.blocked);
        defer _ = self.io.swapCancelProtection(protection);
        defer for (self.workspace.live_records()) |*value| {
            if (value.session) |*session| session.deinit(self.io);
        };
        self.adopt_handed_over();
        self.workspace.completion.reset();
        self.hand_over();
        const finish_ms = now_ms(self.io) + stop_budget_ms;
        for ([_]bool{ true, false }) |confirmed| {
            for (self.workspace.live_records()) |*value| {
                if (value.started != confirmed or !value.started_attempted) continue;
                if (value.ends_completed()) self.stop_record(value, .completed, finish_ms);
                self.stop_record(value, .stopped, finish_ms);
            }
        }
        self.monitor.phase.store(.stopped, .release);
    }

    fn hand_over(self: Task) void {
        const board = self.network.farewells() orelse return;
        for (self.workspace.live_records()) |*value| {
            if (!value.started_attempted) continue;
            const message = self.farewell_message(value) orelse continue;
            if (!board.send(self.io, message)) return;
            value.started_attempted = false;
            value.session = null;
        }
    }

    fn farewell_message(self: Task, value: *const Record) ?farewell.Message {
        const finish_ms = now_ms(self.io) + stop_budget_ms;
        const request: farewell.Request = if (value.http_address) |address| request: {
            const parsed = http_url.parse(value.url) catch return null;
            var options_http = self.http_options(address, parsed, .stopped, finish_ms);
            options_http.tracker_id = value.status.tracker_id_bytes();
            break :request .{ .http = options_http };
        } else request: {
            const reopened = self.network.udp_trackers_relayed() and !value.proxy_failed;
            if (value.session == null and !reopened) return null;
            const address = value.udp_address orelse return null;
            const parsed = tracker_url.parse_udp(value.url) catch return null;
            break :request .{ .udp = .{
                .session = value.session,
                .options = self.options(address, parsed, .stopped, finish_ms),
                .hostname = parsed.host,
                .config = self.network.proxy,
            } };
        };
        return .{
            .request = request,
            .tracker = farewell.Key.of(self.info_hash, value.url).tracker,
            .budget_ms = stop_budget_ms,
            .completed_first = value.ends_completed(),
            .likely = value.started and value.failed_rounds == 0,
        };
    }

    fn stop_http(self: Task, value: *Record, event: udp.Event, finish_ms: i64) void {
        if (now_ms(self.io) >= finish_ms) return;
        const address = value.http_address orelse return;
        const parsed = http_url.parse(value.url) catch return;
        var request = self.http_options(address, parsed, event, finish_ms);
        request.tracker_id = value.status.tracker_id_bytes();
        const response = http_client.announce(
            self.io,
            request,
            &self.workspace.resolver.http,
        ) catch |err| {
            self.monitor.failed(err) catch {};
            return;
        };
        if (response == .failure) {
            self.monitor.failed(error.TrackerFailure) catch {};
        } else self.monitor.success() catch {};
    }

    fn stop_record(self: Task, value: *Record, event: udp.Event, finish_ms: i64) void {
        if (value.http_address != null) return self.stop_http(value, event, finish_ms);
        const session = if (value.session) |*session| session else return;
        if (now_ms(self.io) >= finish_ms) return;
        const parsed = tracker_url.parse_udp(value.url) catch return;
        const response = session.announce(self.io, self.options(
            session.address,
            parsed,
            event,
            finish_ms,
        ), self.buffers()) catch |err| {
            self.monitor.failed(err) catch {};
            return;
        };
        if (response == .failure) {
            self.monitor.failed(error.TrackerFailure) catch {};
        } else self.monitor.success() catch {};
    }
};

fn timestamp_ms(value_ms: i64) Io.Clock.Timestamp {
    return .{ .clock = .awake, .raw = .fromNanoseconds(@as(i96, value_ms) * std.time.ns_per_ms) };
}

fn network_use(target: Target) announce_network.Use {
    return if (target.protocol == .udp) .tracker_udp else .tracker_http;
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn is_http(url: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(url, "https://") or
        std.ascii.startsWithIgnoreCase(url, "http://");
}

fn policy_target(url: []const u8) !Target {
    if (is_http(url)) {
        const parsed = try http_url.parse(url);
        return .{
            .host = parsed.host,
            .literal = parsed.literal,
            .protocol = .tcp,
            .port = parsed.port,
        };
    }
    const parsed = try tracker_url.parse_udp(url);
    return .{
        .host = parsed.host,
        .literal = parsed.literal,
        .protocol = .udp,
        .port = parsed.port,
    };
}

fn with_port(address: Io.net.IpAddress, port: u16) Io.net.IpAddress {
    var copy = address;
    copy.setPort(port);
    return copy;
}

const TestGate = struct {
    count: std.atomic.Value(u32) = .init(0),
    ready: Io.Event = .unset,
    release: Io.Event = .unset,
};

fn test_wait(io: Io, gate: *TestGate) void {
    const count = gate.count.fetchAdd(1, .acq_rel) + 1;
    if (count == @import("../io/runtime.zig").tasks_max) gate.ready.set(io);
    gate.release.wait(io) catch {};
}

test "tracker announcer: worker exhaustion publishes stopped and releases task storage" {
    const runtime_module = @import("../io/runtime.zig");
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    var gate: TestGate = .{};
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..runtime_module.tasks_max) |_| try group.concurrent(io, test_wait, .{ io, &gate });
    try gate.ready.wait(io);
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    workspace.catalog.len = 1;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = "udp://127.0.0.1:9" };
    var monitor: monitor_module.Monitor = .{};
    var uploaded: std.atomic.Value(u64) = .init(0);
    const task = Task{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .uploaded_bytes = &uploaded,
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .address = .{ .ip4 = .loopback(6881) },
        .key = 0,
    };
    try std.testing.expectError(error.ConcurrencyUnavailable, task.start());
    try std.testing.expectEqual(monitor_module.Phase.stopped, monitor.snapshot().phase);
    try std.testing.expectEqualStrings("ConcurrencyUnavailable", monitor.snapshot().error_name);
    gate.release.set(io);
    try group.await(io);
    try runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(usize, 0), runtime.pool.snapshot().denied);
}

test "tracker announcer: HTTP seed options preserve address identity counters and events" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var uploaded: std.atomic.Value(u64) = .init(9007199254740993);
    const task: Task = .{
        .io = testing_io,
        .workspace = &workspace,
        .tls_root_der = "root DER",
        .monitor = &monitor,
        .uploaded_bytes = &uploaded,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .address = .{ .ip4 = .loopback(6881) },
        .key = 3,
    };
    const source = "https://127.0.0.1:8080/announce?passkey=secret";
    const parsed = try http_url.parse(source);
    for ([_]udp.Event{ .started, .none, .stopped }) |event| {
        const options = task.http_options(.{ .ip4 = .loopback(8080) }, parsed, event, 9000);
        try std.testing.expectEqual(@as(u64, 9007199254740993), options.uploaded_bytes);
        try std.testing.expectEqual(@as(u64, 0), options.downloaded_bytes);
        try std.testing.expectEqual(@as(u64, 0), options.left_bytes);
        try std.testing.expectEqual(@as(u16, 6881), options.port);
        try std.testing.expectEqual(@as(u16, 8080), options.address.getPort());
        try std.testing.expectEqual(@as(u32, 3), options.key);
        try std.testing.expectEqual(event, options.event);
        try std.testing.expect(options.url.secure);
        try std.testing.expectEqual(
            @intFromPtr(task.tls_root_der.ptr),
            @intFromPtr(options.tls_root_der.ptr),
        );
        try std.testing.expectEqual(@as(i32, 0), options.num_want);
        try std.testing.expectEqual(@as(i64, 9000), options.deadline.?.raw.toMilliseconds());
        try std.testing.expectEqualSlices(u8, &task.info_hash, &options.info_hash);
        try std.testing.expectEqualSlices(u8, &task.peer_id, &options.peer_id);
        try std.testing.expectEqualStrings("/announce?passkey=secret", options.url.target);
        try std.testing.expectEqual(
            @intFromPtr(parsed.target.ptr),
            @intFromPtr(options.url.target.ptr),
        );
    }
}

test "tracker announcer: HTTP family matching and explicit unsupported TLS" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var uploaded: std.atomic.Value(u64) = .init(0);
    const task: Task = .{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .uploaded_bytes = &uploaded,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .address = .{ .ip4 = .loopback(6881) },
        .key = 3,
    };
    const ipv4: Io.net.IpAddress = .{ .ip4 = .loopback(80) };
    const ipv6: Io.net.IpAddress = .{ .ip6 = .loopback(80) };
    const matched = try task.matching_address(&.{ ipv6, ipv4 });
    try std.testing.expect(ipv4.eql(&matched));
    try std.testing.expectError(error.AddressFamilyUnsupported, task.matching_address(&.{ipv6}));
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectError(
        error.UnsupportedTrackerScheme,
        task.announce(&resolver, "https://127.0.0.1:80/announce"),
    );
    for (workspace.live_records()) |value| try std.testing.expectEqual(@as(usize, 0), value.url.len);
}

test "tracker announcer: automatic seeding keeps real received bytes in UDP and HTTP lifecycle" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var uploaded: std.atomic.Value(u64) = .init(7);
    var downloaded: std.atomic.Value(u64) = .init(9007199254740993);
    const task: Task = .{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .uploaded_bytes = &uploaded,
        .downloaded_bytes = &downloaded,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .address = .{ .ip4 = .loopback(6881) },
        .key = 3,
    };
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(8080) };
    const parsed_udp = try tracker_url.parse_udp("udp://127.0.0.1:8080/a");
    const parsed_http = try http_url.parse("http://127.0.0.1:8080/a");
    for ([_]udp.Event{ .started, .none, .stopped }) |event| {
        const a = task.options(address, parsed_udp, event, 9000);
        const b = task.http_options(address, parsed_http, event, 9000);
        try std.testing.expectEqual(@as(u64, 9007199254740993), a.downloaded_bytes);
        try std.testing.expectEqual(a.downloaded_bytes, b.downloaded_bytes);
        try std.testing.expectEqual(@as(u64, 7), b.uploaded_bytes);
        try std.testing.expectEqual(@as(u64, 0), b.left_bytes);
        try std.testing.expectEqual(@as(u32, 3), b.key);
    }
    downloaded.store(25, .release);
    try std.testing.expectEqual(
        @as(u64, 25),
        task.options(address, parsed_udp, .stopped, 9000).downloaded_bytes,
    );
    var partial = task;
    partial.left_bytes = 9007199254740995;
    for ([_]udp.Event{ .started, .none, .stopped }) |event| {
        const a = partial.options(address, parsed_udp, event, 9000);
        const b = partial.http_options(address, parsed_http, event, 9000);
        try std.testing.expectEqual(partial.left_bytes, a.left_bytes);
        try std.testing.expectEqual(a.left_bytes, b.left_bytes);
        try std.testing.expectEqual(@as(u64, 25), b.downloaded_bytes);
        try std.testing.expectEqual(event, a.event);
        try std.testing.expectEqual(event, b.event);
    }
}

test "tracker announcer: BEP 31 hints skip deferred and retired trackers in later rounds" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var uploaded: std.atomic.Value(u64) = .init(0);
    const task: Task = .{
        .io = testing_io,
        .workspace = &workspace,
        .monitor = &monitor,
        .uploaded_bytes = &uploaded,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .address = .{ .ip4 = .loopback(6881) },
        .key = 3,
    };
    try std.testing.expect(!task.deferred("http://a/announce"));
    const first = try task.record("http://a/announce");
    const second = try task.record("http://b/announce");
    task.defer_record(first, .unspecified);
    try std.testing.expect(task.deferred("http://a/announce"));
    try std.testing.expect(first.retry_after_ms <= now_ms(testing_io) + 15000);
    try std.testing.expectEqual(@as(u8, 1), first.failed_rounds);
    task.defer_record(first, .{ .minutes = 3 });
    try std.testing.expect(task.deferred("http://a/announce"));
    try std.testing.expect(first.retry_after_ms >= now_ms(testing_io) + 2 * 60000);
    task.defer_record(second, .never);
    try std.testing.expect(second.retired);
    try std.testing.expect(task.deferred("http://b/announce"));
    first.retry_after_ms = 0;
    try std.testing.expect(!task.deferred("http://a/announce"));
}

fn test_task(workspace: *Workspace, monitor: *monitor_module.Monitor) Task {
    const uploaded = struct {
        var value: std.atomic.Value(u64) = .init(0);
    };
    return .{
        .io = testing_io,
        .workspace = workspace,
        .monitor = monitor,
        .uploaded_bytes = &uploaded.value,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .address = .{ .ip4 = .loopback(6881) },
        .timeout_ms = 500,
        .key = 3,
    };
}

test "tracker announcer: UDP failures back off per tracker and the round wakes at the minimum" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    const task = test_task(&workspace, &monitor);
    workspace.catalog.len = 3;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = "udp://a.example:1" };
    workspace.catalog.entries[1] = .{ .tier = 0, .url = "http://b.example/announce" };
    workspace.catalog.entries[2] = .{ .tier = 1, .url = "udp://c.example:1" };
    const now = now_ms(testing_io);
    const a = try task.record("udp://a.example:1");
    const b = try task.record("http://b.example/announce");
    const c = try task.record("udp://c.example:1");
    task.defer_record(a, .unspecified);
    task.defer_record(a, .unspecified);
    try std.testing.expect(a.retry_after_ms >= now + 30000);
    task.defer_record(b, .{ .minutes = 2 });
    task.defer_record(c, .never);
    try std.testing.expectEqual(a.retry_after_ms, task.retry_wake_ms());
    a.retry_after_ms = 0;
    try std.testing.expect(task.retry_wake_ms() >= now + schedule_module.manual_delay_ms_min);
    a.retired = true;
    b.retired = true;
    try std.testing.expectEqual(@as(i64, std.math.maxInt(i64)), task.retry_wake_ms());
    workspace.catalog.entries[2].url = "udp://d.example:1";
    try std.testing.expect(task.retry_wake_ms() < now + 60000);
    workspace.resolver.http.retry_hint = .{ .minutes = 9 };
    try std.testing.expect(task.retry_hint("udp://a.example:1") == .unspecified);
    try std.testing.expect(task.retry_hint("http://b.example/announce") == .minutes);
}

test "tracker announcer: a one second tracker interval is floored for the whole seed round" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    var schedule: schedule_module.Schedule = .{};
    const before_ms = now_ms(testing_io);
    try task.succeeded(&schedule, 1);
    const floor_ms: i64 = schedule_module.announce_interval_s_min_default * 1000;
    try std.testing.expect(schedule.next_ms >= before_ms + floor_ms);
    try task.succeeded(&schedule, 0);
    try std.testing.expect(schedule.next_ms >= before_ms + floor_ms);
    task.announce_interval_s_min = 0;
    try task.succeeded(&schedule, 1);
    try std.testing.expect(schedule.next_ms < before_ms + floor_ms);
}

test "tracker announcer: BEP 34 cached policy denies orders and substitutes tracker ports" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var resolver: dns_policy.Resolver = .{ .server = .{ .ip4 = .loopback(9) } };
    var task = test_task(&workspace, &monitor);
    task.dns_policy = &resolver;
    const now = now_ms(testing_io);
    const dns = @import("../net/dns.zig");
    const listed = [_]dns_preferences.Preference{
        .{ .protocol = .udp, .port = 6969 },
        .{ .protocol = .tcp, .port = 80 },
    };
    try resolver.cache.store(try dns.Name.init("tracker.test"), .{
        .ordered = &listed,
    }, 600, now);
    try resolver.cache.store(try dns.Name.init("denied.test"), .deny_all, 600, now);
    workspace.catalog.len = 4;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = "http://tracker.test/announce" };
    workspace.catalog.entries[1] = .{ .tier = 0, .url = "udp://127.0.0.1:7" };
    workspace.catalog.entries[2] = .{ .tier = 0, .url = "udp://tracker.test:6969" };
    workspace.catalog.entries[3] = .{ .tier = 1, .url = "udp://denied.test:1" };
    try task.order_by_policy();
    try std.testing.expectEqualStrings("udp://tracker.test:6969", workspace.catalog.entries[0].url);
    try std.testing.expectEqualStrings("udp://127.0.0.1:7", workspace.catalog.entries[1].url);
    try std.testing.expectEqualStrings(
        "http://tracker.test/announce",
        workspace.catalog.entries[2].url,
    );
    const moved = try task.policy_port(try policy_target("udp://tracker.test:1337"));
    try std.testing.expectEqual(@as(u16, 6969), moved);
    try std.testing.expectError(
        error.TrackerDenied,
        task.policy_port(try policy_target("udp://denied.test:1")),
    );
    try std.testing.expectError(
        error.TrackerPolicyExcluded,
        task.policy_port(try policy_target("http://tracker.test:8080/announce")),
    );
    const literal = try task.policy_port(try policy_target("http://[::1]:81/announce"));
    try std.testing.expectEqual(@as(u16, 81), literal);
    var resolver_source: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectError(
        error.TrackerDenied,
        task.announce(&resolver_source, "udp://denied.test:1"),
    );
}

test "tracker announcer: BEP 24 votes reach the shared external address ballot" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var shared: external_address.ExternalAddress = .{};
    var task = test_task(&workspace, &monitor);
    try task.vote_external("a.example", .{ .ipv4 = .{ 192, 0, 2, 9 } });
    try std.testing.expect((try shared.leader(testing_io, .ipv4)) == null);
    task.external_address = &shared;
    try task.vote_external("a.example", .{ .ipv4 = .{ 192, 0, 2, 9 } });
    try task.vote_external("b.example", .{ .ipv4 = @splat(0) });
    const leader = (try shared.leader(testing_io, .ipv4)).?;
    try std.testing.expectEqual(@as(u32, 1), leader.voters);
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 9 }, &leader.address.ipv4);
}

const FakeUdpTracker = struct {
    socket: Io.net.Socket,
    announces: std.atomic.Value(u32) = .init(0),
    events: [4]std.atomic.Value(u32) = @splat(.init(0)),
    scrapes: std.atomic.Value(u32) = .init(0),
    unanswered: u32 = 0,

    fn init(io: Io) !FakeUdpTracker {
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    fn url(self: *const FakeUdpTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "udp://127.0.0.1:{d}", .{self.socket.address.getPort()});
    }

    fn serve(self: *FakeUdpTracker, io: Io, requests: u32) !void {
        const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(3) } };
        var bytes: [512]u8 = undefined;
        for (0..requests) |_| {
            const message = try self.socket.receiveTimeout(io, &bytes, timeout);
            if (message.data.len < 16) return error.TestUnexpectedResult;
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            var reply: [20]u8 = undefined;
            std.mem.writeInt(u32, reply[0..4], action, .big);
            @memcpy(reply[4..8], message.data[12..16]);
            const words: [3]u32 = switch (action) {
                0 => .{ 0, 0x1234, 0 },
                1 => .{ 1800, 2, 3 },
                2 => .{ 5, 6, 7 },
                else => return error.TestUnexpectedResult,
            };
            for (words, 0..) |word, index| {
                std.mem.writeInt(u32, reply[8 + index * 4 ..][0..4], word, .big);
            }
            if (action == 1) {
                const index = self.announces.fetchAdd(1, .acq_rel);
                const event = std.mem.readInt(u32, message.data[80..84], .big);
                if (index < self.events.len) self.events[index].store(event, .release);
                if (index < self.unanswered) continue;
            }
            if (action == 2) _ = self.scrapes.fetchAdd(1, .acq_rel);
            const length: usize = if (action == 0) 16 else 20;
            try self.socket.sendTimeout(io, &message.from, reply[0..length], timeout);
        }
    }
};

fn release_sessions(workspace: *Workspace) void {
    for (workspace.live_records()) |*value| {
        if (value.session) |*session| session.deinit(testing_io);
        value.session = null;
    }
}

fn fanout_round(fanout: tiers.Fanout) ![2]u32 {
    const io = testing_io;
    var trackers = [_]FakeUdpTracker{ try .init(io), try .init(io) };
    defer for (&trackers) |*tracker| tracker.socket.close(io);
    var urls: [2][64]u8 = undefined;
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    defer release_sessions(&workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    task.fanout = fanout;
    workspace.catalog.len = 2;
    for (&trackers, 0..) |*tracker, index| {
        workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = try tracker.url(
            &urls[index],
        ) };
    }
    var first = try io.concurrent(FakeUdpTracker.serve, .{ &trackers[0], io, 2 });
    defer first.cancel(io) catch {};
    var second = try io.concurrent(FakeUdpTracker.serve, .{ &trackers[1], io, 2 });
    defer second.cancel(io) catch {};
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    return .{ trackers[0].announces.load(.acquire), trackers[1].announces.load(.acquire) };
}

test "tracker announcer: a seed stopped before its first round ends the started of the download" {
    const io = testing_io;
    const SlowHttpTracker = @import("farewell_test.zig").SlowHttpTracker;
    var datagram: FakeUdpTracker = try .init(io);
    defer datagram.socket.close(io);
    var http: SlowHttpTracker = try .init(io, 0);
    defer http.deinit(io);
    var urls: [2][64]u8 = undefined;
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    workspace.catalog.len = 2;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = try datagram.url(&urls[0]) };
    workspace.catalog.entries[1] = .{ .tier = 1, .url = try http.url_text(&urls[1]) };
    var monitor: monitor_module.Monitor = .{};
    const task = test_task(&workspace, &monitor);
    workspace.completion.owed = true;
    const addresses = [_]Io.net.IpAddress{ datagram.socket.address, http.server.socket.address };
    for (addresses, workspace.catalog.entries[0..2]) |address, entry| {
        const heard: accounting.Completion.Heard = .{ .last = .started, .address = address };
        workspace.completion.hear(task.info_hash, entry.url, heard);
    }
    var serving = try io.concurrent(FakeUdpTracker.serve, .{ &datagram, io, 3 });
    defer serving.cancel(io) catch {};
    var serving_http = try io.concurrent(SlowHttpTracker.serve, .{ &http, io });
    defer serving_http.cancel(io) catch {};
    task.stop();
    try serving.await(io);
    try std.testing.expectEqual(@as(u32, 2), datagram.announces.load(.acquire));
    for ([_]udp.Event{ .completed, .stopped }, datagram.events[0..2]) |expected, *event| {
        try std.testing.expectEqual(@as(u32, @backingInt(expected)), event.load(.acquire));
    }
    var noted: [32]u8 = undefined;
    try std.testing.expectEqualStrings("*-", http.noted(&noted));
}

test "tracker announcer: a tracker that answered the download gets completed without started" {
    const io = testing_io;
    var trackers = [_]FakeUdpTracker{ try .init(io), try .init(io) };
    defer for (&trackers) |*tracker| tracker.socket.close(io);
    var urls: [2][64]u8 = undefined;
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    defer release_sessions(&workspace);
    workspace.catalog.len = 2;
    var monitor: monitor_module.Monitor = .{};
    const task = test_task(&workspace, &monitor);
    workspace.completion.owed = true;
    var moved = trackers[1].socket.address;
    moved.ip4.bytes[3] = 9;
    const addresses = [_]Io.net.IpAddress{ trackers[0].socket.address, moved };
    for (&trackers, addresses, 0..) |*tracker, address, index| {
        const url = try tracker.url(&urls[index]);
        workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = url };
        workspace.completion.hear(task.info_hash, url, .{
            .last = .answered,
            .address = address,
            .tracker_id = "kept",
        });
    }
    var first = try io.concurrent(FakeUdpTracker.serve, .{ &trackers[0], io, 2 });
    defer first.cancel(io) catch {};
    var second = try io.concurrent(FakeUdpTracker.serve, .{ &trackers[1], io, 3 });
    defer second.cancel(io) catch {};
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try first.await(io);
    try second.await(io);
    const completed: u32 = @backingInt(udp.Event.completed);
    const started: u32 = @backingInt(udp.Event.started);
    try std.testing.expectEqual(completed, trackers[0].events[0].load(.acquire));
    try std.testing.expectEqual(started, trackers[1].events[0].load(.acquire));
    try std.testing.expectEqual(completed, trackers[1].events[1].load(.acquire));
    for (workspace.live_records()) |*value| {
        try std.testing.expectEqualStrings("kept", value.status.tracker_id_bytes());
    }
}

test "tracker announcer: a lost answer delays completed to one tracker by seconds only" {
    const io = testing_io;
    var trackers = [_]FakeUdpTracker{ try .init(io), try .init(io) };
    defer for (&trackers) |*tracker| tracker.socket.close(io);
    trackers[0].unanswered = 1;
    var urls: [2][64]u8 = undefined;
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    defer release_sessions(&workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    task.timeout_ms = 300;
    workspace.completion.owed = true;
    workspace.catalog.len = 2;
    for (&trackers, 0..) |*tracker, index| {
        const url = try tracker.url(&urls[index]);
        workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = url };
    }
    workspace.completion.hear(task.info_hash, workspace.catalog.entries[0].url, .{
        .last = .started,
        .address = trackers[0].socket.address,
    });
    var lossy = try io.concurrent(FakeUdpTracker.serve, .{ &trackers[0], io, 5 });
    defer lossy.cancel(io) catch {};
    var steady = try io.concurrent(FakeUdpTracker.serve, .{ &trackers[1], io, 3 });
    defer steady.cancel(io) catch {};
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    var schedule: schedule_module.Schedule = .{};
    const start_ms = now_ms(io);
    const wake_ms = try task.iterate(&resolver, &schedule);
    try steady.await(io);
    try std.testing.expect(wake_ms >= start_ms + schedule_module.backoff_ms_min);
    try std.testing.expect(wake_ms < start_ms + 2 * schedule_module.backoff_ms_min);
    const regular_ms = schedule.next_ms;
    try std.testing.expect(regular_ms >= start_ms + 1_800_000);
    (try task.record(workspace.catalog.entries[0].url)).retry_after_ms = now_ms(io);
    try std.testing.expectEqual(regular_ms, try task.iterate(&resolver, &schedule));
    try lossy.await(io);
    try std.testing.expectEqual(regular_ms, schedule.next_ms);
    const sent = [_]udp.Event{ .started, .started, .completed };
    for (sent, trackers[0].events[0..3]) |expected, *event|
        try std.testing.expectEqual(@as(u32, @backingInt(expected)), event.load(.acquire));
    try std.testing.expectEqual(@as(u32, 2), trackers[1].announces.load(.acquire));
}

test "tracker announcer: a silent tracker is announced last and keeps its place in the list" {
    const farewell_test = @import("farewell_test.zig");
    const io = testing_io;
    const pair = try farewell_test.TrackerPair.create(io);
    defer pair.destroy(io);
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    task.info_hash = farewell_test.hash_of(7);
    task.fanout = .{ .announce_to_all_trackers = true };
    task.network.limits.gate = &pair.gate;
    var urls: [2][128]u8 = undefined;
    const silent = try pair.silent.url_changed(&urls[0]);
    const live = try pair.live.url_changed(&urls[1]);
    workspace.catalog.len = 2;
    workspace.catalog.entries[0..2].* = .{
        .{ .tier = 0, .url = silent },
        .{ .tier = 0, .url = live },
    };
    try pair.send_stopped(io, 7);
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try pair.expect_live_first();
    try std.testing.expectEqualStrings(silent, workspace.catalog.entries[0].url);
    try std.testing.expectEqualStrings(live, workspace.catalog.entries[1].url);
    for ([_][]const u8{ silent, live }) |url| {
        const value = task.find_record(url).?;
        try std.testing.expect(value.started);
        try std.testing.expectEqual(@as(u8, 0), value.failed_rounds);
        try std.testing.expectEqual(@as(u32, 0), value.status.failures);
    }
}

test "tracker announcer: the only tracker is announced after its silence at the usual interval" {
    const farewell_test = @import("farewell_test.zig");
    const io = testing_io;
    const pair = try farewell_test.TrackerPair.create(io);
    defer pair.destroy(io);
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    task.info_hash = farewell_test.hash_of(7);
    task.network.limits.gate = &pair.gate;
    var url_bytes: [128]u8 = undefined;
    workspace.catalog.len = 1;
    workspace.catalog.entries[0] = .{
        .tier = 0,
        .url = try pair.silent.url_changed(&url_bytes),
    };
    try pair.send_stopped(io, 7);
    const start_ms = now_ms(io);
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    var schedule: schedule_module.Schedule = .{};
    _ = try task.iterate(&resolver, &schedule);
    try std.testing.expect(now_ms(io) - start_ms < 4000);
    try std.testing.expect(schedule.next_ms >= start_ms + 1_800_000);
    try std.testing.expect(schedule.next_ms < now_ms(io) + 1_900_000);
    var journal: [32]u8 = undefined;
    try std.testing.expectEqualStrings("-+", pair.silent.noted(&journal));
}

test "tracker announcer: BEP 12 tier walk stops at first success unless all tiers is set" {
    try std.testing.expectEqual([2]u32{ 1, 0 }, try fanout_round(.{}));
    try std.testing.expectEqual(
        [2]u32{ 1, 1 },
        try fanout_round(.{ .announce_to_all_tiers = true }),
    );
}

test "tracker announcer: periodic UDP scrape publishes swarm counts and reschedules" {
    const io = testing_io;
    var tracker: FakeUdpTracker = try .init(io);
    defer tracker.socket.close(io);
    var url_bytes: [64]u8 = undefined;
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    defer release_sessions(&workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    task.scrape_interval_ms = scrape_interval_ms_min;
    workspace.catalog.len = 1;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = try tracker.url(&url_bytes) };
    var server = try io.concurrent(FakeUdpTracker.serve, .{ &tracker, io, 3 });
    defer server.cancel(io) catch {};
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expect(task.scrape_wake_ms() == std.math.maxInt(i64));
    _ = try task.round(&resolver);
    try std.testing.expect(task.scrape_wake_ms() >= now_ms(io) + scrape_interval_ms_min - 1000);
    workspace.records[0].scrape_next_ms = 0;
    try std.testing.expectEqual(@as(i64, 0), task.scrape_wake_ms());
    try task.scrape_due();
    try server.await(io);
    const swarm = monitor.snapshot().swarm.?;
    try std.testing.expectEqual(@as(u32, 5), swarm.complete);
    try std.testing.expectEqual(@as(u32, 7), swarm.incomplete);
    try std.testing.expectEqual(@as(u32, 6), swarm.downloaded);
    try std.testing.expectEqual(@as(u32, 1), tracker.scrapes.load(.acquire));
    try std.testing.expect(task.scrape_wake_ms() >= now_ms(io) + scrape_interval_ms_min - 1000);
    try task.scrape_due();
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().scrapes);
    task.scrape_interval_ms = 1;
    try std.testing.expectError(error.InvalidScrapeInterval, task.start());
}

test "tracker announcer: seed announces echo tracker id and post warning alerts" {
    const io = testing_io;
    const Script = @import("download_lifecycle_test.zig").ScriptHttpTracker;
    var remote = try Script.init(io, &.{
        "d8:intervali60e5:peers0:10:tracker id2:t915:warning message2:hie",
        "d14:failure reason4:gonee",
        "d8:intervali60e5:peers0:e",
    });
    defer remote.server.deinit(io);
    var future = try io.concurrent(Script.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const queue = try std.testing.allocator.create(alerts.Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 16, alerts.mask_all);
    const sink: alerts.Sink = .{ .queue = queue };
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(Workspace, workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(workspace, &monitor);
    task.alert_sink = &sink;
    var url_bytes: [128]u8 = undefined;
    try workspace.catalog.append(try remote.url(&url_bytes), 0);
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 60), try task.round(&resolver));
    try std.testing.expectEqual(@as(?u32, null), try task.round(&resolver));
    workspace.records[0].retry_after_ms = 0;
    try std.testing.expectEqual(@as(?u32, 60), try task.round(&resolver));
    try future.await(io);
    try std.testing.expect(std.mem.indexOf(u8, remote.request(1), "&trackerid=t9") != null);
    try std.testing.expect(std.mem.indexOf(u8, remote.request(2), "&trackerid=t9") != null);
    try std.testing.expectEqualStrings("t9", workspace.records[0].status.tracker_id_bytes());
    var output: [8]alerts.Alert = undefined;
    const posted = queue.pop(io, &output).alerts;
    var kinds: [8]alerts.Kind = undefined;
    for (posted, 0..) |alert, index| kinds[index] = alert.kind;
    try std.testing.expectEqualSlices(alerts.Kind, &.{
        .tracker_announce, .tracker_reply,    .trackerid,
        .tracker_warning,  .tracker_announce, .tracker_error,
        .tracker_announce, .tracker_reply,
    }, kinds[0..posted.len]);
    try std.testing.expectEqual(@as(u8, 2), posted[0].payload.tracker.event);
    try std.testing.expectEqual(@as(u8, 0), posted[6].payload.tracker.event);
}

test "tracker announcer: IP filtered seed tracker is skipped until the filter allows it" {
    const io = testing_io;
    const Script = @import("download_lifecycle_test.zig").ScriptHttpTracker;
    const controller_module = @import("../net/ip_filter_controller.zig");
    const ip_filter = @import("../net/ip_filter.zig");
    var remote = try Script.init(io, &.{"d8:intervali60e5:peers0:e"});
    defer remote.server.deinit(io);
    const filter = try std.testing.allocator.create(controller_module.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(controller_module.Controller, filter);
    const blocked = remote.server.socket.address;
    _ = try filter.configure(io, &.{try ip_filter.Range.addresses(blocked, blocked)});
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(Workspace, workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(workspace, &monitor);
    task.ip_filter = filter;
    var url_bytes: [128]u8 = undefined;
    try workspace.catalog.append(try remote.url(&url_bytes), 0);
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, null), try task.round(&resolver));
    try std.testing.expectEqual(@as(usize, 0), remote.served);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().failures);
    _ = try filter.configure(io, &.{});
    workspace.records[0].retry_after_ms = 0;
    var future = try io.concurrent(Script.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    try std.testing.expectEqual(@as(?u32, 60), try task.round(&resolver));
    try std.testing.expectEqual(@as(usize, 1), remote.served);
}

test "tracker announcer: the record count sits at the head of the workspace" {
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Workspace, "records_used"));
}

const places_test = @import("http_gate_test.zig");
const places_timeout_ms = 1000;

const PlacesTorrent = struct {
    task: Task,
    monitor: monitor_module.Monitor,
    workspace: Workspace,
    uploaded: std.atomic.Value(u64),
    resolver: discovery.Source,
    failure: ?anyerror,

    fn init(
        self: *PlacesTorrent,
        index: usize,
        urls: []const []const u8,
        gate: *http_client.Gate,
    ) void {
        in_place.assign_defaults(Workspace, &self.workspace);
        self.failure = null;
        self.uploaded = .init(index);
        self.monitor = .{};
        for (urls, 0..) |url, tier| {
            self.workspace.catalog.entries[tier] = .{ .tier = @intCast(tier), .url = url };
        }
        self.workspace.catalog.len = @intCast(urls.len);
        self.resolver = .{ .workspace = &self.workspace.resolver };
        self.task = test_task(&self.workspace, &self.monitor);
        self.task.uploaded_bytes = &self.uploaded;
        self.task.timeout_ms = places_timeout_ms;
        self.task.fanout = .{
            .announce_to_all_trackers = true,
            .announce_to_all_tiers = true,
        };
        self.task.network.limits.gate = gate;
        std.mem.writeInt(u64, self.task.info_hash[0..8], index, .big);
    }

    fn run(self: *PlacesTorrent) void {
        _ = self.task.round(&self.resolver) catch |err| {
            self.failure = err;
        };
    }
};

fn expect_live_reached(
    torrents: []const PlacesTorrent,
    live: *const places_test.LiveTracker,
    live_url: []const u8,
    start_ms: i64,
) !void {
    var delays_ms: [places_test.torrents_count]i64 = undefined;
    var failures: u32 = 0;
    for (torrents, live.arrivals, &delays_ms) |*torrent, arrival, *delay_ms| {
        try std.testing.expectEqual(@as(?anyerror, null), torrent.failure);
        const record = torrent.task.find_record(live_url).?;
        failures += record.status.failures;
        const arrival_ms = arrival.load(.acquire);
        delay_ms.* = if (arrival_ms == 0) std.math.maxInt(i64) else arrival_ms - start_ms;
    }
    std.mem.sort(i64, &delays_ms, {}, std.sort.asc(i64));
    const median_ms = delays_ms[delays_ms.len / 2];
    errdefer std.debug.print("{d} failures, median {d} ms, last {d} ms\n", .{
        failures, median_ms, delays_ms[delays_ms.len - 1],
    });
    try std.testing.expectEqual(@as(u32, 0), failures);
    try std.testing.expect(median_ms < places_timeout_ms);
    try std.testing.expect(delays_ms[delays_ms.len - 1] != std.math.maxInt(i64));
}

test "tracker places: 300 torrents reach a live tracker listed before three silent ones" {
    const io = testing_io;
    var live = try places_test.LiveTracker.init(io);
    defer live.deinit(io);
    var live_task = try io.concurrent(places_test.LiveTracker.serve, .{ &live, io });
    defer _ = live_task.cancel(io) catch {};
    var silent: [3]Io.net.Server = undefined;
    var opened: usize = 0;
    defer for (silent[0..opened]) |*server| server.deinit(io);
    var url_bytes: [4][128]u8 = undefined;
    var urls: [4][]const u8 = undefined;
    urls[0] = try live.url(&url_bytes[0]);
    for (&silent, url_bytes[1..], urls[1..]) |*server, *bytes, *url| {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        server.* = try loopback.listen(io, .{ .kernel_backlog = 512 });
        opened += 1;
        url.* = try std.fmt.bufPrint(bytes, "http://{f}/announce", .{server.socket.address});
    }
    const allocator = std.heap.page_allocator;
    const torrents = try allocator.alloc(PlacesTorrent, places_test.torrents_count);
    defer allocator.free(torrents);
    var gate: http_client.Gate = .{};
    for (torrents, 0..) |*torrent, index| torrent.init(index, &urls, &gate);
    const start_ms = now_ms(io);
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (torrents) |*torrent| try group.concurrent(io, PlacesTorrent.run, .{torrent});
    try group.await(io);
    try expect_live_reached(torrents, &live, urls[0], start_ms);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
}

const Sharing = enum { several, private, single };

fn asked_with_a_full_share(sharing: Sharing) ![2]bool {
    const io = testing_io;
    var trackers: [2]places_test.LiveTracker = undefined;
    trackers[0] = try .init(io);
    defer trackers[0].deinit(io);
    trackers[1] = try .init(io);
    defer trackers[1].deinit(io);
    var serving: [2]Io.Future(anyerror!void) = undefined;
    serving[0] = try io.concurrent(places_test.serve_live, .{ &trackers[0], io });
    defer _ = serving[0].cancel(io) catch {};
    serving[1] = try io.concurrent(places_test.serve_live, .{ &trackers[1], io });
    defer _ = serving[1].cancel(io) catch {};
    var url_bytes: [2][128]u8 = undefined;
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    const entries = workspace.catalog.entries[0..2];
    for (&trackers, &url_bytes, entries, 0..) |*tracker, *bytes, *entry, tier|
        entry.* = .{ .tier = @intCast(tier), .url = try tracker.url(bytes) };
    workspace.catalog.len = if (sharing == .single) 1 else 2;
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    task.private = sharing == .private;
    var gate: http_gate.Gate = .{};
    gate.configure(io, 8);
    task.network.limits.gate = &gate;
    const first = reputation.of_text(workspace.catalog.entries[0].url).?;
    var held: [2]http_gate.Place = undefined;
    for (&held) |*place| place.* = try gate.enter_shared(io, first, 10);
    defer for (held) |place| gate.leave(io, place, .unclear);
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    const delayed = task.find_record(entries[0].url).?.delayed;
    try std.testing.expectEqual(sharing == .several, delayed);
    return .{
        trackers[0].arrivals[0].load(.acquire) != 0,
        trackers[1].arrivals[0].load(.acquire) != 0,
    };
}

test "tracker places: only a public torrent with another tracker leaves a full share" {
    try std.testing.expectEqual([2]bool{ false, true }, try asked_with_a_full_share(.several));
    try std.testing.expectEqual([2]bool{ true, false }, try asked_with_a_full_share(.private));
    try std.testing.expectEqual([2]bool{ true, false }, try asked_with_a_full_share(.single));
}

test "silent tracker: a torrent with one silent tracker asks it at once" {
    const io = testing_io;
    var live = try places_test.LiveTracker.init(io);
    defer live.deinit(io);
    var live_task = try io.concurrent(places_test.LiveTracker.serve, .{ &live, io });
    defer _ = live_task.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try live.url(&url_bytes);
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    var gate: http_gate.Gate = .{};
    task.network.limits.gate = &gate;
    workspace.catalog.len = 1;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = url };
    const tracker = reputation.of_text(url).?;
    try places_test.mark_silent(&gate, io, url);
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    const start_ms = now_ms(io);
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try std.testing.expect(now_ms(io) - start_ms < 1000);
    try std.testing.expect(!gate.silent(io, tracker));
    try std.testing.expect(live.arrivals[0].load(.acquire) != 0);
}

test "silent tracker: the next tier is asked first and the silent one only when all are announced" {
    const io = testing_io;
    var live0 = try places_test.LiveTracker.init(io);
    defer live0.deinit(io);
    var live1 = try places_test.LiveTracker.init(io);
    defer live1.deinit(io);
    var task0 = try io.concurrent(places_test.LiveTracker.serve, .{ &live0, io });
    defer _ = task0.cancel(io) catch {};
    var task1 = try io.concurrent(places_test.LiveTracker.serve, .{ &live1, io });
    defer _ = task1.cancel(io) catch {};
    var url0_bytes: [128]u8 = undefined;
    var url1_bytes: [128]u8 = undefined;
    const url0 = try live0.url(&url0_bytes);
    const url1 = try live1.url(&url1_bytes);
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    var gate: http_gate.Gate = .{};
    task.network.limits.gate = &gate;
    workspace.catalog.len = 2;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = url0 };
    workspace.catalog.entries[1] = .{ .tier = 1, .url = url1 };
    try places_test.mark_silent(&gate, io, url0);
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try std.testing.expect(live1.arrivals[0].load(.acquire) != 0);
    try std.testing.expectEqual(@as(i64, 0), live0.arrivals[0].load(.acquire));
    live1.delay_ms = 50;
    task.fanout = .{ .announce_to_all_tiers = true, .announce_to_all_trackers = true };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    const tier1_ms = live1.arrivals[0].load(.acquire);
    const tier0_ms = live0.arrivals[0].load(.acquire);
    try std.testing.expect(tier0_ms != 0);
    try std.testing.expect(tier1_ms < tier0_ms);
}

test "silent tracker: a reannounce asked by the user ignores the mark once" {
    const io = testing_io;
    var live0 = try places_test.LiveTracker.init(io);
    defer live0.deinit(io);
    var live1 = try places_test.LiveTracker.init(io);
    defer live1.deinit(io);
    var task0 = try io.concurrent(places_test.LiveTracker.serve, .{ &live0, io });
    defer _ = task0.cancel(io) catch {};
    var task1 = try io.concurrent(places_test.LiveTracker.serve, .{ &live1, io });
    defer _ = task1.cancel(io) catch {};
    var url0_bytes: [128]u8 = undefined;
    var url1_bytes: [128]u8 = undefined;
    const url0 = try live0.url(&url0_bytes);
    const url1 = try live1.url(&url1_bytes);
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    var gate: http_gate.Gate = .{};
    task.network.limits.gate = &gate;
    workspace.catalog.len = 2;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = url0 };
    workspace.catalog.entries[1] = .{ .tier = 1, .url = url1 };
    try places_test.mark_silent(&gate, io, url0);
    monitor.phase.store(.waiting, .release);
    try monitor.request_reannounce(io);
    var schedule: schedule_module.Schedule = .{};
    task.take_reannounce(&schedule);
    try std.testing.expect(task.workspace.silence_ignored);
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try std.testing.expect(!task.workspace.silence_ignored);
    try std.testing.expect(live0.arrivals[0].load(.acquire) != 0);
    try std.testing.expectEqual(@as(i64, 0), live1.arrivals[0].load(.acquire));
}

test "silent tracker: one lost answer of a good tracker changes no order" {
    const io = testing_io;
    const script = @import("download_lifecycle_test.zig");
    const body = "d8:intervali1800e5:peers0:e";
    var first = try script.ScriptHttpTracker.init(io, &.{body});
    var first_open = true;
    defer if (first_open) first.server.deinit(io);
    var first_future = try io.concurrent(script.ScriptHttpTracker.serve, .{ &first, io });
    defer _ = first_future.cancel(io) catch {};
    var second = try script.ScriptHttpTracker.init(io, &.{ body, body });
    defer second.server.deinit(io);
    var second_future = try io.concurrent(script.ScriptHttpTracker.serve, .{ &second, io });
    defer _ = second_future.cancel(io) catch {};
    var url0_bytes: [128]u8 = undefined;
    var url1_bytes: [128]u8 = undefined;
    const url0 = try first.url(&url0_bytes);
    const url1 = try second.url(&url1_bytes);
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    var gate: http_gate.Gate = .{};
    task.network.limits.gate = &gate;
    workspace.catalog.len = 2;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = url0 };
    workspace.catalog.entries[1] = .{ .tier = 1, .url = url1 };
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try std.testing.expectEqual(@as(usize, 1), first.served);
    try std.testing.expectEqual(@as(usize, 0), second.served);
    const tracker = reputation.of_text(url0).?;
    try io.sleep(.fromMilliseconds(5), .awake);
    gate.settle(io, .{
        .tracker = tracker,
        .start_ms = now_ms(io),
        .outcome = .unanswered,
    });
    try std.testing.expect(!gate.silent(io, tracker));
    first.server.deinit(io);
    first_open = false;
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try std.testing.expectEqual(@as(usize, 1), second.served);
    const record0 = task.find_record(url0).?;
    try std.testing.expectEqual(@as(u32, 1), record0.status.failures);
    record0.retry_after_ms = 0;
    record0.failed_rounds = 0;
    try io.sleep(.fromMilliseconds(5), .awake);
    gate.settle(io, .{
        .tracker = tracker,
        .start_ms = now_ms(io),
        .outcome = .unanswered,
    });
    try std.testing.expect(gate.silent(io, tracker));
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try std.testing.expectEqual(@as(usize, 2), second.served);
    try std.testing.expectEqual(@as(u32, 1), record0.status.failures);
    try std.testing.expectEqual(@as(usize, 1), first.served);
}

test "silent tracker: one lost request long after the last answer changes no order" {
    const io = testing_io;
    var trackers: [2]places_test.LiveTracker = undefined;
    var serving: [2]Io.Future(anyerror!void) = undefined;
    var url_bytes: [2][128]u8 = undefined;
    var opened: usize = 0;
    defer for (trackers[0..opened], serving[0..opened]) |*tracker, *future| {
        _ = future.cancel(io) catch {};
        tracker.deinit(io);
    };
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    for (&trackers, &serving, &url_bytes, 0..) |*tracker, *future, *bytes, tier| {
        tracker.* = try places_test.LiveTracker.init(io);
        errdefer tracker.deinit(io);
        future.* = try io.concurrent(places_test.serve_live, .{ tracker, io });
        opened += 1;
        const url = try tracker.url(bytes);
        workspace.catalog.entries[tier] = .{ .tier = @intCast(tier), .url = url };
        workspace.catalog.len = tier + 1;
    }
    var monitor: monitor_module.Monitor = .{};
    var task = test_task(&workspace, &monitor);
    var gate: http_gate.Gate = .{};
    task.network.limits.gate = &gate;
    const main_tracker = reputation.of_text(workspace.catalog.entries[0].url).?;
    const current_ms = now_ms(io);
    gate.trackers.answered(main_tracker, current_ms - 30 * std.time.ms_per_min);
    try std.testing.expect(!gate.trackers.answering(main_tracker, current_ms));
    gate.settle(io, .{
        .tracker = main_tracker,
        .start_ms = current_ms,
        .outcome = .unanswered,
    });
    var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
    try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
    try std.testing.expect(trackers[0].arrivals[0].load(.acquire) != 0);
    try std.testing.expectEqual(@as(i64, 0), trackers[1].arrivals[0].load(.acquire));
}

test "silent tracker: a UDP tracker that does not answer is marked and one that answers is not" {
    const io = testing_io;
    const silent_socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(
        io,
        .{ .mode = .dgram, .protocol = .udp },
    );
    defer silent_socket.close(io);
    var silent_bytes: [64]u8 = undefined;
    const silent_url = try std.fmt.bufPrint(&silent_bytes, "udp://{f}", .{
        silent_socket.address,
    });
    {
        var workspace: Workspace = undefined;
        in_place.assign_defaults(Workspace, &workspace);
        defer release_sessions(&workspace);
        var monitor: monitor_module.Monitor = .{};
        var task = test_task(&workspace, &monitor);
        task.timeout_ms = 1000;
        var gate: http_gate.Gate = .{};
        task.network.limits.gate = &gate;
        workspace.catalog.len = 1;
        workspace.catalog.entries[0] = .{ .tier = 0, .url = silent_url };
        var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
        const silent_tracker = reputation.of_text(silent_url).?;
        for ([_]bool{ false, true }) |silent| {
            workspace.records[0].retry_after_ms = 0;
            _ = try task.round(&resolver);
            try std.testing.expectEqual(silent, gate.silent(io, silent_tracker));
        }
    }
    {
        var tracker = try FakeUdpTracker.init(io);
        defer tracker.socket.close(io);
        var url_bytes: [64]u8 = undefined;
        const url = try tracker.url(&url_bytes);
        var server = try io.concurrent(FakeUdpTracker.serve, .{ &tracker, io, 2 });
        defer server.cancel(io) catch {};
        var workspace: Workspace = undefined;
        in_place.assign_defaults(Workspace, &workspace);
        defer release_sessions(&workspace);
        var monitor: monitor_module.Monitor = .{};
        var task = test_task(&workspace, &monitor);
        var gate: http_gate.Gate = .{};
        task.network.limits.gate = &gate;
        workspace.catalog.len = 1;
        workspace.catalog.entries[0] = .{ .tier = 0, .url = url };
        var resolver: discovery.Source = .{ .workspace = &workspace.resolver };
        try std.testing.expectEqual(@as(?u32, 1800), try task.round(&resolver));
        const tracker_id = reputation.of_text(url).?;
        try std.testing.expect(!gate.silent(io, tracker_id));
        try std.testing.expect(gate.trackers.answering(tracker_id, now_ms(io)));
    }
}

pub fn test_round(task: Task, resolver: *discovery.Source) !?u32 {
    return task.round(resolver);
}

pub fn test_stop(task: Task) void {
    task.stop();
}
