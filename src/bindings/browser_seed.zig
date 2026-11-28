const std = @import("std");
const core = @import("../session/browser_seed.zig");
const metadata = @import("metadata.zig");

const metadata_bytes_max = metadata.header_bytes + core.files_max * metadata.file_bytes +
    core.paths_max * metadata.span_bytes;
var workspace: core.Workspace = undefined;
var session: core.Session = .{};
var input: [core.input_bytes_max]u8 = undefined;
var peer_id: [20]u8 = undefined;
var metadata_output: [metadata_bytes_max]u8 = undefined;
var metadata_length: u32 = 0;
var last_error: []const u8 = "";

fn failed(failure: anyerror) u32 {
    if (failure == error.InputBusy) {
        last_error = "InputBusy";
        return 2;
    }
    const actual = session.poison(failure);
    last_error = @errorName(actual);
    metadata_length = 0;
    return 1;
}

fn success() u32 {
    last_error = session.error_name();
    return 0;
}

export fn zt_seed_source_ptr() usize {
    return @intFromPtr(&workspace.source);
}

export fn zt_seed_source_capacity() u32 {
    return core.source_bytes_max;
}

export fn zt_seed_source_len() u32 {
    return session.source_length;
}

export fn zt_seed_peer_id_ptr() usize {
    return @intFromPtr(&peer_id);
}

export fn zt_seed_input_ptr() usize {
    return @intFromPtr(&input);
}

export fn zt_seed_input_capacity() u32 {
    return input.len;
}

export fn zt_seed_init(length: u32, timeout_ms: u32, now_ms: u64) u32 {
    return initialize(length, timeout_ms, now_ms, false);
}

export fn zt_reader_init(length: u32, timeout_ms: u32, now_ms: u64) u32 {
    return initialize(length, timeout_ms, now_ms, true);
}

fn initialize(length: u32, timeout_ms: u32, now_ms: u64, read_only: bool) u32 {
    if (session.borrowed != .none) return failed(error.InputBusy);
    session = .{};
    metadata_length = 0;
    if (length > core.source_bytes_max) return failed(error.InputTooLarge);
    if (timeout_ms == 0 or timeout_ms > 60000) return failed(error.InvalidTimeout);
    const deadline_ms = std.math.add(u64, now_ms, timeout_ms) catch
        return failed(error.TimeOverflow);
    session.init(&workspace, workspace.source[0..length], .{
        .peer_id = peer_id,
        .now_ms = now_ms,
        .deadline_ms = deadline_ms,
        .read_only = read_only,
    }) catch |err| return failed(err);
    const encoded = metadata.encode_torrent(session.torrent, &metadata_output) catch |err|
        return failed(err);
    metadata_length = @intCast(encoded.len);
    return success();
}

export fn zt_seed_begin_peer(now_ms: u64) u32 {
    session.begin_peer(now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_seed_feed(length: u32, now_ms: u64) u32 {
    if (length > input.len) return failed(error.InputTooLarge);
    session.feed(input[0..length], now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_seed_tick(now_ms: u64) u32 {
    session.tick(now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_seed_end_input(now_ms: u64) u32 {
    session.end_input(now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_seed_end_feed(length: u32, now_ms: u64) u32 {
    if (length > input.len) return failed(error.InputTooLarge);
    session.end_feed(input[0..length], now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_seed_cancel() u32 {
    session.cancel();
    last_error = session.error_name();
    metadata_length = 0;
    return if (session.action() == .fail) 1 else 0;
}

export fn zt_seed_action() u32 {
    return @backingInt(session.action());
}

export fn zt_seed_consumed() u32 {
    return session.consumed_bytes;
}

export fn zt_seed_read_ptr() usize {
    if (session.action() != .read) return 0;
    return @intFromPtr(session.read_destination().ptr);
}

export fn zt_seed_read_len() u32 {
    return if (session.action() == .read) @intCast(session.read_destination().len) else 0;
}

export fn zt_seed_read_offset() u64 {
    return if (session.action() == .read) session.read_offset() else 0;
}

export fn zt_seed_ack_read(accepted: u32, now_ms: u64) u32 {
    if (accepted > 1) return failed(error.InvalidEngineRequest);
    session.ack_read(accepted == 1, now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_seed_output_ptr() usize {
    if (session.action() != .output) return 0;
    return @intFromPtr(session.output().ptr);
}

export fn zt_seed_output_len() u32 {
    return if (session.action() == .output) @intCast(session.output().len) else 0;
}

export fn zt_seed_ack_output(accepted: u32, now_ms: u64) u32 {
    if (accepted > 1) return failed(error.InvalidEngineRequest);
    session.ack_output(accepted == 1, now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_seed_total_bytes() u64 {
    return session.total_bytes;
}

export fn zt_seed_piece_count() u32 {
    return session.total_pieces;
}

export fn zt_seed_verified_bytes() u64 {
    return session.verified_bytes;
}

export fn zt_seed_uploaded_bytes() u64 {
    return session.uploaded_bytes;
}

export fn zt_seed_close_reason() u32 {
    return @backingInt(session.close_reason);
}

export fn zt_seed_metadata_ptr() usize {
    return if (metadata_length == 0) 0 else @intFromPtr(&metadata_output);
}

export fn zt_seed_metadata_len() u32 {
    return metadata_length;
}

export fn zt_seed_error_ptr() usize {
    return if (last_error.len == 0) 0 else @intFromPtr(last_error.ptr);
}

export fn zt_seed_error_len() u32 {
    return @intCast(last_error.len);
}

test "browser seed ABI: empty source waits ready and invalid inputs cannot retain metadata" {
    const testing = std.testing;
    session = .{};
    metadata_length = 0;
    @memset(&peer_id, 1);
    const source = "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:ee";
    @memcpy(workspace.source[0..source.len], source);
    try testing.expectEqual(@as(u32, 0), zt_seed_init(source.len, 1000, 0));
    try testing.expectEqual(@as(u32, 3), zt_seed_action());
    try testing.expect(zt_seed_metadata_len() != 0);
    try testing.expectEqual(@as(u32, 0), zt_seed_begin_peer(1));
    try testing.expectEqual(@as(u32, 68), zt_seed_output_len());
    try testing.expectEqual(@as(u32, 2), zt_seed_init(0, 1000, 0));
    _ = zt_seed_cancel();
    try testing.expectEqual(@as(u32, 0), zt_seed_output_len());
    try testing.expectEqual(@as(usize, 0), zt_seed_output_ptr());
    try testing.expectEqual(@as(u32, 0), zt_seed_metadata_len());
    _ = zt_seed_ack_output(0, 1);
    try testing.expectEqual(@as(u32, 1), zt_seed_init(core.source_bytes_max + 1, 1000, 0));
    try testing.expectEqualStrings("InputTooLarge", last_error);
    try testing.expectEqual(@as(u32, 0), zt_seed_source_len());
}

export fn zt_reader_begin(index: u32, timeout_ms: u32, now_ms: u64) u32 {
    session.begin_verified_read(index, .{ .timeout_ms = timeout_ms, .now_ms = now_ms }) catch |err|
        return failed(err);
    return success();
}

export fn zt_reader_verified_ptr() usize {
    const bytes = session.verified_read();
    return if (bytes.len == 0) 0 else @intFromPtr(bytes.ptr);
}

export fn zt_reader_verified_len() u32 {
    return @intCast(session.verified_read().len);
}
