const std = @import("std");
const websocket = @import("net/websocket/client.zig");
const runtime_module = @import("io/runtime.zig");
const chain = @import("crypto/chain.zig");
const Io = std.Io;

pub fn main(init: std.process.Init) u8 {
    execute(init) catch |err| {
        var buffer: [256]u8 = undefined;
        var writer = Io.File.stderr().writer(init.io, &buffer);
        writer.interface.print("error: {s}\n", .{@errorName(err)}) catch return 1;
        writer.interface.flush() catch return 1;
        return 1;
    };
    return 0;
}

fn execute(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 4 or args.len > 5) return error.InvalidArguments;
    try validate_mode(args[3]);
    const url = try websocket.wire.parse_url(args[1]);
    const address = try Io.net.IpAddress.parseLiteral(args[2]);
    var root_buffer: [chain.certificate_bytes_max + 1]u8 = undefined;
    const root = if (args.len == 5) try load_root(init.io, args[4], &root_buffer) else &.{};
    const spans: [1]chain.Span = .{.{ .start = 0, .end = @intCast(root.len) }};
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const workspace = try init.arena.allocator().create(websocket.Workspace);
    const baseline = runtime.pool.snapshot();
    var connection = try websocket.Connection.connect(io, .{
        .url = url,
        .address = address,
        .roots = .{ .bytes = root, .spans = if (root.len == 0) &.{} else &spans },
        .timeout = timeout(io, 5000),
    }, workspace);
    defer connection.cancel();
    var buffer: [4096]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &buffer);
    try report_ready(&writer.interface, url.secure);
    run(&connection, args[3], &writer.interface) catch |err| {
        connection.cancel();
        try report_failed(&writer.interface, &connection);
        return err;
    };
    const after = runtime.pool.snapshot();
    try report_finished(&writer.interface, &connection, .{
        .calls = after.calls - baseline.calls,
        .used = after.used,
    });
}

fn run(connection: *websocket.Connection, mode: []const u8, writer: *Io.Writer) !void {
    if (std.mem.eql(u8, mode, "cancel")) {
        connection.cancel();
        return;
    }
    if (std.mem.eql(u8, mode, "receive")) {
        while (try connection.read(timeout(connection.io, 3000))) |_| try connection.release();
        return;
    }
    if (std.mem.eql(u8, mode, "read-timeout")) {
        _ = try connection.read(timeout(connection.io, 100));
        return error.ExpectedTimeout;
    }
    var binary: [65536]u8 = undefined;
    for (&binary, 0..) |*byte, index| byte.* = @intCast((index * 37 + 17) % 251);
    if (std.mem.eql(u8, mode, "send-timeout")) {
        const bound = timeout(connection.io, 1000);
        for (0..1024) |_| try connection.send(.{ .kind = .binary, .bytes = &binary }, bound);
        return error.ExpectedTimeout;
    }
    if (!std.mem.eql(u8, mode, "normal") and !std.mem.eql(u8, mode, "remote-close") and
        !std.mem.eql(u8, mode, "cancel-loaned"))
        return error.InvalidArguments;
    const bound = timeout(connection.io, 5000);
    try connection.ping("native-ping", bound);
    try connection.send(.{ .kind = .text, .bytes = "hello \xe2\x82\xac" }, bound);
    try connection.send(.{ .kind = .binary, .bytes = &binary }, bound);
    try connection.send(.{ .kind = .text, .bytes = "" }, bound);
    for (0..3) |index| {
        const message = try connection.read(bound) orelse return error.MissingMessage;
        const expected: []const u8 = switch (index) {
            0 => "hello \xe2\x82\xac",
            1 => &binary,
            else => "",
        };
        if (!std.mem.eql(u8, message.bytes, expected)) return error.PayloadMismatch;
        if ((message.kind == .binary) != (index == 1)) return error.MessageKindMismatch;
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(message.bytes, &hash, .{});
        const message_format = "{{\"event\":\"message\",\"bytes\":{d}," ++
            "\"sha256\":\"{s}\"}}\n";
        try writer.print(message_format, .{
            message.bytes.len, std.fmt.bytesToHex(&hash, .lower),
        });
        if (index == 0 and std.mem.eql(u8, mode, "cancel-loaned")) {
            connection.cancel();
            return;
        }
        try connection.release();
    }
    if (std.mem.eql(u8, mode, "normal")) {
        try connection.close(.{ .reason = "native done" }, bound);
    } else if (try connection.read(bound) != null) return error.UnexpectedMessage;
}

fn load_root(io: Io, path: []const u8, output: []u8) ![]const u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false });
    defer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.InvalidFileKind;
    const length = try file.readPositionalAll(io, output, 0);
    if (length > chain.certificate_bytes_max) return error.CertificateInputTooLarge;
    return output[0..length];
}

fn timeout(io: Io, duration_ms: u32) Io.Timeout {
    return .{ .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(
        Io.Clock.awake.now(io).nanoseconds + @as(i96, duration_ms) * std.time.ns_per_ms,
    ) } };
}

fn report_ready(writer: *Io.Writer, secure: bool) !void {
    const format = "{{\"event\":\"ready\",\"secure\":{},\"connection_bytes\":{d}," ++
        "\"workspace_bytes\":{d}}}\n";
    try writer.print(format, .{
        secure,
        @sizeOf(websocket.Connection),
        @sizeOf(websocket.Workspace),
    });
    try writer.flush();
}

fn report_failed(writer: *Io.Writer, connection: *const websocket.Connection) !void {
    const workspace = connection.workspace;
    const format = "{{\"event\":\"failed\",\"closed\":{},\"buffers_erased\":{}," ++
        "\"bytes_written\":{d},\"frames_written\":{d}}}\n";
    try writer.print(format, .{
        connection.state == .closed,
        std.mem.allEqual(u8, &workspace.message, 0) and
            std.mem.allEqual(u8, &workspace.incoming, 0) and
            std.mem.allEqual(u8, &workspace.outgoing, 0),
        connection.bytes_written,
        connection.frames_written,
    });
    try writer.flush();
}

fn report_finished(
    writer: *Io.Writer,
    connection: *const websocket.Connection,
    pool: struct { calls: usize, used: u32 },
) !void {
    const format = "{{\"event\":\"finished\",\"closed\":{},\"close_sent\":{}," ++
        "\"close_received\":{},\"peer_code\":{?d},\"pings\":{d},\"pongs\":{d}," ++
        "\"frames_read\":{d},\"frames_written\":{d},\"pool_calls\":{d}," ++
        "\"pool_used\":{d}}}\n";
    try writer.print(format, .{
        connection.state == .closed, connection.close_sent,     connection.close_received,
        connection.peer_close_code,  connection.pings_received, connection.pongs_received,
        connection.frames_read,      connection.frames_written, pool.calls,
        pool.used,
    });
    try writer.flush();
}

fn validate_mode(mode: []const u8) !void {
    for ([_][]const u8{
        "normal",
        "remote-close",
        "cancel",
        "cancel-loaned",
        "receive",
        "read-timeout",
        "send-timeout",
    }) |valid| {
        if (std.mem.eql(u8, mode, valid)) return;
    }
    return error.InvalidArguments;
}
