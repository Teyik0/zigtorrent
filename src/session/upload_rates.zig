const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const wire = @import("../peer/message.zig");
const rates = @import("transfer_rates.zig");

pub const requests_max = 512;

pub const Queue = struct {
    requests: [requests_max]wire.Request = undefined,
    head: u16 = 0,
    count: u16 = 0,
    limit: u16 = requests_max,
    gate: rates.Gate = .{ .direction = .upload },

    pub fn init(io: Io, scope: ?rates.Scope) Queue {
        return .{ .gate = .{ .io = io, .scope = scope, .direction = .upload } };
    }

    pub fn bounded(io: Io, scope: ?rates.Scope, limit: u32) Queue {
        var queue = init(io, scope);
        queue.limit = @intCast(std.math.clamp(limit, 1, requests_max));
        return queue;
    }

    pub fn push(self: *Queue, layout: wire.Layout, request: wire.Request) !void {
        _ = try wire.validated_length(.{ .request = request }, layout);
        for (0..self.count) |offset| {
            if (same(self.requests[self.index(offset)], request)) return;
        }
        if (self.count >= @min(self.limit, requests_max)) return error.UploadRequestsFull;
        self.requests[self.index(self.count)] = request;
        self.count += 1;
    }

    pub fn cancel(self: *Queue, request: wire.Request) bool {
        for (0..self.count) |offset| {
            if (!same(self.requests[self.index(offset)], request)) continue;
            for (offset..self.count - 1) |next|
                self.requests[self.index(next)] = self.requests[self.index(next + 1)];
            self.count -= 1;
            if (self.count == 0) self.gate.waiting = false;
            return true;
        }
        return false;
    }

    pub fn cancel_piece(self: *Queue, piece_index: u32) void {
        var retained: u16 = 0;
        for (0..self.count) |offset| {
            const request = self.requests[self.index(offset)];
            if (request.piece_index == piece_index) continue;
            self.requests[self.index(retained)] = request;
            retained += 1;
        }
        self.count = retained;
        if (retained == 0) self.gate.waiting = false;
    }

    pub fn clear(self: *Queue) void {
        self.head = 0;
        self.count = 0;
        self.gate.waiting = false;
    }

    pub fn take(self: *Queue) !?wire.Request {
        if (self.count == 0) return null;
        const request = self.requests[self.head];
        if (!try self.gate.admit(request.length_bytes)) return null;
        self.head = @intCast((@as(usize, self.head) + 1) % requests_max);
        self.count -= 1;
        return request;
    }

    fn index(self: *const Queue, offset: usize) usize {
        return (@as(usize, self.head) + offset) % requests_max;
    }
};

fn same(first: wire.Request, second: wire.Request) bool {
    return first.piece_index == second.piece_index and first.begin_bytes == second.begin_bytes and
        first.length_bytes == second.length_bytes;
}

const test_layout: wire.Layout = .{
    .piece_count = 1,
    .piece_length_bytes = requests_max * wire.block_bytes_max,
    .last_piece_length_bytes = requests_max * wire.block_bytes_max,
};

fn request_at(index: u32) wire.Request {
    return .{
        .piece_index = 0,
        .begin_bytes = index * wire.block_bytes_max,
        .length_bytes = wire.block_bytes_max,
    };
}

test "upload rates: zero queues requests and cancellation never spends shared credit" {
    const io = testing_io;
    var controller: rates.Controller = .{};
    try controller.configure(io, 0, .{ .upload_limit_bytes_s = 1 });
    try controller.configure(io, 1, .{ .upload_limit_bytes_s = 0 });
    var queue = Queue.init(io, .{ .controller = &controller, .index = 1 });
    try queue.push(test_layout, request_at(0));
    try queue.push(test_layout, request_at(1));
    try std.testing.expect((try queue.take()) == null);
    try std.testing.expect(queue.gate.waiting);
    try std.testing.expectEqual(@as(u16, 2), queue.count);
    try std.testing.expect(queue.cancel(request_at(0)));
    try std.testing.expect(!queue.cancel(request_at(0)));
    try controller.configure(io, 1, .{});
    try std.testing.expectEqualDeep(request_at(1), (try queue.take()).?);
    try std.testing.expect(!queue.gate.waiting);
    var other = Queue.init(io, .{ .controller = &controller, .index = 2 });
    try other.push(test_layout, request_at(0));
    try std.testing.expect((try other.take()) == null);
    try std.testing.expect(other.gate.waiting);
    queue.clear();
    try std.testing.expectEqual(@as(u16, 0), queue.count);
    try std.testing.expect(!queue.gate.waiting);
}

test "upload rates: bounded queue wraps retains FIFO and ignores duplicate pending requests" {
    var queue = Queue.init(testing_io, null);
    for (0..requests_max) |index| try queue.push(test_layout, request_at(@intCast(index)));
    try queue.push(test_layout, request_at(0));
    try std.testing.expectEqual(@as(u16, requests_max), queue.count);
    var oversized = test_layout;
    oversized.piece_length_bytes += wire.block_bytes_max;
    oversized.last_piece_length_bytes += wire.block_bytes_max;
    try std.testing.expectError(error.UploadRequestsFull, queue.push(oversized, request_at(requests_max)));
    for (0..requests_max / 2) |index|
        try std.testing.expectEqualDeep(request_at(@intCast(index)), (try queue.take()).?);
    for (0..requests_max / 2) |index| try queue.push(test_layout, request_at(@intCast(index)));
    try std.testing.expect(queue.cancel(request_at(requests_max - 1)));
    for (requests_max / 2..requests_max - 1) |index|
        try std.testing.expectEqualDeep(request_at(@intCast(index)), (try queue.take()).?);
    for (0..requests_max / 2) |index|
        try std.testing.expectEqualDeep(request_at(@intCast(index)), (try queue.take()).?);
    try std.testing.expect((try queue.take()) == null);
}

test "upload rates: hostile ranges leave the queue unchanged" {
    var queue = Queue.init(testing_io, null);
    var hostile = request_at(0);
    hostile.piece_index = 1;
    try std.testing.expectError(error.InvalidPieceIndex, queue.push(test_layout, hostile));
    hostile = request_at(0);
    hostile.length_bytes = 0;
    try std.testing.expectError(error.InvalidBlockRange, queue.push(test_layout, hostile));
    try std.testing.expectEqual(@as(u16, 0), queue.count);
}

fn mixed_request_at(index: u32) wire.Request {
    var request = request_at(index);
    request.piece_index = index % 2;
    return request;
}

test "upload rates: withdrawn piece drops wrapped queued requests before rate admission" {
    const io = testing_io;
    var layout = test_layout;
    layout.piece_count = 2;
    var queue = Queue.init(io, null);
    for (0..requests_max) |index|
        try queue.push(layout, mixed_request_at(@intCast(index)));
    for (0..requests_max / 2) |index|
        try std.testing.expectEqualDeep(mixed_request_at(@intCast(index)), (try queue.take()).?);
    for (0..requests_max / 2) |index|
        try queue.push(layout, mixed_request_at(@intCast(index)));
    var controller: rates.Controller = .{};
    try controller.configure(io, 0, .{ .upload_limit_bytes_s = 1 });
    try controller.configure(io, 1, .{ .upload_limit_bytes_s = 0 });
    queue.gate.scope = .{ .controller = &controller, .index = 1 };
    try std.testing.expect((try queue.take()) == null);
    queue.cancel_piece(0);
    try std.testing.expectEqual(@as(u16, requests_max / 2), queue.count);
    try std.testing.expect(queue.gate.waiting);
    var other = Queue.init(io, .{ .controller = &controller, .index = 2 });
    try other.push(layout, request_at(0));
    try std.testing.expect((try other.take()) != null);
    queue.gate.scope = null;
    for (requests_max / 2..requests_max) |index| {
        if (index % 2 == 0) continue;
        try std.testing.expectEqualDeep(mixed_request_at(@intCast(index)), (try queue.take()).?);
    }
    for (0..requests_max / 2) |index| {
        if (index % 2 == 0) continue;
        try std.testing.expectEqualDeep(mixed_request_at(@intCast(index)), (try queue.take()).?);
    }
    try std.testing.expect((try queue.take()) == null);
    try queue.push(layout, mixed_request_at(0));
    queue.gate.waiting = true;
    queue.cancel_piece(0);
    try std.testing.expectEqual(@as(u16, 0), queue.count);
    try std.testing.expect(!queue.gate.waiting);
}
