const std = @import("std");
const http_url = @import("http_url.zig");
const tracker_url = @import("url.zig");

pub const answer_ms_default: i64 = 10 * std.time.ms_per_min;
pub const silence_ms_default: i64 = std.time.ms_per_min;
const entries_max = 256;
const misses_in_a_row = 2;
const never_ms: i64 = std.math.minInt(i64);

pub const Tracker = u64;

const Scheme = enum(u64) { http, https, udp };

fn key(scheme: Scheme, host: []const u8, port: u16) Tracker {
    var hasher: std.hash.Wyhash = .init(@backingInt(scheme));
    for (host) |byte| hasher.update(&.{std.ascii.toLower(byte)});
    hasher.update(std.mem.asBytes(&port));
    return hasher.final();
}

pub fn of_http(url: http_url.Http) Tracker {
    return key(if (url.secure) .https else .http, url.host, url.port);
}

pub fn of_text(text: []const u8) ?Tracker {
    if (tracker_url.parse_udp(text)) |url| return key(.udp, url.host, url.port) else |_| {}
    return of_http(http_url.parse(text) catch return null);
}

const Entry = struct {
    tracker: Tracker = 0,
    answered_ms: i64 = never_ms,
    silent_end_ms: i64 = never_ms,
    used_ms: i64 = never_ms,
    missed: u8 = 0,
    unproven_active: u32 = 0,
};

pub const Miss = struct {
    tracker: Tracker,
    start_ms: i64,
    current_ms: i64,
    marks: bool,
};

pub const Table = struct {
    entries: [entries_max]Entry = @splat(.{}),
    answer_ms: i64 = answer_ms_default,
    silence_ms: i64 = silence_ms_default,
    forgotten_ms: i64 = never_ms,

    pub fn answering(self: *const Table, tracker: Tracker, current_ms: i64) bool {
        const entry = self.find(tracker) orelse return false;
        return current_ms < entry.answered_ms +| self.answer_ms;
    }

    pub fn silent(self: *const Table, tracker: Tracker, current_ms: i64) bool {
        const entry = self.find(tracker) orelse return false;
        return current_ms < entry.silent_end_ms;
    }

    pub fn answered(self: *Table, tracker: Tracker, current_ms: i64) void {
        self.claim(tracker).* = .{
            .tracker = tracker,
            .answered_ms = current_ms,
            .used_ms = current_ms,
        };
    }

    pub fn missed(self: *Table, miss: Miss) bool {
        if (miss.start_ms <= self.forgotten_ms) return false;
        const entry = self.claim(miss.tracker);
        entry.used_ms = miss.current_ms;
        if (miss.start_ms <= entry.answered_ms) return false;
        entry.missed +|= 1;
        if (entry.missed < misses_in_a_row) return false;
        entry.answered_ms = never_ms;
        if (!miss.marks) return false;
        const silent_before = miss.current_ms < entry.silent_end_ms;
        entry.silent_end_ms = miss.current_ms +| self.silence_ms;
        return !silent_before;
    }

    pub fn forget_silence(self: *Table, current_ms: i64) void {
        self.forgotten_ms = current_ms;
        for (&self.entries) |*entry| {
            entry.silent_end_ms = never_ms;
            entry.missed = 0;
        }
    }

    pub fn unproven_active(self: *const Table, tracker: Tracker) u32 {
        const entry = self.find(tracker) orelse return 0;
        return entry.unproven_active;
    }

    pub fn asked(self: *Table, tracker: Tracker, current_ms: i64) void {
        const entry = self.claim(tracker);
        entry.used_ms = current_ms;
        entry.unproven_active += 1;
    }

    pub fn left(self: *Table, tracker: Tracker) void {
        for (&self.entries) |*entry| {
            if (entry.tracker == tracker) entry.unproven_active -|= 1;
        }
    }

    fn find(self: *const Table, tracker: Tracker) ?*const Entry {
        for (&self.entries) |*entry| if (entry.tracker == tracker) return entry;
        return null;
    }

    fn claim(self: *Table, tracker: Tracker) *Entry {
        var oldest = &self.entries[0];
        for (&self.entries) |*entry| {
            if (entry.tracker == tracker) return entry;
            if (entry.used_ms < oldest.used_ms) oldest = entry;
        }
        oldest.* = .{ .tracker = tracker };
        return oldest;
    }
};

fn test_miss(tracker: Tracker, start_ms: i64, current_ms: i64) Miss {
    return .{ .tracker = tracker, .start_ms = start_ms, .current_ms = current_ms, .marks = true };
}

fn test_silent(table: *Table, tracker: Tracker, start_ms: i64) bool {
    _ = table.missed(test_miss(tracker, start_ms, start_ms));
    return table.missed(test_miss(tracker, start_ms, start_ms));
}

test "tracker reputation: a tracker is silent for one minute after two misses in a row" {
    for ([_]bool{ false, true }) |answered_before| {
        var table: Table = .{};
        if (answered_before) table.answered(1, 1000);
        try std.testing.expect(!table.missed(test_miss(1, 2000, 5000)));
        try std.testing.expect(!table.silent(1, 5000));
        table.answered(1, 6000);
        try std.testing.expect(!table.missed(test_miss(1, 7000, 10_000)));
        try std.testing.expect(!table.silent(1, 10_000) and table.answering(1, 10_000));
        try std.testing.expect(table.missed(test_miss(1, 7500, 10_500)));
        try std.testing.expect(table.silent(1, 10_500) and !table.answering(1, 10_500));
        try std.testing.expect(!table.silent(2, 10_500));
        try std.testing.expect(!table.missed(test_miss(1, 8000, 11_000)));
        try std.testing.expect(table.silent(1, 11_000 + silence_ms_default - 1));
        try std.testing.expect(!table.silent(1, 11_000 + silence_ms_default));
        table.answered(1, 11_500);
        try std.testing.expect(!table.silent(1, 11_500) and table.answering(1, 11_500));
    }
}

test "tracker reputation: trackers that miss in turn are marked" {
    var table: Table = .{};
    for ([_]Tracker{ 1, 2, 3 }) |tracker| {
        try std.testing.expect(!table.missed(test_miss(tracker, 1000, 4000)));
    }
    for ([_]Tracker{ 1, 2, 3 }) |tracker| {
        try std.testing.expect(table.missed(test_miss(tracker, 5000, 8000)));
        try std.testing.expect(table.silent(tracker, 8000));
    }
}

test "tracker reputation: requests sent before the last answer are not misses" {
    var table: Table = .{};
    table.answered(1, 100);
    for (0..5) |_| try std.testing.expect(!table.missed(test_miss(1, 50, 3050)));
    try std.testing.expect(!table.missed(test_miss(1, 4000, 7000)));
    try std.testing.expect(table.answering(1, 7000) and !table.silent(1, 7000));
}

test "tracker reputation: a miss without a mark ends the answers and sets no silence" {
    var table: Table = .{};
    table.answered(1, 100);
    for ([_]i64{ 200, 300 }) |start_ms| {
        var miss = test_miss(1, start_ms, start_ms + 1000);
        miss.marks = false;
        try std.testing.expect(!table.missed(miss));
    }
    try std.testing.expect(!table.answering(1, 1300) and !table.silent(1, 1300));
}

test "tracker reputation: forgetting clears every mark and ignores older requests" {
    var table: Table = .{};
    table.answered(2, 50);
    try std.testing.expect(test_silent(&table, 1, 1100));
    try std.testing.expect(!table.missed(test_miss(2, 100, 1100)));
    table.forget_silence(1200);
    try std.testing.expect(!table.silent(1, 1200) and table.answering(2, 1200));
    try std.testing.expect(!table.missed(test_miss(1, 1100, 4100)));
    try std.testing.expect(!table.silent(1, 4100));
    try std.testing.expect(!table.missed(test_miss(2, 1300, 4300)));
    try std.testing.expect(!table.silent(2, 4300));
}

test "tracker reputation: a full table gives up the least recently used tracker" {
    var table: Table = .{};
    for (0..entries_max) |index| {
        const used_ms: i64 = @intCast(1000 + index);
        if (index % 2 == 0) {
            table.answered(100 + index, used_ms);
        } else try std.testing.expect(test_silent(&table, 100 + index, used_ms));
    }
    table.answered(100, 5000);
    try std.testing.expect(test_silent(&table, 1, 6000));
    try std.testing.expect(table.silent(1, 6000) and table.answering(100, 6000));
    try std.testing.expectEqual(@as(?*const Entry, null), table.find(101));
    for (2..entries_max) |index| try std.testing.expect(table.find(100 + index) != null);
}

test "tracker reputation: a tracker is its scheme, host and port" {
    const first = of_text("udp://Tracker.example:80/announce").?;
    try std.testing.expectEqual(first, of_text("udp://tracker.example:80/other?a=1").?);
    try std.testing.expect(first != of_text("http://tracker.example/announce").?);
    try std.testing.expect(first != of_text("udp://tracker.example:81/announce").?);
    const web = of_text("http://tracker.example/announce").?;
    try std.testing.expectEqual(web, of_text("HTTP://TRACKER.example:80/a").?);
    try std.testing.expect(web != of_text("https://tracker.example:80/announce").?);
    try std.testing.expectEqual(@as(?Tracker, null), of_text("wss://tracker.example/"));
}
