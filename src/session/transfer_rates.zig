const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const wire = @import("../peer/message.zig");
const class_rates = @import("class_rates.zig");

pub const scopes_inline_max = 64;
pub const scopes_capacity_max = 4097;
pub const ScopeIndex = u16;
pub const global_scope = 0;
pub const Direction = enum(u1) { download, upload };
pub const Limits = struct {
    download_limit_bytes_s: i32 = -1,
    upload_limit_bytes_s: i32 = -1,
};
pub const Request = struct {
    scope_index: ScopeIndex,
    direction: Direction,
    length_bytes: u32,
};
pub const Decision = struct { allowed: bool, retry_ms: ?i64 };

pub const Scope = struct { controller: *Controller, index: ScopeIndex };

pub const Gate = struct {
    direction: Direction = .download,
    scope: ?Scope = null,
    class: ?class_rates.Scope = null,
    io: Io = undefined,
    waiting: bool = false,

    pub fn limited(self: Gate) bool {
        return self.scope != null or self.class != null;
    }

    pub fn admit(self: *Gate, length_bytes: u32) !bool {
        const reservation: ?class_rates.Reservation = if (self.class) |class| .{
            .mask = class.mask,
            .direction = if (self.direction == .download) .download else .upload,
            .length_bytes = length_bytes,
        } else null;
        if (self.class) |class| {
            if (!try class.limiter.reserve(self.io, reservation.?)) {
                self.waiting = true;
                return false;
            }
        }
        errdefer if (self.class) |class| class.limiter.refund(self.io, reservation.?);
        const scope = self.scope orelse {
            if (self.class != null) self.waiting = false;
            return true;
        };
        const decision = try scope.controller.reserve(self.io, .{
            .scope_index = scope.index,
            .direction = self.direction,
            .length_bytes = length_bytes,
        });
        self.waiting = !decision.allowed;
        if (!decision.allowed) if (self.class) |class| class.limiter.refund(self.io, reservation.?);
        return decision.allowed;
    }

    pub fn idle(self: Gate, pending: anytype) bool {
        if (!self.waiting) return false;
        for (pending) |slot| if (slot != null) return false;
        return true;
    }
};

pub const Bucket = struct {
    limit_bytes_s: i32 = -1,
    credit_milli_bytes: u64 = 0,
    last_ms: ?i64 = null,

    fn advance(self: *Bucket, now_ms: i64) !void {
        if (now_ms < 0) return error.InvalidDeadline;
        if (self.last_ms) |last_ms| {
            if (now_ms < last_ms) return error.ClockWentBackwards;
            if (self.limit_bytes_s > 0) {
                const elapsed_ms: u64 = @intCast(now_ms - last_ms);
                const rate: u64 = @intCast(self.limit_bytes_s);
                self.credit_milli_bytes = @min(
                    self.capacity_milli_bytes(),
                    self.credit_milli_bytes +| (rate *| elapsed_ms),
                );
            }
        }
        self.last_ms = now_ms;
    }

    fn configure(self: *Bucket, limit_bytes_s: i32, now_ms: i64) !void {
        try self.advance(now_ms);
        const previous = self.limit_bytes_s;
        self.limit_bytes_s = limit_bytes_s;
        self.credit_milli_bytes = if (previous <= 0 and limit_bytes_s > 0)
            self.capacity_milli_bytes()
        else
            @min(self.credit_milli_bytes, self.capacity_milli_bytes());
    }

    fn capacity_milli_bytes(self: Bucket) u64 {
        if (self.limit_bytes_s <= 0) return 0;
        return @max(@as(u64, @intCast(self.limit_bytes_s)), wire.block_bytes_max) * 1000;
    }

    fn decision(self: Bucket, request: Request, now_ms: i64) !Decision {
        if (self.limit_bytes_s < 0) return .{ .allowed = true, .retry_ms = now_ms };
        if (self.limit_bytes_s == 0) return .{ .allowed = false, .retry_ms = null };
        const needed = @as(u64, request.length_bytes) * 1000;
        if (self.credit_milli_bytes >= needed)
            return .{ .allowed = true, .retry_ms = now_ms };
        const missing = needed - self.credit_milli_bytes;
        const rate: u64 = @intCast(self.limit_bytes_s);
        const delay_ms = (missing + rate - 1) / rate;
        return .{
            .allowed = false,
            .retry_ms = std.math.add(i64, now_ms, @intCast(delay_ms)) catch
                return error.TimerOverflow,
        };
    }

    fn charge(self: *Bucket, length_bytes: u32) void {
        if (self.limit_bytes_s > 0) self.credit_milli_bytes -= @as(u64, length_bytes) * 1000;
    }
};

pub const Controller = struct {
    mutex: Io.Mutex = .init,
    buckets_inline: [scopes_inline_max][2]Bucket = @splat(@splat(.{})),
    buckets_attached: [][2]Bucket = &.{},
    buckets_ready: usize = 0,

    pub fn attach(self: *Controller, storage: [][2]Bucket) void {
        std.debug.assert(storage.len == 0 or storage.len > global_scope);
        std.debug.assert(storage.len <= scopes_capacity_max);
        self.buckets_attached = storage;
        self.buckets_ready = 0;
    }

    pub fn scopes_count(self: *const Controller) usize {
        if (self.buckets_attached.len != 0) return self.buckets_attached.len;
        return scopes_inline_max;
    }

    fn pair(self: *Controller, scope_index: ScopeIndex) *[2]Bucket {
        if (self.buckets_attached.len == 0) return &self.buckets_inline[scope_index];
        while (self.buckets_ready <= scope_index) : (self.buckets_ready += 1) {
            self.buckets_attached[self.buckets_ready] = @splat(.{});
        }
        return &self.buckets_attached[scope_index];
    }

    pub fn reset_scope(self: *Controller, io: Io, scope_index: ScopeIndex) !void {
        if (scope_index == global_scope or scope_index >= self.scopes_count())
            return error.InvalidRateScope;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        self.pair(scope_index).* = @splat(.{});
    }

    pub fn configure(
        self: *Controller,
        io: Io,
        scope_index: ScopeIndex,
        limits: Limits,
    ) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        return self.configure_at(scope_index, limits, Io.Clock.awake.now(io).toMilliseconds());
    }

    fn configure_at(
        self: *Controller,
        scope_index: ScopeIndex,
        limits: Limits,
        now_ms: i64,
    ) !void {
        if (scope_index >= self.scopes_count()) return error.InvalidRateScope;
        if (limits.download_limit_bytes_s < -1 or limits.upload_limit_bytes_s < -1)
            return error.InvalidRateLimit;
        var next = self.pair(scope_index).*;
        try next[0].configure(limits.download_limit_bytes_s, now_ms);
        try next[1].configure(limits.upload_limit_bytes_s, now_ms);
        self.pair(scope_index).* = next;
    }

    pub fn get_limits(self: *Controller, io: Io, scope_index: ScopeIndex) !Limits {
        if (scope_index >= self.scopes_count()) return error.InvalidRateScope;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const limits = self.pair(scope_index).*;
        return .{
            .download_limit_bytes_s = limits[0].limit_bytes_s,
            .upload_limit_bytes_s = limits[1].limit_bytes_s,
        };
    }

    pub fn reserve(self: *Controller, io: Io, request: Request) !Decision {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        return self.reserve_at(request, Io.Clock.awake.now(io).toMilliseconds());
    }

    fn reserve_at(self: *Controller, request: Request, now_ms: i64) !Decision {
        if (request.scope_index == global_scope or request.scope_index >= self.scopes_count())
            return error.InvalidRateScope;
        if (request.length_bytes == 0 or request.length_bytes > wire.block_bytes_max)
            return error.InvalidRateRequest;
        const direction = @backingInt(request.direction);
        var global = self.pair(global_scope)[direction];
        var local = self.pair(request.scope_index)[direction];
        try global.advance(now_ms);
        try local.advance(now_ms);
        const global_decision = try global.decision(request, now_ms);
        const local_decision = try local.decision(request, now_ms);
        const allowed = global_decision.allowed and local_decision.allowed;
        if (allowed) {
            global.charge(request.length_bytes);
            local.charge(request.length_bytes);
        }
        self.pair(global_scope)[direction] = global;
        self.pair(request.scope_index)[direction] = local;
        return .{
            .allowed = allowed,
            .retry_ms = if (global_decision.retry_ms) |global_ms|
                if (local_decision.retry_ms) |local_ms| @max(global_ms, local_ms) else null
            else
                null,
        };
    }
};

const TimedRequest = struct { request: Request, now_ms: i64 };

fn download(scope_index: ScopeIndex, length_bytes: u32, now_ms: i64) TimedRequest {
    return .{
        .request = .{
            .scope_index = scope_index,
            .direction = .download,
            .length_bytes = length_bytes,
        },
        .now_ms = now_ms,
    };
}

fn take(controller: *Controller, request: TimedRequest) !Decision {
    return controller.reserve_at(request.request, request.now_ms);
}

test "transfer rates: global and torrent zero independently block without charging" {
    var controller: Controller = .{};
    try controller.configure_at(0, .{ .download_limit_bytes_s = 1024 }, 0);
    try controller.configure_at(1, .{ .download_limit_bytes_s = 0 }, 0);
    const credit = controller.buckets_inline[0][0].credit_milli_bytes;
    const blocked = try take(&controller, download(1, wire.block_bytes_max, 0));
    try std.testing.expect(!blocked.allowed and blocked.retry_ms == null);
    try std.testing.expectEqual(credit, controller.buckets_inline[0][0].credit_milli_bytes);
    try controller.configure_at(1, .{}, 0);
    try std.testing.expect((try take(&controller, download(1, wire.block_bytes_max, 0))).allowed);
    try controller.configure_at(0, .{ .download_limit_bytes_s = 0 }, 0);
    try std.testing.expect(!(try take(&controller, download(2, 1, 0))).allowed);
    var upload = download(2, 1, 0);
    upload.request.direction = .upload;
    try std.testing.expect((try take(&controller, upload)).allowed);
}

test "transfer rates: a failed scope reservation refunds the class reservation" {
    const io = testing_io;
    const peer_classes = @import("peer_classes.zig");
    var registry: peer_classes.Registry = .{};
    _ = try registry.set(io, .tcp, .{ .download_limit_bytes_s = wire.block_bytes_max });
    var limiter = class_rates.Limiter.init(&registry);
    var controller: Controller = .{};
    const remote: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 8, 8, 8, 8 }, .port = 1 } };
    var gate: Gate = .{
        .scope = .{ .controller = &controller, .index = scopes_inline_max },
        .class = .{ .limiter = &limiter, .mask = peer_classes.classify(remote, .tcp) },
        .io = io,
    };
    try std.testing.expectError(error.InvalidRateScope, gate.admit(wire.block_bytes_max));
    gate.scope = null;
    try std.testing.expect(try gate.admit(wire.block_bytes_max));
}

test "transfer rates: exact refill and shared quota survive repeated configuration" {
    var controller: Controller = .{};
    try controller.configure_at(0, .{ .download_limit_bytes_s = 1024 }, 0);
    const block = wire.block_bytes_max;
    try std.testing.expect((try take(&controller, download(1, block, 0))).allowed);
    try controller.configure_at(0, .{ .download_limit_bytes_s = 1024 }, 0);
    const denied = try take(&controller, download(2, block, 0));
    try std.testing.expect(!denied.allowed);
    try std.testing.expectEqual(@as(?i64, 16000), denied.retry_ms);
    try std.testing.expect(!(try take(&controller, download(1, block, 15999))).allowed);
    try std.testing.expect((try take(&controller, download(2, block, 16000))).allowed);
    try std.testing.expect(!(try take(&controller, download(1, block, 16000))).allowed);
    try controller.configure_at(0, .{}, 16000);
    try std.testing.expect((try take(&controller, download(1, block, 16000))).allowed);
}

test "transfer rates: local denial preserves global credit and retries the slower scope" {
    var controller: Controller = .{};
    try controller.configure_at(0, .{ .download_limit_bytes_s = 32768 }, 100);
    try controller.configure_at(1, .{ .download_limit_bytes_s = 1024 }, 100);
    try std.testing.expect((try take(&controller, download(1, wire.block_bytes_max, 100))).allowed);
    const credit = controller.buckets_inline[0][0].credit_milli_bytes;
    const decision = try take(&controller, download(1, wire.block_bytes_max, 100));
    try std.testing.expectEqual(@as(?i64, 16100), decision.retry_ms);
    try std.testing.expectEqual(credit, controller.buckets_inline[0][0].credit_milli_bytes);
    try std.testing.expect((try take(&controller, download(2, wire.block_bytes_max, 100))).allowed);
}

test "transfer rates: invalid configuration clocks scopes and overflow are transactional" {
    var controller: Controller = .{};
    const block = wire.block_bytes_max;
    const latest_ms = std.math.maxInt(i64);
    try controller.configure_at(0, .{ .download_limit_bytes_s = 1 }, 0);
    try std.testing.expect((try take(&controller, download(1, block, 0))).allowed);
    try std.testing.expect((try take(&controller, download(1, block, latest_ms))).allowed);
    const before = controller.buckets_inline;
    try std.testing.expectError(error.TimerOverflow, take(&controller, download(1, block, latest_ms)));
    try std.testing.expectError(
        error.InvalidRateLimit,
        controller.configure_at(0, .{ .upload_limit_bytes_s = -2 }, latest_ms),
    );
    try std.testing.expectError(error.ClockWentBackwards, take(&controller, download(1, 1, 0)));
    try std.testing.expectError(error.InvalidDeadline, controller.configure_at(2, .{}, -1));
    try std.testing.expectError(error.InvalidRateScope, take(&controller, download(0, 1, 0)));
    try std.testing.expectError(error.InvalidRateRequest, take(&controller, download(1, 0, 0)));
    try std.testing.expectEqualDeep(before, controller.buckets_inline);
}

test "transfer rates: fractional refill retains sub-byte credit across denied reservations" {
    var controller: Controller = .{};
    try controller.configure_at(0, .{ .download_limit_bytes_s = 3 }, 0);
    try std.testing.expect((try take(&controller, download(1, wire.block_bytes_max, 0))).allowed);
    try std.testing.expect(!(try take(&controller, download(1, 1, 333))).allowed);
    try std.testing.expect((try take(&controller, download(1, 1, 334))).allowed);
    const denied = try take(&controller, download(1, 1, 666));
    try std.testing.expect(!denied.allowed);
    try std.testing.expectEqual(@as(?i64, 667), denied.retry_ms);
    try std.testing.expect((try take(&controller, download(1, 1, 667))).allowed);
}

const Concurrent = struct {
    controller: *Controller,
    gate: *Io.Event,
    scope_index: u8,
    accepted_bytes: u32 = 0,
    failure: ?anyerror = null,

    fn run(self: *Concurrent, io: Io) void {
        self.work(io) catch |err| {
            self.failure = err;
        };
    }

    fn work(self: *Concurrent, io: Io) !void {
        try self.gate.wait(io);
        for (0..128) |_| {
            const decision = try self.controller.reserve(io, .{
                .scope_index = self.scope_index,
                .direction = .download,
                .length_bytes = 64,
            });
            if (decision.allowed) self.accepted_bytes += 64;
        }
    }
};

test "transfer rates: concurrent torrents cannot oversubscribe the shared global burst" {
    const io = testing_io;
    var controller: Controller = .{};
    try controller.configure(io, 0, .{ .download_limit_bytes_s = 1 });
    var gate: Io.Event = .unset;
    var workers: [4]Concurrent = undefined;
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (&workers, 0..) |*worker, index| {
        worker.* = .{
            .controller = &controller,
            .gate = &gate,
            .scope_index = @intCast(index + 1),
        };
        try group.concurrent(io, Concurrent.run, .{ worker, io });
    }
    gate.set(io);
    try group.await(io);
    var accepted_bytes: u32 = 0;
    for (workers) |worker| {
        try std.testing.expect(worker.failure == null);
        accepted_bytes += worker.accepted_bytes;
    }
    try std.testing.expectEqual(@as(u32, wire.block_bytes_max), accepted_bytes);
}
