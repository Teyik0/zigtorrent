const std = @import("std");
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const discovery = @import("../session/discovery.zig");
const lifecycle = @import("download_lifecycle.zig");
const race = @import("race.zig");
const reputation = @import("reputation.zig");
const udp = @import("udp.zig");

pub const Outcome = union(enum) { none, flying, answered, failed: anyerror };

const First = struct {
    source: discovery.Source,
    context: discovery.Context,
    index: u8,
    alternatives: usize,
    addresses_len: usize = 0,
    address_next: usize = 0,

    fn next_address(self: *First, io: Io) !Io.net.IpAddress {
        if (self.addresses_len == 0) {
            const addresses = try self.source.tracker_addresses(io, self.index, self.context);
            self.addresses_len = addresses.len;
        }
        if (self.address_next >= self.addresses_len) return error.NoAddress;
        defer self.address_next += 1;
        return self.source.workspace.addresses[self.address_next];
    }

    fn addresses_left(self: *const First) usize {
        return self.addresses_len - self.address_next;
    }
};

pub const Flight = struct {
    service: lifecycle.Workspace,
    source: discovery.Workspace,
    query: lifecycle.Query,
    begun: lifecycle.Begun,
    finish_ms: i64,
    response: anyerror!udp.AnnounceResponse,
    first: ?First,

    fn reset(self: *Flight, finish_ms: i64) void {
        in_place.assign_defaults(lifecycle.Workspace, &self.service);
        self.finish_ms = finish_ms;
        self.response = error.Canceled;
        self.first = null;
    }

    fn failure(self: *const Flight) ?anyerror {
        const response = self.response catch |err| return err;
        return if (response == .failure) error.TrackerFailure else null;
    }
};

pub const FirstRequest = struct {
    source: *const discovery.Source,
    context: discovery.Context,
    index: usize,
    alternatives: usize,
};

pub fn table_of(service: lifecycle.Service) ?*race.Table {
    if (service.private) return null;
    const gate = service.network.limits.gate orelse return null;
    return gate.race;
}

pub fn harvest(service: lifecycle.Service) !u32 {
    try service.workspace.mutex.lock(service.io);
    defer service.workspace.mutex.unlock(service.io);
    const observed = service.workspace.crowd.changes.load(.acquire);
    try land_finished(service);
    return observed;
}

pub fn outcome(service: lifecycle.Service, index: usize) !Outcome {
    try service.workspace.mutex.lock(service.io);
    defer service.workspace.mutex.unlock(service.io);
    return service.workspace.first[index];
}

pub fn scheduled_ms(service: lifecycle.Service, url: []const u8) !?i64 {
    try service.workspace.mutex.lock(service.io);
    defer service.workspace.mutex.unlock(service.io);
    const record = find_record(service.workspace, url) orelse return null;
    return if (record.flying) std.math.maxInt(i64) else record.schedule.next_ms;
}

fn find_record(workspace: *lifecycle.Workspace, url: []const u8) ?*const lifecycle.Record {
    for (workspace.live_records()) |*record| {
        const query = record.query orelse continue;
        if (std.mem.eql(u8, query.url, url)) return record;
    }
    return null;
}

pub fn first_open_ms(service: lifecycle.Service, url: []const u8) !?i64 {
    try service.workspace.mutex.lock(service.io);
    defer service.workspace.mutex.unlock(service.io);
    return open_ms(service, url);
}

pub fn open_ms(service: lifecycle.Service, url: []const u8) ?i64 {
    const crowd = &service.workspace.crowd;
    const flying = crowd.flying();
    if (flying == 0) return std.math.minInt(i64);
    if (flying == race.crowd_max or crowd.holds(reputation.of_text(url))) return null;
    return crowd.start_ms;
}

pub fn launch_first(service: lifecycle.Service, request: FirstRequest) !bool {
    try service.workspace.mutex.lock(service.io);
    defer service.workspace.mutex.unlock(service.io);
    const workspace = service.workspace;
    const url = request.source.tracker_url_at(request.index).?;
    if (workspace.first[request.index] == .flying) return false;
    if (workspace.records_used + workspace.crowd.flying() >= lifecycle.records_max) return false;
    if (find_record(workspace, url) != null) return false;
    const lone = request.source.trackers_len == 1;
    const attempt = claim(service, url, lone) orelse return false;
    const flight = table_of(service).?.flight(attempt);
    flight.reset(request.context.deadline_ms);
    flight.first = .{
        .source = request.source.*,
        .context = request.context,
        .index = @intCast(request.index),
        .alternatives = request.alternatives,
    };
    const source = &flight.first.?.source;
    source.workspace = &flight.source;
    source.resolvers_len = 0;
    const listed = request.source.workspace;
    flight.source.trackers[request.index] = listed.trackers[request.index];
    flight.source.tracker_urls[request.index] = listed.tracker_urls[request.index];
    flight.source.tracker_tiers[request.index] = listed.tracker_tiers[request.index];
    start(service, attempt, flight) catch {
        table_of(service).?.release(service.io, attempt);
        return false;
    };
    workspace.first[request.index] = .flying;
    service.monitor.phase.store(.announcing, .release);
    return true;
}

pub fn launch(
    service: lifecycle.Service,
    record: *lifecycle.Record,
    query: lifecycle.Query,
    finish_ms: i64,
) bool {
    const alone = service.workspace.records_used == 1 and service.workspace.crowd.flying() == 0;
    if (alone) return false;
    const attempt = claim(service, query.url, false) orelse return false;
    const flight = table_of(service).?.flight(attempt);
    attempt.slot = service.workspace.slot_of(record);
    flight.reset(finish_ms);
    flight.query = query;
    flight.begun = service.begin(record, query);
    flight.service.records[0] = record.*;
    flight.service.records_used = 1;
    start(service, attempt, flight) catch {
        record.updating = false;
        table_of(service).?.release(service.io, attempt);
        return false;
    };
    record.session = null;
    record.flying = true;
    return true;
}

fn claim(service: lifecycle.Service, url: []const u8, lone: bool) ?*race.Attempt {
    const table = table_of(service) orelse return null;
    const tracker = reputation.of_text(url) orelse return null;
    if (service.network.limits.gate.?.proven(service.io, tracker)) return null;
    const attempt = table.claim_download(service.io, lone) orelse return null;
    attempt.tracker = tracker;
    return attempt;
}

fn start(service: lifecycle.Service, attempt: *race.Attempt, flight: *Flight) !void {
    const table = table_of(service).?;
    const crowd = &service.workspace.crowd;
    var copy = service;
    copy.workspace = &flight.service;
    copy.deadline_ms = @min(service.query_deadline(), flight.finish_ms);
    copy.policy_deadline_ms = null;
    try crowd.start(service.io, attempt, fly, .{ copy, flight, attempt });
    const fanout = service.fanout orelse @import("tiers.zig").Fanout{};
    const together = fanout.announce_to_all_tiers and fanout.announce_to_all_trackers;
    const head_start_ms: i64 = if (together) 0 else table.head_start_ms;
    crowd.start_ms = lifecycle.now_ms(service.io) + head_start_ms;
}

fn fly(service: lifecycle.Service, flight: *Flight, attempt: *race.Attempt) void {
    flight.response = ask(service, flight);
    attempt.finish(service.io);
    service.monitor.land(service.io);
}

fn ask(service: lifecycle.Service, flight: *Flight) !udp.AnnounceResponse {
    const record = &service.workspace.records[0];
    var finish_ms = service.deadline_ms;
    if (flight.first) |*first| {
        const address = try first.next_address(service.io);
        const left = first.alternatives + first.addresses_left();
        const context = try discovery.candidate_context(service.io, first.context, left);
        const query = try first.source.tracked_query(service.io, address, first.index, context);
        const time = try discovery.operation_time(service.io, context);
        finish_ms = @min(finish_ms, time.deadline_ms);
        var bounded = service;
        bounded.deadline_ms = finish_ms;
        flight.query = try bounded.effective_query(query);
        in_place.assign_defaults(lifecycle.Record, record);
        record.query = flight.query;
        record.updating = true;
        flight.begun = .{ .event = .started, .attempted_before = false };
        service.workspace.records_used = 1;
    }
    return service.ask_tracker(record, flight.query, flight.begun.event, finish_ms);
}

pub fn land_finished(service: lifecycle.Service) !void {
    const crowd = &service.workspace.crowd;
    while (crowd.take_finished(service.io)) |attempt| {
        try land(service, attempt);
        if (crowd.flying() == 0) service.monitor.phase.store(.waiting, .release);
    }
}

fn land(service: lifecycle.Service, attempt: *race.Attempt) !void {
    const protection = service.io.swapCancelProtection(.blocked);
    defer _ = service.io.swapCancelProtection(protection);
    const table = table_of(service).?;
    const flight = table.flight(attempt);
    var kept = false;
    defer if (!kept) table.release(service.io, attempt);
    const failure = flight.failure();
    if (failure != null) service.workspace.crowd.start_ms = 0;
    if (flight.first) |*first| {
        service.workspace.first[first.index] = if (failure) |err|
            .{ .failed = err }
        else
            .answered;
    }
    const hint = flight.service.http.retry_hint;
    if (retake(service, attempt, flight)) |record| {
        try service.land(record, .{
            .query = flight.query,
            .begun = flight.begun,
            .result = flight.response,
            .hint = if (flight.query.http_url == null) .unspecified else hint,
        });
        if (flight.response) |response| try service.deliver(record, response) else |_| {}
    }
    const first = if (flight.first) |*value| value else return;
    if (failure) |err| if (first.addresses_left() != 0 and discovery.scope(err) != .transfer) {
        attempt.finished.store(false, .release);
        flight.service.records_used = 0;
        if (start(service, attempt, flight)) |_| {
            kept = true;
            service.workspace.first[first.index] = .flying;
        } else |_| {}
    };
}

pub fn abandon(service: lifecycle.Service) void {
    while (service.workspace.crowd.take_canceled(service.io)) |attempt| {
        const table = table_of(service).?;
        const flight = table.flight(attempt);
        if (retake(service, attempt, flight)) |record| record.updating = false;
        if (flight.first) |*first| service.workspace.first[first.index] = .none;
        table.release(service.io, attempt);
    }
}

fn retake(
    service: lifecycle.Service,
    attempt: *const race.Attempt,
    flight: *Flight,
) ?*lifecycle.Record {
    if (flight.service.records_used == 0) return null;
    const flown = &flight.service.records[0];
    defer flown.session = null;
    if (flight.first == null) {
        const record = &service.workspace.records[attempt.slot];
        record.* = flown.*;
        return record;
    }
    const record = service.workspace.admit(flight.query) catch {
        if (flown.session) |*session| session.deinit(service.io);
        return null;
    };
    if (record.flying or record.started_attempted) {
        if (flown.session) |*session| session.deinit(service.io);
        return null;
    }
    if (record.session) |*session| session.deinit(service.io);
    record.* = flown.*;
    return record;
}

test {
    _ = @import("download_race_test.zig");
}
