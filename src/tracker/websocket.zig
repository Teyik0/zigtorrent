const std = @import("std");
pub const json = @import("json.zig");
pub const source_bytes_max = json.bytes_max;
pub const sdp_bytes_max = 32768;
pub const Identity = struct { info_hash: [20]u8, peer_id: [20]u8, offer_id: [20]u8 };
pub const Workspace = struct { json: json.Workspace = .{} };
pub const Answer = struct { remote_peer_id: [20]u8, sdp: []const u8 };
pub const Reply = union(enum) { answer: Answer, update: Update, ignored, failure: []const u8 };
pub const Update = struct { interval_ms: ?u32 = null };
pub const Offer = struct {
    remote_peer_id: [20]u8,
    offer_id: [20]u8,
    sdp: []const u8,
};
pub const SeedReply = union(enum) { offer: Offer, update: Update, ignored, failure: []const u8 };
pub const SeedStatus = struct { event: enum { started, update, stopped }, uploaded_bytes: u64 };
pub const AnswerOptions = struct {
    remote_peer_id: [20]u8,
    offer_id: [20]u8,
    sdp: []const u8,
    uploaded_bytes: u64,
};
pub const Status = struct {
    event: enum { update, completed, stopped },
    left_bytes: ?u64,
    downloaded_bytes: u64,
    uploaded_bytes: u64 = 0,
};

const Writer = struct {
    output: []u8,
    length: usize = 0,

    fn append(self: *Writer, bytes: []const u8) !void {
        if (bytes.len > self.output.len - self.length) return error.OutputTooSmall;
        @memcpy(self.output[self.length..][0..bytes.len], bytes);
        self.length += bytes.len;
    }

    fn binary(self: *Writer, bytes: []const u8) !void {
        const digits = "0123456789abcdef";
        try self.append("\"");
        for (bytes) |byte| {
            try self.append(&.{ '\\', 'u', '0', '0', digits[byte >> 4], digits[byte & 15] });
        }
        try self.append("\"");
    }

    fn string(self: *Writer, bytes: []const u8) !void {
        if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidSdp;
        try self.append("\"");
        for (bytes) |byte| {
            switch (byte) {
                '"' => try self.append("\\\""),
                '\\' => try self.append("\\\\"),
                0...31 => {
                    const digits = "0123456789abcdef";
                    try self.append(&.{
                        '\\',
                        'u',
                        '0',
                        '0',
                        digits[byte >> 4],
                        digits[byte & 15],
                    });
                },
                else => try self.append(&.{byte}),
            }
        }
        try self.append("\"");
    }
};

fn prefix(writer: *Writer, identity: Identity, left_bytes: ?u64, stopped: bool) !void {
    if ((left_bytes orelse 0) > 9007199254740991) return error.TrackerCounterTooLarge;
    try writer.append("{\"action\":\"announce\",\"info_hash\":");
    try writer.binary(&identity.info_hash);
    try writer.append(",\"peer_id\":");
    try writer.binary(&identity.peer_id);
    try writer.append(",\"uploaded\":0,\"downloaded\":0");
    try append_left(writer, left_bytes);
    try writer.append(if (stopped) ",\"event\":\"stopped\"}" else ",\"event\":\"started\"");
}

fn append_left(writer: *Writer, left_bytes: ?u64) !void {
    const known = left_bytes orelse return;
    var digits: [20]u8 = undefined;
    try writer.append(",\"left\":");
    try writer.append(try std.fmt.bufPrint(&digits, "{d}", .{known}));
}

pub fn encode_announce(
    identity: Identity,
    sdp: []const u8,
    left_bytes: ?u64,
    output: []u8,
) ![]const u8 {
    if (sdp.len == 0 or sdp.len > sdp_bytes_max) return error.InvalidSdp;
    var writer: Writer = .{ .output = output };
    try prefix(&writer, identity, left_bytes, false);
    try writer.append(",\"numwant\":1,\"offers\":[{\"offer\":{\"type\":\"offer\",\"sdp\":");
    try writer.string(sdp);
    try writer.append("},\"offer_id\":");
    try writer.binary(&identity.offer_id);
    try writer.append("}]}");
    return output[0..writer.length];
}

pub fn encode_status(identity: Identity, status: Status, output: []u8) ![]const u8 {
    if (status.event == .completed and status.left_bytes == null)
        return error.InvalidTrackerStatus;
    if ((status.left_bytes orelse 0) > 9007199254740991 or
        status.downloaded_bytes > 9007199254740991 or
        status.uploaded_bytes > 9007199254740991) return error.TrackerCounterTooLarge;
    var writer: Writer = .{ .output = output };
    try writer.append("{\"action\":\"announce\",\"info_hash\":");
    try writer.binary(&identity.info_hash);
    try writer.append(",\"peer_id\":");
    try writer.binary(&identity.peer_id);
    try append_left(&writer, status.left_bytes);
    var counters: [128]u8 = undefined;
    const counter_format = ",\"downloaded\":{d},\"uploaded\":{d}";
    try writer.append(try std.fmt.bufPrint(&counters, counter_format, .{
        status.downloaded_bytes,
        status.uploaded_bytes,
    }));
    try writer.append(switch (status.event) {
        .update => ",\"numwant\":0,\"offers\":[]}",
        .completed => ",\"event\":\"completed\"}",
        .stopped => ",\"event\":\"stopped\"}",
    });
    return output[0..writer.length];
}

pub fn encode_stopped(identity: Identity, left_bytes: u64, output: []u8) ![]const u8 {
    return encode_status(identity, .{
        .event = .stopped,
        .left_bytes = left_bytes,
        .downloaded_bytes = 0,
    }, output);
}

fn seed_prefix(writer: *Writer, identity: Identity, uploaded_bytes: u64) !void {
    if (uploaded_bytes > 9007199254740991) return error.TrackerCounterTooLarge;
    try writer.append("{\"action\":\"announce\",\"info_hash\":");
    try writer.binary(&identity.info_hash);
    try writer.append(",\"peer_id\":");
    try writer.binary(&identity.peer_id);
    var counters: [96]u8 = undefined;
    try writer.append(try std.fmt.bufPrint(
        &counters,
        ",\"downloaded\":0,\"left\":0,\"uploaded\":{d}",
        .{uploaded_bytes},
    ));
}

pub fn encode_seed_status(identity: Identity, status: SeedStatus, output: []u8) ![]const u8 {
    var writer: Writer = .{ .output = output };
    try seed_prefix(&writer, identity, status.uploaded_bytes);
    try writer.append(switch (status.event) {
        .started => ",\"event\":\"started\",\"numwant\":0,\"offers\":[]}",
        .update => ",\"numwant\":0,\"offers\":[]}",
        .stopped => ",\"event\":\"stopped\"}",
    });
    return output[0..writer.length];
}

pub fn encode_answer(identity: Identity, options: AnswerOptions, output: []u8) ![]const u8 {
    if (options.sdp.len == 0 or options.sdp.len > sdp_bytes_max) return error.InvalidSdp;
    var writer: Writer = .{ .output = output };
    try seed_prefix(&writer, identity, options.uploaded_bytes);
    try writer.append(",\"to_peer_id\":");
    try writer.binary(&options.remote_peer_id);
    try writer.append(",\"offer_id\":");
    try writer.binary(&options.offer_id);
    try writer.append(",\"answer\":{\"type\":\"answer\",\"sdp\":");
    try writer.string(options.sdp);
    try writer.append("}}");
    return output[0..writer.length];
}

const Fields = struct {
    action: ?u16,
    hash: ?u16,
    peer: ?u16,
    offer_id: ?u16,
    answer: ?u16,
    offer: ?u16,
    failure: ?u16,
};

fn fields(workspace: *Workspace, source: []const u8) !Fields {
    const parser = &workspace.json;
    const names = .{
        "action",
        "info_hash",
        "peer_id",
        "offer_id",
        "answer",
        "offer",
        "failure reason",
        "warning message",
        "interval",
        "min interval",
        "complete",
        "incomplete",
        "tracker id",
        "to_peer_id",
    };
    inline for (names) |name| _ = try json.field(parser, source, 0, name);
    return .{
        .action = try json.field(parser, source, 0, "action"),
        .hash = try json.field(parser, source, 0, "info_hash"),
        .peer = try json.field(parser, source, 0, "peer_id"),
        .offer_id = try json.field(parser, source, 0, "offer_id"),
        .answer = try json.field(parser, source, 0, "answer"),
        .offer = try json.field(parser, source, 0, "offer"),
        .failure = try json.field(parser, source, 0, "failure reason"),
    };
}

fn identity_bytes(workspace: *Workspace, source: []const u8, index: u16) ![20]u8 {
    var bytes: [20]u8 = undefined;
    const decoded = json.decode(source, workspace.json.nodes[index], &bytes, true) catch
        return error.InvalidTrackerIdentity;
    if (decoded.len != 20) return error.InvalidTrackerIdentity;
    return bytes;
}

fn text(workspace: *Workspace, source: []const u8, index: u16, output: []u8) ![]const u8 {
    return json.decode(source, workspace.json.nodes[index], output, false);
}

fn signal(
    workspace: *Workspace,
    source: []const u8,
    index: u16,
    kind: []const u8,
    output: []u8,
) ![]const u8 {
    const type_index = try json.field(&workspace.json, source, index, "type") orelse
        return error.InvalidTrackerReply;
    const sdp_index = try json.field(&workspace.json, source, index, "sdp") orelse
        return error.InvalidTrackerReply;
    var type_bytes: [16]u8 = undefined;
    if (!std.mem.eql(u8, try text(workspace, source, type_index, &type_bytes), kind)) {
        return error.InvalidTrackerReply;
    }
    const decoded = try text(
        workspace,
        source,
        sdp_index,
        output[0..@min(output.len, sdp_bytes_max)],
    );
    if (decoded.len == 0) return error.InvalidSdp;
    return decoded;
}

fn interval(workspace: *Workspace, source: []const u8) !?u32 {
    const preferred = try json.field(&workspace.json, source, 0, "interval");
    const minimum = try json.field(&workspace.json, source, 0, "min interval");
    var value: ?u32 = null;
    for ([_]?u16{ minimum, preferred }) |optional| {
        const index = optional orelse continue;
        const node = workspace.json.nodes[index];
        if (node.kind != .scalar) return error.InvalidTrackerInterval;
        const bytes = source[node.start..node.end];
        for (bytes) |byte| {
            if (!std.ascii.isDigit(byte)) return error.InvalidTrackerInterval;
        }
        const seconds = std.fmt.parseInt(u32, bytes, 10) catch
            return error.InvalidTrackerInterval;
        if (seconds == 0 or seconds > 86400) return error.InvalidTrackerInterval;
        value = @max(value orelse 0, seconds * 1000);
    }
    return value;
}

pub fn parse_reply(
    workspace: *Workspace,
    source: []const u8,
    identity: Identity,
    decoded_sdp: []u8,
) !Reply {
    try json.parse(&workspace.json, source);
    const values = try fields(workspace, source);
    var action: [16]u8 = undefined;
    const action_index = values.action orelse return error.InvalidTrackerReply;
    if (!std.mem.eql(u8, try text(workspace, source, action_index, &action), "announce")) {
        return .ignored;
    }
    if (values.hash) |index| {
        if (!std.mem.eql(u8, &try identity_bytes(workspace, source, index), &identity.info_hash)) {
            return .ignored;
        }
    } else if (values.failure == null) return error.InvalidTrackerReply;
    if (values.failure) |index| {
        return .{ .failure = try text(
            workspace,
            source,
            index,
            decoded_sdp[0..@min(decoded_sdp.len, 256)],
        ) };
    }
    if (values.answer != null and values.offer != null) return error.InvalidTrackerReply;
    if (values.answer == null and values.offer == null) {
        return .{ .update = .{ .interval_ms = try interval(workspace, source) } };
    }
    const peer = try identity_bytes(
        workspace,
        source,
        values.peer orelse return error.InvalidTrackerReply,
    );
    const offer_id = try identity_bytes(
        workspace,
        source,
        values.offer_id orelse return error.InvalidTrackerReply,
    );
    const sdp = try signal(
        workspace,
        source,
        values.answer orelse values.offer.?,
        if (values.answer != null) "answer" else "offer",
        decoded_sdp,
    );
    if (values.offer != null or std.mem.eql(u8, &peer, &identity.peer_id) or
        !std.mem.eql(u8, &offer_id, &identity.offer_id)) return .ignored;
    return .{ .answer = .{ .remote_peer_id = peer, .sdp = sdp } };
}

pub fn parse_seed_reply(
    workspace: *Workspace,
    source: []const u8,
    identity: Identity,
    decoded_sdp: []u8,
) !SeedReply {
    return switch (try parse_reply(workspace, source, identity, decoded_sdp)) {
        .answer => .ignored,
        .update => |update| .{ .update = update },
        .failure => |reason| .{ .failure = reason },
        .ignored => try incoming_offer(workspace, source, identity, decoded_sdp),
    };
}

fn incoming_offer(
    workspace: *Workspace,
    source: []const u8,
    identity: Identity,
    decoded_sdp: []u8,
) !SeedReply {
    const values = try fields(workspace, source);
    const offer_index = values.offer orelse return .ignored;
    var action: [16]u8 = undefined;
    const action_index = values.action orelse return error.InvalidTrackerReply;
    if (!std.mem.eql(u8, try text(workspace, source, action_index, &action), "announce"))
        return .ignored;
    const hash_index = values.hash orelse return error.InvalidTrackerReply;
    const hash = try identity_bytes(workspace, source, hash_index);
    if (!std.mem.eql(u8, &hash, &identity.info_hash)) return .ignored;
    const peer_index = values.peer orelse return error.InvalidTrackerReply;
    const peer = try identity_bytes(workspace, source, peer_index);
    if (std.mem.eql(u8, &peer, &identity.peer_id)) return .ignored;
    const offer_id_index = values.offer_id orelse return error.InvalidTrackerReply;
    return .{ .offer = .{
        .remote_peer_id = peer,
        .offer_id = try identity_bytes(workspace, source, offer_id_index),
        .sdp = try signal(workspace, source, offer_index, "offer", decoded_sdp),
    } };
}

const test_identity: Identity = .{
    .info_hash = @as([20]u8, @splat(0)),
    .peer_id = @as([20]u8, @splat(255)),
    .offer_id = @as([20]u8, @splat(128)),
};

fn test_reply(identity: Identity, peer: [20]u8, sdp: []const u8, output: []u8) ![]const u8 {
    var writer: Writer = .{ .output = output };
    try writer.append("{\"action\":\"announce\",\"info_hash\":");
    try writer.binary(&identity.info_hash);
    try writer.append(",\"peer_id\":");
    try writer.binary(&peer);
    try writer.append(",\"offer_id\":");
    try writer.binary(&identity.offer_id);
    try writer.append(",\"answer\":{\"type\":\"answer\",\"sdp\":");
    try writer.string(sdp);
    try writer.append("}}");
    return output[0..writer.length];
}

test "websocket tracker: binary identities and Unicode SDP roundtrip without allocation" {
    var workspace: Workspace = .{};
    var encoded: [2048]u8 = undefined;
    var decoded: [256]u8 = undefined;
    const sdp = "v=0\r\na=unicode:é😀\r\n\"\\";
    const reply = try parse_reply(&workspace, try test_reply(
        test_identity,
        @as([20]u8, @splat(129)),
        sdp,
        &encoded,
    ), test_identity, &decoded);
    try std.testing.expectEqualSlices(u8, sdp, reply.answer.sdp);
    try std.testing.expectEqualSlices(
        u8,
        &(@as([20]u8, @splat(129))),
        &reply.answer.remote_peer_id,
    );
    const announce = try encode_announce(test_identity, sdp, 123, &encoded);
    try json.parse(&workspace.json, announce);
    const offers = (try json.field(&workspace.json, announce, 0, "offers")).?;
    try std.testing.expectEqual(json.Kind.array, workspace.json.nodes[offers].kind);
    const stopped = try encode_stopped(test_identity, 0, &encoded);
    try json.parse(&workspace.json, stopped);
    try std.testing.expectEqual(null, try json.field(&workspace.json, stopped, 0, "offers"));
}

test "websocket tracker: other swarms unknown offers and self responses are ignored" {
    var workspace: Workspace = .{};
    var encoded: [2048]u8 = undefined;
    var decoded: [256]u8 = undefined;
    var other = test_identity;
    other.info_hash[0] = 1;
    const reply = try test_reply(other, @as([20]u8, @splat(2)), "v=0", &encoded);
    try std.testing.expectEqual(Reply.ignored, try parse_reply(
        &workspace,
        reply,
        test_identity,
        &decoded,
    ));
    other = test_identity;
    other.offer_id[19] = 1;
    const unknown = try test_reply(other, @as([20]u8, @splat(2)), "v=0", &encoded);
    try std.testing.expectEqual(Reply.ignored, try parse_reply(
        &workspace,
        unknown,
        test_identity,
        &decoded,
    ));
    const self = try test_reply(test_identity, test_identity.peer_id, "v=0", &encoded);
    try std.testing.expectEqual(Reply.ignored, try parse_reply(
        &workspace,
        self,
        test_identity,
        &decoded,
    ));
}

test "websocket tracker: global failures known duplicate escaped keys and update" {
    var workspace: Workspace = .{};
    var decoded: [256]u8 = undefined;
    const failure = try parse_reply(
        &workspace,
        "{\"action\":\"announce\",\"failure reason\":\"denied\"}",
        test_identity,
        &decoded,
    );
    try std.testing.expectEqualStrings("denied", failure.failure);
    try std.testing.expectError(error.DuplicateField, parse_reply(
        &workspace,
        "{\"action\":\"announce\",\"\\u0061ction\":\"announce\"}",
        test_identity,
        &decoded,
    ));
    var encoded: [1024]u8 = undefined;
    const update = try encode_stopped(test_identity, 0, &encoded);
    try std.testing.expectEqual(@as(?u32, null), (try parse_reply(
        &workspace,
        update,
        test_identity,
        &decoded,
    )).update.interval_ms);
}

test "websocket tracker: encoding limits and decoded capacity fail explicitly" {
    var encoded: [1024]u8 = undefined;
    try std.testing.expectError(error.TrackerCounterTooLarge, encode_stopped(
        test_identity,
        9007199254740992,
        &encoded,
    ));
    try std.testing.expectError(
        error.OutputTooSmall,
        encode_stopped(test_identity, 0, encoded[0..1]),
    );
    try std.testing.expectError(error.InvalidSdp, encode_announce(test_identity, "", 0, &encoded));
    try std.testing.expectError(
        error.InvalidSdp,
        encode_announce(test_identity, "\xff", 0, &encoded),
    );
    var workspace: Workspace = .{};
    var decoded: [2]u8 = undefined;
    const reply = try test_reply(test_identity, @as([20]u8, @splat(1)), "v=0", &encoded);
    try std.testing.expectError(error.OutputTooSmall, parse_reply(
        &workspace,
        reply,
        test_identity,
        &decoded,
    ));
}

test "websocket tracker: lifecycle counters intervals and inbound offers are validated" {
    var workspace: Workspace = .{};
    var encoded: [4096]u8 = undefined;
    var decoded: [256]u8 = undefined;
    const status = try encode_status(test_identity, .{
        .event = .update,
        .left_bytes = 42,
        .downloaded_bytes = 15,
        .uploaded_bytes = 3,
    }, &encoded);
    try json.parse(&workspace.json, status);
    try std.testing.expectEqual(null, try json.field(&workspace.json, status, 0, "event"));
    const completed = try encode_status(test_identity, .{
        .event = .completed,
        .left_bytes = 0,
        .downloaded_bytes = 57,
    }, &encoded);
    try json.parse(&workspace.json, completed);
    try std.testing.expectEqual(null, try json.field(&workspace.json, completed, 0, "offers"));
    var writer: Writer = .{ .output = &encoded };
    try writer.append("{\"action\":\"announce\",\"interval\":30,\"info_hash\":");
    try writer.binary(&test_identity.info_hash);
    try writer.append("}");
    const update = try parse_reply(&workspace, encoded[0..writer.length], test_identity, &decoded);
    try std.testing.expectEqual(@as(?u32, 30000), update.update.interval_ms);
    const bad = [_][]const u8{ "0", "86401", "1.0", "1e1", "-1", "\"30\"", "null" };
    for (bad) |seconds| {
        writer.length = 0;
        try writer.append("{\"action\":\"announce\",\"interval\":");
        try writer.append(seconds);
        try writer.append(",\"info_hash\":");
        try writer.binary(&test_identity.info_hash);
        try writer.append("}");
        try std.testing.expectError(error.InvalidTrackerInterval, parse_reply(
            &workspace,
            encoded[0..writer.length],
            test_identity,
            &decoded,
        ));
    }
    try std.testing.expectError(error.TrackerCounterTooLarge, encode_status(test_identity, .{
        .event = .completed,
        .left_bytes = 0,
        .downloaded_bytes = 9007199254740992,
    }, &encoded));
}

fn fuzz_reply(_: void, smith: *std.testing.Smith) !void {
    var workspace: Workspace = .{};
    var buffer: [1024]u8 = undefined;
    var decoded: [256]u8 = undefined;
    const source = buffer[0..smith.slice(&buffer)];
    _ = parse_reply(&workspace, source, test_identity, &decoded) catch return;
}

test "websocket tracker: bounded hostile reply fuzz" {
    try std.testing.fuzz({}, fuzz_reply, .{});
}

test "websocket tracker: binary octets raw UTF8 incoming offers and nested duplicates" {
    var workspace: Workspace = .{};
    var encoded: [2048]u8 = undefined;
    var decoded: [256]u8 = undefined;
    var writer: Writer = .{ .output = &encoded };
    try writer.append("{\"action\":\"announce\",\"info_hash\":");
    try writer.binary(&test_identity.info_hash);
    try writer.append(",\"peer_id\":");
    try writer.binary(&@as([20]u8, @splat(1)));
    try writer.append(",\"offer_id\":");
    try writer.binary(&test_identity.offer_id);
    try writer.append(",\"offer\":{\"type\":\"offer\",\"sdp\":\"v=0\"}}");
    try std.testing.expectEqual(Reply.ignored, try parse_reply(
        &workspace,
        encoded[0..writer.length],
        test_identity,
        &decoded,
    ));
    var octets: [256]u8 = undefined;
    for (&octets, 0..) |*byte, index| byte.* = @intCast(index);
    writer.length = 0;
    try writer.binary(&octets);
    try json.parse(&workspace.json, encoded[0..writer.length]);
    try std.testing.expectEqualSlices(u8, &octets, try json.decode(
        encoded[0..writer.length],
        workspace.json.nodes[0],
        &decoded,
        true,
    ));
    const raw = "\"ÿ\"";
    try json.parse(&workspace.json, raw);
    try std.testing.expectEqualSlices(u8, &.{255}, try json.decode(
        raw,
        workspace.json.nodes[0],
        &decoded,
        true,
    ));
    const nested = "{\"type\":\"answer\",\"type\":\"answer\",\"sdp\":\"v=0\"}";
    try json.parse(&workspace.json, nested);
    try std.testing.expectError(error.DuplicateField, signal(
        &workspace,
        nested,
        0,
        "answer",
        &decoded,
    ));
}

test "websocket tracker: SDP quotas and every reply truncation reject before publication" {
    var workspace: Workspace = .{};
    var source: [65536]u8 = undefined;
    var decoded: [sdp_bytes_max]u8 = undefined;
    const sdp: [sdp_bytes_max + 1]u8 = @splat('a');
    _ = try encode_announce(test_identity, sdp[0..sdp_bytes_max], 0, &source);
    try std.testing.expectError(error.InvalidSdp, encode_announce(test_identity, &sdp, 0, &source));
    const reply = try test_reply(test_identity, @as([20]u8, @splat(1)), "v=0", &source);
    for (0..reply.len) |length| {
        if (parse_reply(&workspace, reply[0..length], test_identity, &decoded)) |_| {
            return error.TruncatedReplyAccepted;
        } else |_| {}
    }
    _ = try parse_reply(&workspace, reply, test_identity, &decoded);
}

test "websocket tracker: unknown payload length omits left rather than announcing a seeder" {
    var workspace: Workspace = .{};
    var output: [2048]u8 = undefined;
    const announce = try encode_announce(test_identity, "v=0", null, &output);
    try json.parse(&workspace.json, announce);
    try std.testing.expectEqual(null, try json.field(&workspace.json, announce, 0, "left"));
    for ([_]Status{ .{
        .event = .update,
        .left_bytes = null,
        .downloaded_bytes = 123,
        .uploaded_bytes = 7,
    }, .{
        .event = .stopped,
        .left_bytes = null,
        .downloaded_bytes = 123,
        .uploaded_bytes = 7,
    } }) |status| {
        const encoded = try encode_status(test_identity, status, &output);
        try json.parse(&workspace.json, encoded);
        try std.testing.expectEqual(null, try json.field(&workspace.json, encoded, 0, "left"));
        const downloaded = (try json.field(&workspace.json, encoded, 0, "downloaded")).?;
        const uploaded = (try json.field(&workspace.json, encoded, 0, "uploaded")).?;
        const download_node = workspace.json.nodes[downloaded];
        const upload_node = workspace.json.nodes[uploaded];
        try std.testing.expectEqualStrings("123", encoded[download_node.start..download_node.end]);
        try std.testing.expectEqualStrings("7", encoded[upload_node.start..upload_node.end]);
    }
    try std.testing.expectError(error.InvalidTrackerStatus, encode_status(test_identity, .{
        .event = .completed,
        .left_bytes = null,
        .downloaded_bytes = 0,
    }, &output));
}

fn responder_offer(identity: Identity, peer: [20]u8, sdp: []const u8, output: []u8) ![]const u8 {
    var writer: Writer = .{ .output = output };
    try writer.append("{\"action\":\"announce\",\"info_hash\":");
    try writer.binary(&identity.info_hash);
    try writer.append(",\"peer_id\":");
    try writer.binary(&peer);
    try writer.append(",\"offer_id\":");
    try writer.binary(&identity.offer_id);
    try writer.append(",\"offer\":{\"type\":\"offer\",\"sdp\":");
    try writer.string(sdp);
    try writer.append("}}");
    return output[0..writer.length];
}

test "websocket seed: foreign offers retain IDs and ignore wrong swarm self answers" {
    var workspace: Workspace = .{};
    var source: [2048]u8 = undefined;
    var decoded: [256]u8 = undefined;
    var remote = test_identity;
    remote.offer_id = @splat(42);
    const peer: [20]u8 = @splat(129);
    const sdp = "v=0\r\na=unicode:é😀\\\"";
    var incoming = try responder_offer(remote, peer, sdp, &source);
    const reply = try parse_seed_reply(&workspace, incoming, test_identity, &decoded);
    try std.testing.expectEqualSlices(u8, &peer, &reply.offer.remote_peer_id);
    try std.testing.expectEqualSlices(u8, &remote.offer_id, &reply.offer.offer_id);
    try std.testing.expectEqualStrings(sdp, reply.offer.sdp);
    remote.info_hash[0] ^= 1;
    incoming = try responder_offer(remote, peer, sdp, &source);
    try std.testing.expectEqual(SeedReply.ignored, try parse_seed_reply(
        &workspace,
        incoming,
        test_identity,
        &decoded,
    ));
    incoming = try responder_offer(test_identity, test_identity.peer_id, sdp, &source);
    try std.testing.expectEqual(SeedReply.ignored, try parse_seed_reply(
        &workspace,
        incoming,
        test_identity,
        &decoded,
    ));
    incoming = try test_reply(test_identity, peer, sdp, &source);
    try std.testing.expectEqual(SeedReply.ignored, try parse_seed_reply(
        &workspace,
        incoming,
        test_identity,
        &decoded,
    ));
}

test "websocket seed: responder raw Unicode binary identities and known duplicates" {
    var workspace: Workspace = .{};
    var decoded: [256]u8 = undefined;
    const identity: Identity = .{
        .info_hash = @splat('A'),
        .peer_id = @splat('B'),
        .offer_id = @splat('C'),
    };
    const source = "{\"action\":\"announce\",\"info_hash\":\"AAAAAAAAAAAAAAAAAAAA\"," ++
        "\"peer_id\":\"éééééééééééééééééééé\"," ++
        "\"offer_id\":\"ÿÿÿÿÿÿÿÿÿÿÿÿÿÿÿÿÿÿÿÿ\"," ++
        "\"offer\":{\"type\":\"offer\",\"sdp\":\"v=0\\uD83D\\uDE00\"}}";
    const reply = try parse_seed_reply(&workspace, source, identity, &decoded);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(0xe9)), &reply.offer.remote_peer_id);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(0xff)), &reply.offer.offer_id);
    try std.testing.expectEqualStrings("v=0😀", reply.offer.sdp);
    const duplicates = [_][]const u8{
        "{\"action\":\"announce\",\"\\u0061ction\":\"announce\"}",
        "{\"action\":\"announce\",\"offer_id\":\"a\",\"offer_id\":\"b\"}",
        "{\"action\":\"announce\",\"peer_id\":\"a\",\"peer_id\":\"b\"}",
    };
    for (duplicates) |duplicate| {
        try std.testing.expectError(error.DuplicateField, parse_seed_reply(
            &workspace,
            duplicate,
            identity,
            &decoded,
        ));
    }
}

const golden_zero_id = "\\u0000\\u0000\\u0000\\u0000\\u0000" ++
    "\\u0000\\u0000\\u0000\\u0000\\u0000" ++
    "\\u0000\\u0000\\u0000\\u0000\\u0000" ++
    "\\u0000\\u0000\\u0000\\u0000\\u0000";
const golden_seed_prefix = "{\"action\":\"announce\",\"info_hash\":\"" ++ golden_zero_id ++
    "\",\"peer_id\":\"" ++ golden_zero_id ++ "\",\"downloaded\":0,\"left\":0,\"uploaded\":";

test "websocket seed: status and answer exact wire goldens preserve counters and routing" {
    const identity: Identity = .{
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .offer_id = @splat(0),
    };
    var output: [2048]u8 = undefined;
    try std.testing.expectEqualStrings(golden_seed_prefix ++
        "7,\"event\":\"started\",\"numwant\":0,\"offers\":[]}", try encode_seed_status(identity, .{
        .event = .started,
        .uploaded_bytes = 7,
    }, &output));
    try std.testing.expectEqualStrings(golden_seed_prefix ++
        "8,\"numwant\":0,\"offers\":[]}", try encode_seed_status(
        identity,
        .{ .event = .update, .uploaded_bytes = 8 },
        &output,
    ));
    const stopped_expected = golden_seed_prefix ++ "9,\"event\":\"stopped\"}";
    try std.testing.expectEqualStrings(stopped_expected, try encode_seed_status(identity, .{
        .event = .stopped,
        .uploaded_bytes = 9,
    }, &output));
    const expected = golden_seed_prefix ++ "10,\"to_peer_id\":\"" ++ golden_zero_id ++
        "\",\"offer_id\":\"" ++ golden_zero_id ++
        "\",\"answer\":{\"type\":\"answer\",\"sdp\":\"v=0\\u000d\\u000aé😀\\\"\\\\\"}}";
    try std.testing.expectEqualStrings(expected, try encode_answer(identity, .{
        .remote_peer_id = @splat(0),
        .offer_id = @splat(0),
        .sdp = "v=0\r\né😀\"\\",
        .uploaded_bytes = 10,
    }, &output));
}

test "websocket seed: responder capacities malformed offers and unsafe counters fail explicitly" {
    var workspace: Workspace = .{};
    var source: [2048]u8 = undefined;
    var output: [2048]u8 = undefined;
    var short: [2]u8 = undefined;
    const valid = try responder_offer(test_identity, @as([20]u8, @splat(1)), "v=0", &source);
    try std.testing.expectError(error.OutputTooSmall, parse_seed_reply(
        &workspace,
        valid,
        test_identity,
        &short,
    ));
    try std.testing.expectError(error.TrackerCounterTooLarge, encode_seed_status(test_identity, .{
        .event = .update,
        .uploaded_bytes = 9007199254740992,
    }, &output));
    try std.testing.expectError(error.TrackerCounterTooLarge, encode_answer(test_identity, .{
        .remote_peer_id = @splat(1),
        .offer_id = @splat(2),
        .sdp = "v=0",
        .uploaded_bytes = 9007199254740992,
    }, &output));
    try std.testing.expectError(error.InvalidSdp, encode_answer(test_identity, .{
        .remote_peer_id = @splat(1),
        .offer_id = @splat(2),
        .sdp = "",
        .uploaded_bytes = 0,
    }, &output));
    try std.testing.expectError(error.OutputTooSmall, encode_answer(test_identity, .{
        .remote_peer_id = @splat(1),
        .offer_id = @splat(2),
        .sdp = "v=0",
        .uploaded_bytes = 0,
    }, &short));
    const max = try encode_seed_status(test_identity, .{
        .event = .update,
        .uploaded_bytes = 9007199254740991,
    }, &output);
    try std.testing.expect(std.mem.indexOf(u8, max, "9007199254740991") != null);
}

fn fuzz_seed_responder(_: void, smith: *std.testing.Smith) !void {
    var workspace: Workspace = .{};
    var source: [2048]u8 = undefined;
    var decoded: [sdp_bytes_max]u8 = undefined;
    const valid = try responder_offer(test_identity, @as([20]u8, @splat(1)), "v=0😀", &source);
    const length = if (smith.value(bool)) smith.slice(&source) else blk: {
        const count = smith.index(5);
        for (0..count) |_| source[smith.index(valid.len)] = smith.value(u8);
        break :blk valid.len;
    };
    const reply = parse_seed_reply(&workspace, source[0..length], test_identity, &decoded) catch
        return;
    if (reply == .offer) {
        try std.testing.expect(reply.offer.sdp.len > 0);
        try std.testing.expect(reply.offer.sdp.len <= sdp_bytes_max);
        try std.testing.expect(!std.mem.eql(
            u8,
            &test_identity.peer_id,
            &reply.offer.remote_peer_id,
        ));
    }
}

test "websocket seed: valid offers and hostile mutations responder fuzz" {
    try std.testing.fuzz({}, fuzz_seed_responder, .{});
}

test "websocket seed: malformed offer type nested duplicates and empty SDP are rejected" {
    var workspace: Workspace = .{};
    var decoded: [256]u8 = undefined;
    const identity: Identity = .{
        .info_hash = @splat('A'),
        .peer_id = @splat('B'),
        .offer_id = @splat('C'),
    };
    const prefix_bytes = "{\"action\":\"announce\",\"info_hash\":\"AAAAAAAAAAAAAAAAAAAA\"," ++
        "\"peer_id\":\"DDDDDDDDDDDDDDDDDDDD\",\"offer_id\":\"CCCCCCCCCCCCCCCCCCCC\",";
    try std.testing.expectError(error.InvalidTrackerReply, parse_seed_reply(
        &workspace,
        prefix_bytes ++ "\"offer\":{\"type\":\"answer\",\"sdp\":\"v=0\"}}",
        identity,
        &decoded,
    ));
    try std.testing.expectError(error.DuplicateField, parse_seed_reply(
        &workspace,
        prefix_bytes ++ "\"offer\":{\"type\":\"offer\",\"type\":\"offer\",\"sdp\":\"v=0\"}}",
        identity,
        &decoded,
    ));
    try std.testing.expectError(error.InvalidSdp, parse_seed_reply(
        &workspace,
        prefix_bytes ++ "\"offer\":{\"type\":\"offer\",\"sdp\":\"\"}}",
        identity,
        &decoded,
    ));
}
