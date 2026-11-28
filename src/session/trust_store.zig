const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const bytes_max = @import("../crypto/trust_bundle.zig").bytes_max;

pub const entries_max = 4;

pub const Store = struct {
    memory: []u8 = &.{},
    lengths: [entries_max]usize = @splat(0),
    users: [entries_max]u32 = @splat(0),

    pub fn init(allocator: std.mem.Allocator) !Store {
        return .{ .memory = try lazy_memory.alloc(allocator, u8, entries_max * bytes_max) };
    }

    pub fn deinit(self: *Store, allocator: std.mem.Allocator) void {
        lazy_memory.free(allocator, self.memory);
        self.* = .{};
    }

    pub fn acquire(self: *Store, bytes: []const u8) ?[]const u8 {
        if (self.memory.len == 0 or bytes.len == 0 or bytes.len > bytes_max) return null;
        const index = self.find(bytes) orelse self.vacant() orelse return null;
        const entry = self.region(index);
        if (self.users[index] == 0) {
            if (self.lengths[index] != bytes.len) lazy_memory.discard(entry);
            @memcpy(entry[0..bytes.len], bytes);
            self.lengths[index] = bytes.len;
        }
        self.users[index] += 1;
        return entry[0..bytes.len];
    }

    pub fn release(self: *Store, bytes: []const u8) void {
        if (bytes.len == 0 or self.memory.len == 0) return;
        const base = @intFromPtr(self.memory.ptr);
        const address = @intFromPtr(bytes.ptr);
        if (address < base or address >= base + self.memory.len) return;
        const index = (address - base) / bytes_max;
        std.debug.assert(self.users[index] != 0);
        self.users[index] -= 1;
        if (self.users[index] != 0) return;
        self.lengths[index] = 0;
        lazy_memory.discard(self.region(index));
    }

    fn region(self: *Store, index: usize) []u8 {
        return self.memory[index * bytes_max ..][0..bytes_max];
    }

    fn find(self: *Store, bytes: []const u8) ?usize {
        for (self.users, self.lengths, 0..) |users, length, index| {
            if (users == 0 or length != bytes.len) continue;
            if (std.mem.eql(u8, self.region(index)[0..length], bytes)) return index;
        }
        return null;
    }

    fn vacant(self: *const Store) ?usize {
        for (self.users, 0..) |users, index| if (users == 0) return index;
        return null;
    }
};

test "trust store: equal bundles share one copy and distinct bundles stay bounded" {
    const allocator = std.heap.page_allocator;
    var store = try Store.init(allocator);
    defer store.deinit(allocator);
    const first = store.acquire("alpha").?;
    const second = store.acquire("alpha").?;
    try std.testing.expectEqual(first.ptr, second.ptr);
    const others: [entries_max - 1][]const u8 = .{ "beta", "gamma", "delta" };
    var held: [entries_max - 1][]const u8 = undefined;
    for (others, &held) |bytes, *value| value.* = store.acquire(bytes).?;
    try std.testing.expect(store.acquire("epsilon") == null);
    try std.testing.expect(store.acquire("") == null);
    store.release(first);
    try std.testing.expectEqualStrings("alpha", second);
    store.release(second);
    try std.testing.expectEqualStrings("epsilon", store.acquire("epsilon").?);
    for (held) |value| store.release(value);
    store.release("foreign");
}
