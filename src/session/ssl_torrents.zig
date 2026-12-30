const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const ssl_peer = @import("../net/ssl_peer.zig");
const mutual = @import("../tls/mutual.zig");
const peer_identity = @import("../tls/peer_identity.zig");
const ssl_cert = @import("../torrent/ssl_cert.zig");
const metainfo_v2 = @import("../torrent/metainfo_v2.zig");
const chain = @import("../crypto/chain.zig");
const pem = @import("../crypto/pem.zig");
const tcp = @import("../net/tcp_deadline.zig");
const tcp_listener = @import("../net/tcp_listener.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const proxy = @import("../net/proxy/root.zig");
const ip_filter_controller = @import("../net/ip_filter_controller.zig");
const peer_relay = @import("peer_relay.zig");
const relay_origins = @import("relay_origins.zig");

pub const torrents_max = 8;
pub const torrents_capacity_max = 65536;
const lazy_memory = @import("../io/lazy_memory.zig");
pub const required_max = 64;
pub const relays_max = 16;
pub const name_bytes_max = 256;
pub const handshake_timeout_ms_default: u32 = 10_000;
const accept_retry_ms = 50;

pub const relays_capacity_max = 256;
const InfoHash = [ssl_peer.info_hash_bytes]u8;

pub const StartOptions = struct {
    listen_address: Io.net.IpAddress = .{ .ip4 = .unspecified(ssl_peer.ssl_listen_port_default) },
    incoming_target: Io.net.IpAddress,
    handshake_timeout_ms: u32 = handshake_timeout_ms_default,
    idle_timeout_ms: u32 = peer_relay.idle_timeout_ms_default,
    publisher: relay_origins.Publisher = .{},
};

pub const OutgoingPolicy = struct {
    proxy: ?proxy.Config = null,
    peer_filter: ?*ip_filter_controller.Controller = null,
};

pub const PeerRoute = struct {
    service: *Service,
    info_hash: InfoHash,

    pub fn route(
        self: PeerRoute,
        io: Io,
        remote: Io.net.IpAddress,
        timeout: Io.Timeout,
    ) !Io.net.IpAddress {
        return self.service.outgoing(io, self.info_hash, remote, timeout);
    }

    pub fn connect(self: PeerRoute, io: Io, dial: Dial) !tcp_peer.Connection {
        const timeout = dial.timeout.toDeadline(io);
        if (dial.peer_filter) |filter| try filter.require_peer(io, dial.address);
        const relay = try self.route(io, dial.address, timeout);
        const stream = try tcp.connect(io, relay, timeout);
        return tcp_peer.Connection.adopt(io, stream, .{
            .address = dial.address,
            .peer_filter = dial.peer_filter,
        });
    }
};

pub const Dial = struct {
    address: Io.net.IpAddress,
    timeout: Io.Timeout,
    peer_filter: ?*ip_filter_controller.Controller = null,
};

const Required = struct {
    active: bool = false,
    info_hash: InfoHash = undefined,
    alias: ?InfoHash = null,

    fn matches(self: *const Required, info_hash: InfoHash) bool {
        if (!self.active) return false;
        if (std.mem.eql(u8, &self.info_hash, &info_hash)) return true;
        const alias = self.alias orelse return false;
        return std.mem.eql(u8, &alias, &info_hash);
    }
};

pub const Certificate = struct {
    info_hash: InfoHash,
    alias: ?InfoHash = null,
    torrent_ssl_cert_pem: []const u8,
    name: []const u8,
    cert_pem: []const u8,
    key_pem: []const u8,
};

pub const Snapshot = struct {
    address: ?Io.net.IpAddress = null,
    torrents: u32 = 0,
    accepted: u64 = 0,
    failure: ?anyerror = null,
    relays: peer_relay.Snapshot = .{},
};

const Entry = struct {
    active: bool = false,
    users: u32 = 0,
    info_hash: InfoHash = undefined,
    alias: ?InfoHash = null,
    name_bytes: [name_bytes_max]u8 = undefined,
    name_len: u16 = 0,
    roots: ssl_cert.Roots = .{},
    identity: peer_identity.Identity = undefined,

    fn torrent(self: *const Entry) ssl_peer.Torrent {
        return .{
            .info_hash = self.info_hash,
            .name = self.name_bytes[0..self.name_len],
            .roots = self.roots.certificates(),
            .identity = &self.identity,
            .alias = self.alias,
        };
    }

    fn matches(self: *const Entry, info_hash: InfoHash) bool {
        if (!self.active) return false;
        if (std.mem.eql(u8, &self.info_hash, &info_hash)) return true;
        const alias = self.alias orelse return false;
        return std.mem.eql(u8, &alias, &info_hash);
    }
};

const Direction = enum { outgoing, incoming };

const Job = struct {
    service: *Service = undefined,
    io: Io = undefined,
    direction: Direction = .outgoing,
    entry_index: ?u32 = null,
    torrent: ssl_peer.Torrent = undefined,
    server_hash: InfoHash = undefined,
    policy: OutgoingPolicy = .{},
    remote: Io.net.IpAddress = undefined,
    timeout: Io.Timeout = .none,
    origin_ticket: ?relay_origins.Ticket = null,
    connection: mutual.Connection = undefined,
    workspace: mutual.Workspace = undefined,

    fn establish(self: *Job) peer_relay.Establish {
        return .{ .context = self, .connect = connect, .finish = finish };
    }

    fn connect(context: *anyopaque, io: Io, initial: Io.net.Stream) anyerror!peer_relay.Pair {
        const self: *Job = @ptrCast(@alignCast(context));
        return switch (self.direction) {
            .outgoing => self.connect_outgoing(io, initial),
            .incoming => self.connect_incoming(io, initial),
        };
    }

    fn connect_outgoing(self: *Job, io: Io, initial: Io.net.Stream) !peer_relay.Pair {
        errdefer initial.close(io);
        if (self.policy.peer_filter) |filter| try filter.require_peer(io, self.remote);
        const stream = try proxy.route.connect(io, .{
            .config = self.policy.proxy,
            .use = .peer_tcp,
            .address = self.remote,
            .timeout = self.timeout,
        });
        self.connection = try ssl_peer.connect(io, stream, .{
            .torrent = &self.torrent,
            .timeout = self.timeout,
            .now_sec = self.service.now_sec,
            .server_hash = self.server_hash,
        }, &self.workspace);
        errdefer self.connection.close();
        return .{
            .local = .{ .plain = initial },
            .remote = .{ .tls = &self.connection },
            .remote_lease = try register_lease(io, .{
                .filter = self.policy.peer_filter,
                .stream = self.connection.stream,
                .address = self.remote,
            }),
        };
    }

    fn connect_incoming(self: *Job, io: Io, initial: Io.net.Stream) !peer_relay.Pair {
        self.connection = try mutual.Connection.server(io, initial, .{
            .selector = .{ .context = self, .select = select },
            .timeout = self.timeout,
            .now_sec = self.service.now_sec,
        }, &self.workspace);
        errdefer self.connection.close();
        const lease = try register_lease(io, .{
            .filter = self.service.publisher.peer_filter,
            .stream = initial,
            .address = initial.socket.address,
        });
        errdefer if (lease) |value| value.release();
        const target = try tcp.connect(io, self.remote, self.timeout);
        errdefer target.close(io);
        self.origin_ticket = try self.service.publisher.publish(io, target, self.remote, .{
            .address = initial.socket.address,
            .transport = .ssl,
            .flags = .{ .encrypted = true },
            .ssl_info_hash = self.service.entry_slots()[self.entry_index.?].info_hash,
        });
        return .{
            .local = .{ .plain = target },
            .remote = .{ .tls = &self.connection },
            .remote_lease = lease,
        };
    }

    fn select(context: *const anyopaque, name: ?[]const u8) anyerror!mutual.ServerContext {
        const self: *Job = @ptrCast(@alignCast(@constCast(context)));
        const service = self.service;
        service.mutex.lockUncancelable(self.io);
        defer service.mutex.unlock(self.io);
        const routing = service.router_view().selector();
        const selected = try routing.select(routing.context, name);
        const index = service.entry_of(selected.identity) orelse return error.SslTorrentUnknown;
        service.entry_slots()[index].users += 1;
        self.entry_index = index;
        return selected;
    }

    fn finish(context: *anyopaque, io: Io) void {
        const self: *Job = @ptrCast(@alignCast(context));
        relay_origins.retract(io, self.origin_ticket);
        self.origin_ticket = null;
        self.service.release_entry(io, self.entry_index);
        self.entry_index = null;
    }
};

pub const Service = struct {
    mutex: Io.Mutex = .init,
    router_storage: [torrents_max]ssl_peer.Torrent = undefined,
    router: ssl_peer.Router = .{ .torrents = &.{} },
    entries: [torrents_max]Entry = @splat(.{}),
    server: ?Io.net.Server = null,
    accept_future: ?Io.Future(void) = null,
    incoming_target: Io.net.IpAddress = undefined,
    publisher: relay_origins.Publisher = .{},
    outgoing_policy: OutgoingPolicy = .{},
    handshake_timeout_ms: u32 = handshake_timeout_ms_default,
    idle_timeout_ms: u32 = peer_relay.idle_timeout_ms_default,
    now_sec: ?u64 = null,
    accepted: u64 = 0,
    failure: ?anyerror = null,
    pool: peer_relay.Slab = .{},
    jobs: []Job = &.{},
    relays_inline: [relays_max]peer_relay.Relay = undefined,
    jobs_inline: [relays_max]Job = @splat(.{}),
    required: [required_max]Required = @splat(.{}),
    entries_external: []Entry = &.{},
    router_external: []ssl_peer.Torrent = &.{},
    required_external: []Required = &.{},
    entries_used: u32 = 0,
    required_used: u32 = 0,

    pub fn torrents_capacity(self: *const Service) usize {
        return if (self.entries_external.len != 0) self.entries_external.len else torrents_max;
    }

    fn entry_slots(self: *Service) []Entry {
        return if (self.entries_external.len != 0) self.entries_external else &self.entries;
    }

    fn entries_live(self: *Service) []Entry {
        return self.entry_slots()[0..self.entries_used];
    }

    fn required_slots(self: *Service) []Required {
        if (self.required_external.len != 0) return self.required_external;
        return &self.required;
    }

    fn required_live(self: *Service) []Required {
        return self.required_slots()[0..self.required_used];
    }

    pub fn attach(self: *Service, memory: Memory) !void {
        if (self.server != null) return error.SslListenerBusy;
        if (memory.relays.len != memory.jobs.len or memory.relays.len == 0)
            return error.InvalidCapacity;
        self.pool.bind(memory.relays);
        self.jobs = memory.jobs;
        if (memory.entries.len == 0) return;
        for (self.entries_live()) |*entry| if (entry.active or entry.users != 0)
            return error.EngineBusy;
        for (self.required_live()) |*entry| if (entry.active) return error.EngineBusy;
        self.entries_external = memory.entries;
        self.router_external = memory.router;
        self.required_external = memory.required;
        self.entries_used = 0;
        self.required_used = 0;
        self.router = .{ .torrents = &.{} };
    }

    pub fn detach(self: *Service) void {
        std.debug.assert(self.server == null);
        self.pool.bind(&.{});
        self.jobs = &.{};
        self.entries_external = &.{};
        self.router_external = &.{};
        self.required_external = &.{};
        self.entries_used = 0;
        self.required_used = 0;
        self.router = .{ .torrents = &.{} };
    }

    pub fn relay_capacity(self: *const Service) u32 {
        return if (self.jobs.len == 0) relays_max else @intCast(self.jobs.len);
    }

    fn bind_capacity(self: *Service) void {
        if (self.jobs.len != 0) return;
        self.pool.bind(&self.relays_inline);
        self.jobs = &self.jobs_inline;
    }

    pub fn start(self: *Service, io: Io, options: StartOptions) !Snapshot {
        try validate_timeouts(options.handshake_timeout_ms, options.idle_timeout_ms);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.server != null) return error.SslListenerBusy;
        self.bind_capacity();
        self.server = try tcp_listener.listen(io, .{ .address = options.listen_address });
        errdefer {
            self.server.?.deinit(io);
            self.server = null;
        }
        self.incoming_target = options.incoming_target;
        self.publisher = options.publisher;
        self.handshake_timeout_ms = options.handshake_timeout_ms;
        self.idle_timeout_ms = options.idle_timeout_ms;
        self.failure = null;
        self.pool.reopen(io);
        self.accept_future = try io.concurrent(accept_loop, .{ self, io });
        return self.snapshot_locked(io);
    }

    pub fn stop(self: *Service, io: Io) void {
        if (self.accept_future) |*future| future.cancel(io);
        self.accept_future = null;
        self.pool.stop(io);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.server) |*server| server.deinit(io);
        self.server = null;
    }

    pub fn snapshot(self: *Service, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.snapshot_locked(io);
    }

    fn snapshot_locked(self: *Service, io: Io) Snapshot {
        var torrents: u32 = 0;
        for (self.entries_live()) |*entry| torrents += @intFromBool(entry.active);
        return .{
            .address = if (self.server) |server| server.socket.address else null,
            .torrents = torrents,
            .accepted = self.accepted,
            .failure = self.failure,
            .relays = self.pool.snapshot(io),
        };
    }

    pub fn set_certificate(self: *Service, io: Io, certificate: Certificate) !void {
        if (certificate.name.len == 0) return error.SslTorrentNameEmpty;
        if (certificate.name.len > name_bytes_max) return error.SslTorrentNameTooLong;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.free_entry() orelse return error.SslTorrentTableFull;
        const entry = &self.entry_slots()[index];
        errdefer entry.identity.clear();
        try load_entry(entry, certificate);
        self.entries_used = @max(self.entries_used, index + 1);
        const router = self.router_view();
        if (self.find_entry(certificate.info_hash)) |previous| {
            _ = router.remove(self.entry_slots()[previous].info_hash);
            self.retire_entry(previous);
        }
        if (certificate.alias) |alias| if (self.find_entry(alias)) |previous| {
            _ = router.remove(self.entry_slots()[previous].info_hash);
            self.retire_entry(previous);
        };
        _ = try router.add(entry.torrent());
        entry.active = true;
    }

    pub fn set_outgoing_policy(self: *Service, io: Io, policy: OutgoingPolicy) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.outgoing_policy = policy;
    }

    pub fn has_certificate(self: *Service, io: Io, info_hash: InfoHash) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.find_entry(info_hash) != null;
    }

    pub fn require(self: *Service, io: Io, info_hash: InfoHash, alias: ?InfoHash) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var vacant: ?u32 = null;
        for (self.required_live(), 0..) |*entry, index| {
            if (entry.matches(info_hash)) {
                entry.* = .{ .active = true, .info_hash = info_hash, .alias = alias };
                return;
            }
            if (!entry.active and vacant == null) vacant = @intCast(index);
        }
        const capacity = self.required_slots().len;
        if (vacant == null and self.required_used < capacity) vacant = self.required_used;
        const index = vacant orelse return error.SslTorrentTableFull;
        self.required_slots()[index] = .{ .active = true, .info_hash = info_hash, .alias = alias };
        self.required_used = @max(self.required_used, index + 1);
    }

    pub fn release_requirement(self: *Service, io: Io, info_hash: InfoHash) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.required_live()) |*entry| {
            if (entry.matches(info_hash)) entry.* = .{};
        }
    }

    pub fn required_hash(self: *Service, io: Io, info_hash: InfoHash) ?InfoHash {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.find_entry(info_hash)) |index| return self.entry_slots()[index].info_hash;
        for (self.required_live()) |*entry| if (entry.matches(info_hash)) return entry.info_hash;
        return null;
    }

    pub fn peer_route(self: *Service, info_hash: InfoHash) PeerRoute {
        return .{ .service = self, .info_hash = info_hash };
    }

    pub fn remove(self: *Service, io: Io, info_hash: InfoHash) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.find_entry(info_hash) orelse return false;
        _ = self.router_view().remove(info_hash);
        self.retire_entry(index);
        return true;
    }

    pub fn outgoing(
        self: *Service,
        io: Io,
        info_hash: InfoHash,
        remote: Io.net.IpAddress,
        timeout: Io.Timeout,
    ) !Io.net.IpAddress {
        try self.admit_outgoing(io, remote);
        self.mutex.lockUncancelable(io);
        self.bind_capacity();
        self.mutex.unlock(io);
        const slot = try self.pool.reserve(io);
        const job = &self.jobs[slot];
        self.claim_outgoing(io, job, info_hash) catch |err| {
            self.pool.release(io, slot);
            return err;
        };
        job.remote = remote;
        job.timeout = timeout;
        return self.pool.launch_loopback(io, slot, .{
            .establish = job.establish(),
            .accept_timeout = timeout,
            .idle_timeout_ms = self.idle_timeout_ms,
        }) catch |err| {
            self.release_entry(io, job.entry_index);
            job.entry_index = null;
            return err;
        };
    }

    fn admit_outgoing(self: *Service, io: Io, remote: Io.net.IpAddress) !void {
        self.mutex.lockUncancelable(io);
        const filter = self.outgoing_policy.peer_filter;
        self.mutex.unlock(io);
        const controller = filter orelse return;
        controller.require_peer(io, remote) catch |err| {
            if (self.publisher.table) |table| table.record_refusal(io);
            return err;
        };
    }

    fn claim_outgoing(self: *Service, io: Io, job: *Job, info_hash: InfoHash) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.find_entry(info_hash) orelse return error.SslCertificateRequired;
        const entry = &self.entry_slots()[index];
        entry.users += 1;
        in_place.assign_defaults(Job, job);
        job.service = self;
        job.io = io;
        job.direction = .outgoing;
        job.entry_index = index;
        job.torrent = entry.torrent();
        job.server_hash = info_hash;
        job.policy = self.outgoing_policy;
    }

    fn router_view(self: *Service) *ssl_peer.Router {
        if (self.router.torrents.len != 0) return &self.router;
        self.router = if (self.router_external.len != 0)
            .init(self.router_external)
        else
            .init(&self.router_storage);
        return &self.router;
    }

    fn find_entry(self: *Service, info_hash: InfoHash) ?u32 {
        for (self.entries_live(), 0..) |*entry, index| {
            if (entry.matches(info_hash)) return @intCast(index);
        }
        return null;
    }

    fn free_entry(self: *Service) ?u32 {
        for (self.entries_live(), 0..) |*entry, index| {
            if (!entry.active and entry.users == 0) return @intCast(index);
        }
        if (self.entries_used < self.entry_slots().len) return self.entries_used;
        return null;
    }

    fn entry_of(self: *Service, identity: *const peer_identity.Identity) ?u32 {
        for (self.entries_live(), 0..) |*entry, index| {
            if (entry.active and &entry.identity == identity) return @intCast(index);
        }
        return null;
    }

    fn retire_entry(self: *Service, index: u32) void {
        const entry = &self.entry_slots()[index];
        entry.active = false;
        if (entry.users == 0) entry.identity.clear();
    }

    fn release_entry(self: *Service, io: Io, index: ?u32) void {
        const value = index orelse return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const entry = &self.entry_slots()[value];
        std.debug.assert(entry.users > 0);
        entry.users -= 1;
        if (!entry.active and entry.users == 0) entry.identity.clear();
    }

    fn accept_loop(self: *Service, io: Io) void {
        while (true) {
            const slot = self.pool.reserve(io) catch |err| {
                if (err == error.PeerRelayStopped) return;
                io.sleep(.fromMilliseconds(accept_retry_ms), .awake) catch return;
                continue;
            };
            const stream = self.server.?.accept(io) catch |err| {
                self.pool.release(io, slot);
                if (err == error.Canceled) return;
                self.record_failure(io, err);
                io.sleep(.fromMilliseconds(accept_retry_ms), .awake) catch return;
                continue;
            };
            self.publisher.admit(io, stream.socket.address) catch {
                stream.close(io);
                self.pool.release(io, slot);
                continue;
            };
            self.launch_incoming(io, slot, stream) catch |err| self.record_failure(io, err);
        }
    }

    fn launch_incoming(self: *Service, io: Io, slot: u32, stream: Io.net.Stream) !void {
        const job = &self.jobs[slot];
        in_place.assign_defaults(Job, job);
        job.service = self;
        job.io = io;
        job.direction = .incoming;
        job.remote = self.incoming_target;
        job.timeout = timeout_from_ms(self.handshake_timeout_ms);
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

pub const Memory = struct {
    relays: []peer_relay.Relay,
    jobs: []Job,
    entries: []Entry = &.{},
    router: []ssl_peer.Torrent = &.{},
    required: []Required = &.{},

    pub fn init(allocator: std.mem.Allocator, capacity: u32) !Memory {
        if (capacity == 0 or capacity > relays_capacity_max) return error.InvalidCapacity;
        const relays = try lazy_memory.alloc(allocator, peer_relay.Relay, capacity);
        errdefer lazy_memory.free(allocator, relays);
        const jobs = try lazy_memory.alloc(allocator, Job, capacity);
        for (jobs) |*job| lazy_memory.assign_defaults(allocator, Job, job);
        return .{ .relays = relays, .jobs = jobs };
    }

    pub fn init_torrents(self: *Memory, allocator: std.mem.Allocator, torrents: u32) !void {
        if (torrents > torrents_capacity_max) return error.InvalidCapacity;
        if (torrents <= torrents_max) return;
        const entries = torrents + 1;
        const required = @max(torrents, required_max);
        self.entries = try lazy_memory.alloc(allocator, Entry, entries);
        errdefer self.free_torrents(allocator);
        self.router = try lazy_memory.alloc(allocator, ssl_peer.Torrent, entries);
        self.required = try lazy_memory.alloc(allocator, Required, required);
        for (self.entries) |*entry| lazy_memory.assign_defaults(allocator, Entry, entry);
    }

    fn free_torrents(self: *Memory, allocator: std.mem.Allocator) void {
        lazy_memory.free(allocator, self.entries);
        lazy_memory.free(allocator, self.router);
        lazy_memory.free(allocator, self.required);
        self.entries = &.{};
        self.router = &.{};
        self.required = &.{};
    }

    pub fn deinit(self: *Memory, allocator: std.mem.Allocator) void {
        self.free_torrents(allocator);
        lazy_memory.free(allocator, self.jobs);
        lazy_memory.free(allocator, self.relays);
        self.* = undefined;
    }
};

pub fn relay_capacity_for(peers: u32) u32 {
    return std.math.clamp(peers, relays_max, relays_capacity_max);
}

pub const Identity = struct { info_hash: InfoHash, alias: ?InfoHash = null };

pub fn v1_identity(info: []const u8, info_hash: InfoHash) !?Identity {
    _ = try ssl_cert.scan(info) orelse return null;
    return .{ .info_hash = info_hash };
}

pub fn v2_identity(torrent: metainfo_v2.Torrent) !?Identity {
    const span = torrent.info;
    if (span.start > span.end or span.end > torrent.source.len) return error.InvalidMetadataSpan;
    _ = try ssl_cert.scan(torrent.source[span.start..span.end]) orelse return null;
    const truncated = torrent.info_hash[0..20].*;
    const hybrid = torrent.hybrid orelse return .{ .info_hash = truncated };
    return .{ .info_hash = hybrid.info_hash, .alias = truncated };
}

pub fn upgrade(io: Io, service: *Service, identity: Identity) !PeerRoute {
    try service.require(io, identity.info_hash, identity.alias);
    return service.peer_route(identity.info_hash);
}

pub fn secure_options(io: Io, options: anytype, identity: ?Identity) !@TypeOf(options) {
    if (options.ssl_route != null) return options;
    const service = options.ssl_service orelse return options;
    const required = identity orelse return options;
    const route = try upgrade(io, service, required);
    if (options.incoming_seed) |manager| try manager.require_ssl(route);
    var result = options;
    result.ssl_route = route;
    result.transport = .tcp;
    result.transport_fallback = false;
    result.holepunch = null;
    result.utp_relay = null;
    secure_auto_seed(&result, route);
    return result;
}

fn secure_auto_seed(options: anytype, route: PeerRoute) void {
    const Options = @typeInfo(@TypeOf(options)).pointer.child;
    if (!@hasField(Options, "seed_after_download")) return;
    const Auto = @typeInfo(@FieldType(Options, "seed_after_download")).optional.child;
    if (!@hasField(Auto, "ssl_route")) return;
    if (options.seed_after_download) |*auto| auto.ssl_route = route;
}

fn validate_timeouts(handshake_timeout_ms: u32, idle_timeout_ms: u32) !void {
    if (handshake_timeout_ms == 0 or handshake_timeout_ms > 120_000) return error.InvalidTimeout;
    if (idle_timeout_ms == 0 or idle_timeout_ms > peer_relay.idle_timeout_ms_max) {
        return error.InvalidTimeout;
    }
}

const LeaseOptions = struct {
    filter: ?*ip_filter_controller.Controller,
    stream: Io.net.Stream,
    address: Io.net.IpAddress,
};

fn register_lease(io: Io, options: LeaseOptions) !?ip_filter_controller.TcpLease {
    const controller = options.filter orelse return null;
    return try controller.register_tcp(io, .{
        .stream = options.stream,
        .peer_address = options.address,
    });
}

fn timeout_from_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn load_entry(entry: *Entry, certificate: Certificate) !void {
    _ = try ssl_cert.decode_roots(certificate.torrent_ssl_cert_pem, &entry.roots);
    var chain_bytes: [peer_identity.chain_bytes_max]u8 = undefined;
    var spans: [peer_identity.chain_len_max]chain.Span = undefined;
    const decoded = pem.decode(.{
        .source = certificate.cert_pem,
        .output = &chain_bytes,
        .spans = &spans,
    }) catch |err| return switch (err) {
        error.TooManyCertificates, error.BufferTooSmall => error.SslIdentityTooLarge,
        else => error.SslIdentityInvalid,
    };
    var chain_der: [peer_identity.chain_len_max][]const u8 = undefined;
    for (decoded.spans, 0..) |span, index| {
        chain_der[index] = decoded.bytes[span.start..span.end];
    }
    var key = try peer_identity.parse_private_key_pem(certificate.key_pem);
    defer @import("../crypto/private_key.zig").clear(&key);
    entry.identity = try peer_identity.Identity.init(key, chain_der[0..decoded.spans.len]);
    entry.info_hash = certificate.info_hash;
    entry.alias = certificate.alias;
    entry.name_len = @intCast(certificate.name.len);
    @memcpy(entry.name_bytes[0..certificate.name.len], certificate.name);
}

const factory = @import("../crypto/testing/certificates.zig");
const echo = @import("testing/relay_echo.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const test_now_sec = 1800000000;
const test_name = "ubuntu.iso";
const test_info_hash: InfoHash = @splat(0xab);
const pem_bytes_max = 8192;
const pkcs8_ed25519_prefix = "\x30\x2e\x02\x01\x00\x30\x05\x06\x03\x2b\x65\x70\x04\x22\x04\x20";

fn test_timeout() Io.Timeout {
    return timeout_from_ms(5000);
}

const PemText = struct {
    bytes: [pem_bytes_max]u8 = undefined,
    len: usize = 0,

    fn text(self: *const PemText) []const u8 {
        return self.bytes[0..self.len];
    }
};

const Credentials = struct {
    root: PemText = .{},
    cert: PemText = .{},
    key: PemText = .{},

    fn init(self: *Credentials, seed: u8, issuer_seed: u8) !void {
        var der: [factory.bytes_max]u8 = undefined;
        const root = try factory.create(.{
            .subject = "torrent root",
            .issuer = "torrent root",
            .subject_seed = @splat(1),
            .issuer_seed = @splat(1),
            .is_ca = true,
            .key_usage = 32,
        }, &der);
        self.root.len = (try ssl_cert.encode_pem(root, &self.root.bytes)).len;
        const leaf = try factory.create(.{
            .subject = "peer",
            .issuer = "torrent root",
            .subject_seed = @splat(seed),
            .issuer_seed = @splat(issuer_seed),
            .key_usage = 1,
            .dns_name = test_name,
        }, &der);
        self.cert.len = (try ssl_cert.encode_pem(leaf, &self.cert.bytes)).len;
        var key_der: [48]u8 = undefined;
        @memcpy(key_der[0..16], pkcs8_ed25519_prefix);
        key_der[16..48].* = @splat(seed);
        var encoded: [64]u8 = undefined;
        const body = std.base64.standard.Encoder.encode(&encoded, &key_der);
        const key = try std.fmt.bufPrint(&self.key.bytes, "{s}\n{s}\n{s}\n", .{
            "-----BEGIN PRIVATE KEY-----",
            body,
            "-----END PRIVATE KEY-----",
        });
        self.key.len = key.len;
    }

    fn certificate(self: *const Credentials) Certificate {
        return .{
            .info_hash = test_info_hash,
            .torrent_ssl_cert_pem = self.root.text(),
            .name = test_name,
            .cert_pem = self.cert.text(),
            .key_pem = self.key.text(),
        };
    }
};

fn create_service(seed: u8, issuer_seed: u8) !*Service {
    const service = try std.testing.allocator.create(Service);
    errdefer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    service.now_sec = test_now_sec;
    var credentials: Credentials = undefined;
    in_place.assign_defaults(Credentials, &credentials);
    try credentials.init(seed, issuer_seed);
    try service.set_certificate(testing_io, credentials.certificate());
    return service;
}

fn destroy_service(service: *Service) void {
    service.stop(testing_io);
    std.testing.allocator.destroy(service);
}

fn wait_failure(service: *Service, io: Io) !peer_relay.Snapshot {
    for (0..500) |_| {
        const status = service.snapshot(io).relays;
        if (status.failed != 0) return status;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.TestRelayNeverFailed;
}

test "SSL torrents: relay carries peer wire bytes through mutual TLS into the target" {
    const io = testing_io;
    var target: echo.Server = .{};
    try target.start(io);
    defer target.stop(io);
    const seeder = try create_service(2, 1);
    defer destroy_service(seeder);
    const listening = try seeder.start(io, .{
        .listen_address = .{ .ip4 = .loopback(0) },
        .incoming_target = target.address(),
    });
    try std.testing.expectEqual(@as(u32, 1), listening.torrents);
    const leecher = try create_service(3, 1);
    defer destroy_service(leecher);
    const relay = try leecher.outgoing(io, test_info_hash, listening.address.?, test_timeout());
    const client = try tcp.connect(io, relay, test_timeout());
    defer client.close(io);
    var handshake: [68]u8 = undefined;
    for (&handshake, 0..) |*byte, index| byte.* = @truncate(index *% 5);
    try echo.round_trip(io, client, &handshake);
    var payload: [40000]u8 = undefined;
    for (&payload, 0..) |*byte, index| byte.* = @truncate(index *% 13);
    try echo.round_trip(io, client, &payload);
    try std.testing.expectEqual(@as(u32, 1), target.accepted.load(.acquire));
    try std.testing.expectEqual(@as(u64, 1), seeder.snapshot(io).accepted);
    try std.testing.expectError(
        error.SslCertificateRequired,
        leecher.outgoing(io, @splat(1), listening.address.?, test_timeout()),
    );
}

test "SSL torrents: peer certificate from another root is rejected before the target" {
    const io = testing_io;
    var target: echo.Server = .{};
    try target.start(io);
    defer target.stop(io);
    const seeder = try create_service(2, 1);
    defer destroy_service(seeder);
    const listening = try seeder.start(io, .{
        .listen_address = .{ .ip4 = .loopback(0) },
        .incoming_target = target.address(),
    });
    const stranger = try create_service(4, 9);
    defer destroy_service(stranger);
    const relay = try stranger.outgoing(io, test_info_hash, listening.address.?, test_timeout());
    const client = try tcp.connect(io, relay, test_timeout());
    defer client.close(io);
    echo.write_all(io, client, "hello") catch {};
    var tail: [8]u8 = undefined;
    const received = echo.read_some(io, client, &tail) catch 0;
    try std.testing.expectEqual(@as(usize, 0), received);
    const status = try wait_failure(seeder, io);
    const expected: ?anyerror = error.CertificateSignatureInvalid;
    try std.testing.expectEqual(expected, status.last_failure);
    try std.testing.expectEqual(@as(u32, 0), target.accepted.load(.acquire));
    try std.testing.expect(stranger.remove(io, test_info_hash));
    try std.testing.expect(!stranger.remove(io, test_info_hash));
}

const fixtures = "../crypto/testing/ssl_fixtures/";
const test_relay = @import("../net/proxy/test_relay.zig");

const Listening = struct {
    target: echo.Server = .{},
    seeder: *Service,
    address: Io.net.IpAddress,
};

fn start_seeder(io: Io, listening: *Listening) !void {
    try listening.target.start(io);
    errdefer listening.target.stop(io);
    const status = try listening.seeder.start(io, .{
        .listen_address = .{ .ip4 = .loopback(0) },
        .incoming_target = listening.target.address(),
    });
    listening.address = status.address.?;
}

fn exchange_through(io: Io, relay: Io.net.IpAddress) !void {
    const client = try tcp.connect(io, relay, test_timeout());
    defer client.close(io);
    var payload: [20000]u8 = undefined;
    for (&payload, 0..) |*byte, index| byte.* = @truncate(index *% 7);
    try echo.round_trip(io, client, &payload);
}

fn create_pem_service(certificate: Certificate) !*Service {
    const service = try std.testing.allocator.create(Service);
    errdefer std.testing.allocator.destroy(service);
    in_place.assign_defaults(Service, service);
    service.now_sec = test_now_sec;
    try service.set_certificate(testing_io, certificate);
    return service;
}

fn rsa_certificate(alias: ?InfoHash, seeding: bool) Certificate {
    return .{
        .info_hash = test_info_hash,
        .alias = alias,
        .torrent_ssl_cert_pem = @embedFile(fixtures ++ "root_rsa.pem"),
        .name = test_name,
        .cert_pem = if (seeding)
            @embedFile(fixtures ++ "leaf_rsa.pem")
        else
            @embedFile(fixtures ++ "leaf_p256.pem"),
        .key_pem = if (seeding)
            @embedFile(fixtures ++ "leaf_rsa.pkcs1.key")
        else
            @embedFile(fixtures ++ "leaf_p256.key"),
    };
}

test "SSL torrents: hybrid torrent dials by truncated v2 alias with RSA and P-256 PEM keys" {
    const io = testing_io;
    const alias: InfoHash = @splat(0x2e);
    var listening: Listening = .{
        .seeder = try create_pem_service(rsa_certificate(alias, true)),
        .address = undefined,
    };
    defer destroy_service(listening.seeder);
    try start_seeder(io, &listening);
    defer listening.target.stop(io);
    const leecher = try create_pem_service(rsa_certificate(alias, false));
    defer destroy_service(leecher);
    try std.testing.expect(leecher.has_certificate(io, alias));
    const route = leecher.peer_route(alias);
    try exchange_through(io, try route.route(io, listening.address, test_timeout()));
    const relay_address = try leecher.outgoing(
        io,
        test_info_hash,
        listening.address,
        test_timeout(),
    );
    try exchange_through(io, relay_address);
    try std.testing.expectEqual(@as(u32, 2), listening.target.accepted.load(.acquire));
    try std.testing.expect(leecher.remove(io, alias));
    try std.testing.expect(!leecher.has_certificate(io, test_info_hash));
}

test "SSL torrents: outgoing SSL dial is tunneled through the configured SOCKS5 proxy" {
    const io = testing_io;
    var listening: Listening = .{ .seeder = try create_service(2, 1), .address = undefined };
    defer destroy_service(listening.seeder);
    try start_seeder(io, &listening);
    defer listening.target.stop(io);
    var relay = try test_relay.Relay.init(io, .socks5);
    defer relay.deinit(io);
    var relay_future = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer relay_future.cancel(io) catch {};
    defer io.sleep(.fromMilliseconds(250), .awake) catch {};
    const leecher = try create_service(3, 1);
    defer destroy_service(leecher);
    leecher.set_outgoing_policy(io, .{ .proxy = .{
        .address = relay.address(),
        .policy = .{ .kind = .socks5 },
    } });
    const relay_address = try leecher.outgoing(
        io,
        test_info_hash,
        listening.address,
        test_timeout(),
    );
    try exchange_through(io, relay_address);
    try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
    try std.testing.expect(relay.target.?.eql(&listening.address));
    try std.testing.expectEqual(@as(u32, 1), listening.target.accepted.load(.acquire));
}

test "SSL torrents: blocked real address is refused before any SSL dial" {
    const io = testing_io;
    var listening: Listening = .{ .seeder = try create_service(2, 1), .address = undefined };
    defer destroy_service(listening.seeder);
    try start_seeder(io, &listening);
    defer listening.target.stop(io);
    const controller = try std.testing.allocator.create(ip_filter_controller.Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(ip_filter_controller.Controller, controller);
    _ = try controller.ban_peer(io, listening.address);
    const leecher = try create_service(3, 1);
    defer destroy_service(leecher);
    leecher.set_outgoing_policy(io, .{ .peer_filter = controller });
    const blocked = leecher.outgoing(io, test_info_hash, listening.address, test_timeout());
    try std.testing.expectError(error.IpAddressBlocked, blocked);
    try std.testing.expectEqual(@as(u64, 0), listening.seeder.snapshot(io).accepted);
    try std.testing.expectEqual(@as(u64, 0), leecher.snapshot(io).relays.started);
}

test "SSL torrents: startup memory scales certificate and requirement tables with transfers" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var memory = try Memory.init(allocator, relays_max);
    defer memory.deinit(allocator);
    try memory.init_torrents(allocator, 600);
    var service: Service = .{};
    try service.attach(memory);
    defer service.detach();
    try std.testing.expectEqual(@as(usize, 601), service.torrents_capacity());
    for (0..600) |index| {
        var hash: InfoHash = @splat(0);
        std.mem.writeInt(u32, hash[0..4], @intCast(index), .big);
        try service.require(io, hash, null);
    }
    var last: InfoHash = @splat(0);
    std.mem.writeInt(u32, last[0..4], 599, .big);
    try std.testing.expectEqual(last, service.required_hash(io, last).?);
    try std.testing.expectError(error.InvalidCapacity, memory.init_torrents(
        allocator,
        torrents_capacity_max + 1,
    ));
}
