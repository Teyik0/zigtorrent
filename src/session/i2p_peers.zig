const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const sam = @import("../net/i2p/sam.zig");
const i2p_session = @import("../net/i2p/session.zig");
const destination = @import("../net/i2p/destination.zig");
const tcp = @import("../net/tcp_deadline.zig");
const peer_relay = @import("peer_relay.zig");
const relay_origins = @import("relay_origins.zig");

pub const relays_max = 32;
pub const control_timeout_ms_default: u32 = 60_000;
const accept_retry_ms = 1000;
const reserve_retry_ms = 50;

pub const RelayPool = peer_relay.Pool(relays_max);

pub const StartOptions = struct {
    sam_address: Io.net.IpAddress = .{ .ip4 = .loopback(7656) },
    nickname: []const u8,
    tunnels: sam.TunnelOptions = .{},
    signature_type: u16 = destination.signature_type_ed25519,
    private_destination: ?[]const u8 = null,
    generate_destination: bool = false,
    incoming_target: Io.net.IpAddress,
    control_timeout_ms: u32 = control_timeout_ms_default,
    idle_timeout_ms: u32 = peer_relay.idle_timeout_ms_default,
    origins: ?*relay_origins.Table = null,
};

pub const Snapshot = struct {
    active: bool = false,
    accepted: u64 = 0,
    failure: ?anyerror = null,
    relays: peer_relay.Snapshot = .{},
};

pub const TrackerRule = enum { any, all };

pub const PolicyOptions = struct {
    tracker_urls: []const []const u8,
    rule: TrackerRule = .any,
    allow_i2p_mixed: bool = false,
    torrent_is_private: bool = false,
};

pub fn tracker_host(url: []const u8) ?[]const u8 {
    const scheme_end = std.mem.indexOf(u8, url, "://") orelse return null;
    const authority_start = scheme_end + 3;
    var host_start = authority_start;
    var index = authority_start;
    while (index < url.len) : (index += 1) {
        switch (url[index]) {
            '/', '?', '#' => break,
            '@' => host_start = index + 1,
            else => {},
        }
    }
    const authority = url[host_start..index];
    if (authority.len != 0 and authority[0] == '[') return null;
    const host_end = std.mem.indexOfScalar(u8, authority, ':') orelse authority.len;
    if (host_end == 0) return null;
    return authority[0..host_end];
}

pub fn torrent_is_i2p(tracker_urls: []const []const u8, rule: TrackerRule) bool {
    if (tracker_urls.len == 0) return false;
    var i2p_count: usize = 0;
    for (tracker_urls) |url| {
        const host = tracker_host(url) orelse continue;
        if (destination.is_i2p_host(host)) i2p_count += 1;
    }
    return switch (rule) {
        .any => i2p_count != 0,
        .all => i2p_count == tracker_urls.len,
    };
}

pub fn mixed_policy(options: PolicyOptions) destination.MixedPolicy {
    return .{
        .torrent_is_i2p = torrent_is_i2p(options.tracker_urls, options.rule),
        .allow_i2p_mixed = options.allow_i2p_mixed,
        .torrent_is_private = options.torrent_is_private,
    };
}

const Direction = enum { outgoing, incoming };

const Job = struct {
    direction: Direction = .outgoing,
    session: i2p_session.Session = undefined,
    target: Io.net.IpAddress = undefined,
    timeout: Io.Timeout = .none,
    remote_bytes: [destination.destination_bytes_max]u8 = undefined,
    remote_len: u16 = 0,
    origins: ?*relay_origins.Table = null,
    origin_ticket: ?relay_origins.Ticket = null,
    workspace: i2p_session.Workspace = .{},

    fn establish(self: *Job) peer_relay.Establish {
        return .{ .context = self, .connect = connect, .finish = finish };
    }

    fn connect(context: *anyopaque, io: Io, initial: Io.net.Stream) anyerror!peer_relay.Pair {
        const self: *Job = @ptrCast(@alignCast(context));
        errdefer initial.close(io);
        switch (self.direction) {
            .outgoing => {
                const remote = try destination.parse(self.remote_bytes[0..self.remote_len]);
                const stream = try self.session.connect(remote, &self.workspace);
                return .{ .local = .{ .plain = initial }, .remote = .{ .plain = stream } };
            },
            .incoming => {
                const target = try tcp.connect(io, self.target, self.timeout);
                errdefer target.close(io);
                const publisher: relay_origins.Publisher = .{ .table = self.origins };
                self.origin_ticket = try publisher.publish(io, target, self.target, .{
                    .address = null,
                    .transport = .i2p,
                    .flags = .{ .encrypted = true },
                });
                return .{ .local = .{ .plain = target }, .remote = .{ .plain = initial } };
            },
        }
    }

    fn finish(context: *anyopaque, io: Io) void {
        const self: *Job = @ptrCast(@alignCast(context));
        relay_origins.retract(io, self.origin_ticket);
        self.origin_ticket = null;
        self.remote_len = 0;
    }
};

pub const Service = struct {
    mutex: Io.Mutex = .init,
    session: ?i2p_session.Session = null,
    control_workspace: i2p_session.Workspace = .{},
    generated: i2p_session.GeneratedBuffers = .{},
    private_len: u16 = 0,
    local_text: [destination.destination_text_bytes_max]u8 = undefined,
    local_text_len: u16 = 0,
    local_b32: [destination.b32_address_bytes]u8 = undefined,
    incoming_target: Io.net.IpAddress = undefined,
    origins: ?*relay_origins.Table = null,
    idle_timeout_ms: u32 = peer_relay.idle_timeout_ms_default,
    control_timeout_ms: u32 = control_timeout_ms_default,
    accept_future: ?Io.Future(void) = null,
    accept_workspace: i2p_session.Workspace = .{},
    accept_remote: [destination.destination_bytes_max]u8 = undefined,
    accepted: u64 = 0,
    failure: ?anyerror = null,
    pool: RelayPool = .{},
    jobs: [relays_max]Job = @splat(.{}),

    pub fn start(self: *Service, io: Io, options: StartOptions) !Snapshot {
        try validate_start(options);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.session != null) return error.I2pSessionBusy;
        const timeout = timeout_from_ms(options.control_timeout_ms);
        const private_destination = try self.resolve_private(io, options, timeout);
        var session = try i2p_session.Session.create(io, .{
            .bridge = options.sam_address,
            .timeout = timeout,
            .session = .{
                .id = options.nickname,
                .destination = private_destination,
                .signature_type = options.signature_type,
                .tunnels = options.tunnels,
            },
        }, &self.control_workspace);
        errdefer session.close();
        const local = session.local_destination();
        self.local_text_len = @intCast((try local.encode_base64(&self.local_text)).len);
        _ = try local.encode_b32_address(&self.local_b32);
        self.session = session;
        errdefer self.session = null;
        self.incoming_target = options.incoming_target;
        self.origins = options.origins;
        self.idle_timeout_ms = options.idle_timeout_ms;
        self.control_timeout_ms = options.control_timeout_ms;
        self.failure = null;
        self.pool.reopen(io);
        self.accept_future = try io.concurrent(accept_loop, .{ self, io });
        return self.snapshot_locked(io);
    }

    fn resolve_private(
        self: *Service,
        io: Io,
        options: StartOptions,
        timeout: Io.Timeout,
    ) ![]const u8 {
        if (options.private_destination) |text| return text;
        if (!options.generate_destination) return "TRANSIENT";
        const generated = try i2p_session.generate_destination(io, .{
            .bridge = options.sam_address,
            .timeout = timeout,
            .signature_type = options.signature_type,
        }, &self.control_workspace, &self.generated);
        self.private_len = @intCast(generated.private_text.len);
        return generated.private_text;
    }

    pub fn stop(self: *Service, io: Io) void {
        if (self.accept_future) |*future| future.cancel(io);
        self.accept_future = null;
        self.pool.stop(io);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.session) |*session| session.close();
        self.session = null;
        self.local_text_len = 0;
    }

    pub fn snapshot(self: *Service, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.snapshot_locked(io);
    }

    fn snapshot_locked(self: *Service, io: Io) Snapshot {
        return .{
            .active = self.session != null,
            .accepted = self.accepted,
            .failure = self.failure,
            .relays = self.pool.snapshot(io),
        };
    }

    pub fn local_destination_text(self: *const Service) ?[]const u8 {
        if (self.local_text_len == 0) return null;
        return self.local_text[0..self.local_text_len];
    }

    pub fn local_b32_address(self: *const Service) ?[]const u8 {
        if (self.local_text_len == 0) return null;
        return &self.local_b32;
    }

    pub fn generated_private_destination(self: *const Service) ?[]const u8 {
        if (self.private_len == 0) return null;
        return self.generated.private_text[0..self.private_len];
    }

    pub fn outgoing(
        self: *Service,
        io: Io,
        peer: []const u8,
        timeout: Io.Timeout,
    ) !Io.net.IpAddress {
        const slot = try self.pool.reserve(io);
        const job = &self.jobs[slot];
        self.prepare_outgoing(io, job, peer, timeout) catch |err| {
            self.pool.release(io, slot);
            return err;
        };
        return self.pool.launch_loopback(io, slot, .{
            .establish = job.establish(),
            .accept_timeout = timeout,
            .idle_timeout_ms = self.idle_timeout_ms,
        });
    }

    fn prepare_outgoing(
        self: *Service,
        io: Io,
        job: *Job,
        peer: []const u8,
        timeout: Io.Timeout,
    ) !void {
        if (timeout == .none) return error.InvalidTimeout;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const session = self.session orelse return error.I2pSessionRequired;
        job.direction = .outgoing;
        job.session = session;
        job.session.timeout = timeout;
        job.timeout = timeout;
        const remote = if (destination.is_i2p_host(peer))
            try session.lookup(peer, &self.control_workspace, &job.remote_bytes)
        else
            try destination.decode_base64(peer, &job.remote_bytes);
        job.remote_len = @intCast(remote.bytes.len);
    }

    fn accept_loop(self: *Service, io: Io) void {
        while (true) {
            const slot = self.pool.reserve(io) catch |err| {
                if (err == error.PeerRelayStopped) return;
                io.sleep(.fromMilliseconds(reserve_retry_ms), .awake) catch return;
                continue;
            };
            const accepted = self.accept_one(io) catch |err| {
                self.pool.release(io, slot);
                if (err == error.Canceled) return;
                self.record_failure(io, err);
                io.sleep(.fromMilliseconds(accept_retry_ms), .awake) catch return;
                continue;
            };
            self.launch_incoming(io, slot, accepted) catch |err| self.record_failure(io, err);
        }
    }

    fn accept_one(self: *Service, io: Io) !Io.net.Stream {
        self.mutex.lockUncancelable(io);
        const session = self.session orelse {
            self.mutex.unlock(io);
            return error.I2pSessionRequired;
        };
        self.mutex.unlock(io);
        const accepted = try session.accept(&self.accept_workspace, .none, &self.accept_remote);
        return accepted.stream;
    }

    fn launch_incoming(self: *Service, io: Io, slot: u32, stream: Io.net.Stream) !void {
        const job = &self.jobs[slot];
        job.direction = .incoming;
        job.target = self.incoming_target;
        job.origins = self.origins;
        job.origin_ticket = null;
        job.timeout = timeout_from_ms(self.control_timeout_ms);
        self.mutex.lockUncancelable(io);
        self.accepted +|= 1;
        self.mutex.unlock(io);
        try self.pool.launch_stream(io, slot, stream, .{
            .establish = job.establish(),
            .accept_timeout = job.timeout,
            .idle_timeout_ms = self.idle_timeout_ms,
        });
    }

    fn record_failure(self: *Service, io: Io, failure: anyerror) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.failure = failure;
    }
};

fn validate_start(options: StartOptions) !void {
    if (options.nickname.len == 0) return error.SamInvalidToken;
    if (options.nickname.len > i2p_session.id_bytes_max) return error.SamInvalidToken;
    if (options.control_timeout_ms == 0 or options.control_timeout_ms > 600_000) {
        return error.InvalidTimeout;
    }
    if (options.idle_timeout_ms == 0 or options.idle_timeout_ms > peer_relay.idle_timeout_ms_max) {
        return error.InvalidTimeout;
    }
}

fn timeout_from_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

const fake = @import("../net/i2p/testing/fake_sam.zig");
const echo = @import("testing/relay_echo.zig");

fn test_timeout() Io.Timeout {
    return timeout_from_ms(5000);
}

fn create_service(
    io: Io,
    bridge: *fake.Bridge,
    nickname: []const u8,
    target: Io.net.IpAddress,
) !*Service {
    const service = try std.testing.allocator.create(Service);
    errdefer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    _ = try service.start(io, .{
        .sam_address = bridge.address(),
        .nickname = nickname,
        .incoming_target = target,
        .control_timeout_ms = 5000,
    });
    return service;
}

fn destroy_service(service: *Service) void {
    service.stop(testing_io);
    std.testing.allocator.destroy(service);
}

fn wait_idle(service: *Service, io: Io) !Snapshot {
    for (0..500) |_| {
        const status = service.snapshot(io);
        if (status.relays.establishing == 0 and status.relays.piping == 0) return status;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.TestRelayStillBusy;
}

test "I2P peers: outgoing relay reaches a destination whose accept loop feeds the target" {
    const io = testing_io;
    var bridge = try fake.Bridge.init(io, .none);
    defer bridge.deinit();
    try bridge.start();
    var target: echo.Server = .{};
    try target.start(io);
    defer target.stop(io);
    const seeder = try create_service(io, &bridge, "seeder", target.address());
    defer destroy_service(seeder);
    const leecher = try create_service(io, &bridge, "leecher", target.address());
    defer destroy_service(leecher);
    var expected: [destination.destination_text_bytes_max]u8 = undefined;
    const seeder_text = try destination.encode_i2p_base64(bridge.destination_of(0), &expected);
    try std.testing.expectEqualStrings(seeder_text, seeder.local_destination_text().?);
    try std.testing.expect(std.mem.endsWith(u8, seeder.local_b32_address().?, ".b32.i2p"));
    const relay = try leecher.outgoing(io, seeder.local_destination_text().?, test_timeout());
    const client = try tcp.connect(io, relay, test_timeout());
    var handshake: [68]u8 = undefined;
    for (&handshake, 0..) |*byte, index| byte.* = @truncate(index *% 3);
    try echo.round_trip(io, client, &handshake);
    var piece: [16384 + 13]u8 = undefined;
    for (&piece, 0..) |*byte, index| byte.* = @truncate(index *% 7);
    try echo.round_trip(io, client, &piece);
    client.close(io);
    try std.testing.expectEqual(@as(u32, 1), target.accepted.load(.acquire));
    const leecher_status = try wait_idle(leecher, io);
    try std.testing.expectEqual(@as(u64, 1), leecher_status.relays.completed);
    const outbound_bytes: u64 = piece.len + handshake.len;
    try std.testing.expectEqual(outbound_bytes, leecher_status.relays.bytes_outbound);
    try std.testing.expectEqual(@as(u64, 1), seeder.snapshot(io).accepted);
}

test "I2P peers: names resolve through SAM and failures surface explicit errors" {
    const io = testing_io;
    var bridge = try fake.Bridge.init(io, .none);
    defer bridge.deinit();
    try bridge.start();
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const service = try create_service(io, &bridge, "alpha", loopback);
    defer destroy_service(service);
    try std.testing.expectError(
        error.SamKeyNotFound,
        service.outgoing(io, "missing.i2p", test_timeout()),
    );
    try std.testing.expectError(
        error.I2pInvalidBase64,
        service.outgoing(io, "not base64", test_timeout()),
    );
    const relay = try service.outgoing(io, "peer.i2p", test_timeout());
    const client = try tcp.connect(io, relay, test_timeout());
    defer client.close(io);
    var tail: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try echo.read_some(io, client, &tail));
    const status = try wait_idle(service, io);
    try std.testing.expectEqual(@as(?anyerror, error.SamCantReachPeer), status.relays.last_failure);
    const generated = try std.testing.allocator.create(Service);
    defer std.testing.allocator.destroy(generated);
    in_place.assign_defaults(@TypeOf(generated.*), generated);
    _ = try generated.start(io, .{
        .sam_address = bridge.address(),
        .nickname = "beta",
        .generate_destination = true,
        .incoming_target = loopback,
        .control_timeout_ms = 5000,
    });
    defer generated.stop(io);
    const private_text = generated.generated_private_destination().?;
    try std.testing.expectEqualStrings(fake.private_text, private_text);
    var idle: Service = undefined;
    in_place.assign_defaults(Service, &idle);
    const unstarted = idle.outgoing(io, "peer.i2p", test_timeout());
    try std.testing.expectError(error.I2pSessionRequired, unstarted);
    try std.testing.expectError(error.I2pSessionBusy, service.start(io, .{
        .sam_address = bridge.address(),
        .nickname = "alpha",
        .incoming_target = loopback,
    }));
}

test "I2P peers: tracker hosts decide i2p torrents and mixed policy" {
    const i2p_only = [_][]const u8{
        "http://tracker2.postman.i2p/announce",
        "http://a.b32.i2p:80/a",
    };
    const mixed = [_][]const u8{ "http://tracker2.postman.i2p/announce", "udp://example.org:6969" };
    const clear = [_][]const u8{ "udp://example.org:6969", "http://user@host.net/i2p" };
    try std.testing.expect(torrent_is_i2p(&i2p_only, .all));
    try std.testing.expect(torrent_is_i2p(&mixed, .any));
    try std.testing.expect(!torrent_is_i2p(&mixed, .all));
    try std.testing.expect(!torrent_is_i2p(&clear, .any));
    try std.testing.expect(!torrent_is_i2p(&.{}, .any));
    try std.testing.expectEqualStrings("host.net", tracker_host("http://user@host.net:1/x").?);
    try std.testing.expectEqual(@as(?[]const u8, null), tracker_host("http://[::1]:80/"));
    try std.testing.expectEqual(@as(?[]const u8, null), tracker_host("no scheme"));
    const strict = mixed_policy(.{ .tracker_urls = &mixed });
    try std.testing.expect(strict.allows_peer(true));
    try std.testing.expect(!strict.allows_peer(false));
    const relaxed = mixed_policy(.{ .tracker_urls = &mixed, .allow_i2p_mixed = true });
    try std.testing.expect(relaxed.allows_peer(false));
    try std.testing.expect(relaxed.allows_pex());
}
