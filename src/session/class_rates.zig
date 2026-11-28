const std = @import("std");
const Io = std.Io;
const peer_classes = @import("peer_classes.zig");
const wire = @import("../peer/message.zig");

pub const Direction = enum(u1) { download, upload };

const Bucket = struct {
    limit_bytes_s: i32 = -1,
    credit_milli_bytes: u64 = 0,
    last_ms: ?i64 = null,

    fn capacity_milli_bytes(limit_bytes_s: i32) u64 {
        if (limit_bytes_s <= 0) return 0;
        return @max(@as(u64, @intCast(limit_bytes_s)), wire.block_bytes_max) * 1000;
    }

    fn advance(self: *Bucket, limit_bytes_s: i32, now_ms: i64) !void {
        if (now_ms < 0) return error.InvalidDeadline;
        if (limit_bytes_s != self.limit_bytes_s) {
            const was_unlimited = self.limit_bytes_s <= 0;
            self.limit_bytes_s = limit_bytes_s;
            self.credit_milli_bytes = if (was_unlimited)
                capacity_milli_bytes(limit_bytes_s)
            else
                @min(self.credit_milli_bytes, capacity_milli_bytes(limit_bytes_s));
            self.last_ms = now_ms;
            return;
        }
        if (self.last_ms) |last_ms| {
            if (now_ms < last_ms) return error.ClockWentBackwards;
            if (limit_bytes_s > 0) {
                const elapsed_ms: u64 = @intCast(now_ms - last_ms);
                const rate: u64 = @intCast(limit_bytes_s);
                self.credit_milli_bytes = @min(
                    capacity_milli_bytes(limit_bytes_s),
                    self.credit_milli_bytes +| (rate *| elapsed_ms),
                );
            }
        }
        self.last_ms = now_ms;
    }

    fn allows(self: Bucket, length_bytes: u32) bool {
        if (self.limit_bytes_s < 0) return true;
        if (self.limit_bytes_s == 0) return false;
        return self.credit_milli_bytes >= @as(u64, length_bytes) * 1000;
    }

    fn charge(self: *Bucket, length_bytes: u32) void {
        if (self.limit_bytes_s > 0) self.credit_milli_bytes -= @as(u64, length_bytes) * 1000;
    }

    fn refund(self: *Bucket, length_bytes: u32) void {
        if (self.limit_bytes_s <= 0) return;
        self.credit_milli_bytes = @min(
            capacity_milli_bytes(self.limit_bytes_s),
            self.credit_milli_bytes +| @as(u64, length_bytes) * 1000,
        );
    }
};

pub const Reservation = struct {
    mask: peer_classes.Mask,
    direction: Direction,
    length_bytes: u32,
};

pub const Limiter = struct {
    mutex: Io.Mutex = .init,
    registry: *peer_classes.Registry,
    buckets: [peer_classes.classes_count][2]Bucket = @splat(@splat(.{})),

    pub fn init(registry: *peer_classes.Registry) Limiter {
        return .{ .registry = registry };
    }

    pub fn resolve(
        self: *Limiter,
        io: Io,
        address: Io.net.IpAddress,
        transport: peer_classes.Transport,
    ) peer_classes.Effective {
        return self.registry.resolve(io, address, transport);
    }

    pub fn reserve(self: *Limiter, io: Io, reservation: Reservation) !bool {
        const limits_bytes_s = self.limits(io, reservation.direction);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const now_ms = Io.Clock.awake.now(io).toMilliseconds();
        return self.reserve_at(reservation, limits_bytes_s, now_ms);
    }

    pub fn refund(self: *Limiter, io: Io, reservation: Reservation) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (0..peer_classes.classes_count) |index| {
            if (!reservation.mask.has(@fromBackingInt(@intCast(index)))) continue;
            self.buckets[index][@backingInt(reservation.direction)].refund(
                reservation.length_bytes,
            );
        }
    }

    fn limits(self: *Limiter, io: Io, direction: Direction) [peer_classes.classes_count]i32 {
        var result: [peer_classes.classes_count]i32 = undefined;
        for (&result, 0..) |*limit, index| {
            const info = self.registry.get(io, @fromBackingInt(@intCast(index)));
            limit.* = switch (direction) {
                .download => info.download_limit_bytes_s,
                .upload => info.upload_limit_bytes_s,
            };
        }
        return result;
    }

    fn reserve_at(
        self: *Limiter,
        reservation: Reservation,
        limits_bytes_s: [peer_classes.classes_count]i32,
        now_ms: i64,
    ) !bool {
        if (reservation.length_bytes == 0 or reservation.length_bytes > wire.block_bytes_max)
            return error.InvalidRateRequest;
        const direction = @backingInt(reservation.direction);
        var next = self.buckets;
        var allowed = true;
        for (0..peer_classes.classes_count) |index| {
            if (!reservation.mask.has(@fromBackingInt(@intCast(index)))) continue;
            const bucket = &next[index][direction];
            try bucket.advance(limits_bytes_s[index], now_ms);
            allowed = allowed and bucket.allows(reservation.length_bytes);
        }
        if (allowed) for (0..peer_classes.classes_count) |index| {
            if (!reservation.mask.has(@fromBackingInt(@intCast(index)))) continue;
            next[index][direction].charge(reservation.length_bytes);
        };
        self.buckets = next;
        return allowed;
    }
};

pub const Scope = struct {
    limiter: *Limiter,
    mask: peer_classes.Mask,
};

fn test_mask(address: Io.net.IpAddress, transport: peer_classes.Transport) peer_classes.Mask {
    return peer_classes.classify(address, transport);
}

test "class rates: tcp class limit charges every connection of the class and refills" {
    var registry: peer_classes.Registry = .{};
    var limiter = Limiter.init(&registry);
    var limits: [peer_classes.classes_count]i32 = @splat(-1);
    limits[@backingInt(peer_classes.Class.tcp)] = 16384;
    const remote: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 8, 8, 8, 8 }, .port = 1 } };
    const tcp_mask = test_mask(remote, .tcp);
    const utp_mask = test_mask(remote, .utp);
    const block: Reservation = .{
        .mask = tcp_mask,
        .direction = .download,
        .length_bytes = wire.block_bytes_max,
    };
    try std.testing.expect(try limiter.reserve_at(block, limits, 0));
    try std.testing.expect(!try limiter.reserve_at(block, limits, 0));
    var other = block;
    other.mask = utp_mask;
    try std.testing.expect(try limiter.reserve_at(other, limits, 0));
    try std.testing.expect(!try limiter.reserve_at(block, limits, 999));
    try std.testing.expect(try limiter.reserve_at(block, limits, 1000));
}

test "class rates: zero blocks local class and invalid requests fail without charging" {
    var registry: peer_classes.Registry = .{};
    var limiter = Limiter.init(&registry);
    var limits: [peer_classes.classes_count]i32 = @splat(-1);
    limits[@backingInt(peer_classes.Class.local)] = 0;
    const local: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 1 } };
    const reservation: Reservation = .{
        .mask = test_mask(local, .tcp),
        .direction = .upload,
        .length_bytes = 1,
    };
    try std.testing.expect(!try limiter.reserve_at(reservation, limits, 0));
    var empty = reservation;
    empty.length_bytes = 0;
    try std.testing.expectError(error.InvalidRateRequest, limiter.reserve_at(empty, limits, 0));
    try std.testing.expectError(error.ClockWentBackwards, blk: {
        _ = try limiter.reserve_at(reservation, limits, 10);
        break :blk limiter.reserve_at(reservation, limits, 5);
    });
}
