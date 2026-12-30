const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const rtc_peer = @import("rtc_peer.zig");
const signaling = @import("../net/webrtc/native_signaling.zig");
const websocket_wire = @import("../net/websocket/wire.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const tcp_listener = @import("../net/tcp_listener.zig");
const relay_origins = @import("relay_origins.zig");
const resume_controls = @import("resume_controls.zig");
const ip_filter_controller = @import("../net/ip_filter_controller.zig");
pub const rtc_turn = @import("rtc_turn.zig");

pub const trackers_max = rtc_peer.trackers_max;
pub const url_bytes_max = 256;
pub const torrents_max = 16;
pub const slots_per_torrent = 2;
pub const slots_max = torrents_max * slots_per_torrent;
pub const buffer_bytes = 16 * 1024;
pub const session_ms = 60_000;
pub const idle_timeout_ms = 30_000;
pub const relay_timeout_ms = 10_000;
pub const local_poll_ms = 5;
pub const retry_ms = 1000;
pub const tracker_connect_ms = 8_000;
pub const answer_ms = 8_000;
pub const establish_ms = 15_000;
pub const claim_poll_ms = 25;

pub const Role = rtc_peer.Role;
pub const TurnServer = rtc_turn.Server;
pub const turn_servers_max = rtc_turn.servers_max;

pub const InjectFn = *const fn (
    context: *anyopaque,
    io: Io,
    address: Io.net.IpAddress,
) anyerror!void;

pub const Attach = struct {
    handle: u32,
    info_hash: [20]u8,
    alternate_info_hash: ?[20]u8 = null,
    role: Role,
    left_bytes: u64 = 1,
    seed_target: ?Io.net.IpAddress = null,
    inject_context: ?*anyopaque = null,
    inject: ?InjectFn = null,
    relay: ?RelayFn = null,
    bans: ?*const resume_controls.Bans = null,
};

pub const RelayNote = struct {
    loopback: Io.net.IpAddress,
    remote: ?Io.net.IpAddress = null,
    active: bool,
};

pub const RelayFn = *const fn (*anyopaque, Io, RelayNote) void;

pub const Config = struct {
    trackers: []const []const u8 = &.{},
    bind_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    stun_server: ?Io.net.IpAddress = null,
    turn_servers: []const TurnServer = &.{},
    impairment: rtc_peer.Impairment = .{},
    origins: ?*relay_origins.Table = null,
    peer_filter: ?*ip_filter_controller.Controller = null,
};

pub const Snapshot = struct {
    trackers: u32 = 0,
    turn_servers: u32 = 0,
    active_slots: u32 = 0,
    sessions_started: u64 = 0,
    sessions_connected: u64 = 0,
    sessions_failed: u64 = 0,
    sessions_relayed: u64 = 0,
    relay_failures: u64 = 0,
    bytes_inbound: u64 = 0,
    bytes_outbound: u64 = 0,
    last_failure: ?anyerror = null,
};

pub const Slot = struct {
    owner: u32 = 0,
    attach: Attach = undefined,
    info_hash: [20]u8 = undefined,
    offering: bool = false,
    stopping: std.atomic.Value(bool) = .init(false),
    future: ?Io.Future(void) = null,
    discovery: rtc_peer.Discovery = undefined,
    workspace: rtc_peer.Workspace = undefined,
    outbound: [buffer_bytes]u8 = undefined,
};

pub const Service = struct {
    mutex: Io.Mutex = .init,
    urls: [trackers_max][url_bytes_max]u8 = undefined,
    endpoints: [trackers_max]signaling.Endpoint = undefined,
    trackers_len: u8 = 0,
    bind_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    stun_server: ?Io.net.IpAddress = null,
    turn: rtc_turn.Table = .{},
    impairment: rtc_peer.Impairment = .{},
    publisher: relay_origins.Publisher = .{},
    identity: rtc_peer.Identity = .{ .key = @splat(0) },
    counters: Snapshot = .{},
    slots: [slots_max]Slot = undefined,
    external: []Slot = &.{},
    slots_used: usize = 0,

    pub fn attach_slots(self: *Service, external: []Slot) void {
        for (self.live()) |*slot| std.debug.assert(slot.owner == 0);
        self.external = external;
        self.slots_used = 0;
    }

    pub fn torrents_capacity(self: *const Service) usize {
        const count = if (self.external.len != 0) self.external.len else slots_max;
        return count / slots_per_torrent;
    }

    fn all(self: *Service) []Slot {
        return if (self.external.len != 0) self.external else &self.slots;
    }

    fn live(self: *Service) []Slot {
        return self.all()[0..self.slots_used];
    }

    fn slot_at(self: *Service, io: Io, index: usize) *Slot {
        std.debug.assert(index <= self.slots_used);
        const slot = &self.all()[index];
        if (index == self.slots_used) {
            in_place.assign_defaults(Slot, slot);
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.slots_used += 1;
        }
        return slot;
    }

    pub fn configure(self: *Service, io: Io, config: Config) !Snapshot {
        const urls = config.trackers;
        if (urls.len > trackers_max) return error.RtcTrackersFull;
        if (unspecified(config.bind_address)) return error.RtcBindAddressRequired;
        if (config.stun_server) |server| if (server.getPort() == 0) return error.InvalidPort;
        for (self.live()) |*slot| if (slot.owner != 0) return error.EngineBusy;
        var turn_addresses: [turn_servers_max]Io.net.IpAddress = undefined;
        try rtc_turn.validate(config.turn_servers, &turn_addresses);
        var endpoints: [trackers_max]signaling.Endpoint = undefined;
        for (urls, 0..) |url, index| endpoints[index] = try endpoint_for(url);
        for (urls, 0..) |url, index| {
            @memcpy(self.urls[index][0..url.len], url);
            endpoints[index].url = self.urls[index][0..url.len];
        }
        io.random(&self.identity.key);
        self.endpoints = endpoints;
        self.trackers_len = @intCast(urls.len);
        self.bind_address = config.bind_address;
        self.stun_server = config.stun_server;
        try self.turn.configure(config.turn_servers);
        self.impairment = config.impairment;
        self.publisher = .{ .table = config.origins, .peer_filter = config.peer_filter };
        return self.snapshot(io);
    }

    pub fn enabled(self: *const Service) bool {
        return self.trackers_len != 0;
    }

    pub fn snapshot(self: *Service, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var result = self.counters;
        result.trackers = self.trackers_len;
        result.turn_servers = @intCast(self.turn.servers().len);
        result.active_slots = 0;
        for (self.live()) |*slot| result.active_slots += @intFromBool(slot.owner != 0);
        return result;
    }

    pub fn attach(self: *Service, io: Io, options: Attach) !void {
        if (!self.enabled()) return;
        if (options.handle == 0) return error.InvalidTransferHandle;
        switch (options.role) {
            .seed => if (options.seed_target == null) return error.TcpListenerRequired,
            .download => if (options.inject == null or options.inject_context == null)
                return error.InvalidEngineRequest,
        }
        self.detach(io, options.handle);
        var started: u32 = 0;
        for (0..self.all().len) |index| {
            if (started == slots_per_torrent) break;
            const slot = self.slot_at(io, index);
            if (slot.owner != 0) continue;
            slot.owner = options.handle;
            slot.attach = options;
            slot.stopping.store(false, .release);
            slot.info_hash = slot_info_hash(options, started);
            slot.future = io.concurrent(run_slot, .{ self, io, slot }) catch |err| {
                slot.owner = 0;
                if (started == 0) return err;
                break;
            };
            started += 1;
        }
        if (started == 0) return error.RtcDiscoveryFull;
    }

    pub fn detach(self: *Service, io: Io, handle: u32) void {
        for (self.live()) |*slot| {
            if (slot.owner != handle) continue;
            slot.stopping.store(true, .release);
            if (slot.future) |*future| future.cancel(io);
            slot.future = null;
            slot.owner = 0;
        }
    }

    pub fn stop(self: *Service, io: Io) void {
        for (self.live()) |*slot| {
            if (slot.owner == 0) continue;
            self.detach(io, slot.owner);
        }
    }

    fn record(self: *Service, io: Io, event: Event) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        switch (event) {
            .started => self.counters.sessions_started +|= 1,
            .connected => self.counters.sessions_connected +|= 1,
            .relayed => self.counters.sessions_relayed +|= 1,
            .relay_failed => self.counters.relay_failures +|= 1,
            .failed => |err| {
                self.counters.sessions_failed +|= 1;
                self.counters.last_failure = err;
            },
            .bytes => |amounts| {
                self.counters.bytes_inbound +|= amounts[0];
                self.counters.bytes_outbound +|= amounts[1];
            },
        }
    }

    fn run_slot(self: *Service, io: Io, slot: *Slot) void {
        while (!slot.stopping.load(.acquire)) {
            self.attempt(io, slot) catch |err| {
                if (err == error.Canceled) return;
                self.record(io, .{ .failed = err });
            };
            if (slot.stopping.load(.acquire)) return;
            io.sleep(.fromMilliseconds(retry_ms), .awake) catch return;
        }
    }

    fn attempt(self: *Service, io: Io, slot: *Slot) !void {
        try self.claim_offer(io, slot);
        defer self.release_offer(io, slot);
        self.record(io, .started);
        try self.session(io, slot);
    }

    fn claim_offer(self: *Service, io: Io, slot: *Slot) Io.Cancelable!void {
        if (slot.attach.role == .seed) return io.checkCancel();
        while (!self.try_claim_offer(io, slot))
            try io.sleep(.fromMilliseconds(claim_poll_ms), .awake);
    }

    fn try_claim_offer(self: *Service, io: Io, slot: *Slot) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.live()) |*other| {
            if (other == slot or !other.offering) continue;
            if (std.mem.eql(u8, &other.info_hash, &slot.info_hash)) return false;
        }
        slot.offering = true;
        return true;
    }

    fn release_offer(self: *Service, io: Io, slot: *Slot) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        slot.offering = false;
    }

    fn session(self: *Service, io: Io, slot: *Slot) !void {
        const options = slot.attach;
        try slot.discovery.start(io, &slot.workspace, .{
            .trackers = self.endpoints[0..self.trackers_len],
            .info_hash = slot.info_hash,
            .peer_id = self.identity.peer_id(io, slot.info_hash),
            .identity = self.identity,
            .depart_on_answer = true,
            .role = options.role,
            .left_bytes = if (options.role == .seed) 0 else options.left_bytes,
            .bind = self.bind_address,
            .stun_server = self.stun_server,
            .turn_servers = self.turn.servers(),
            .impairment = self.impairment,
            .tracker_connect_ms = tracker_connect_ms,
            .answer_ms = answer_ms,
            .establish_ms = establish_ms,
            .finish = deadline(io, session_ms),
        });
        defer slot.discovery.close();
        if (slot.discovery.relay_failure != null) self.record(io, .relay_failed);
        const stream = try slot.discovery.connect();
        slot.discovery.leave_tracker();
        self.release_offer(io, slot);
        self.record(io, .connected);
        if (slot.discovery.statistics().relay_selected) self.record(io, .relayed);
        const remote = remote_address(stream);
        try refuse_banned(options, remote);
        try self.publisher.admit(io, remote);
        const bridge = try open_local(io, options, remote);
        defer bridge.close(io, options);
        const local = bridge.stream;
        const ticket = if (options.seed_target) |target|
            try self.publisher.publish(io, local, target, .{
                .address = remote,
                .transport = .rtc,
                .flags = .{ .encrypted = true },
            })
        else
            null;
        defer relay_origins.retract(io, ticket);
        try self.pump(io, slot, stream, local);
    }

    fn pump(
        self: *Service,
        io: Io,
        slot: *Slot,
        stream: *rtc_peer.Stream,
        local: Io.net.Stream,
    ) !void {
        const connection = stream.connection;
        var last_activity_ms = now_ms(io);
        while (now_ms(io) - last_activity_ms < idle_timeout_ms) {
            if (slot.stopping.load(.acquire)) return error.Canceled;
            stream.driver.progress(stream.driver.context, stream.timeout) catch |err| {
                if (err == error.EndOfStream or err == error.RtcClosed) return;
                return err;
            };
            while (connection.next_message() catch |err| {
                if (err == error.RtcClosed) return;
                return err;
            }) |loan| {
                try write_local(io, local, loan.bytes);
                self.record(io, .{ .bytes = .{ loan.bytes.len, 0 } });
                last_activity_ms = now_ms(io);
                try connection.release(loan.token);
            }
            const outbound = try read_local(io, local, &slot.outbound) orelse continue;
            if (outbound == 0) return;
            try stream.write_all(slot.outbound[0..outbound]);
            self.record(io, .{ .bytes = .{ 0, outbound } });
            last_activity_ms = now_ms(io);
        }
        return error.Timeout;
    }
};

const Event = union(enum) {
    started,
    connected,
    relayed,
    relay_failed,
    failed: anyerror,
    bytes: [2]u64,
};

pub fn refuse_banned(options: Attach, remote: ?Io.net.IpAddress) !void {
    const bans = options.bans orelse return;
    const address = remote orelse return;
    if (bans.banned(address)) return error.PeerBanned;
}

pub fn slot_info_hash(options: Attach, started: u32) [20]u8 {
    if (started % 2 == 1) return options.alternate_info_hash orelse options.info_hash;
    return options.info_hash;
}

fn remote_address(stream: *rtc_peer.Stream) ?Io.net.IpAddress {
    const agent = &stream.connection.transport.ice;
    const index = agent.selected orelse return null;
    return agent.remotes[agent.pairs[index].remote].address;
}

const Bridge = struct {
    stream: Io.net.Stream,
    loopback: ?Io.net.IpAddress = null,

    fn close(self: Bridge, io: Io, options: Attach) void {
        self.stream.close(io);
        const loopback = self.loopback orelse return;
        const relay = options.relay orelse return;
        relay(options.inject_context.?, io, .{ .loopback = loopback, .active = false });
    }
};

fn open_local(io: Io, options: Attach, remote: ?Io.net.IpAddress) !Bridge {
    const timeout = timeout_ms(relay_timeout_ms);
    if (options.role == .seed)
        return .{ .stream = try tcp_deadline.connect(io, options.seed_target.?, timeout) };
    var listener = try tcp_listener.listen(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .kernel_backlog = 1,
    });
    defer listener.deinit(io);
    const context = options.inject_context.?;
    const loopback = listener.socket.address;
    if (options.relay) |relay|
        relay(context, io, .{ .loopback = loopback, .remote = remote, .active = true });
    errdefer if (options.relay) |relay|
        relay(context, io, .{ .loopback = loopback, .active = false });
    try options.inject.?(context, io, loopback);
    return .{ .stream = try tcp_deadline.accept(io, &listener, timeout), .loopback = loopback };
}

fn unspecified(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
}

pub fn endpoint_for(url: []const u8) !signaling.Endpoint {
    if (url.len == 0 or url.len > url_bytes_max) return error.InvalidTrackerUrl;
    const parsed = try websocket_wire.parse_url(url);
    const literal = parsed.literal orelse return error.RtcTrackerAddressRequired;
    const result: signaling.Endpoint = .{
        .url = url,
        .address = literal,
        .provenance = .configured,
        .routing = .direct_public,
        .scope = .public_v1,
    };
    _ = try result.validate();
    return result;
}

fn read_local(io: Io, local: Io.net.Stream, output: []u8) !?usize {
    var slices = [_][]u8{output};
    const result = io.operateTimeout(.{ .net_read = .{
        .socket_handle = local.socket.handle,
        .data = &slices,
    } }, timeout_ms(local_poll_ms)) catch |err| switch (err) {
        error.Timeout => return null,
        else => return err,
    };
    return (try result.net_read).data_len;
}

fn write_local(io: Io, local: Io.net.Stream, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = local.socket.handle,
            .data = &.{bytes[offset..]},
            .header = &.{},
        } }, timeout_ms(relay_timeout_ms));
        const written = try result.net_write;
        if (written == 0) return error.EndOfStream;
        offset += written;
    }
}

fn timeout_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn deadline(io: Io, milliseconds: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = Io.Clock.awake.now(io).addDuration(.fromMilliseconds(milliseconds)),
    } };
}

fn now_ms(io: Io) i64 {
    return @intCast(Io.Clock.awake.now(io).toMilliseconds());
}

test "rtc swarm: tracker URLs require ws literals and bounded counts" {
    const endpoint = try endpoint_for("ws://127.0.0.1:8000/announce");
    try std.testing.expectEqual(@as(u16, 8000), endpoint.address.getPort());
    try std.testing.expectError(
        error.RtcTrackerAddressRequired,
        endpoint_for("wss://example.com/a"),
    );
    try std.testing.expectError(error.WebSocketSchemeUnsupported, endpoint_for("http://1.2.3.4/a"));
    try std.testing.expectError(error.InvalidTrackerUrl, endpoint_for(""));
    const io = testing_io;
    const service = try std.testing.allocator.create(Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    try std.testing.expect(!service.enabled());
    try service.attach(io, .{ .handle = 1, .info_hash = @splat(1), .role = .seed });
    try std.testing.expectEqual(@as(u32, 0), service.snapshot(io).active_slots);
    const urls = [_][]const u8{ "ws://127.0.0.1:8000/a", "ws://127.0.0.1:8001/b" };
    const configured = try service.configure(io, .{ .trackers = &urls });
    try std.testing.expectEqual(@as(u32, 2), configured.trackers);
    const many: [trackers_max + 1][]const u8 = @splat("ws://127.0.0.1:1/a");
    const overflow = service.configure(io, .{ .trackers = &many });
    try std.testing.expectError(error.RtcTrackersFull, overflow);
    try std.testing.expectError(error.RtcBindAddressRequired, service.configure(io, .{
        .trackers = &urls,
        .bind_address = .{ .ip4 = .unspecified(0) },
    }));
    try std.testing.expectError(
        error.TcpListenerRequired,
        service.attach(io, .{ .handle = 1, .info_hash = @splat(1), .role = .seed }),
    );
    try std.testing.expectError(
        error.InvalidEngineRequest,
        service.attach(io, .{ .handle = 1, .info_hash = @splat(1), .role = .download }),
    );
    _ = try service.configure(io, .{});
    try std.testing.expect(!service.enabled());
}

test {
    _ = rtc_turn;
}

test "rtc swarm: banned remote origins are refused before the local relay opens" {
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    const banned: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 4 }, .port = 9 } };
    const other: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 5 }, .port = 9 } };
    _ = try bans.ban(testing_io, banned);
    const options: Attach = .{ .handle = 1, .info_hash = @splat(1), .role = .download };
    try refuse_banned(options, banned);
    var guarded = options;
    guarded.bans = &bans;
    try std.testing.expectError(error.PeerBanned, refuse_banned(guarded, banned));
    try refuse_banned(guarded, other);
    try refuse_banned(guarded, null);
}
