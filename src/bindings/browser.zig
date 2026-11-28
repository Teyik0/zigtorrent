const core = @import("../session/browser_download.zig");
const metadata = @import("metadata.zig");
const magnet = @import("../torrent/magnet.zig");
const selection = @import("../torrent/selection.zig");
const std = @import("std");

pub const input_bytes_max = core.input_bytes_max;
const metadata_bytes_max = metadata.header_bytes + core.files_max * metadata.file_bytes +
    core.paths_max * metadata.span_bytes;
var workspace: core.Workspace = undefined;
var session: core.Session = .{};
var peer_id: [20]u8 = undefined;
var input: [input_bytes_max]u8 = undefined;
var metadata_output: [metadata_bytes_max]u8 = undefined;
var metadata_length: u32 = 0;
var last_error: []const u8 = "";

fn failed(failure: anyerror) u32 {
    if (failure == error.InputBusy) {
        last_error = "InputBusy";
        return 2;
    }
    if (session.action() != .fail) session.poison(failure);
    last_error = session.error_name();
    metadata_length = 0;
    return 1;
}

fn success() u32 {
    if (session.action() == .metadata_ready and metadata_length == 0) {
        const encoded = metadata.encode_torrent(session.torrent, &metadata_output) catch |err|
            return failed(err);
        metadata_length = @intCast(encoded.len);
    }
    last_error = session.error_name();
    return 0;
}

const MagnetIdentity = struct { info_hash: [20]u8, files: selection.Files };

fn magnet_identity(source: []const u8) !MagnetIdentity {
    var parameters: [magnet.parameters_max]magnet.Parameter = undefined;
    const parsed = try magnet.parse(source, .{ .parameters = &parameters, .decoded = &input });
    if (parsed.info_hash_v2 != null) return error.UnsupportedFormat;
    const hash = parsed.info_hash_v1 orelse return error.MissingExactTopic;
    for (parsed.parameters) |parameter| {
        const key = parsed.text(parameter.key);
        if (std.mem.eql(u8, key, "xt")) {
            if (!std.ascii.startsWithIgnoreCase(parsed.text(parameter.value), "urn:btih:"))
                return error.UnsupportedExactTopic;
        } else if (!std.mem.eql(u8, key, "dn") and !std.mem.eql(u8, key, "tr") and
            !std.mem.eql(u8, key, "so"))
        {
            return error.UnsupportedMagnetParameter;
        }
    }
    return .{ .info_hash = hash, .files = try selection.from_magnet(parsed) };
}

export fn zt_browser_source_ptr() usize {
    return @intFromPtr(&workspace.source);
}

export fn zt_browser_source_capacity() u32 {
    return core.source_bytes_max;
}

export fn zt_browser_source_len() u32 {
    return session.source_length;
}

export fn zt_browser_info_hash_ptr() usize {
    return @intFromPtr(&session.info_hash);
}

export fn zt_browser_peer_id_ptr() usize {
    return @intFromPtr(&peer_id);
}

export fn zt_browser_input_ptr() usize {
    return @intFromPtr(&input);
}

export fn zt_browser_input_capacity() u32 {
    return input_bytes_max;
}

export fn zt_browser_init(length: u32, timeout_ms: u32, now_ms: u64) u32 {
    return initialize(length, timeout_ms, now_ms, false);
}

export fn zt_browser_init_resume(length: u32, timeout_ms: u32, now_ms: u64) u32 {
    return initialize(length, timeout_ms, now_ms, true);
}

fn initialize(length: u32, timeout_ms: u32, now_ms: u64, resume_existing: bool) u32 {
    if (session.borrowed != .none) return failed(error.InputBusy);
    if (length > workspace.source.len) {
        session = .{};
        return failed(error.InputTooLarge);
    }
    session.init(&workspace, workspace.source[0..length], .{
        .peer_id = peer_id,
        .timeout_ms = timeout_ms,
        .now_ms = now_ms,
        .resume_existing = resume_existing,
    }) catch |err| return failed(err);
    const encoded = metadata.encode_torrent(session.torrent, &metadata_output) catch |err|
        return failed(err);
    metadata_length = @intCast(encoded.len);
    return success();
}

export fn zt_browser_init_magnet(length: u32, timeout_ms: u32, now_ms: u64) u32 {
    return initialize_magnet(length, timeout_ms, now_ms, false);
}

export fn zt_browser_init_magnet_resume(length: u32, timeout_ms: u32, now_ms: u64) u32 {
    return initialize_magnet(length, timeout_ms, now_ms, true);
}

fn initialize_magnet(length: u32, timeout_ms: u32, now_ms: u64, resume_existing: bool) u32 {
    if (session.borrowed != .none) return failed(error.InputBusy);
    session = .{};
    metadata_length = 0;
    if (length > magnet.source_bytes_max) return failed(error.InputTooLarge);
    const identity = magnet_identity(workspace.source[0..length]) catch |err| return failed(err);
    session.init_hash(&workspace, identity.info_hash, .{
        .peer_id = peer_id,
        .timeout_ms = timeout_ms,
        .now_ms = now_ms,
        .resume_existing = resume_existing,
        .files = identity.files,
    }) catch |err| return failed(err);
    return success();
}

export fn zt_browser_feed(length: u32, now_ms: u64) u32 {
    if (length > input.len) return failed(error.InputTooLarge);
    session.feed(input[0..length], now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_browser_end_input(now_ms: u64) u32 {
    session.end_input(now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_browser_tick(now_ms: u64) u32 {
    session.tick(now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_browser_cancel() u32 {
    session.cancel();
    return failed(error.Canceled);
}

export fn zt_browser_action() u32 {
    return @backingInt(session.action());
}

export fn zt_browser_consumed() u32 {
    return session.consumed_bytes;
}

export fn zt_browser_output_ptr() usize {
    const bytes = session.output();
    return if (bytes.len == 0) 0 else @intFromPtr(bytes.ptr);
}

export fn zt_browser_output_len() u32 {
    return @intCast(session.output().len);
}

export fn zt_browser_piece_ptr() usize {
    const bytes = session.stored_piece();
    return if (bytes.len == 0) 0 else @intFromPtr(bytes.ptr);
}

export fn zt_browser_piece_len() u32 {
    return @intCast(session.stored_piece().len);
}

export fn zt_browser_piece_offset() u64 {
    return session.piece_offset();
}

export fn zt_browser_ack_output(accepted: u32, now_ms: u64) u32 {
    if (accepted > 1) return failed(error.InvalidEngineRequest);
    session.ack_output(accepted == 1, now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_browser_ack_store(accepted: u32, now_ms: u64) u32 {
    if (accepted > 1) return failed(error.InvalidEngineRequest);
    session.ack_store(accepted == 1, now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_browser_ack_flush(accepted: u32, now_ms: u64) u32 {
    if (accepted > 1) return failed(error.InvalidEngineRequest);
    session.ack_flush(accepted == 1, now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_browser_ack_metadata(accepted: u32, now_ms: u64) u32 {
    if (accepted > 1) return failed(error.InvalidEngineRequest);
    session.ack_metadata(accepted == 1, now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_browser_metadata_ptr() usize {
    return if (metadata_length == 0) 0 else @intFromPtr(&metadata_output);
}

export fn zt_browser_metadata_len() u32 {
    return metadata_length;
}

export fn zt_browser_error_ptr() usize {
    return @intFromPtr(last_error.ptr);
}

export fn zt_browser_error_len() u32 {
    return @intCast(last_error.len);
}

export fn zt_browser_total_bytes() u64 {
    return session.total_bytes;
}

export fn zt_browser_piece_count() u32 {
    return session.total_pieces;
}

export fn zt_browser_private_torrent() u32 {
    return if (metadata_length == 0) 2 else @intFromBool(session.torrent.private_torrent);
}

export fn zt_browser_received_bytes() u64 {
    return session.received_bytes;
}

export fn zt_browser_verified_bytes() u64 {
    return session.verified_bytes;
}

export fn zt_browser_written_bytes() u64 {
    return session.written_bytes;
}

test "browser ABI: private admission flag is unavailable after failed or canceled metadata" {
    const testing = @import("std").testing;
    session = .{};
    metadata_length = 0;
    @memset(&peer_id, 1);
    try testing.expectEqual(@as(u32, 2), zt_browser_private_torrent());
    const source = "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e" ++
        "6:pieces0:7:privatei1eee";
    @memcpy(workspace.source[0..source.len], source);
    try testing.expectEqual(@as(u32, 0), zt_browser_init(source.len, 1000, 0));
    try testing.expectEqual(@as(u32, 1), zt_browser_private_torrent());
    _ = zt_browser_cancel();
    try testing.expectEqual(@as(u32, 2), zt_browser_private_torrent());
    _ = zt_browser_ack_flush(0, 0);
}

test "browser ABI: magnet input borrows cannot overwrite the admitted identity or publish metadata" {
    const testing = @import("std").testing;
    session = .{};
    metadata_length = 0;
    @memset(&peer_id, 1);
    const source = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567";
    @memcpy(workspace.source[0..source.len], source);
    try testing.expectEqual(@as(u32, 0), zt_browser_init_magnet(source.len, 1000, 0));
    const identity = session.info_hash;
    try testing.expectEqual(@as(u32, 0), zt_browser_source_len());
    try testing.expectEqual(@as(u32, 0), zt_browser_metadata_len());
    try testing.expectEqual(@as(u32, 1), zt_browser_action());
    try testing.expectEqual(@as(u32, 2), zt_browser_init_magnet(0, 1000, 0));
    try testing.expectEqualSlices(u8, &identity, &session.info_hash);
    _ = zt_browser_cancel();
    _ = zt_browser_ack_output(0, 0);
    try testing.expectEqual(@as(u32, 1), zt_browser_init_magnet(0, 1000, 0));
    try testing.expectEqual(@as(u32, 0), zt_browser_source_len());
    try testing.expectEqual(@as(usize, 0), zt_browser_metadata_ptr());
}

test "browser ABI: empty transfer metadata and flush acknowledgments keep memory bounded" {
    const testing = @import("std").testing;
    session = .{};
    const source = "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:ee";
    @memcpy(workspace.source[0..source.len], source);
    @memset(&peer_id, 1);
    try testing.expectEqual(@as(u32, 0), zt_browser_init(source.len, 1000, 0));
    try testing.expectEqual(@as(u32, 3), zt_browser_action());
    try testing.expectEqual(@as(u32, 0), zt_browser_piece_count());
    try testing.expectEqual(@as(u32, 0), session.torrent.piece_count());
    try testing.expectEqualStrings("ZT01", metadata_output[0..4]);
    try testing.expect(zt_browser_metadata_len() > 0);
    try testing.expectEqual(@as(u32, 2), zt_browser_feed(0, 0));
    try testing.expectEqual(@as(u32, 3), zt_browser_action());
    try testing.expectEqual(@as(u32, 1), zt_browser_ack_flush(0, 0));
    try testing.expectEqual(@as(u32, 5), zt_browser_action());
    try testing.expectEqual(@as(u32, 0), zt_browser_metadata_len());
    try testing.expectEqual(@as(u32, 0), zt_browser_piece_len());
    try testing.expectEqual(@as(u32, 0), zt_browser_init(source.len, 1000, 1));
    try testing.expectEqual(@as(u32, 0), zt_browser_ack_flush(1, 1));
    try testing.expectEqual(@as(u32, 4), zt_browser_action());
    try testing.expectEqual(@as(u32, 1), zt_browser_feed(input_bytes_max + 1, 1));
    try testing.expectEqual(@as(u32, 0), zt_browser_metadata_len());
}

test "browser ABI: catalog counters survive failure and reject invalid initialization coherently" {
    const testing = @import("std").testing;
    session = .{};
    const source = "d4:infod6:lengthi3e4:name1:a12:piece lengthi16384e" ++
        "6:pieces20:01234567890123456789ee";
    @memcpy(workspace.source[0..source.len], source);
    @memset(&peer_id, 1);
    try testing.expectEqual(@as(u32, 0), zt_browser_init(source.len, 1000, 0));
    try testing.expectEqual(@as(u64, 3), zt_browser_total_bytes());
    try testing.expectEqual(@as(u32, 1), zt_browser_piece_count());
    try testing.expectEqual(@as(u32, 1), zt_browser_end_input(0));
    try testing.expectEqualStrings("EndOfStream", last_error);
    try testing.expectEqual(@as(u64, 3), zt_browser_total_bytes());
    try testing.expectEqual(@as(u32, 1), zt_browser_piece_count());
    try testing.expectEqual(@as(u32, 0), zt_browser_metadata_len());
    try testing.expectEqual(@as(u32, 1), zt_browser_ack_output(1, 0));
    try testing.expectEqual(@as(u32, 1), zt_browser_init(source.len, 0, 0));
    try testing.expectEqual(@as(u64, 0), zt_browser_total_bytes());
    try testing.expectEqual(@as(u32, 0), zt_browser_piece_count());
    try testing.expectEqual(@as(u32, 1), zt_browser_init(core.source_bytes_max + 1, 1000, 0));
    try testing.expectEqual(@as(u64, 0), zt_browser_total_bytes());
}

export fn zt_browser_resume_ptr() usize {
    const bytes = session.resume_destination();
    return if (bytes.len == 0) 0 else @intFromPtr(bytes.ptr);
}

export fn zt_browser_resume_len() u32 {
    return @intCast(session.resume_destination().len);
}

export fn zt_browser_resume_offset() u64 {
    return session.resume_offset();
}

export fn zt_browser_ack_resume(present: u32, now_ms: u64) u32 {
    if (present > 1) return failed(error.InvalidEngineRequest);
    session.ack_resume(present == 1, now_ms) catch |err| return failed(err);
    return success();
}

export fn zt_browser_resumed_bytes() u64 {
    return session.resumed_bytes;
}

test "browser ABI: magnet so= selections are admitted and hostile indices fail explicitly" {
    const testing = @import("std").testing;
    session = .{};
    metadata_length = 0;
    @memset(&peer_id, 1);
    const hash = "0123456789abcdef0123456789abcdef01234567";
    const selected = "magnet:?xt=urn:btih:" ++ hash ++ "&so=0,2-3";
    @memcpy(workspace.source[0..selected.len], selected);
    try testing.expectEqual(@as(u32, 0), zt_browser_init_magnet(selected.len, 1000, 0));
    try testing.expect(session.files.explicit);
    try testing.expectEqual(@as(u64, 0b1101), session.files.bits);
    _ = zt_browser_cancel();
    _ = zt_browser_ack_output(0, 0);
    const hostile = "magnet:?xt=urn:btih:" ++ hash ++ "&so=64";
    @memcpy(workspace.source[0..hostile.len], hostile);
    try testing.expectEqual(@as(u32, 1), zt_browser_init_magnet(hostile.len, 1000, 0));
    try testing.expectEqualStrings("InvalidFileIndex", last_error);
    const unknown = "magnet:?xt=urn:btih:" ++ hash ++ "&x.pe=1.2.3.4:5";
    @memcpy(workspace.source[0..unknown.len], unknown);
    try testing.expectEqual(@as(u32, 1), zt_browser_init_magnet(unknown.len, 1000, 0));
    try testing.expectEqualStrings("UnsupportedMagnetParameter", last_error);
}
