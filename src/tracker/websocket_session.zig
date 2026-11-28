const std = @import("std");
const in_place = @import("../io/in_place.zig");
pub const codec = @import("websocket.zig");
const sdp = @import("../net/webrtc/sdp.zig");

pub const interval_ms_default = 120000;
pub const negotiation_ms_max = 60000;
pub const State = enum { idle, offering, seeding, negotiated, stopped, failed };
pub const Counters = struct {
    left_bytes: ?u64,
    downloaded_bytes: u64 = 0,
    uploaded_bytes: u64 = 0,
};
pub const Event = union(enum) {
    update,
    ignored,
    busy,
    offer: codec.Offer,
    answer: codec.Answer,
    failure: []const u8,
};
pub const Workspace = struct {
    parser: codec.Workspace = .{},
    decoded: [sdp.bytes_max]u8 = undefined,
    offer: [sdp.bytes_max]u8 = undefined,
};

pub const Session = struct {
    identity: codec.Identity,
    workspace: *Workspace,
    state: State = .idle,
    counters: Counters = .{ .left_bytes = null },
    interval_ms: u32 = interval_ms_default,
    next_announce_ms: u64 = 0,
    negotiation_deadline_ms: ?u64 = null,
    last_now_ms: u64 = 0,
    offer_length: u32 = 0,
    pending: ?struct { peer_id: [20]u8, offer_id: [20]u8 } = null,
    loaned: bool = false,
    completed: bool = false,

    pub fn init(identity: codec.Identity, workspace: *Workspace) Session {
        return .{ .identity = identity, .workspace = workspace };
    }

    pub fn start_offer(self: *Session, source: []const u8, options: struct {
        now_ms: u64,
        timeout_ms: u32,
        left_bytes: ?u64,
    }, output: []u8) ![]const u8 {
        if (self.state != .idle) return error.TrackerSessionStarted;
        try self.check_time(options.now_ms);
        const expires = try negotiation_end(options.now_ms, options.timeout_ms);
        const next = try next_time(options.now_ms, self.interval_ms);
        var description = try sdp.parse(source, .offer);
        defer erase_description(&description);
        try self.check_buffers(source, output);
        const encoded = try codec.encode_announce(
            self.identity,
            source,
            options.left_bytes,
            output,
        );
        @memcpy(self.workspace.offer[0..source.len], source);
        self.offer_length = @intCast(source.len);
        self.counters.left_bytes = options.left_bytes;
        self.next_announce_ms = next;
        self.negotiation_deadline_ms = expires;
        self.state = .offering;
        return encoded;
    }

    pub fn start_seed(self: *Session, now_ms: u64, output: []u8) ![]const u8 {
        if (self.state != .idle) return error.TrackerSessionStarted;
        try self.check_time(now_ms);
        try self.check_buffers(&.{}, output);
        const next = try next_time(now_ms, self.interval_ms);
        const encoded = try codec.encode_seed_status(self.identity, .{
            .event = .started,
            .uploaded_bytes = 0,
        }, output);
        self.counters.left_bytes = 0;
        self.next_announce_ms = next;
        self.state = .seeding;
        return encoded;
    }

    pub fn receive(self: *Session, source: []const u8, now_ms: u64) !Event {
        try self.check_live(now_ms);
        if (self.loaned) return error.TrackerEventBorrowed;
        try self.check_buffers(source, &.{});
        const reply = try codec.parse_seed_reply(
            &self.workspace.parser,
            source,
            self.identity,
            &self.workspace.decoded,
        );
        switch (reply) {
            .update => |status| {
                if (status.interval_ms) |interval_ms| self.interval_ms = interval_ms;
                self.next_announce_ms = try next_time(now_ms, self.interval_ms);
                return .update;
            },
            .failure => |reason| {
                self.state = .failed;
                self.erase_offer();
                self.loaned = true;
                return .{ .failure = reason };
            },
            .offer => |offer| return self.accept_offer(offer, now_ms),
            .ignored => {},
        }
        if (self.state != .offering) return .ignored;
        const response = try codec.parse_reply(
            &self.workspace.parser,
            source,
            self.identity,
            &self.workspace.decoded,
        );
        if (response != .answer) return .ignored;
        try self.validate_pair(response.answer.sdp);
        self.state = .negotiated;
        self.erase_offer();
        self.loaned = true;
        return .{ .answer = response.answer };
    }

    fn accept_offer(self: *Session, offer: codec.Offer, now_ms: u64) !Event {
        if (self.state != .seeding) return .ignored;
        if (self.pending != null) return .busy;
        var description = try sdp.parse(offer.sdp, .offer);
        defer erase_description(&description);
        @memcpy(self.workspace.offer[0..offer.sdp.len], offer.sdp);
        self.offer_length = @intCast(offer.sdp.len);
        self.pending = .{ .peer_id = offer.remote_peer_id, .offer_id = offer.offer_id };
        self.negotiation_deadline_ms = try next_time(now_ms, negotiation_ms_max);
        self.loaned = true;
        return .{ .offer = offer };
    }

    pub fn answer(self: *Session, source: []const u8, now_ms: u64, output: []u8) ![]const u8 {
        try self.check_live(now_ms);
        if (self.state != .seeding) return error.TrackerNotSeeding;
        const pending = self.pending orelse return error.TrackerNoOffer;
        try self.check_buffers(source, output);
        try self.validate_pair(source);
        const encoded = try codec.encode_answer(self.identity, .{
            .remote_peer_id = pending.peer_id,
            .offer_id = pending.offer_id,
            .sdp = source,
            .uploaded_bytes = self.counters.uploaded_bytes,
        }, output);
        self.state = .negotiated;
        self.erase_offer();
        return encoded;
    }

    fn validate_pair(self: *Session, source: []const u8) !void {
        var offer = try sdp.parse(self.workspace.offer[0..self.offer_length], .offer);
        defer erase_description(&offer);
        var reply = try sdp.parse(source, .answer);
        defer erase_description(&reply);
        try sdp.validate_answer(&offer, &reply);
    }

    pub fn decline(self: *Session) !void {
        if (self.state != .seeding or self.pending == null) return error.TrackerNoOffer;
        self.erase_offer();
        if (self.loaned) try self.release();
    }

    pub fn release(self: *Session) !void {
        if (!self.loaned) return error.TrackerNoEvent;
        std.crypto.secureZero(u8, &self.workspace.decoded);
        self.loaned = false;
    }

    pub fn update(self: *Session, counters: Counters, options: struct {
        now_ms: u64,
        completed: bool = false,
    }, output: []u8) ![]const u8 {
        try self.check_live(options.now_ms);
        try self.check_counters(counters);
        if (options.completed and (counters.left_bytes != 0 or self.completed))
            return error.InvalidTrackerStatus;
        try self.check_buffers(&.{}, output);
        const next = try next_time(options.now_ms, self.interval_ms);
        const encoded = try codec.encode_status(self.identity, .{
            .event = if (options.completed) .completed else .update,
            .left_bytes = counters.left_bytes,
            .downloaded_bytes = counters.downloaded_bytes,
            .uploaded_bytes = counters.uploaded_bytes,
        }, output);
        self.counters = counters;
        self.completed = self.completed or options.completed;
        self.next_announce_ms = next;
        return encoded;
    }

    pub fn stop(self: *Session, now_ms: u64, output: []u8) ![]const u8 {
        if (self.state == .idle or self.state == .stopped or self.state == .failed)
            return error.TrackerSessionClosed;
        try self.check_time(now_ms);
        try self.check_buffers(&.{}, output);
        const encoded = try codec.encode_status(self.identity, .{
            .event = .stopped,
            .left_bytes = self.counters.left_bytes,
            .downloaded_bytes = self.counters.downloaded_bytes,
            .uploaded_bytes = self.counters.uploaded_bytes,
        }, output);
        self.cancel();
        return encoded;
    }

    pub fn due(self: *Session, now_ms: u64) !bool {
        try self.check_live(now_ms);
        return now_ms >= self.next_announce_ms;
    }

    pub fn cancel(self: *Session) void {
        self.erase_offer();
        std.crypto.secureZero(u8, std.mem.asBytes(self.workspace));
        self.loaned = false;
        self.state = .stopped;
    }

    fn erase_offer(self: *Session) void {
        std.crypto.secureZero(u8, &self.workspace.offer);
        self.offer_length = 0;
        self.pending = null;
        self.negotiation_deadline_ms = null;
    }

    fn check_live(self: *Session, now_ms: u64) !void {
        if (self.state == .idle or self.state == .stopped or self.state == .failed)
            return error.TrackerSessionClosed;
        try self.check_time(now_ms);
        if (self.negotiation_deadline_ms) |deadline| {
            if (now_ms >= deadline) {
                self.state = .failed;
                self.erase_offer();
                std.crypto.secureZero(u8, &self.workspace.decoded);
                self.loaned = false;
                return error.TrackerNegotiationTimeout;
            }
        }
    }

    fn check_time(self: *Session, now_ms: u64) !void {
        if (now_ms < self.last_now_ms) return error.TrackerClockRegressed;
        self.last_now_ms = now_ms;
    }

    fn check_counters(self: *const Session, counters: Counters) !void {
        if (self.completed and counters.left_bytes != 0) return error.InvalidTrackerStatus;
        if (counters.downloaded_bytes < self.counters.downloaded_bytes or
            counters.uploaded_bytes < self.counters.uploaded_bytes)
            return error.TrackerCounterRegressed;
        if (self.counters.left_bytes != null and counters.left_bytes == null)
            return error.TrackerLengthForgotten;
    }

    fn check_buffers(self: *const Session, source: []const u8, output: []u8) !void {
        const workspace = std.mem.asBytes(self.workspace);
        const state = std.mem.asBytes(self);
        if (overlap(source, workspace) or overlap(output, workspace) or
            overlap(source, state) or overlap(output, state) or overlap(source, output))
            return error.TrackerAliasedBuffer;
    }
};

fn overlap(a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    const first = @intFromPtr(a.ptr);
    const second = @intFromPtr(b.ptr);
    return if (first >= second) first - second < b.len else second - first < a.len;
}

fn next_time(now_ms: u64, interval_ms: u32) !u64 {
    return std.math.add(u64, now_ms, interval_ms) catch error.TrackerClockOverflow;
}

fn negotiation_end(now_ms: u64, timeout_ms: u32) !u64 {
    if (timeout_ms == 0 or timeout_ms > negotiation_ms_max)
        return error.InvalidTrackerTimeout;
    return next_time(now_ms, timeout_ms);
}

fn erase_description(description: *sdp.Description) void {
    std.crypto.secureZero(u8, std.mem.asBytes(&description.credentials));
}

const test_identity: codec.Identity = .{
    .info_hash = @splat('h'),
    .peer_id = @splat('p'),
    .offer_id = @splat('o'),
};

fn test_sdp(kind: sdp.Kind, mid: []const u8, output: []u8) ![]const u8 {
    return sdp.encode(.{
        .kind = kind,
        .setup = if (kind == .offer) .actpass else .active,
        .credentials = try @import("../net/ice/credentials.zig").Credentials.init(.{
            .ufrag = "abcd",
            .password = "abcdefghijklmnopqrstuv",
        }),
        .fingerprint = .{ .hash = @splat(1) },
        .mid = mid,
        .candidates = &.{},
        .trickle = true,
        .session_id = 1,
    }, output);
}

fn test_signal(kind: sdp.Kind, source: []const u8, output: []u8) ![]const u8 {
    var writer = std.Io.Writer.fixed(output);
    try writer.writeAll("{\"action\":\"announce\",\"info_hash\":\"hhhhhhhhhhhhhhhhhhhh\"," ++
        "\"peer_id\":\"qqqqqqqqqqqqqqqqqqqq\",\"offer_id\":\"oooooooooooooooooooo\",");
    try writer.print("\"{s}\":{{\"type\":\"{s}\",\"sdp\":", .{ @tagName(kind), @tagName(kind) });
    try std.json.Stringify.value(source, .{}, &writer);
    try writer.writeAll("}}");
    return writer.buffered();
}

test "tracker session: offer answer binding loan and exactly one negotiation" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var session = Session.init(test_identity, &workspace);
    defer session.cancel();
    var description: [4096]u8 = undefined;
    var output: [8192]u8 = undefined;
    var reply: [8192]u8 = undefined;
    _ = try session.start_offer(try test_sdp(.offer, "data", &description), .{
        .now_ms = 1,
        .timeout_ms = 1000,
        .left_bytes = null,
    }, &output);
    try std.testing.expectError(error.TrackerSessionStarted, session.start_seed(1, &output));
    const bad = try test_signal(.answer, try test_sdp(.answer, "wrong", &description), &reply);
    try std.testing.expectError(error.SdpAnswerMidMismatch, session.receive(bad, 2));
    try std.testing.expectEqual(State.offering, session.state);
    const good = try test_signal(.answer, try test_sdp(.answer, "data", &description), &reply);
    const event = try session.receive(good, 3);
    try std.testing.expectEqualSlices(u8, "qqqqqqqqqqqqqqqqqqqq", &event.answer.remote_peer_id);
    try std.testing.expectEqual(State.negotiated, session.state);
    try std.testing.expectError(error.TrackerEventBorrowed, session.receive(good, 4));
    try std.testing.expectEqual(@as(u32, 0), session.offer_length);
    try session.release();
    try std.testing.expect(std.mem.allEqual(u8, &workspace.decoded, 0));
    try std.testing.expectEqual(Event.ignored, try session.receive(good, 5));
    try std.testing.expectError(error.TrackerNoEvent, session.release());
}

test "tracker session: seed answer targets offered identity and keeps pending loan" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var session = Session.init(test_identity, &workspace);
    defer session.cancel();
    var description: [4096]u8 = undefined;
    var output: [8192]u8 = undefined;
    var reply: [8192]u8 = undefined;
    _ = try session.start_seed(0, &output);
    const source = try test_signal(.offer, try test_sdp(.offer, "data", &description), &reply);
    _ = (try session.receive(source, 1)).offer;
    try session.release();
    try std.testing.expectEqual(Event.busy, try session.receive(source, 2));
    const answer_bytes = try test_sdp(.answer, "data", &description);
    const encoded = try session.answer(answer_bytes, 3, &output);
    try std.testing.expect(std.mem.indexOf(u8, encoded, "\"to_peer_id\":") != null);
    try std.testing.expectEqual(State.negotiated, session.state);
    try std.testing.expectEqual(@as(?u64, null), session.negotiation_deadline_ms);
    try std.testing.expect(std.mem.allEqual(u8, &workspace.offer, 0));
    try std.testing.expectEqual(Event.ignored, try session.receive(source, 4));
}

test "tracker session: interval due monotonic counters completion and stopped cleanup" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var session = Session.init(test_identity, &workspace);
    var output: [8192]u8 = undefined;
    _ = try session.start_seed(10, &output);
    const update_reply = "{\"action\":\"announce\",\"info_hash\":\"hhhhhhhhhhhhhhhhhhhh\"," ++
        "\"interval\":1,\"min interval\":3}";
    try std.testing.expectEqual(Event.update, try session.receive(update_reply, 20));
    try std.testing.expectEqual(@as(u32, 3000), session.interval_ms);
    try std.testing.expect(!try session.due(3019));
    try std.testing.expect(try session.due(3020));
    try std.testing.expectError(error.TrackerClockRegressed, session.due(3010));
    _ = try session.update(.{ .left_bytes = 0, .uploaded_bytes = 4 }, .{
        .now_ms = 3021,
    }, &output);
    try std.testing.expectError(error.TrackerCounterRegressed, session.update(.{
        .left_bytes = 0,
        .uploaded_bytes = 3,
    }, .{ .now_ms = 3022 }, &output));
    try std.testing.expectError(error.TrackerLengthForgotten, session.update(.{
        .left_bytes = null,
        .uploaded_bytes = 4,
    }, .{ .now_ms = 3023 }, &output));
    _ = try session.update(session.counters, .{ .now_ms = 3024, .completed = true }, &output);
    try std.testing.expectError(error.InvalidTrackerStatus, session.update(session.counters, .{
        .now_ms = 3025,
        .completed = true,
    }, &output));
    const stopped = try session.stop(3026, &output);
    try std.testing.expect(std.mem.indexOf(u8, stopped, "\"event\":\"stopped\"") != null);
    try std.testing.expectEqual(State.stopped, session.state);
    try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&workspace), 0));
    try std.testing.expectError(error.TrackerSessionClosed, session.receive(update_reply, 3027));
    try std.testing.expectError(error.TrackerSessionClosed, session.stop(3028, &output));
    session.cancel();
}

test "tracker session: negotiation expiry bounds alias and output failures preserve admission" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var session = Session.init(test_identity, &workspace);
    defer session.cancel();
    var description: [4096]u8 = undefined;
    var output: [8192]u8 = undefined;
    const offer = try test_sdp(.offer, "0", &description);
    for ([_]u32{ 0, negotiation_ms_max + 1 }) |timeout_ms| {
        try std.testing.expectError(error.InvalidTrackerTimeout, session.start_offer(offer, .{
            .now_ms = 0,
            .timeout_ms = timeout_ms,
            .left_bytes = 10,
        }, &output));
    }
    try std.testing.expectError(error.OutputTooSmall, session.start_seed(0, output[0..1]));
    try std.testing.expectEqual(State.idle, session.state);
    try std.testing.expectError(error.TrackerAliasedBuffer, session.start_seed(
        0,
        &workspace.offer,
    ));
    _ = try session.start_offer(offer, .{
        .now_ms = 1,
        .timeout_ms = 100,
        .left_bytes = 10,
    }, &output);
    try std.testing.expectError(error.TrackerNegotiationTimeout, session.due(101));
    try std.testing.expectEqual(State.failed, session.state);
    try std.testing.expect(std.mem.allEqual(u8, &workspace.offer, 0));
    var overflow = Session.init(test_identity, &workspace);
    try std.testing.expectError(error.TrackerClockOverflow, overflow.start_seed(
        std.math.maxInt(u64),
        &output,
    ));
    try std.testing.expectEqual(State.idle, overflow.state);
}

test "tracker session: failure loan survives rejection and cancel erases credentials" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var session = Session.init(test_identity, workspace);
    var output: [2048]u8 = undefined;
    _ = try session.start_seed(0, &output);
    const source = "{\"action\":\"announce\",\"failure reason\":\"denied\"}";
    const event = try session.receive(source, 1);
    try std.testing.expectEqualStrings("denied", event.failure);
    try std.testing.expectEqual(State.failed, session.state);
    try session.release();
    session.cancel();
    try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(workspace), 0));
}

fn fuzz_session(_: void, smith: *std.testing.Smith) !void {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    var session = Session.init(test_identity, &workspace);
    defer session.cancel();
    var description: [4096]u8 = undefined;
    var message: [8192]u8 = undefined;
    var output: [8192]u8 = undefined;
    var now: u64 = 0;
    for (0..32) |_| {
        now +|= smith.value(u16);
        switch (smith.index(10)) {
            0 => _ = session.start_seed(now, &output) catch {},
            1 => _ = session.start_offer(try test_sdp(.offer, "0", &description), .{
                .now_ms = now,
                .timeout_ms = 1000,
                .left_bytes = null,
            }, &output) catch {},
            2 => _ = session.receive(message[0..smith.slice(&message)], now) catch {},
            3, 4 => |kind| {
                const source = try test_sdp(
                    if (kind == 3) .offer else .answer,
                    "0",
                    &description,
                );
                const bytes = try test_signal(
                    if (kind == 3) .offer else .answer,
                    source,
                    &message,
                );
                _ = session.receive(bytes, now) catch {};
            },
            5 => _ = session.answer(
                try test_sdp(.answer, "0", &description),
                now,
                &output,
            ) catch {},
            6 => session.release() catch {},
            7 => _ = session.update(.{
                .left_bytes = if (smith.value(bool)) null else smith.value(u64),
                .downloaded_bytes = smith.value(u64),
                .uploaded_bytes = smith.value(u64),
            }, .{ .now_ms = now, .completed = smith.value(bool) }, &output) catch {},
            8 => _ = session.due(now) catch {},
            9 => {
                session.cancel();
                session = Session.init(test_identity, &workspace);
            },
            else => return error.InvalidFuzzOperation,
        }
        try std.testing.expect(session.offer_length <= sdp.bytes_max);
        try std.testing.expect(session.pending == null or session.state == .seeding);
        if (session.state == .negotiated)
            try std.testing.expectEqual(@as(u32, 0), session.offer_length);
    }
    session.cancel();
    try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&workspace), 0));
}

test "tracker session: hostile input and lifecycle mutations remain bounded" {
    try std.testing.fuzz({}, fuzz_session, .{});
}
