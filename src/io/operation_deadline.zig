const std = @import("std");
const testing_io = @import("testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;
const windows = std.os.windows;

pub const Error = Io.Batch.AwaitConcurrentError;
const ReadError = Io.Operation.NetRead.Error;
const write_settle_ms: i64 = 25;
const ReadProbe = if (builtin.os.tag == .windows) AfdPeek else ReceivePeek;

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
    complete(batch, index, try operate(io, operation, timeout));
}

pub fn complete(
    batch: *Io.Batch,
    index: Io.Operation.OptionalIndex,
    result: Io.Operation.Result,
) void {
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
    return switch (operation) {
        .net_send => io.operate(operation),
        .net_read => |read| read_when_ready(io, read, deadline),
        .net_receive => |receive| if (builtin.os.tag == .windows)
            receive_when_ready(io, receive, deadline)
        else
            race_until(io, operation, deadline),
        .net_write => write_until(io, operation, deadline),
        else => race_until(io, operation, deadline),
    };
}

fn write_until(
    io: Io,
    operation: Io.Operation,
    deadline: Io.Clock.Timestamp,
) Error!Io.Operation.Result {
    try io.checkCancel();
    return race_until(io, operation, deadline);
}

fn read_when_ready(
    io: Io,
    read: Io.Operation.NetRead,
    deadline: Io.Clock.Timestamp,
) Error!Io.Operation.Result {
    var probe: ReadProbe = .{};
    const ready = try race_until(io, probe.operation(read.socket_handle), deadline);
    if (ReadProbe.failure(ready)) |failure| return .{ .net_read = failure };
    return io.operate(.{ .net_read = read });
}

fn receive_when_ready(
    io: Io,
    receive: Io.Operation.NetReceive,
    deadline: Io.Clock.Timestamp,
) Error!Io.Operation.Result {
    var probe = receive;
    probe.flags.peek = true;
    const ready = try race_until(io, .{ .net_receive = probe }, deadline);
    if (receive.flags.peek) return ready;
    if (!delivered(ready)) return race_until(io, .{ .net_receive = receive }, deadline);
    return io.operate(.{ .net_receive = receive });
}

const AfdPeek = struct {
    byte: [1]u8 = undefined,
    buffers: [1]windows.AFD.WSABUF(.@"var") = undefined,
    info: windows.AFD.RECV_INFO = undefined,

    fn operation(self: *AfdPeek, handle: Io.net.Socket.Handle) Io.Operation {
        self.buffers = .{.{ .len = self.byte.len, .buf = &self.byte }};
        self.info = .{
            .BufferArray = &self.buffers,
            .BufferCount = self.buffers.len,
            .AfdFlags = .{ .NO_FAST_IO = true, .OVERLAPPED = true },
            .TdiFlags = .{ .NORMAL = true, .PEEK = true },
        };
        return .{ .device_io_control = .{
            .file = .{ .handle = handle, .flags = .{ .nonblocking = true } },
            .code = windows.IOCTL.AFD.RECEIVE,
            .in = std.mem.asBytes(&self.info),
        } };
    }

    fn failure(result: Io.Operation.Result) ?ReadError {
        return switch (result.device_io_control.u.Status) {
            .SUCCESS => null,
            .INSUFFICIENT_RESOURCES => error.SystemResources,
            .IO_TIMEOUT => error.ConnectionTimedOut,
            else => error.ConnectionResetByPeer,
        };
    }
};

const ReceivePeek = struct {
    byte: [1]u8 = undefined,
    message: [1]Io.net.IncomingMessage = .{.init},

    fn operation(self: *ReceivePeek, handle: Io.net.Socket.Handle) Io.Operation {
        return .{ .net_receive = .{
            .socket_handle = handle,
            .message_buffer = &self.message,
            .data_buffer = &self.byte,
            .flags = .{ .peek = true },
        } };
    }

    fn failure(result: Io.Operation.Result) ?ReadError {
        const received = result.net_receive;
        if (received[0] != null) return error.ConnectionResetByPeer;
        return null;
    }
};

fn race_until(
    io: Io,
    operation: Io.Operation,
    deadline: Io.Clock.Timestamp,
) Error!Io.Operation.Result {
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
            error.Timeout => if (expired(io, deadline))
                return abandon(io, operation, &future),
            error.Canceled => {
                if (operation == .net_write)
                    return settle_write(io, operation.net_write, &future, &finished);
                _ = future.cancel(io) catch {};
                return error.Canceled;
            },
        };
    }
    return future.await(io);
}

fn settle_write(
    io: Io,
    write: Io.Operation.NetWrite,
    future: *Io.Future(Io.Cancelable!Io.Operation.Result),
    finished: *Io.Event,
) Io.Cancelable!Io.Operation.Result {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    finished.waitTimeout(io, timeout_ms(write_settle_ms)) catch {};
    const written = future.cancel(io) catch |err| {
        end_writes(io, write.socket_handle);
        return err;
    };
    io.recancel();
    return written;
}

pub fn end_writes(io: Io, handle: Io.net.Socket.Handle) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    io.vtable.netShutdown(io.userdata, handle, .send) catch {};
}

fn abandon(
    io: Io,
    operation: Io.Operation,
    future: *Io.Future(Io.Cancelable!Io.Operation.Result),
) Error!Io.Operation.Result {
    const late = future.cancel(io) catch {
        if (operation == .net_write) end_writes(io, operation.net_write.socket_handle);
        return error.Timeout;
    };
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
    const io = testing_io;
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

fn send_paced(io: Io, sender: Io.net.Socket, receiver: *const Io.net.IpAddress) !void {
    for (0..datagrams_paced) |index| {
        const byte: [1]u8 = .{@intCast(index)};
        try sender.send(io, receiver, &byte);
        if (index % 3 == 0) try io.sleep(.fromMilliseconds(1), .awake);
    }
}

const datagrams_paced: usize = 250;

test "operation deadline: receives expiring at once lose no queued datagram" {
    const io = testing_io;
    const receiver = try loopback_socket(io);
    defer receiver.close(io);
    const sender = try loopback_socket(io);
    defer sender.close(io);
    var writer = try io.concurrent(send_paced, .{ io, sender, &receiver.address });
    defer writer.cancel(io) catch {};
    const finish_ms = Io.Clock.awake.now(io).toMilliseconds() + 20000;
    var received: usize = 0;
    while (received < datagrams_paced) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= finish_ms) break;
        var message: Io.net.IncomingMessage = .init;
        var buffer: [64]u8 = undefined;
        const result = receive_when_ready(
            io,
            receive_operation(receiver, &message, &buffer).net_receive,
            timeout_ms(@intCast(received % 2)).toTimestamp(io).?,
        ) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        if (!delivered(result)) continue;
        try std.testing.expectEqualSlices(u8, &.{@as(u8, @intCast(received))}, message.data);
        received += 1;
    }
    try writer.await(io);
    try std.testing.expectEqual(datagrams_paced, received);
}

test "operation deadline: a single network batch completes in place of the default path" {
    const io = testing_io;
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

fn read_until_deadline(io: Io, stream: Io.net.Stream, bytes: []u8) !usize {
    var slices = [_][]u8{bytes};
    const result = operate(io, .{ .net_read = .{
        .socket_handle = stream.socket.handle,
        .data = &slices,
    } }, timeout_ms(1)) catch |err| switch (err) {
        error.Timeout => return 0,
        else => return err,
    };
    const count = (try result.net_read).data_len;
    if (count == 0) return error.EndOfStream;
    return count;
}

fn write_paced(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const end = @min(bytes.len, offset + 9);
        var writer = stream.writer(io, &.{});
        try writer.interface.writeAll(bytes[offset..end]);
        offset = end;
        if (offset % 360 == 0) try io.sleep(.fromMilliseconds(3), .awake);
    }
}

test "operation deadline: reads expiring every millisecond lose no byte of a paced stream" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const client = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    defer client.close(io);
    const accepted = try server.accept(io);
    defer accepted.close(io);
    var sent: [36000]u8 = undefined;
    for (&sent, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 7);
    var writer = try io.concurrent(write_paced, .{ io, client, @as([]const u8, &sent) });
    defer writer.cancel(io) catch {};
    var received: [36000]u8 = undefined;
    var offset: usize = 0;
    var idle_count: u32 = 0;
    while (offset < received.len) {
        const count = try read_until_deadline(io, accepted, received[offset..]);
        if (count == 0) idle_count += 1;
        offset += count;
    }
    try writer.await(io);
    try std.testing.expectEqualSlices(u8, &sent, &received);
    try std.testing.expect(idle_count != 0);
}

fn write_byte(io: Io, stream: Io.net.Stream) !usize {
    const result = try operate(io, .{ .net_write = .{
        .socket_handle = stream.socket.handle,
        .data = &.{"x"},
    } }, timeout_ms(5000));
    return result.net_write;
}

fn write_until_canceled(io: Io, stream: Io.net.Stream, written_bytes: *usize) !void {
    while (true) written_bytes.* += try write_byte(io, stream);
}

fn count_until_end(io: Io, stream: Io.net.Stream) !usize {
    var received_bytes: usize = 0;
    while (true) {
        var bytes: [4096]u8 = undefined;
        var slices = [_][]u8{&bytes};
        const result = try operate(io, .{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, timeout_ms(5000));
        const count = (try result.net_read).data_len;
        if (count == 0) return received_bytes;
        received_bytes += count;
    }
}

test "operation deadline: a canceled write reports every byte that left or ends the stream" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const address = server.socket.address;
    var usable_streams: usize = 0;
    for (0..60) |round| {
        const client = try address.connect(io, .{ .mode = .stream, .protocol = .tcp });
        defer client.close(io);
        const accepted = try server.accept(io);
        defer accepted.close(io);
        var written_bytes: usize = 0;
        var writer = try io.concurrent(write_until_canceled, .{ io, client, &written_bytes });
        if (round % 3 != 0) try io.sleep(.fromMicroseconds(@intCast(round * 40)), .awake);
        try std.testing.expectError(error.Canceled, writer.cancel(io));
        const usable = if (write_byte(io, client)) |count| count == 1 else |_| false;
        if (!usable) {
            const received_bytes = try count_until_end(io, accepted);
            try std.testing.expect(received_bytes >= written_bytes);
            try std.testing.expect(received_bytes - written_bytes <= 1);
            continue;
        }
        usable_streams += 1;
        try client.shutdown(io, .send);
        try std.testing.expectEqual(written_bytes + 1, try count_until_end(io, accepted));
    }
    try std.testing.expect(usable_streams != 0);
}

test "operation deadline: an idle read expires and a closed peer reads as end of stream" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const client = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    const accepted = try server.accept(io);
    defer accepted.close(io);
    var bytes: [16]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try read_until_deadline(io, accepted, &bytes));
    client.close(io);
    var slices = [_][]u8{&bytes};
    const result = try operate(io, .{ .net_read = .{
        .socket_handle = accepted.socket.handle,
        .data = &slices,
    } }, timeout_ms(5000));
    try std.testing.expectEqual(@as(usize, 0), (try result.net_read).data_len);
}

test "operation deadline: sends and non-network batches keep their default paths" {
    const io = testing_io;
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
