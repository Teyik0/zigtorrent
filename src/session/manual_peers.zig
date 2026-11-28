const std = @import("std");
const Io = std.Io;

pub const peers_max = 16;
pub const reconnect_ms_min = 3000;
pub const failcount_max = 3;

pub const Redial = struct {
    failcount_max: u8 = failcount_max,
    counted: bool = true,
};

pub const Entry = struct {
    address: Io.net.IpAddress,
    failcount: u8,
    due_ms: i64,
};

pub const Book = struct {
    entries: [peers_max]Entry = undefined,
    count: u8 = 0,

    pub fn clear(self: *Book) void {
        self.count = 0;
    }

    pub fn remember(self: *Book, address: Io.net.IpAddress, now_ms: i64) bool {
        const due_ms = now_ms + reconnect_ms_min;
        for (self.entries[0..self.count]) |*entry| {
            if (!entry.address.eql(&address)) continue;
            entry.failcount = 0;
            entry.due_ms = due_ms;
            return true;
        }
        if (self.count == peers_max) return false;
        self.entries[self.count] = .{ .address = address, .failcount = 0, .due_ms = due_ms };
        self.count += 1;
        return true;
    }

    pub fn connected(self: *Book, now_ms: i64) void {
        for (self.entries[0..self.count]) |*entry| {
            entry.failcount = 0;
            entry.due_ms = now_ms + reconnect_ms_min;
        }
    }

    pub fn recovered(self: *Book, now_ms: i64) void {
        for (self.entries[0..self.count]) |*entry| {
            entry.failcount = 0;
            entry.due_ms = now_ms;
        }
    }

    pub fn take_due(
        self: *Book,
        now_ms: i64,
        output: []Io.net.IpAddress,
        redial: Redial,
    ) []Io.net.IpAddress {
        var count: usize = 0;
        for (self.entries[0..self.count]) |*entry| {
            if (count == output.len) break;
            if (entry.failcount >= redial.failcount_max or now_ms < entry.due_ms) continue;
            if (redial.counted) entry.failcount +|= 1;
            entry.due_ms = now_ms + reconnect_ms_min * (@as(i64, entry.failcount) + 1);
            output[count] = entry.address;
            count += 1;
        }
        return output[0..count];
    }
};

fn test_address(port: u16) Io.net.IpAddress {
    return .{ .ip4 = .loopback(port) };
}

test "manual peers: endpoints are kept once and bounded by capacity" {
    var book: Book = .{};
    try std.testing.expect(book.remember(test_address(1), 0));
    try std.testing.expect(book.remember(test_address(1), 0));
    try std.testing.expectEqual(@as(u8, 1), book.count);
    for (2..peers_max + 1) |port| {
        try std.testing.expect(book.remember(test_address(@intCast(port)), 0));
    }
    try std.testing.expectEqual(@as(u8, peers_max), book.count);
    try std.testing.expect(!book.remember(test_address(999), 0));
    book.clear();
    try std.testing.expectEqual(@as(u8, 0), book.count);
}

test "manual peers: redials back off and stop after the failure limit" {
    var book: Book = .{};
    _ = book.remember(test_address(7), 0);
    var output: [peers_max]Io.net.IpAddress = undefined;
    const early = book.take_due(reconnect_ms_min - 1, &output, .{});
    try std.testing.expectEqual(@as(usize, 0), early.len);
    var now_ms: i64 = reconnect_ms_min;
    var dials: usize = 0;
    while (now_ms < 100 * reconnect_ms_min) : (now_ms += 500) {
        dials += book.take_due(now_ms, &output, .{}).len;
    }
    try std.testing.expectEqual(@as(usize, failcount_max), dials);
    book.connected(now_ms);
    try std.testing.expectEqual(@as(usize, 0), book.take_due(now_ms, &output, .{}).len);
    const redialed = book.take_due(now_ms + reconnect_ms_min, &output, .{});
    try std.testing.expectEqual(@as(usize, 1), redialed.len);
    try std.testing.expectEqual(@as(u16, 7), redialed[0].getPort());
    try std.testing.expectEqual(@as(i64, now_ms + 3 * reconnect_ms_min), book.entries[0].due_ms);
}

test "manual peers: relayed outages do not count and recovery redials at once" {
    var book: Book = .{};
    _ = book.remember(test_address(9), 0);
    var output: [peers_max]Io.net.IpAddress = undefined;
    var now_ms: i64 = reconnect_ms_min;
    for (0..10) |_| {
        _ = book.take_due(now_ms, &output, .{ .failcount_max = 2, .counted = false });
        now_ms += 10 * reconnect_ms_min;
    }
    try std.testing.expectEqual(@as(u8, 0), book.entries[0].failcount);
    for (0..4) |_| {
        _ = book.take_due(now_ms, &output, .{ .failcount_max = 2 });
        now_ms += 10 * reconnect_ms_min;
    }
    try std.testing.expectEqual(@as(u8, 2), book.entries[0].failcount);
    try std.testing.expectEqual(@as(usize, 0), book.take_due(now_ms, &output, .{
        .failcount_max = 2,
    }).len);
    book.recovered(now_ms);
    const redialed = book.take_due(now_ms, &output, .{ .failcount_max = 2 });
    try std.testing.expectEqual(@as(usize, 1), redialed.len);
}
