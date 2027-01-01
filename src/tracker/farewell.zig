const std = @import("std");
const Io = std.Io;
const lazy_memory = @import("../io/lazy_memory.zig");
const trust_bundle = @import("../crypto/trust_bundle.zig");
const trust_store = @import("../session/trust_store.zig");
const proxy = @import("../net/proxy/root.zig");
const destination = @import("../net/i2p/destination.zig");
const tiers = @import("tiers.zig");
const udp = @import("udp.zig");
const client = @import("udp_client.zig");
const http_client = @import("http_client.zig");
const http_url = @import("http_url.zig");
const http_response = @import("http_response.zig");

pub const entries_max = 1024;
pub const workers_max = 64;
pub const workers_open_max = 16;
pub const room_min = tiers.trackers_max;
pub const quiet_ms_default: u32 = 1000;
pub const close_ms_max: u32 = 3000;
pub const wait_ms_max: u32 = 1500;
pub const silence_ms_default: i64 = 5000;
const silences_max = 16;
const credential_bytes_max = 255;
const text_bytes_max = 2 * http_url.url_bytes_max + http_response.tracker_id_bytes_max +
    destination.destination_text_bytes_max + 2 * credential_bytes_max;

pub const Udp = struct {
    session: ?client.Session = null,
    options: client.Options,
    hostname: []const u8 = &.{},
    config: ?proxy.Config = null,
};

pub const Request = union(enum) { http: http_client.Options, udp: Udp };

pub const Key = struct {
    info_hash: [20]u8,
    tracker: u64,

    pub fn of(info_hash: [20]u8, url: []const u8) Key {
        const scheme = std.mem.indexOf(u8, url, "://");
        const start = if (scheme) |index| index + 3 else 0;
        const end = std.mem.indexOfAnyPos(u8, url, start, "/?#") orelse url.len;
        var hasher: std.hash.Wyhash = .init(0);
        for (url[0..end]) |byte| hasher.update(&.{std.ascii.toLower(byte)});
        return .{ .info_hash = info_hash, .tracker = hasher.final() };
    }
};

const Silence = struct { tracker: u64 = 0, end_ms: i64 = 0 };

pub const Message = struct {
    request: Request,
    tracker: u64,
    budget_ms: u32,
    completed_first: bool = false,
    likely: bool = true,

    fn info_hash(self: *const Message) [20]u8 {
        return switch (self.request) {
            .http => |*options| options.info_hash,
            .udp => |*value| value.options.info_hash,
        };
    }
};

const Workspace = struct {
    roots: trust_bundle.Cache = .{},
    http: http_client.Workspace = undefined,
    packet: [4096]u8 = undefined,
};

const Entry = struct {
    state: enum(u8) { free, queued, sending } = .free,
    turn: u64 = 0,
    message: Message = undefined,
    text_len: usize = 0,
    text: [text_bytes_max]u8 = undefined,

    fn adopt(self: *Entry, message: Message, turn: u64) !void {
        self.text_len = 0;
        self.turn = turn;
        self.message = message;
        switch (self.message.request) {
            .http => |*options| {
                try self.own(&options.url.host);
                try self.own(&options.url.target);
                try self.own(&options.url.authority);
                try self.own(&options.tracker_id);
                try self.own(&options.i2p_destination);
                try self.own_credentials(&options.proxy);
                options.tls_root_cache = null;
            },
            .udp => |*value| {
                try self.own(&value.options.url_data);
                try self.own(&value.hostname);
                try self.own_credentials(&value.config);
                value.options.proxy = null;
                value.options.hostname = &.{};
            },
        }
        self.state = .queued;
    }

    fn own_credentials(self: *Entry, config: *?proxy.Config) !void {
        const active = if (config.*) |*value| value else return;
        const credentials = if (active.credentials) |*value| value else return;
        try self.own(&credentials.username);
        try self.own(&credentials.password);
    }

    fn own(self: *Entry, slice: *[]const u8) !void {
        const source = slice.*;
        if (source.len > self.text.len - self.text_len) return error.InputTooLarge;
        const copy = self.text[self.text_len..][0..source.len];
        @memcpy(copy, source);
        self.text_len += source.len;
        slice.* = copy;
    }

    fn roots(self: *const Entry) []const u8 {
        return switch (self.message.request) {
            .http => |*options| options.tls_root_der,
            .udp => &.{},
        };
    }

    fn release(self: *Entry, io: Io) void {
        switch (self.message.request) {
            .http => {},
            .udp => |*value| if (value.session) |*session| session.deinit(io),
        }
    }

    fn deliver(self: *Entry, io: Io, workspace: *Workspace) !void {
        const finish_ms = now_ms(io) + self.message.budget_ms;
        if (self.message.completed_first) {
            const half_ms = finish_ms - self.message.budget_ms / 2;
            self.announce(io, workspace, .completed, half_ms) catch |err| {
                if (err == error.Canceled) return err;
            };
        }
        try self.announce(io, workspace, .stopped, finish_ms);
    }

    fn announce(
        self: *Entry,
        io: Io,
        workspace: *Workspace,
        event: udp.Event,
        finish_ms: i64,
    ) !void {
        const response = switch (self.message.request) {
            .http => |*options| response: {
                options.event = event;
                options.deadline = timestamp_ms(finish_ms);
                options.limits.gate = null;
                options.tls_root_cache = &workspace.roots;
                break :response try http_client.announce(io, options.*, &workspace.http);
            },
            .udp => |*value| response: {
                value.options.event = event;
                value.options.deadline = timestamp_ms(finish_ms);
                const connected = if (value.session) |*session| !session.relay_lost(io) else false;
                if (!connected) try reopen(io, value, finish_ms);
                break :response try value.session.?.announce(io, value.options, .{
                    .packet = &workspace.packet,
                    .peers = &workspace.http.peers,
                });
            },
        };
        if (response == .failure) return error.TrackerFailure;
    }
};

fn reopen(io: Io, value: *Udp, finish_ms: i64) !void {
    const config = value.config orelse return error.SourceRouteDenied;
    if (config.route(.tracker_udp) != .udp_relay) return error.SourceRouteDenied;
    const session = try client.Session.open_host(io, .{
        .address = value.options.address,
        .hostname = value.hostname,
        .config = config,
        .finish = timestamp_ms(finish_ms),
    });
    if (value.session) |*stale| stale.deinit(io);
    value.session = session;
}

pub const Board = struct {
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    entries: []Entry = &.{},
    workspaces: []Workspace = &.{},
    trust: trust_store.Store = .{},
    group: Io.Group = .init,
    lanes: [workers_max]bool = @splat(false),
    running: u32 = 0,
    used: u32 = 0,
    dropped: u32 = 0,
    active: u32 = 0,
    turn: u64 = 0,
    silences: [silences_max]Silence = @splat(.{}),
    silence_ms: i64 = silence_ms_default,
    answered_ms: i64 = 0,
    limit_ms: i64 = 0,
    quiet_ms: ?u32 = null,
    closed: bool = false,
    expired: bool = false,

    pub fn init(allocator: std.mem.Allocator) !Board {
        std.debug.assert(lazy_memory.zeroed(allocator));
        const entries = try lazy_memory.reserve(allocator, Entry, entries_max);
        errdefer lazy_memory.free(allocator, entries);
        const workspaces = try lazy_memory.reserve(allocator, Workspace, workers_max);
        errdefer lazy_memory.free(allocator, workspaces);
        return .{
            .entries = entries,
            .workspaces = workspaces,
            .trust = try .init(allocator),
        };
    }

    pub fn deinit(self: *Board, allocator: std.mem.Allocator) void {
        std.debug.assert(self.active == 0 and self.running == 0);
        lazy_memory.free(allocator, self.entries);
        lazy_memory.free(allocator, self.workspaces);
        if (self.trust.memory.len != 0) self.trust.deinit(allocator);
        self.* = .{};
    }

    pub fn send(self: *Board, io: Io, message: Message) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        while (true) {
            if (self.closed or self.entries.len == 0) return false;
            if (self.expired) return self.discard(io, message);
            if (self.admit(io, message)) |accepted| return accepted;
            self.wait_place(io);
        }
    }

    fn discard(self: *Board, io: Io, message: Message) bool {
        self.dropped += 1;
        switch (message.request) {
            .http => {},
            .udp => |value| if (value.session) |held| {
                var session = held;
                session.deinit(io);
            },
        }
        return true;
    }

    fn wait_place(self: *Board, io: Io) void {
        const quiet_ms = self.quiet_ms orelse {
            return self.changed.waitUncancelable(io, &self.mutex);
        };
        self.wait_answer(io, quiet_ms);
    }

    fn wait_answer(self: *Board, io: Io, quiet_ms: u32) void {
        const finish_ms = @min(self.answered_ms + quiet_ms, self.limit_ms);
        if (now_ms(io) >= finish_ms) {
            self.expired = true;
            return;
        }
        self.changed.waitTimeout(io, &self.mutex, .{
            .deadline = timestamp_ms(finish_ms),
        }) catch {};
    }

    fn admit(self: *Board, io: Io, message: Message) ?bool {
        const index = self.vacant() orelse return null;
        if (self.active == 0) lazy_memory.commit(self.entries) catch return false;
        const entry = &self.entries[index];
        entry.adopt(message, self.turn) catch return self.refuse(entry);
        if (entry.roots().len != 0) {
            const shared = self.trust.acquire(entry.roots()) orelse {
                _ = self.refuse(entry);
                return if (self.active == 0) false else null;
            };
            entry.message.request.http.tls_root_der = shared;
        }
        self.start_worker(io);
        if (self.running == 0) {
            self.trust.release(entry.roots());
            return self.refuse(entry);
        }
        self.turn += 1;
        self.active += 1;
        self.used = @max(self.used, index + 1);
        return true;
    }

    fn refuse(self: *Board, entry: *Entry) bool {
        entry.state = .free;
        if (self.active == 0) lazy_memory.decommit(self.entries);
        return false;
    }

    fn vacant(self: *const Board) ?u32 {
        if (self.active == 0) return 0;
        for (self.entries[0..self.used], 0..) |*entry, index| {
            if (entry.state == .free) return @intCast(index);
        }
        return if (self.used == self.entries.len) null else self.used;
    }

    fn lanes_open(self: *const Board) u32 {
        if (self.quiet_ms != null or self.active > self.entries.len / 2) return workers_max;
        return workers_open_max;
    }

    fn start_worker(self: *Board, io: Io) void {
        const open = self.lanes[0..self.lanes_open()];
        const lane = std.mem.indexOfScalar(bool, open, false) orelse return;
        const workspace = &self.workspaces[lane];
        lazy_memory.commit(std.mem.asBytes(workspace)) catch return;
        self.group.concurrent(io, work, .{ self, io, lane }) catch {
            lazy_memory.decommit(std.mem.asBytes(workspace));
            return;
        };
        self.lanes[lane] = true;
        self.running += 1;
    }

    fn work(self: *Board, io: Io, lane: usize) void {
        const workspace = &self.workspaces[lane];
        workspace.roots = .{};
        while (self.take(io, lane)) |entry| {
            const answered = answer: {
                entry.deliver(io, workspace) catch |err| break :answer err == error.TrackerFailure;
                break :answer true;
            };
            entry.release(io);
            self.finish(io, entry, answered);
        }
    }

    fn take(self: *Board, io: Io, lane: usize) ?*Entry {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.expired) if (self.next()) |entry| {
            entry.state = .sending;
            return entry;
        };
        lazy_memory.decommit(std.mem.asBytes(&self.workspaces[lane]));
        self.lanes[lane] = false;
        self.running -= 1;
        return null;
    }

    fn next(self: *Board) ?*Entry {
        if (self.active == 0) return null;
        var best: ?*Entry = null;
        for (self.entries[0..self.used]) |*entry| {
            if (entry.state != .queued) continue;
            const previous = best orelse {
                best = entry;
                continue;
            };
            const likely = entry.message.likely;
            if (likely != previous.message.likely) {
                if (likely) best = entry;
            } else if (entry.turn < previous.turn) best = entry;
        }
        return best;
    }

    fn finish(self: *Board, io: Io, entry: *Entry, answered: bool) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (answered) self.answered_ms = now_ms(io);
        const silence_end = if (answered) 0 else now_ms(io) + self.silence_ms;
        self.note_silence(entry.message.tracker, silence_end);
        if (!answered and self.expired) self.dropped += 1;
        self.vacate(entry);
        self.changed.broadcast(io);
    }

    fn note_silence(self: *Board, tracker: u64, end_ms: i64) void {
        if (end_ms != 0) self.postpone(tracker);
        var oldest = &self.silences[0];
        for (&self.silences) |*silence| {
            if (silence.tracker == tracker) {
                silence.end_ms = end_ms;
                return;
            }
            if (silence.end_ms < oldest.end_ms) oldest = silence;
        }
        if (end_ms != 0) oldest.* = .{ .tracker = tracker, .end_ms = end_ms };
    }

    fn silence_end_ms(self: *const Board, io: Io, tracker: u64) ?i64 {
        for (self.silences) |silence| {
            if (silence.tracker != tracker) continue;
            return if (now_ms(io) < silence.end_ms) silence.end_ms else null;
        }
        return null;
    }

    fn postpone(self: *Board, tracker: u64) void {
        for (self.entries[0..self.used]) |*entry| {
            if (entry.state == .free or entry.message.tracker != tracker) continue;
            entry.message.likely = false;
        }
    }

    fn vacate(self: *Board, entry: *Entry) void {
        self.trust.release(entry.roots());
        entry.state = .free;
        self.active -= 1;
        if (self.active != 0) return;
        self.used = 0;
        lazy_memory.decommit(self.entries);
    }

    pub fn wait_room(self: *Board, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        while (!self.closed and !self.roomy()) self.changed.waitUncancelable(io, &self.mutex);
    }

    fn roomy(self: *const Board) bool {
        return self.active == 0 or self.entries.len - self.active >= room_min;
    }

    pub fn wait_sent(self: *Board, io: Io, key: Key) Io.Cancelable!void {
        const finish_ms = now_ms(io) + self.silence_ms;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        while (true) {
            const timeout: Io.Timeout = if (self.pending(key)) .none else timeout: {
                const end_ms = self.silence_end_ms(io, key.tracker) orelse return;
                if (now_ms(io) >= finish_ms) return;
                break :timeout .{ .deadline = timestamp_ms(@min(end_ms, finish_ms)) };
            };
            self.changed.waitTimeout(io, &self.mutex, timeout) catch |err| {
                if (err == error.Canceled) return error.Canceled;
            };
        }
    }

    pub fn wait_answered(self: *Board, io: Io, key: Key) !i64 {
        const start_ms = now_ms(io);
        const deadline: Io.Timeout = .{ .deadline = timestamp_ms(start_ms + wait_ms_max) };
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        while (true) {
            if (self.silence_end_ms(io, key.tracker) != null) return error.Timeout;
            if (!self.pending(key)) return now_ms(io) - start_ms;
            try self.changed.waitTimeout(io, &self.mutex, deadline);
        }
    }

    fn pending(self: *const Board, key: Key) bool {
        if (self.active == 0) return false;
        for (self.entries[0..self.used]) |*entry| {
            if (entry.state == .free or entry.message.tracker != key.tracker) continue;
            if (std.mem.eql(u8, &entry.message.info_hash(), &key.info_hash)) return true;
        }
        return false;
    }

    pub fn begin_close(self: *Board, io: Io, quiet_ms: u32) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.quiet_ms = quiet_ms;
        self.answered_ms = now_ms(io);
        self.limit_ms = self.answered_ms + @max(close_ms_max, quiet_ms);
        for (self.running..@max(self.running, @min(self.active, workers_max))) |_| {
            self.start_worker(io);
        }
        self.changed.broadcast(io);
    }

    pub fn close(self: *Board, io: Io) u32 {
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        self.wait_answers(io);
        self.group.cancel(io);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(self.running == 0);
        self.discard_queued(io);
        self.changed.broadcast(io);
        return self.dropped;
    }

    fn discard_queued(self: *Board, io: Io) void {
        if (self.active == 0) return;
        for (self.entries[0..self.used]) |*entry| {
            if (entry.state == .free) continue;
            self.dropped += 1;
            entry.release(io);
            self.vacate(entry);
            if (self.active == 0) return;
        }
    }

    fn wait_answers(self: *Board, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const quiet_ms = self.quiet_ms orelse quiet_ms_default;
        self.closed = true;
        self.answered_ms = now_ms(io);
        self.limit_ms = @max(self.limit_ms, self.answered_ms + quiet_ms);
        self.changed.broadcast(io);
        while (self.active != 0 and !self.expired) self.wait_answer(io, quiet_ms);
        self.expired = true;
    }
};

fn timestamp_ms(value_ms: i64) Io.Clock.Timestamp {
    return .{ .clock = .awake, .raw = .fromNanoseconds(@as(i96, value_ms) * std.time.ns_per_ms) };
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}
