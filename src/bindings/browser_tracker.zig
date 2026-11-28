const tracker = @import("../tracker/websocket.zig");

var workspace: tracker.Workspace = .{};
var identity_bytes: [60]u8 = undefined;
var identity: tracker.Identity = undefined;
var initialized: bool = false;
var seed_mode: bool = false;
var seed_has_offer: bool = false;
var seed_peer: [20]u8 = undefined;
var seed_offer: [20]u8 = undefined;
var input: [tracker.source_bytes_max]u8 = undefined;
var output: [tracker.source_bytes_max]u8 = undefined;
var decoded: [tracker.sdp_bytes_max]u8 = undefined;
var remote_peer: [20]u8 = @splat(0);
var output_length: u32 = 0;
var result_length: u32 = 0;
var result_kind: u32 = 0;
var interval_ms: u32 = 0;
var last_error: []const u8 = "";

fn reset_result() void {
    output_length = 0;
    result_length = 0;
    result_kind = 0;
    interval_ms = 0;
    remote_peer = @splat(0);
    last_error = "";
}

fn failed(failure: anyerror) u32 {
    reset_result();
    last_error = @errorName(failure);
    return 1;
}

export fn zt_signal_identity_ptr() usize {
    return @intFromPtr(&identity_bytes);
}

export fn zt_signal_input_ptr() usize {
    return @intFromPtr(&input);
}

export fn zt_signal_input_capacity() u32 {
    return input.len;
}

export fn zt_signal_init() u32 {
    reset_result();
    identity = .{
        .info_hash = identity_bytes[0..20].*,
        .peer_id = identity_bytes[20..40].*,
        .offer_id = identity_bytes[40..60].*,
    };
    initialized = true;
    seed_mode = false;
    seed_has_offer = false;
    return 0;
}

export fn zt_signal_seed_init() u32 {
    _ = zt_signal_init();
    seed_mode = true;
    return 0;
}

export fn zt_signal_offer(length: u32, left_bytes: u64) u32 {
    return offer(length, left_bytes);
}

export fn zt_signal_offer_unknown(length: u32) u32 {
    return offer(length, null);
}

fn offer(length: u32, left_bytes: ?u64) u32 {
    reset_result();
    if (!initialized or seed_mode) return failed(error.InvalidEngineRequest);
    if (length > tracker.sdp_bytes_max) return failed(error.InputTooLarge);
    const bytes = tracker.encode_announce(identity, input[0..length], left_bytes, &output) catch |err|
        return failed(err);
    output_length = @intCast(bytes.len);
    return 0;
}

export fn zt_signal_status(event: u32, left_bytes: u64, downloaded_bytes: u64) u32 {
    return status(event, left_bytes, downloaded_bytes);
}

export fn zt_signal_status_unknown(event: u32, downloaded_bytes: u64) u32 {
    return status(event, null, downloaded_bytes);
}

fn status(event: u32, left_bytes: ?u64, downloaded_bytes: u64) u32 {
    reset_result();
    if (!initialized or seed_mode) return failed(error.InvalidEngineRequest);
    const values: tracker.Status = .{
        .event = switch (event) {
            1 => .update,
            2 => .completed,
            3 => .stopped,
            else => return failed(error.InvalidEngineRequest),
        },
        .left_bytes = left_bytes,
        .downloaded_bytes = downloaded_bytes,
    };
    const bytes = tracker.encode_status(identity, values, &output) catch |err| return failed(err);
    output_length = @intCast(bytes.len);
    return 0;
}

export fn zt_signal_reply(length: u32) u32 {
    reset_result();
    if (!initialized or seed_mode) return failed(error.InvalidEngineRequest);
    if (length > input.len) return failed(error.InputTooLarge);
    const reply = tracker.parse_reply(&workspace, input[0..length], identity, &decoded) catch |err|
        return failed(err);
    switch (reply) {
        .ignored => {},
        .update => |update| {
            result_kind = 1;
            interval_ms = update.interval_ms orelse 0;
        },
        .answer => |answer| {
            result_kind = 2;
            result_length = @intCast(answer.sdp.len);
            remote_peer = answer.remote_peer_id;
        },
        .failure => |reason| {
            result_kind = 3;
            result_length = @intCast(reason.len);
        },
    }
    return 0;
}

export fn zt_signal_seed_status(event: u32, uploaded_bytes: u64) u32 {
    reset_result();
    if (!initialized or !seed_mode) return failed(error.InvalidEngineRequest);
    const value: tracker.SeedStatus = .{
        .event = switch (event) {
            1 => .started,
            2 => .update,
            3 => .stopped,
            else => return failed(error.InvalidEngineRequest),
        },
        .uploaded_bytes = uploaded_bytes,
    };
    const bytes = tracker.encode_seed_status(identity, value, &output) catch |err| return failed(err);
    output_length = @intCast(bytes.len);
    return 0;
}

export fn zt_signal_seed_reply(length: u32) u32 {
    reset_result();
    if (!initialized or !seed_mode) return failed(error.InvalidEngineRequest);
    if (length > input.len) return failed(error.InputTooLarge);
    const reply = tracker.parse_seed_reply(&workspace, input[0..length], identity, &decoded) catch |err|
        return failed(err);
    switch (reply) {
        .ignored => {},
        .update => |update| {
            result_kind = 1;
            interval_ms = update.interval_ms orelse 0;
        },
        .failure => |reason| {
            result_kind = 3;
            result_length = @intCast(reason.len);
        },
        .offer => |offer_value| {
            if (seed_has_offer) return 0;
            seed_has_offer = true;
            seed_peer = offer_value.remote_peer_id;
            seed_offer = offer_value.offer_id;
            result_kind = 4;
            result_length = @intCast(offer_value.sdp.len);
        },
    }
    return 0;
}

export fn zt_signal_seed_answer(length: u32, uploaded_bytes: u64) u32 {
    reset_result();
    if (!initialized or !seed_mode) return failed(error.InvalidEngineRequest);
    if (!seed_has_offer) return failed(error.MissingTrackerOffer);
    if (length > tracker.sdp_bytes_max) return failed(error.InputTooLarge);
    const bytes = tracker.encode_answer(identity, .{
        .remote_peer_id = seed_peer,
        .offer_id = seed_offer,
        .sdp = input[0..length],
        .uploaded_bytes = uploaded_bytes,
    }, &output) catch |err| return failed(err);
    output_length = @intCast(bytes.len);
    return 0;
}

export fn zt_signal_output_ptr() usize {
    return if (output_length == 0) 0 else @intFromPtr(&output);
}

export fn zt_signal_output_len() u32 {
    return output_length;
}

export fn zt_signal_result_ptr() usize {
    return if (result_length == 0) 0 else @intFromPtr(&decoded);
}

export fn zt_signal_result_len() u32 {
    return result_length;
}

export fn zt_signal_result_kind() u32 {
    return result_kind;
}

export fn zt_signal_interval_ms() u32 {
    return interval_ms;
}

export fn zt_signal_remote_peer_ptr() usize {
    return if (result_kind == 2) @intFromPtr(&remote_peer) else 0;
}

export fn zt_signal_error_ptr() usize {
    return if (last_error.len == 0) 0 else @intFromPtr(last_error.ptr);
}

export fn zt_signal_error_len() u32 {
    return @intCast(last_error.len);
}

test "browser tracker ABI: identities are owned and malformed input invalidates all results" {
    const testing = @import("std").testing;
    initialized = false;
    try testing.expectEqual(@as(u32, 1), zt_signal_offer(0, 0));
    @memset(identity_bytes[0..20], 'A');
    @memset(identity_bytes[20..40], 'B');
    @memset(identity_bytes[40..60], 'C');
    try testing.expectEqual(@as(u32, 0), zt_signal_init());
    @memset(&identity_bytes, 0);
    const source = "{\"action\":\"announce\",\"info_hash\":\"AAAAAAAAAAAAAAAAAAAA\"," ++
        "\"peer_id\":\"DDDDDDDDDDDDDDDDDDDD\",\"offer_id\":\"CCCCCCCCCCCCCCCCCCCC\"," ++
        "\"answer\":{\"type\":\"answer\",\"sdp\":\"v=0\\r\\n\"}}";
    @memcpy(input[0..source.len], source);
    try testing.expectEqual(@as(u32, 0), zt_signal_reply(source.len));
    try testing.expectEqual(@as(u32, 2), zt_signal_result_kind());
    try testing.expectEqualStrings("v=0\r\n", decoded[0..result_length]);
    try testing.expectEqualStrings("DDDDDDDDDDDDDDDDDDDD", &remote_peer);
    try testing.expectEqual(@as(u32, 1), zt_signal_reply(input.len + 1));
    try testing.expectEqualStrings("InputTooLarge", last_error);
    try testing.expectEqual(@as(u32, 0), zt_signal_result_kind());
    try testing.expectEqual(@as(usize, 0), zt_signal_result_ptr());
    try testing.expectEqual(@as(usize, 0), zt_signal_remote_peer_ptr());
    try testing.expectEqual(@as(u32, 0), zt_signal_output_len());
}

test "browser tracker ABI: lifecycle uses checked counters and never retains stale output" {
    const testing = @import("std").testing;
    try testing.expectEqual(@as(u32, 0), zt_signal_init());
    @memcpy(input[0..5], "v=0\r\n");
    try testing.expectEqual(@as(u32, 0), zt_signal_offer(5, 99));
    try testing.expect(zt_signal_output_len() > 0);
    try testing.expectEqual(@as(u32, 1), zt_signal_status(4, 0, 99));
    try testing.expectEqual(@as(usize, 0), zt_signal_output_ptr());
    try testing.expectEqual(@as(u32, 1), zt_signal_status(2, 0, 9007199254740992));
    try testing.expectEqualStrings("TrackerCounterTooLarge", last_error);
    try testing.expectEqual(@as(u32, 0), zt_signal_status(2, 0, 99));
    try testing.expect(zt_signal_output_len() > 0);
    try testing.expectEqual(@as(u32, 0), zt_signal_error_len());
}
