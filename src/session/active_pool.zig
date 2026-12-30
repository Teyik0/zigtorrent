const std = @import("std");
const builtin = @import("builtin");
const auto_seed = @import("auto_seed.zig");
const seed_host = @import("seed_host.zig");
const seed_handoff = @import("seed_handoff.zig");
const seed_peers = @import("seed_peers.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const download_peers = @import("download_peers.zig");

pub const active_default_max = 16;
pub const free_owner: u32 = 0;
pub const kept_max = 2 * seed_handoff.peers_max + 1;

pub const Options = struct {
    count: u32,
    seed_peers_max: u8,
    download_peers_max: u8 = 0,
    checks: u32 = 0,

    fn arena_required(self: Options) bool {
        return self.seed_peers_max > seed_peers.peers_inline_max;
    }
};

pub const Purpose = enum { transfer, check };

pub const Kept = struct {
    ranges: [kept_max]Range = undefined,
    count: usize = 0,

    const Range = struct { first: usize, last: usize };

    pub fn add(self: *Kept, bytes: []const u8) void {
        std.debug.assert(self.count < kept_max);
        const first = @intFromPtr(bytes.ptr);
        var index = self.count;
        while (index > 0 and self.ranges[index - 1].first > first) : (index -= 1)
            self.ranges[index] = self.ranges[index - 1];
        self.ranges[index] = .{ .first = first, .last = first + bytes.len };
        self.count += 1;
    }

    pub fn discard_outside(self: *const Kept, bytes: []u8) void {
        self.empty_outside(.{ .bytes = bytes });
    }

    pub fn empty_outside(self: *const Kept, region: lazy_memory.Region) void {
        const bytes = region.bytes;
        const base = @intFromPtr(bytes.ptr);
        const end = base + bytes.len;
        var cursor = base;
        for (self.ranges[0..self.count]) |range| {
            const first = std.math.clamp(range.first, cursor, end);
            region.empty(bytes[cursor - base .. first - base]);
            cursor = std.math.clamp(range.last, cursor, end);
        }
        region.empty(bytes[cursor - base ..]);
    }
};

fn discard_around(bytes: []u8, kept: []const u8) void {
    const first = @intFromPtr(bytes.ptr);
    const last = first + bytes.len;
    const kept_first = std.math.clamp(@intFromPtr(kept.ptr), first, last);
    const kept_last = std.math.clamp(@intFromPtr(kept.ptr) + kept.len, first, last);
    if (kept.len == 0 or kept_first == kept_last) return lazy_memory.discard(bytes);
    lazy_memory.discard(bytes[0 .. kept_first - first]);
    lazy_memory.discard(bytes[kept_last - first ..]);
}

pub var refusing_tested: std.atomic.Value(bool) = .init(false);
const entry_page_alignment = 16 * 1024;
const entry_head_alignment = 128;

pub fn Pool(comptime Work: type) type {
    return struct {
        const Self = @This();

        pub const Head = struct {
            seed_arena: ?seed_peers.Arena align(entry_head_alignment),
            download_arena: ?download_peers.Arena align(entry_head_alignment),
            idle_ticks: u8 align(entry_head_alignment) = 0,
            host: seed_host.Host = .{},
        };

        pub const Entry = struct {
            head: Head align(entry_page_alignment),
            work: Work align(entry_page_alignment),
            auto_seed: auto_seed.Workspace,

            pub fn discard_download(self: *Entry, kept: *const Kept) void {
                kept.discard_outside(std.mem.asBytes(&self.work));
                if (self.head.download_arena) |arena| kept.empty_outside(arena.region());
            }

            pub fn discard_except(self: *Entry, kept: []const u8) void {
                discard_around(std.mem.asBytes(&self.work), kept);
                discard_around(std.mem.asBytes(&self.auto_seed), kept);
                if (self.head.seed_arena) |arena| arena.region().empty(arena.bytes);
                if (self.head.download_arena) |arena| arena.region().empty(arena.bytes);
            }
        };

        pub const Lease = struct {
            seed_arena: ?seed_peers.Arena = null,
            download_arena: ?download_peers.Arena = null,
            owner: u32 = free_owner,
            purpose: Purpose = .transfer,
        };

        entries: []Entry = &.{},
        leases: []Lease = &.{},
        entries_ready: u32 = 0,
        reserved: bool = false,
        transfers_max: u32 = 0,
        used: u32 = 0,
        used_max: u32 = 0,
        checks_used: u32 = 0,

        pub fn init(allocator: std.mem.Allocator, options: Options) !Self {
            if (options.count == 0) return error.InvalidEngineRequest;
            var result: Self = .{ .reserved = lazy_memory.zeroed(allocator) };
            errdefer result.deinit(allocator);
            const total = options.count + options.checks;
            result.transfers_max = options.count;
            result.leases = try lazy_memory.alloc(allocator, Lease, total);
            for (result.leases) |*lease| lease.* = .{};
            result.entries = try lazy_memory.reserve(allocator, Entry, total);
            if (options.download_peers_max != 0) for (result.leases) |*lease| {
                lease.download_arena = try download_peers.Arena.init(
                    allocator,
                    options.download_peers_max,
                );
            };
            if (!options.arena_required()) return result;
            for (result.leases) |*lease| {
                lease.seed_arena = try seed_peers.Arena.init(allocator, options.seed_peers_max);
            }
            return result;
        }

        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            for (self.leases) |*lease| {
                if (lease.seed_arena) |*arena| arena.deinit(allocator);
                if (lease.download_arena) |*arena| arena.deinit(allocator);
            }
            lazy_memory.free(allocator, self.leases);
            lazy_memory.free(allocator, self.entries);
            self.* = .{};
        }

        pub fn acquire(self: *Self, owner: u32) ?*Entry {
            if (self.used == self.transfers_max) return null;
            const entry = self.lend(owner, .transfer) orelse return null;
            self.count_transfer();
            return entry;
        }

        pub fn acquire_check(self: *Self, owner: u32) ?*Entry {
            if (self.checks_used == self.entries.len - self.transfers_max) return null;
            const entry = self.lend(owner, .check) orelse return null;
            self.checks_used += 1;
            return entry;
        }

        pub fn keep_as_transfer(self: *Self, entry: *Entry) bool {
            const lease = &self.leases[self.index_of(entry)];
            std.debug.assert(lease.owner != free_owner);
            if (lease.purpose == .transfer) return true;
            if (self.used == self.transfers_max) return false;
            lease.purpose = .transfer;
            self.checks_used -= 1;
            self.count_transfer();
            return true;
        }

        fn count_transfer(self: *Self) void {
            std.debug.assert(self.used < self.transfers_max);
            self.used += 1;
            self.used_max = @max(self.used_max, self.used);
        }

        fn lend(self: *Self, owner: u32, purpose: Purpose) ?*Entry {
            std.debug.assert(owner != free_owner);
            const index = self.free_index() orelse return null;
            const lease = &self.leases[index];
            lease.owner = owner;
            lease.purpose = purpose;
            const entry = &self.entries[index];
            entry.head.seed_arena = lease.seed_arena;
            entry.head.download_arena = lease.download_arena;
            entry.head.idle_ticks = 0;
            entry.head.host.reset(null);
            return entry;
        }

        fn free_index(self: *Self) ?usize {
            for (self.leases[0..self.entries_ready], 0..) |lease, index| {
                if (lease.owner == free_owner) return self.committed(index);
            }
            if (self.entries_ready == self.entries.len) return null;
            const index = self.committed(self.entries_ready) orelse return null;
            self.entries_ready += 1;
            return index;
        }

        fn committed(self: *Self, index: usize) ?usize {
            if (comptime builtin.is_test) if (refusing_tested.load(.monotonic)) return null;
            self.commit(index) catch return null;
            return index;
        }

        fn commit(self: *Self, index: usize) !void {
            const entry = std.mem.asBytes(&self.entries[index]);
            const lease = &self.leases[index];
            try lazy_memory.commit(entry);
            errdefer self.give_back(entry);
            if (lease.seed_arena) |arena| try arena.region().commit_base();
            errdefer if (lease.seed_arena) |arena| self.give_back(arena.bytes);
            if (lease.download_arena) |arena| try arena.region().commit_base();
        }

        fn give_back(self: *const Self, bytes: []u8) void {
            if (self.reserved) lazy_memory.decommit(bytes) else lazy_memory.discard(bytes);
        }

        fn index_of(self: *const Self, entry: *const Entry) usize {
            const offset = @intFromPtr(entry) - @intFromPtr(self.entries.ptr);
            std.debug.assert(offset % @sizeOf(Entry) == 0);
            const index = offset / @sizeOf(Entry);
            std.debug.assert(index < self.entries_ready);
            return index;
        }

        pub fn release(self: *Self, entry: *Entry) void {
            const index = self.index_of(entry);
            const lease = &self.leases[index];
            std.debug.assert(lease.owner != free_owner);
            switch (lease.purpose) {
                .transfer => self.used -= 1,
                .check => self.checks_used -= 1,
            }
            lease.owner = free_owner;
            if (lease.seed_arena) |arena| self.give_back(arena.bytes);
            if (lease.download_arena) |arena| self.give_back(arena.bytes);
            self.give_back(std.mem.asBytes(entry));
        }

        pub fn available(self: *const Self) u32 {
            return self.transfers_max - self.used;
        }

        pub fn bytes_required(options: Options) usize {
            const arena = if (options.arena_required())
                seed_peers.Arena.bytes_required(options.seed_peers_max)
            else
                0;
            const download = if (options.download_peers_max != 0)
                download_peers.Arena.bytes_required(options.download_peers_max)
            else
                0;
            const total: usize = options.count + options.checks;
            return total * (@sizeOf(Entry) + arena + download);
        }
    };
}

test "active pool: entries are lent once and returned without leaks" {
    const allocator = std.testing.allocator;
    const Small = Pool(struct { value: u8 });
    var pool = try Small.init(allocator, .{ .count = 2, .seed_peers_max = 8 });
    defer pool.deinit(allocator);
    const first = pool.acquire(1).?;
    const second = pool.acquire(2).?;
    try std.testing.expect(first != second);
    try std.testing.expect(pool.acquire(3) == null);
    try std.testing.expectEqual(@as(u8, 8), first.head.seed_arena.?.peers_count);
    try std.testing.expectEqual(@as(u32, 2), pool.entries_ready);
    pool.release(first);
    try std.testing.expectEqual(@as(u32, 1), pool.available());
    try std.testing.expect(pool.acquire(4) == first);
    try std.testing.expectEqual(@as(u32, 2), pool.used_max);
    try std.testing.expectError(error.InvalidEngineRequest, Small.init(allocator, .{
        .count = 0,
        .seed_peers_max = 2,
    }));
}

test "active pool: the check entry stays free while every transfer entry is lent" {
    const allocator = std.testing.allocator;
    const Small = Pool(struct { value: u8 });
    var pool = try Small.init(allocator, .{ .count = 1, .checks = 1, .seed_peers_max = 2 });
    defer pool.deinit(allocator);
    const transfer = pool.acquire(1).?;
    try std.testing.expect(pool.acquire(2) == null);
    const check = pool.acquire_check(3).?;
    try std.testing.expect(check != transfer);
    try std.testing.expect(pool.acquire_check(4) == null);
    try std.testing.expect(pool.keep_as_transfer(transfer));
    try std.testing.expect(!pool.keep_as_transfer(check));
    try std.testing.expectEqual(@as(u32, 1), pool.used);
    pool.release(transfer);
    try std.testing.expect(pool.keep_as_transfer(check));
    try std.testing.expectEqual(@as(u32, 0), pool.checks_used);
    try std.testing.expect(pool.acquire(5) == null);
    const next = pool.acquire_check(6).?;
    pool.release(next);
    pool.release(check);
    try std.testing.expectEqual(@as(u32, 0), pool.used + pool.checks_used);
    try std.testing.expectEqual(@as(u32, 1), pool.used_max);
}

test "active pool: discarding a download keeps only the ranges still in use" {
    const allocator = std.testing.allocator;
    const Large = Pool(struct { bytes: [1 << 20]u8 });
    var pool = try Large.init(allocator, .{
        .count = 1,
        .seed_peers_max = 2,
        .download_peers_max = 4,
    });
    defer pool.deinit(allocator);
    const entry = pool.acquire(1).?;
    const arena = entry.head.download_arena.?.bytes;
    @memset(&entry.work.bytes, 7);
    @memset(arena, 7);
    var kept: Kept = .{};
    kept.add(arena[300_000..300_100]);
    kept.add(entry.work.bytes[70_000..90_000]);
    kept.add(arena[0..10]);
    entry.discard_download(&kept);
    for (entry.work.bytes, 0..) |byte, index| {
        const expected: u8 = if (index >= 70_000 and index < 90_000) 7 else 0;
        if (byte != expected) return error.TestUnexpectedResult;
    }
    for (arena, 0..) |byte, index| {
        const used = index < 10 or (index >= 300_000 and index < 300_100);
        if (byte != @as(u8, if (used) 7 else 0)) return error.TestUnexpectedResult;
    }
}

test "active pool: emptying a download arena forgets its committed blocks" {
    const allocator = std.heap.page_allocator;
    const Small = Pool(struct { value: u8 });
    var pool = try Small.init(allocator, .{
        .count = 1,
        .seed_peers_max = 2,
        .download_peers_max = 4,
    });
    defer pool.deinit(allocator);
    const Path = enum { discard_download, discard_except, release };
    var entry = pool.acquire(1).?;
    for (std.enums.values(Path)) |path| {
        const committed_blocks = committed_blocks_of(entry);
        try std.testing.expectEqual(@as(u32, 0), committed_blocks.*);
        committed_blocks.* = 7;
        switch (path) {
            .discard_download => entry.discard_download(&.{}),
            .discard_except => entry.discard_except(&.{}),
            .release => {
                pool.release(entry);
                entry = pool.acquire(2).?;
            },
        }
        try std.testing.expectEqual(@as(u32, 0), committed_blocks_of(entry).*);
    }
    pool.release(entry);
}

fn committed_blocks_of(entry: anytype) *u32 {
    return entry.head.download_arena.?.piece_memory(&.{}).reserved.?.committed_blocks;
}

test "active pool: every entry owns a download peer arena sized at startup" {
    const allocator = std.testing.allocator;
    const Small = Pool(struct { value: u8 });
    var pool = try Small.init(allocator, .{
        .count = 2,
        .seed_peers_max = 2,
        .download_peers_max = 40,
    });
    defer pool.deinit(allocator);
    const first = pool.acquire(1).?;
    const second = pool.acquire(2).?;
    try std.testing.expectEqual(@as(u8, 40), first.head.download_arena.?.peers_count);
    const first_bytes = first.head.download_arena.?.bytes;
    try std.testing.expect(first_bytes.ptr != second.head.download_arena.?.bytes.ptr);
    const required = Small.bytes_required(.{
        .count = 2,
        .seed_peers_max = 2,
        .download_peers_max = 40,
    });
    try std.testing.expect(required >= 2 * download_peers.Arena.bytes_required(40));
}

test "active pool: the entry head starts a page and keeps its small fields before the host" {
    const Small = Pool(struct { value: u8 });
    const Head = Small.Head;
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Small.Entry, "head") % entry_page_alignment);
    try std.testing.expect(@offsetOf(Head, "seed_arena") < @offsetOf(Head, "host"));
    try std.testing.expect(@offsetOf(Head, "download_arena") < @offsetOf(Head, "host"));
    try std.testing.expect(@offsetOf(Head, "idle_ticks") < @offsetOf(Head, "host"));
    try std.testing.expect(@offsetOf(Head, "host") <= 4 * entry_head_alignment);
}

test "active pool: peer arenas are writable from the first claim of their entry" {
    const allocator = std.heap.page_allocator;
    const Small = Pool(struct { value: u8 });
    var pool = try Small.init(allocator, .{
        .count = 3,
        .seed_peers_max = seed_peers.peers_inline_max + 1,
        .download_peers_max = 4,
    });
    defer pool.deinit(allocator);
    try std.testing.expectEqual(@as(u32, 0), pool.entries_ready);
    const entry = pool.acquire(1).?;
    try std.testing.expectEqual(@as(u32, 1), pool.entries_ready);
    try lazy_memory.commit(entry.head.seed_arena.?.bytes);
    @memset(entry.head.seed_arena.?.bytes, 0xa5);
    try lazy_memory.commit(entry.head.download_arena.?.bytes);
    @memset(entry.head.download_arena.?.bytes, 0x5a);
    pool.release(entry);
    const again = pool.acquire(2).?;
    try std.testing.expect(again == entry);
    try std.testing.expectEqual(@as(u8, 0), again.head.seed_arena.?.bytes[0]);
    pool.release(again);
}

test "active pool: a released entry is lent again with only zeroes" {
    const allocator = std.heap.page_allocator;
    const Large = Pool(struct { bytes: [4 << 20]u8 });
    var pool = try Large.init(allocator, .{
        .count = 1,
        .checks = 1,
        .seed_peers_max = seed_peers.peers_inline_max + 1,
        .download_peers_max = 4,
    });
    defer pool.deinit(allocator);
    for ([_]bool{ true, false, true, true, false }) |check| {
        const entry = (if (check) pool.acquire_check(1) else pool.acquire(1)).?;
        try std.testing.expectEqual(&pool.entries[0], entry);
        try lazy_memory.commit(entry.head.seed_arena.?.bytes);
        try lazy_memory.commit(entry.head.download_arena.?.bytes);
        const regions = [_][]u8{
            &entry.work.bytes,
            entry.head.seed_arena.?.bytes,
            entry.head.download_arena.?.bytes,
        };
        for (regions) |region| {
            for (region) |byte| if (byte != 0) return error.TestUnexpectedResult;
            @memset(region, 0xa5);
        }
        pool.release(entry);
    }
}
