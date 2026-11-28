const std = @import("std");
const Io = std.Io;

pub const Options = struct {
    argv: []const []const u8,
    cwd: std.process.Child.Cwd = .inherit,
    timeout_ms: u32 = 5000,
};

pub const Result = struct {
    term: std.process.Child.Term,
    stdout: []const u8,
    stderr: []const u8,
};

const Completion = union(enum) {
    stdout: anyerror!usize,
    stderr: anyerror!usize,
    term: anyerror!std.process.Child.Term,
    timer: Io.Cancelable!void,
};

pub fn run(io: Io, options: Options, stdout: []u8, stderr: []u8) !Result {
    if (options.timeout_ms == 0) return error.InvalidTimeout;
    var child = try std.process.spawn(io, .{
        .argv = options.argv,
        .cwd = options.cwd,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    return finish(io, &child, options.timeout_ms, stdout, stderr);
}

pub fn finish(
    io: Io,
    child: *std.process.Child,
    timeout_ms: u32,
    stdout: []u8,
    stderr: []u8,
) !Result {
    var waiter = child.*;
    waiter.stdin = null;
    waiter.stdout = null;
    waiter.stderr = null;
    var reaped = false;
    var completions: [4]Completion = undefined;
    var select = Io.Select(Completion).init(io, &completions);
    defer {
        while (select.cancel()) |completion| {
            if (completion == .term) {
                if (completion.term) |_| reaped = true else |_| {}
            }
        }
        if (reaped) {
            child.stdout.?.close(io);
            child.stderr.?.close(io);
            child.id = null;
            child.stdout = null;
            child.stderr = null;
        } else child.kill(io);
    }
    const deadline = (Io.Timeout{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(timeout_ms),
    } }).toTimestamp(io).?;
    try select.concurrent(.stdout, capture, .{ io, child.stdout.?, stdout });
    try select.concurrent(.stderr, capture, .{ io, child.stderr.?, stderr });
    try select.concurrent(.term, wait, .{ io, &waiter });
    try select.concurrent(.timer, timer, .{ io, deadline });
    var result: Result = undefined;
    for (0..3) |_| {
        switch (try select.await()) {
            .stdout => |length| result.stdout = stdout[0..try length],
            .stderr => |length| result.stderr = stderr[0..try length],
            .term => |term| {
                result.term = try term;
                reaped = true;
            },
            .timer => |expired| {
                try expired;
                return error.Timeout;
            },
        }
    }
    return result;
}

fn capture(io: Io, file: Io.File, buffer: []u8) !usize {
    var length: usize = 0;
    while (length < buffer.len) {
        const count = file.readStreaming(io, &.{buffer[length..]}) catch |err| switch (err) {
            error.EndOfStream => return length,
            else => return err,
        };
        if (count == 0) return length;
        length += count;
    }
    var overflow: [1]u8 = undefined;
    const extra = file.readStreaming(io, &.{&overflow}) catch |err| switch (err) {
        error.EndOfStream => return length,
        else => return err,
    };
    if (extra != 0) return error.OutputTooLarge;
    return length;
}

fn wait(io: Io, child: *std.process.Child) !std.process.Child.Term {
    return child.wait(io);
}

fn timer(io: Io, deadline: Io.Clock.Timestamp) Io.Cancelable!void {
    try deadline.wait(io);
}
