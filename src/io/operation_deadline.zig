const std = @import("std");
const Io = std.Io;

pub const Error = Io.Batch.AwaitConcurrentError;

pub fn network_submission(batch: *const Io.Batch) ?Io.Operation.OptionalIndex {
    const index = batch.submitted.head;
    if (index == .none or index != batch.submitted.tail) return null;
    if (batch.pending.head != .none) return null;
    return switch (batch.storage[index.toIndex()].submission.operation) {
        .net_receive, .net_send, .net_read, .net_write => index,
        else => null,
    };
}

pub fn await_network(io: Io, batch: *Io.Batch, timeout: Io.Timeout) Error!void {
    const index = network_submission(batch).?;
    const operation = batch.storage[index.toIndex()].submission.operation;
    const result = try operate(io, operation, timeout);
    batch.storage[index.toIndex()] = .{ .completion = .{
        .node = .{ .next = .none },
        .result = result,
    } };
    switch (batch.completed.tail) {
        .none => batch.completed.head = index,
        else => |tail| batch.storage[tail.toIndex()].completion.node.next = index,
    }
    batch.completed.tail = index;
    batch.submitted = .empty;
}

pub fn operate(io: Io, operation: Io.Operation, timeout: Io.Timeout) Error!Io.Operation.Result {
    const deadline = timeout.toTimestamp(io) orelse return io.operate(operation);
    if (operation == .net_send) return io.operate(operation);
    while (true) {
        return race(io, operation, deadline) catch |err| switch (err) {
            error.ConcurrencyUnavailable => {
                if (expired(io, deadline)) return error.Timeout;
                try io.sleep(.fromMilliseconds(1), .awake);
                continue;
            },
            else => |failure| return failure,
        };
    }
}

fn race(io: Io, operation: Io.Operation, deadline: Io.Clock.Timestamp) Error!Io.Operation.Result {
    var finished: Io.Event = .unset;
    var future = try io.concurrent(operate_task, .{ io, operation, &finished });
    while (!finished.isSet()) {
        finished.waitTimeout(io, .{ .deadline = deadline }) catch |err| switch (err) {
            error.Timeout => if (expired(io, deadline)) return abandon(io, &future),
            error.Canceled => {
                _ = future.cancel(io) catch {};
                return error.Canceled;
            },
        };
    }
    return future.await(io);
}

fn abandon(io: Io, future: *Io.Future(Io.Cancelable!Io.Operation.Result)) Error!Io.Operation.Result {
    const late = future.cancel(io) catch return error.Timeout;
    if (delivered(late)) return late;
    return error.Timeout;
}

fn delivered(result: Io.Operation.Result) bool {
    return switch (result) {
        .net_receive => |received| received[1] != 0,
        else => true,
    };
}

fn operate_task(
    io: Io,
    operation: Io.Operation,
    finished: *Io.Event,
) Io.Cancelable!Io.Operation.Result {
    defer finished.set(io);
    return io.operate(operation);
}

fn expired(io: Io, deadline: Io.Clock.Timestamp) bool {
    return deadline.clock.now(io).nanoseconds >= deadline.raw.nanoseconds;
}

fn loopback_socket(io: Io) !Io.net.Socket {
    const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 0 } };
    return address.bind(io, .{ .mode = .dgram, .protocol = .udp });
}

fn receive_operation(
    socket: Io.net.Socket,
    message: *Io.net.IncomingMessage,
    buffer: []u8,
) Io.Operation {
    return .{ .net_receive = .{
        .socket_handle = socket.handle,
        .message_buffer = message[0..1],
        .data_buffer = buffer,
        .flags = .{},
    } };
}

fn timeout_ms(milliseconds: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

test "operation deadline: an idle receive expires and a queued datagram is delivered" {
    const io = std.testing.io;
    const receiver = try loopback_socket(io);
    defer receiver.close(io);
    const sender = try loopback_socket(io);
    defer sender.close(io);
    var message: Io.net.IncomingMessage = .init;
    var buffer: [64]u8 = undefined;
    const started = Io.Clock.awake.now(io);
    try std.testing.expectError(error.Timeout, operate(
        io,
        receive_operation(receiver, &message, &buffer),
        timeout_ms(50),
    ));
    const elapsed_ms = started.durationTo(Io.Clock.awake.now(io)).toMilliseconds();
    try std.testing.expect(elapsed_ms >= 40 and elapsed_ms < 5000);
    try sender.send(io, &receiver.address, "ping");
    const result = try operate(
        io,
        receive_operation(receiver, &message, &buffer),
        timeout_ms(5000),
    );
    try std.testing.expectEqual(@as(usize, 1), result.net_receive[1]);
    try std.testing.expectEqualStrings("ping", message.data);
}

test "operation deadline: a single network batch completes in place of the default path" {
    const io = std.testing.io;
    const receiver = try loopback_socket(io);
    defer receiver.close(io);
    const sender = try loopback_socket(io);
    defer sender.close(io);
    var message: Io.net.IncomingMessage = .init;
    var buffer: [64]u8 = undefined;
    var storage: [1]Io.Operation.Storage = undefined;
    var batch: Io.Batch = .init(&storage);
    batch.addAt(0, receive_operation(receiver, &message, &buffer));
    try std.testing.expect(network_submission(&batch) != null);
    try std.testing.expectError(error.Timeout, await_network(io, &batch, timeout_ms(20)));
    try sender.send(io, &receiver.address, "pong");
    try await_network(io, &batch, timeout_ms(5000));
    const completion = batch.next().?;
    try std.testing.expectEqual(@as(u32, 0), completion.index);
    try std.testing.expectEqual(@as(usize, 1), completion.result.net_receive[1]);
    try std.testing.expectEqualStrings("pong", message.data);
    try std.testing.expect(batch.next() == null);
}

test "operation deadline: sends and non-network batches keep their default paths" {
    const io = std.testing.io;
    const receiver = try loopback_socket(io);
    defer receiver.close(io);
    const sender = try loopback_socket(io);
    defer sender.close(io);
    var outgoing: Io.net.OutgoingMessage = .{
        .address = &receiver.address,
        .data_ptr = "sent",
        .data_len = 4,
    };
    const sent = try operate(io, .{ .net_send = .{
        .socket_handle = sender.handle,
        .messages = (&outgoing)[0..1],
        .flags = .{},
    } }, timeout_ms(5000));
    try std.testing.expectEqual(@as(usize, 1), sent.net_send[1]);
    var storage: [2]Io.Operation.Storage = undefined;
    var batch: Io.Batch = .init(&storage);
    try std.testing.expect(network_submission(&batch) == null);
    var message: Io.net.IncomingMessage = .init;
    var buffer: [64]u8 = undefined;
    batch.addAt(0, receive_operation(receiver, &message, &buffer));
    batch.addAt(1, receive_operation(receiver, &message, &buffer));
    try std.testing.expect(network_submission(&batch) == null);
}
