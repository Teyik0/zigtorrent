const std = @import("std");
const Io = std.Io;
const resume_data = @import("../storage/resume_data.zig");
const choker = @import("choker.zig");
const ip_filter = @import("../net/ip_filter.zig");

pub const banned_max = resume_data.peers_max;
pub const unlimited: i64 = -1;
const ip4_record_bytes = 6;
const ip6_record_bytes = 18;

pub const BanRecords = struct {
    banned4: [banned_max * ip4_record_bytes]u8 = undefined,
    banned6: [banned_max * ip6_record_bytes]u8 = undefined,
};

comptime {
    std.debug.assert(banned_max <= std.math.maxInt(u8) + 1);
    std.debug.assert(banned_max * ip6_record_bytes <= std.math.maxInt(u16));
}

pub const Bans = struct {
    mutex: Io.Mutex = .init,
    records: ?*BanRecords = null,
    banned4_len: std.atomic.Value(u16) = .init(0),
    banned6_len: std.atomic.Value(u16) = .init(0),
    oldest4: u8 = 0,
    oldest6: u8 = 0,

    pub fn bind(self: *Bans, records: *BanRecords) void {
        std.debug.assert(self.records == null or self.records == records);
        self.records = records;
    }

    pub fn reset(self: *Bans) void {
        self.banned4_len.store(0, .release);
        self.banned6_len.store(0, .release);
        self.oldest4 = 0;
        self.oldest6 = 0;
    }

    pub fn load(self: *Bans, records4: []const u8, records6: []const u8) !void {
        if (records4.len % ip4_record_bytes != 0 or records6.len % ip6_record_bytes != 0)
            return error.InvalidResumeData;
        if (records4.len == 0 and records6.len == 0) return self.reset();
        const records = self.records orelse return error.TooManyResumeEntries;
        if (records4.len > records.banned4.len or records6.len > records.banned6.len)
            return error.TooManyResumeEntries;
        @memcpy(records.banned4[0..records4.len], records4);
        @memcpy(records.banned6[0..records6.len], records6);
        self.banned4_len.store(@intCast(records4.len), .release);
        self.banned6_len.store(@intCast(records6.len), .release);
        self.oldest4 = 0;
        self.oldest6 = 0;
    }

    pub fn peers4(self: *const Bans) []const u8 {
        const length = self.banned4_len.load(.acquire);
        if (length == 0) return &.{};
        return self.records.?.banned4[0..length];
    }

    pub fn peers6(self: *const Bans) []const u8 {
        const length = self.banned6_len.load(.acquire);
        if (length == 0) return &.{};
        return self.records.?.banned6[0..length];
    }

    pub fn count(self: *const Bans) usize {
        return self.peers4().len / ip4_record_bytes + self.peers6().len / ip6_record_bytes;
    }

    pub fn banned(self: *const Bans, address: Io.net.IpAddress) bool {
        switch (ip_filter.peer_address(address)) {
            .ip4 => |value| {
                const records = self.peers4();
                var cursor: usize = 0;
                while (cursor < records.len) : (cursor += ip4_record_bytes) {
                    if (std.mem.eql(u8, records[cursor..][0..4], &value.bytes)) return true;
                }
            },
            .ip6 => |value| {
                const records = self.peers6();
                var cursor: usize = 0;
                while (cursor < records.len) : (cursor += ip6_record_bytes) {
                    if (std.mem.eql(u8, records[cursor..][0..16], &value.bytes)) return true;
                }
            },
        }
        return false;
    }

    pub fn ban(self: *Bans, io: Io, address: Io.net.IpAddress) !bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.banned(address)) return false;
        const records = self.records orelse return error.TooManyBannedPeers;
        switch (ip_filter.peer_address(address)) {
            .ip4 => |value| {
                var record: [ip4_record_bytes]u8 = undefined;
                record[0..4].* = value.bytes;
                std.mem.writeInt(u16, record[4..6], value.port, .big);
                store_record(&records.banned4, &self.banned4_len, &self.oldest4, &record);
            },
            .ip6 => |value| {
                var record: [ip6_record_bytes]u8 = undefined;
                record[0..16].* = value.bytes;
                std.mem.writeInt(u16, record[16..18], value.port, .big);
                store_record(&records.banned6, &self.banned6_len, &self.oldest6, &record);
            },
        }
        return true;
    }
};

fn store_record(
    table: []u8,
    table_len: *std.atomic.Value(u16),
    oldest: *u8,
    record: []const u8,
) void {
    const used = table_len.load(.acquire);
    if (used < table.len) {
        @memcpy(table[used..][0..record.len], record);
        table_len.store(used + @as(u16, @intCast(record.len)), .release);
        return;
    }
    const records_count = table.len / record.len;
    std.debug.assert(oldest.* < records_count);
    @memcpy(table[@as(usize, oldest.*) * record.len ..][0..record.len], record);
    oldest.* = @intCast((@as(usize, oldest.*) + 1) % records_count);
}

pub const Controls = struct {
    max_connections: i64 = unlimited,
    max_uploads: i64 = unlimited,
    disable_dht: bool = false,
    disable_lsd: bool = false,
    disable_pex: bool = false,
    bans: Bans = .{},

    pub fn reset(self: *Controls) void {
        self.max_connections = unlimited;
        self.max_uploads = unlimited;
        self.disable_dht = false;
        self.disable_lsd = false;
        self.disable_pex = false;
        self.bans.reset();
    }

    pub fn load(self: *Controls, data: resume_data.ResumeData) !void {
        if (data.banned_peers.len % ip4_record_bytes != 0 or
            data.banned_peers6.len % ip6_record_bytes != 0) return error.InvalidResumeData;
        if (data.banned_peers.len > banned_max * ip4_record_bytes or
            data.banned_peers6.len > banned_max * ip6_record_bytes)
            return error.TooManyResumeEntries;
        self.reset();
        self.max_connections = limit_of(data.max_connections);
        self.max_uploads = limit_of(data.max_uploads);
        self.disable_dht = data.disable_dht;
        self.disable_lsd = data.disable_lsd;
        self.disable_pex = data.disable_pex;
        try self.bans.load(data.banned_peers, data.banned_peers6);
    }

    pub fn banned_peers(self: *const Controls) []const u8 {
        return self.bans.peers4();
    }

    pub fn banned_peers6(self: *const Controls) []const u8 {
        return self.bans.peers6();
    }

    pub fn banned(self: *const Controls, address: Io.net.IpAddress) bool {
        return self.bans.banned(address);
    }

    pub fn ban(self: *Controls, io: Io, address: Io.net.IpAddress) !bool {
        return self.bans.ban(io, address);
    }

    pub fn peers_max(self: *const Controls, current: u8, capacity: u8) u8 {
        if (self.max_connections <= 0) return current;
        return @intCast(@min(@as(i64, @min(current, capacity)), self.max_connections));
    }

    pub fn connections_limit(self: *const Controls, current: u16, capacity: u16) u16 {
        if (self.max_connections <= 0) return current;
        const bounded: u16 = @intCast(@min(self.max_connections, capacity));
        return if (current == 0) bounded else @min(current, bounded);
    }

    pub fn choking(self: *const Controls, config: choker.Config) choker.Config {
        if (self.max_uploads < 0) return config;
        var result = config;
        result.unchoke_slots_limit = @intCast(@min(self.max_uploads, choker.peers_max));
        return result;
    }
};

fn limit_of(value: i64) i64 {
    if (value <= 0 or value >= 0xffffff) return unlimited;
    return value;
}

test "resume controls: limits, flags and banned peers load from libtorrent fields" {
    var ban_records: BanRecords = .{};
    var controls: Controls = .{ .bans = .{ .records = &ban_records } };
    try controls.load(.{
        .max_connections = 5,
        .max_uploads = 2,
        .disable_dht = true,
        .disable_pex = true,
        .banned_peers = "\x0a\x00\x00\x09\x1a\xe1",
        .banned_peers6 = "\x20\x01" ++ @as([14]u8, @splat(0)) ++ "\x1a\xe1",
    });
    try std.testing.expect(controls.disable_dht and controls.disable_pex and !controls.disable_lsd);
    try std.testing.expectEqual(@as(u8, 5), controls.peers_max(8, 32));
    try std.testing.expectEqual(@as(u8, 3), controls.peers_max(3, 32));
    try std.testing.expectEqual(@as(u16, 5), controls.connections_limit(0, 128));
    try std.testing.expectEqual(@as(?u16, 2), controls.choking(.{}).unchoke_slots_limit);
    const banned: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 9 }, .port = 1 } };
    try std.testing.expect(controls.banned(banned));
    var ip6: Io.net.IpAddress = .{ .ip6 = .{ .bytes = @splat(0), .port = 2 } };
    ip6.ip6.bytes[0] = 0x20;
    ip6.ip6.bytes[1] = 0x01;
    try std.testing.expect(controls.banned(ip6));
    const other: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 8 }, .port = 1 } };
    try std.testing.expect(!controls.banned(other));
    try std.testing.expect(try controls.ban(std.testing.io, other));
    try std.testing.expect(!try controls.ban(std.testing.io, other));
    try std.testing.expectEqual(@as(usize, 12), controls.banned_peers().len);
    try std.testing.expectError(error.InvalidResumeData, controls.load(.{ .banned_peers = "x" }));
    try controls.load(.{ .max_connections = 16777215, .max_uploads = -1 });
    try std.testing.expectEqual(unlimited, controls.max_connections);
    try std.testing.expectEqual(@as(u8, 8), controls.peers_max(8, 32));
    try std.testing.expectEqual(@as(?u16, 8), controls.choking(.{}).unchoke_slots_limit);
}

test "resume controls: bans match mapped addresses and stay readable while appending" {
    var ban_records: BanRecords = .{};
    var bans: Bans = .{ .records = &ban_records };
    const io = std.testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 7 }, .port = 6881 } };
    var mapped: Io.net.IpAddress = .{ .ip6 = .{ .bytes = @splat(0), .port = 51413 } };
    mapped.ip6.bytes[10] = 0xff;
    mapped.ip6.bytes[11] = 0xff;
    mapped.ip6.bytes[12..16].* = .{ 192, 0, 2, 7 };
    try std.testing.expect(!bans.banned(mapped));
    try std.testing.expect(try bans.ban(io, mapped));
    try std.testing.expect(bans.banned(address));
    try std.testing.expectEqual(@as(usize, 6), bans.peers4().len);
    try std.testing.expectEqual(@as(usize, 0), bans.peers6().len);
    for (0..banned_max - 1) |index| {
        const value: Io.net.IpAddress = .{ .ip4 = .{
            .bytes = .{ 10, 1, @intCast(index / 256), @intCast(index % 256) },
            .port = 1,
        } };
        try std.testing.expect(try bans.ban(io, value));
    }
    try std.testing.expectEqual(@as(usize, banned_max), bans.count());
    bans.reset();
    try std.testing.expect(!bans.banned(address));
}

test "resume controls: a full ban table evicts its oldest address for each family" {
    var ban_records: BanRecords = .{};
    var bans: Bans = .{ .records = &ban_records };
    const io = std.testing.io;
    for (0..banned_max) |index| {
        try std.testing.expect(try bans.ban(io, numbered4(index)));
        try std.testing.expect(try bans.ban(io, numbered6(index)));
    }
    try std.testing.expectEqual(@as(usize, 2 * banned_max), bans.count());
    try std.testing.expect(try bans.ban(io, numbered4(banned_max)));
    try std.testing.expect(try bans.ban(io, numbered6(banned_max)));
    try std.testing.expect(!bans.banned(numbered4(0)) and !bans.banned(numbered6(0)));
    try std.testing.expect(bans.banned(numbered4(1)) and bans.banned(numbered6(1)));
    try std.testing.expect(bans.banned(numbered4(banned_max)));
    try std.testing.expect(bans.banned(numbered6(banned_max)));
    try std.testing.expectEqual(@as(usize, 2 * banned_max), bans.count());
    try std.testing.expect(!try bans.ban(io, numbered4(banned_max)));
    try std.testing.expect(try bans.ban(io, numbered4(0)));
    try std.testing.expect(!bans.banned(numbered4(1)) and bans.banned(numbered4(2)));
    try std.testing.expectEqual(@as(usize, 2 * banned_max), bans.count());
}

fn numbered4(index: usize) Io.net.IpAddress {
    const bytes: [4]u8 = .{ 10, 3, @intCast(index / 256), @intCast(index % 256) };
    return .{ .ip4 = .{ .bytes = bytes, .port = 1 } };
}

fn numbered6(index: usize) Io.net.IpAddress {
    var bytes: [16]u8 = @splat(0);
    bytes[0] = 0x20;
    bytes[1] = 0x01;
    std.mem.writeInt(u16, bytes[14..16], @intCast(index), .big);
    return .{ .ip6 = .{ .bytes = bytes, .port = 1 } };
}

test "resume controls: the bans header stays inline and records live in bound storage" {
    try std.testing.expect(@sizeOf(Bans) <= 24);
    var controls: Controls = .{};
    const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 7 }, .port = 1 } };
    try std.testing.expectError(error.TooManyBannedPeers, controls.ban(std.testing.io, address));
    try std.testing.expectEqual(@as(usize, 0), controls.banned_peers().len);
    var ban_records: BanRecords = .{};
    controls.bans.bind(&ban_records);
    try std.testing.expect(try controls.ban(std.testing.io, address));
    try std.testing.expect(controls.banned(address));
    controls.reset();
    try std.testing.expect(!controls.banned(address));
}
