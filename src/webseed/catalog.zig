const std = @import("std");
const in_place = @import("../io/in_place.zig");
const metadata = @import("../torrent/webseed.zig");
const url = @import("client.zig").url;
const hoffman = @import("hoffman.zig");

pub const capacity = metadata.urls_max;
pub const url_bytes_max = 2048;
pub const name_lookup_retry_sec_default: u32 = 1800;
pub const Catalog = struct {
    lengths: [capacity]u16 = @splat(0),
    provenance: [capacity]metadata.Provenance = undefined,
    disabled: [capacity]bool = @splat(false),
    kinds: [capacity]metadata.Kind = @splat(.url_list),
    backoff: [capacity]hoffman.Backoff = @splat(.{}),
    retry_at_ms: [capacity]i64 = @splat(0),
    banned: [capacity]bool = @splat(false),
    removed: [capacity]bool = @splat(false),
    count: u32 = 0,
    ban_corrupt: bool = true,
    local_network_allowed: bool = false,
    wait_retry_sec: u32 = hoffman.retry_sec_default,
    name_lookup_retry_sec: u32 = name_lookup_retry_sec_default,
    bytes: [capacity][url_bytes_max]u8 = undefined,

    pub fn add(self: *Catalog, source: metadata.Source) !u32 {
        if (source.bytes.len > url_bytes_max) return error.WebseedUrlTooLarge;
        const parsed = try url.parse(source.bytes);
        switch (source.kind) {
            .url_list => if (std.mem.indexOfScalar(u8, parsed.target, '?') != null)
                return error.QueryUnsupported,
            .http_seed => try hoffman.validate_request(.{
                .base_url = source.bytes,
                .info_hash = @splat(0),
                .piece_index = 0,
                .piece_length_bytes = 1,
            }),
        }
        var disabled = false;
        for (0..self.count) |index| {
            const previous = try self.url_bytes(@intCast(index));
            if (!std.mem.eql(u8, previous, source.bytes)) continue;
            disabled = disabled or self.banned[index];
            if (self.provenance[index] == source.provenance and
                self.kinds[index] == source.kind) return @intCast(index);
        }
        if (self.count == capacity) return error.TooManyWebseeds;
        const index = self.count;
        @memcpy(self.bytes[index][0..source.bytes.len], source.bytes);
        self.lengths[index] = @intCast(source.bytes.len);
        self.provenance[index] = source.provenance;
        self.disabled[index] = disabled;
        self.kinds[index] = source.kind;
        self.backoff[index] = .initial(self.wait_retry_sec);
        self.retry_at_ms[index] = 0;
        self.banned[index] = disabled;
        self.removed[index] = false;
        self.count += 1;
        return index;
    }

    pub fn remove(self: *Catalog, index: u32) void {
        std.debug.assert(index < self.count);
        self.removed[index] = true;
        self.disabled[index] = true;
    }

    pub fn restore(self: *Catalog, index: u32) void {
        std.debug.assert(index < self.count);
        if (!self.removed[index]) return;
        self.removed[index] = false;
        self.disabled[index] = self.banned[index];
        self.backoff[index] = .initial(self.wait_retry_sec);
        self.retry_at_ms[index] = 0;
    }

    pub fn url_bytes(self: *const Catalog, index: u32) ![]const u8 {
        if (index >= self.count or index >= capacity) return error.InvalidWebseedIndex;
        const length = self.lengths[index];
        if (length == 0 or length > url_bytes_max) return error.InvalidCatalog;
        return self.bytes[index][0..length];
    }

    pub fn admit_http_seed(self: *const Catalog, index: u32, now_ms: i64) !void {
        _ = try self.url_bytes(index);
        if (self.kinds[index] != .http_seed) return error.InvalidWebseedIndex;
        if (now_ms < self.retry_at_ms[index]) return error.SourceBackoff;
    }

    pub fn record_http_seed(self: *Catalog, index: u32, report: HttpSeedReport) !void {
        _ = try self.url_bytes(index);
        if (self.kinds[index] != .http_seed) return error.InvalidWebseedIndex;
        const backoff = &self.backoff[index];
        switch (report.result) {
            .success => backoff.on_success(),
            .busy => |seconds| backoff.on_retry_after(seconds),
            .failure => backoff.on_failure(),
        }
        const waiting = switch (report.result) {
            .success => false,
            .busy => true,
            .failure => backoff.failures > hoffman.failures_before_backoff,
        };
        const delay_ms = @as(i64, backoff.retry_sec) * std.time.ms_per_s;
        self.retry_at_ms[index] = if (waiting) report.now_ms +| delay_ms else 0;
    }

    pub fn defer_lookup(self: *Catalog, index: u32, now_ms: i64) void {
        std.debug.assert(index < self.count);
        const delay_ms = @as(i64, self.name_lookup_retry_sec) * std.time.ms_per_s;
        self.retry_at_ms[index] = now_ms +| delay_ms;
    }

    pub fn set_wait_retry(self: *Catalog, retry_sec: u32) void {
        self.wait_retry_sec = retry_sec;
        for (self.backoff[0..self.count]) |*backoff| {
            if (backoff.failures == 0) backoff.* = .initial(retry_sec);
        }
    }

    pub fn ban_corrupted(self: *Catalog, index: u32, disabled: bool) !void {
        if (disabled and self.ban_corrupt) try self.ban(index);
    }

    pub fn ban(self: *Catalog, index: u32) !void {
        const banned = try self.url_bytes(index);
        for (0..self.count) |other| {
            if (std.mem.eql(u8, banned, try self.url_bytes(@intCast(other)))) {
                self.disabled[other] = true;
                self.banned[other] = true;
            }
        }
    }
};

pub const HttpSeedResult = union(enum) { success, busy: u32, failure };
pub const HttpSeedReport = struct { now_ms: i64, result: HttpSeedResult };

test "webseed catalog: wait retry and corruption bans follow the session" {
    var catalog: Catalog = .{};
    const index = try catalog.add(.{
        .bytes = "http://seed.example/seed.php",
        .kind = .http_seed,
        .provenance = .metainfo,
    });
    catalog.set_wait_retry(5);
    try std.testing.expectEqual(@as(u32, 5), catalog.backoff[index].retry_sec);
    catalog.ban_corrupt = false;
    try catalog.ban_corrupted(index, true);
    try std.testing.expect(!catalog.disabled[index]);
    catalog.ban_corrupt = true;
    try catalog.ban_corrupted(index, true);
    try std.testing.expect(catalog.disabled[index]);
}

test "webseed catalog: http seeds keep separate kinds and follow the BEP 17 backoff" {
    const catalog = try std.testing.allocator.create(Catalog);
    defer std.testing.allocator.destroy(catalog);
    in_place.assign_defaults(@TypeOf(catalog.*), catalog);
    const seed = try catalog.add(.{
        .bytes = "http://a/seed.php?token=1",
        .provenance = .metainfo,
        .kind = .http_seed,
    });
    try std.testing.expectError(error.QueryUnsupported, catalog.add(.{
        .bytes = "http://a/seed.php?token=1",
        .provenance = .metainfo,
    }));
    const list = try catalog.add(.{ .bytes = "http://a/x", .provenance = .metainfo });
    try std.testing.expectError(error.InvalidWebseedIndex, catalog.admit_http_seed(list, 0));
    try catalog.admit_http_seed(seed, 0);
    try catalog.record_http_seed(seed, .{ .now_ms = 1000, .result = .{ .busy = 5 } });
    try std.testing.expectError(error.SourceBackoff, catalog.admit_http_seed(seed, 5999));
    try catalog.admit_http_seed(seed, 6000);
    for (0..hoffman.failures_before_backoff) |_| {
        try catalog.record_http_seed(seed, .{ .now_ms = 7000, .result = .failure });
        try catalog.admit_http_seed(seed, 7000);
    }
    try catalog.record_http_seed(seed, .{ .now_ms = 7000, .result = .failure });
    try std.testing.expectError(error.SourceBackoff, catalog.admit_http_seed(seed, 16999));
    try catalog.admit_http_seed(seed, 17000);
    try catalog.record_http_seed(seed, .{ .now_ms = 17000, .result = .success });
    try catalog.admit_http_seed(seed, 17000);
    try std.testing.expectEqual(@as(u32, 0), catalog.backoff[seed].failures);
}

test "webseed catalog owns bytes preserves provenance and permanent bans" {
    const catalog = try std.testing.allocator.create(Catalog);
    defer std.testing.allocator.destroy(catalog);
    in_place.assign_defaults(@TypeOf(catalog.*), catalog);
    var bytes: [10]u8 = "http://a/x".*;
    const index = try catalog.add(.{ .bytes = &bytes, .provenance = .metainfo });
    @memset(&bytes, 0);
    try std.testing.expectEqualStrings("http://a/x", try catalog.url_bytes(index));
    try catalog.ban(index);
    try std.testing.expectEqual(index, try catalog.add(.{
        .bytes = "http://a/x",
        .provenance = .metainfo,
    }));
    try std.testing.expect(catalog.disabled[index]);
    try std.testing.expectEqual(@as(u32, 1), try catalog.add(.{
        .bytes = "http://a/x",
        .provenance = .explicit_user,
    }));
    try std.testing.expectError(error.InvalidWebseedIndex, catalog.url_bytes(capacity));
}

test "webseed catalog: web_seed_name_lookup_retry defers a source after a failed lookup" {
    const catalog = try std.testing.allocator.create(Catalog);
    defer std.testing.allocator.destroy(catalog);
    in_place.assign_defaults(Catalog, catalog);
    const index = try catalog.add(.{
        .bytes = "http://seed.example/seed",
        .kind = .http_seed,
        .provenance = .metainfo,
    });
    catalog.name_lookup_retry_sec = 60;
    catalog.defer_lookup(index, 1000);
    try std.testing.expectError(error.SourceBackoff, catalog.admit_http_seed(index, 60_999));
    try catalog.admit_http_seed(index, 61_000);
}
