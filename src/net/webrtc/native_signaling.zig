const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const in_place = @import("../../io/in_place.zig");
const websocket = @import("../websocket/client.zig");
const protocol = @import("../../tracker/websocket_session.zig");
const addresses = @import("../utp/address.zig");
const chain = @import("../../crypto/chain.zig");
const sdp = @import("sdp.zig");
const Io = std.Io;

pub const Provenance = enum { configured, verified_metadata, peer_supplied };
pub const Routing = enum { direct_public, proxy_required, disabled };
pub const Scope = enum { public_v1, private_torrent, other_format };
pub const Phase = enum { connected, waiting, offering, offered, answered, stopped, canceled };
pub const messages_max = 128;
pub const rejected_max = 8;
pub const Endpoint = struct {
    url: []const u8,
    address: Io.net.IpAddress,
    provenance: Provenance,
    routing: Routing,
    scope: Scope,

    pub fn validate(self: Endpoint) !websocket.wire.Url {
        if (self.provenance == .peer_supplied) return error.RtcTrackerOriginRejected;
        switch (self.routing) {
            .proxy_required => return error.RtcTrackerProxyRequired,
            .disabled => return error.RtcTrackerDisabled,
            .direct_public => {},
        }
        if (self.scope != .public_v1) return error.RtcTrackerScopeUnsupported;
        const url = try websocket.wire.parse_url(self.url);
        try addresses.validate_peer(self.address);
        if (url.port != self.address.getPort()) return error.InvalidTrackerAddress;
        if (url.literal) |literal| {
            if (!literal.eql(&self.address)) return error.RtcTrackerEndpointMismatch;
        }
        return url;
    }
};

pub const Workspace = struct {
    socket: websocket.Workspace,
    session: protocol.Workspace = .{},
    endpoint: [2048]u8 = undefined,
    outgoing: [websocket.wire.message_bytes_max]u8 = undefined,
    answer: [sdp.bytes_max]u8 = undefined,
};
pub const Options = struct {
    endpoint: Endpoint,
    identity: protocol.codec.Identity,
    deadline: Io.Timeout,
    roots: chain.Certificates = .{ .bytes = &.{}, .spans = &.{} },
};
pub const Offer = protocol.codec.Offer;
pub const Answer = protocol.codec.Answer;
pub const Counters = protocol.Counters;

pub const Signaling = struct {
    io: Io,
    workspace: *Workspace,
    socket: websocket.Connection,
    session: protocol.Session,
    deadline: Io.Timeout,
    provenance: Provenance,
    phase: Phase = .connected,
    received: u16 = 0,
    rejected: u8 = 0,

    pub fn connect(io: Io, options: Options, workspace: *Workspace) !Signaling {
        _ = try options.endpoint.validate();
        _ = try remaining_ms(io, options.deadline);
        const bytes = std.mem.asBytes(workspace);
        if (websocket.wire.overlap(options.endpoint.url, bytes) or
            websocket.wire.overlap(options.roots.bytes, bytes) or
            websocket.wire.overlap(std.mem.sliceAsBytes(options.roots.spans), bytes))
            return error.RtcAliasedBuffer;
        if (options.endpoint.url.len > workspace.endpoint.len)
            return error.TrackerUrlTooLarge;
        @memcpy(workspace.endpoint[0..options.endpoint.url.len], options.endpoint.url);
        errdefer std.crypto.secureZero(u8, std.mem.asBytes(workspace));
        const url = try websocket.wire.parse_url(workspace.endpoint[0..options.endpoint.url.len]);
        const socket = try websocket.Connection.connect(io, .{
            .url = url,
            .address = options.endpoint.address,
            .timeout = options.deadline,
            .roots = options.roots,
        }, &workspace.socket);
        in_place.assign_defaults(@TypeOf(workspace.session), &workspace.session);
        return .{
            .io = io,
            .workspace = workspace,
            .socket = socket,
            .session = protocol.Session.init(options.identity, &workspace.session),
            .deadline = options.deadline,
            .provenance = options.endpoint.provenance,
        };
    }

    pub fn start_seed(self: *Signaling) !void {
        if (self.phase != .connected) return error.TrackerSessionStarted;
        _ = try self.check_live();
        errdefer self.cancel();
        const message = try self.session.start_seed(now_ms(self.io), &self.workspace.outgoing);
        try self.send(message);
        self.phase = .waiting;
    }

    pub fn wait_offer(self: *Signaling) !Offer {
        if (self.phase != .waiting) return error.RtcTrackerNotWaiting;
        errdefer self.cancel();
        while (self.received < messages_max) {
            const event = try self.next_event() orelse continue;
            switch (event) {
                .offer => |offer| {
                    self.phase = .offered;
                    return offer;
                },
                .failure => return error.RtcTrackerRejected,
                .update, .ignored, .busy => {},
                .answer => return error.RtcTrackerUnexpectedAnswer,
            }
        }
        return error.RtcTrackerMessageBudget;
    }

    pub fn decline(self: *Signaling) !void {
        if (self.phase != .offered) return error.TrackerNoOffer;
        try self.session.decline();
        self.phase = .waiting;
    }

    pub fn depart(self: *Signaling) !void {
        if (self.phase != .answered) return error.RtcTrackerNotAnswered;
        _ = try self.check_live();
        try self.send(try self.session.stop(now_ms(self.io), &self.workspace.outgoing));
    }

    pub fn start_offer(self: *Signaling, source: []const u8, left_bytes: u64) !void {
        if (self.phase != .connected) return error.TrackerSessionStarted;
        const remaining = try self.check_live();
        errdefer self.cancel();
        const message = try self.session.start_offer(source, .{
            .now_ms = now_ms(self.io),
            .timeout_ms = @min(remaining, protocol.negotiation_ms_max),
            .left_bytes = left_bytes,
        }, &self.workspace.outgoing);
        try self.send(message);
        self.phase = .offering;
    }

    pub fn wait_answer(self: *Signaling) !Answer {
        if (self.phase != .offering) return error.RtcTrackerNotOffering;
        errdefer self.cancel();
        while (self.received < messages_max) {
            const event = try self.next_event() orelse continue;
            switch (event) {
                .answer => |reply| return self.keep_answer(reply),
                .failure => return error.RtcTrackerRejected,
                .update, .ignored, .busy => {},
                .offer => return error.RtcTrackerUnexpectedOffer,
            }
        }
        return error.RtcTrackerMessageBudget;
    }

    fn keep_answer(self: *Signaling, reply: Answer) !Answer {
        if (reply.sdp.len > self.workspace.answer.len) return error.SdpTooLarge;
        const kept = self.workspace.answer[0..reply.sdp.len];
        @memcpy(kept, reply.sdp);
        try self.session.release();
        self.phase = .answered;
        return .{ .remote_peer_id = reply.remote_peer_id, .sdp = kept };
    }

    fn next_event(self: *Signaling) !?protocol.Event {
        _ = try self.check_live();
        const message = try self.socket.read(self.deadline) orelse
            return error.RtcTrackerClosed;
        defer self.socket.release() catch {};
        self.received += 1;
        if (message.kind != .text) return error.InvalidTrackerMessage;
        return self.session.receive(message.bytes, now_ms(self.io)) catch |err| {
            if (self.session.state == .failed) return err;
            self.rejected += 1;
            if (self.rejected == rejected_max) return error.RtcTrackerRejectBudget;
            return null;
        };
    }

    pub fn answer(self: *Signaling, source: []const u8) !void {
        if (self.phase != .offered) return error.TrackerNoOffer;
        _ = try self.check_live();
        errdefer self.cancel();
        const message = try self.session.answer(
            source,
            now_ms(self.io),
            &self.workspace.outgoing,
        );
        try self.send(message);
        if (self.session.loaned) try self.session.release();
        self.phase = .answered;
    }

    pub fn stop(self: *Signaling, counters: Counters) !void {
        if (self.phase != .answered) return error.RtcTrackerNotAnswered;
        _ = try self.check_live();
        errdefer self.cancel();
        const completed = counters.left_bytes == 0 and !self.session.completed and
            (self.session.counters.left_bytes orelse 0) != 0;
        const update = try self.session.update(counters, .{
            .now_ms = now_ms(self.io),
            .completed = completed,
        }, &self.workspace.outgoing);
        try self.send(update);
        const stopped = try self.session.stop(now_ms(self.io), &self.workspace.outgoing);
        try self.send(stopped);
        try self.socket.close(.{ .reason = "native-rtc-done" }, self.deadline);
        self.clear();
        self.phase = .stopped;
    }

    pub fn cancel(self: *Signaling) void {
        if (self.phase == .stopped or self.phase == .canceled) return;
        self.clear();
        self.phase = .canceled;
    }

    fn clear(self: *Signaling) void {
        self.socket.cancel();
        self.session.cancel();
        std.crypto.secureZero(u8, std.mem.asBytes(self.workspace));
    }

    fn send(self: *Signaling, bytes: []const u8) !void {
        _ = try self.check_live();
        try self.socket.send(.{ .kind = .text, .bytes = bytes }, self.deadline);
    }

    pub fn check_live(self: *Signaling) !u32 {
        if (self.phase == .stopped or self.phase == .canceled)
            return error.TrackerSessionClosed;
        try self.io.checkCancel();
        return remaining_ms(self.io, self.deadline);
    }
};

pub fn remaining_ms(io: Io, timeout: Io.Timeout) !u32 {
    if (timeout != .deadline) return error.RtcDeadlineRequired;
    const end = timeout.deadline;
    if (end.clock != .awake) return error.RtcClockUnsupported;
    const remaining = std.math.sub(
        i96,
        end.raw.nanoseconds,
        Io.Clock.awake.now(io).nanoseconds,
    ) catch return error.InvalidDeadline;
    return whole_ms_remaining(remaining, 60000);
}

pub fn whole_ms_remaining(remaining_ns: i96, ms_max: u32) !u32 {
    if (remaining_ns <= 0) return error.Timeout;
    if (remaining_ns > @as(i96, ms_max) * std.time.ns_per_ms) return error.InvalidTimeout;
    return @intCast(@divFloor(remaining_ns + std.time.ns_per_ms - 1, std.time.ns_per_ms));
}

test "native signaling: remaining milliseconds round up so no wait ends before the deadline" {
    try std.testing.expectError(error.Timeout, whole_ms_remaining(0, 60000));
    try std.testing.expectError(error.Timeout, whole_ms_remaining(-1, 60000));
    try std.testing.expectEqual(@as(u32, 1), try whole_ms_remaining(1, 60000));
    try std.testing.expectEqual(@as(u32, 1), try whole_ms_remaining(std.time.ns_per_ms, 60000));
    try std.testing.expectEqual(@as(u32, 2), try whole_ms_remaining(std.time.ns_per_ms + 1, 60000));
    const ms_max_ns: i96 = 60000 * std.time.ns_per_ms;
    try std.testing.expectEqual(@as(u32, 60000), try whole_ms_remaining(ms_max_ns, 60000));
    try std.testing.expectError(error.InvalidTimeout, whole_ms_remaining(ms_max_ns + 1, 60000));
}

fn now_ms(io: Io) u64 {
    return @intCast(@max(0, Io.Clock.awake.now(io).toMilliseconds()));
}

test "native signaling: tracker origin scope and proxy failures precede network admission" {
    var endpoint: Endpoint = .{
        .url = "ws://127.0.0.1:12345/announce",
        .address = .{ .ip4 = .loopback(12345) },
        .provenance = .configured,
        .routing = .direct_public,
        .scope = .public_v1,
    };
    _ = try endpoint.validate();
    endpoint.provenance = .peer_supplied;
    try std.testing.expectError(error.RtcTrackerOriginRejected, endpoint.validate());
    endpoint.provenance = .verified_metadata;
    endpoint.routing = .proxy_required;
    try std.testing.expectError(error.RtcTrackerProxyRequired, endpoint.validate());
    endpoint.routing = .disabled;
    try std.testing.expectError(error.RtcTrackerDisabled, endpoint.validate());
    endpoint.routing = .direct_public;
    endpoint.scope = .private_torrent;
    try std.testing.expectError(error.RtcTrackerScopeUnsupported, endpoint.validate());
    endpoint.scope = .other_format;
    try std.testing.expectError(error.RtcTrackerScopeUnsupported, endpoint.validate());
}

test "native signaling: numeric tracker binding and caller resolved hostname stay explicit" {
    var endpoint: Endpoint = .{
        .url = "ws://127.0.0.1:12345/announce",
        .address = .{ .ip4 = .loopback(12346) },
        .provenance = .configured,
        .routing = .direct_public,
        .scope = .public_v1,
    };
    try std.testing.expectError(error.InvalidTrackerAddress, endpoint.validate());
    endpoint.address = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 1 }, .port = 12345 } };
    try std.testing.expectError(error.RtcTrackerEndpointMismatch, endpoint.validate());
    endpoint.url = "wss://tracker.invalid/announce";
    endpoint.address = .{ .ip4 = .loopback(443) };
    const parsed = try endpoint.validate();
    try std.testing.expect(parsed.secure and parsed.literal == null);
    try std.testing.expectEqualStrings("tracker.invalid", parsed.host);
}

test "native signaling: deadline is absolute awake and never reconstructed from duration" {
    const io = testing_io;
    try std.testing.expectError(error.RtcDeadlineRequired, remaining_ms(io, .none));
    try std.testing.expectError(error.RtcDeadlineRequired, remaining_ms(io, .{
        .duration = .{ .clock = .awake, .raw = .fromSeconds(30) },
    }));
    try std.testing.expectError(error.RtcClockUnsupported, remaining_ms(io, .{
        .deadline = .{ .clock = .real, .raw = .fromNanoseconds(0) },
    }));
    try std.testing.expectError(error.Timeout, remaining_ms(io, .{
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) },
    }));
    const now = Io.Clock.awake.now(io);
    try std.testing.expectError(error.InvalidTimeout, remaining_ms(io, .{
        .deadline = .{ .clock = .awake, .raw = now.addDuration(.fromSeconds(120)) },
    }));
    const deadline: Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = now.addDuration(.fromSeconds(5)),
    } };
    const first = try remaining_ms(io, deadline);
    const second = try remaining_ms(io, deadline);
    try std.testing.expect(first <= 5000 and second <= first and second != 0);
}

test "native signaling: factory rejects privacy policy before touching startup workspace" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.RtcTrackerProxyRequired, Signaling.connect(
        testing_io,
        .{
            .endpoint = .{
                .url = "ws://127.0.0.1:12345/announce",
                .address = .{ .ip4 = .loopback(12345) },
                .provenance = .configured,
                .routing = .proxy_required,
                .scope = .public_v1,
            },
            .identity = .{
                .info_hash = @splat(1),
                .peer_id = @splat(2),
                .offer_id = @splat(3),
            },
            .deadline = .none,
        },
        workspace,
    ));
}
