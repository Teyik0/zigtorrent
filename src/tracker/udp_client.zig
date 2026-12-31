const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const codec = @import("udp.zig");
const udp_options = @import("udp_options.zig");
const proxy = @import("../net/proxy/root.zig");
const udp_send = @import("../net/udp_send.zig");

pub const relay_packet_bytes_max = 2048;

pub const timeout_ms_max: u32 = 60000;
pub const packets_max: u32 = 128;

pub const Options = struct {
    address: Io.net.IpAddress,
    info_hash: [20]u8,
    peer_id: [20]u8,
    left_bytes: u64,
    downloaded_bytes: u64 = 0,
    uploaded_bytes: u64 = 0,
    event: codec.Event = .none,
    port: u16,
    num_want: i32 = -1,
    timeout_ms: u32 = 30000,
    deadline: ?Io.Clock.Timestamp = null,
    url_data: []const u8 = &.{},
    key: ?u32 = null,
    proxy: ?proxy.Config = null,
    hostname: []const u8 = &.{},
};

pub const Buffers = struct { packet: []u8, peers: []codec.Peer };

pub const token_expiry_ms_default: u32 = 60000;
pub const retry_base_ms_default: u32 = 15000;

pub const Timing = struct {
    token_expiry_ms: u32 = token_expiry_ms_default,
    retry_base_ms: u32 = retry_base_ms_default,
};

pub fn discover(io: Io, options: Options, buffers: Buffers) !codec.AnnounceResponse {
    try validate_options(options, buffers);
    var bounded = options;
    bounded.deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, try deadline_ms(io, options)) * std.time.ns_per_ms),
    };
    var session = try Session.open_host(io, .{
        .address = options.address,
        .hostname = options.hostname,
        .config = options.proxy,
        .finish = bounded.deadline.?,
    });
    defer session.deinit(io);
    return session.announce(io, bounded, buffers);
}

fn validate_options(options: Options, buffers: Buffers) !void {
    if (options.timeout_ms == 0 or options.timeout_ms > timeout_ms_max) {
        return error.InvalidTimeout;
    }
    if (options.port == 0 or options.address.getPort() == 0) return error.InvalidPort;
    if (options.num_want < -1) return error.InvalidNumWant;
    if (buffers.packet.len < 20) return error.BufferTooSmall;
    _ = try udp_options.encoded_len(options.url_data.len);
}

pub const ScrapeOptions = struct {
    address: Io.net.IpAddress,
    info_hashes: []const [20]u8,
    timeout_ms: u32 = 30000,
    deadline: ?Io.Clock.Timestamp = null,
    proxy: ?proxy.Config = null,
    hostname: []const u8 = &.{},
};

pub const ScrapeBuffers = struct { packet: []u8, stats: []codec.Scrape };

pub fn scrape(io: Io, options: ScrapeOptions, buffers: ScrapeBuffers) !codec.ScrapeResponse {
    try validate_scrape(options, buffers);
    const finish_ms = try bounded_deadline_ms(io, options.timeout_ms, options.deadline);
    var session = try Session.open_host(io, .{
        .address = options.address,
        .hostname = options.hostname,
        .config = options.proxy,
        .finish = timestamp_ms(finish_ms),
    });
    defer session.deinit(io);
    return session.scrape(io, options, buffers);
}

fn validate_scrape(options: ScrapeOptions, buffers: ScrapeBuffers) !void {
    if (options.timeout_ms == 0 or options.timeout_ms > timeout_ms_max) {
        return error.InvalidTimeout;
    }
    if (options.address.getPort() == 0) return error.InvalidPort;
    const count = options.info_hashes.len;
    if (count == 0 or count > codec.scrape_hashes_max) return error.InvalidScrapeCount;
    if (buffers.packet.len < 8 + count * 12 or buffers.stats.len < count) {
        return error.BufferTooSmall;
    }
}

pub const Relay = struct {
    association: proxy.udp_relay.Association,
    destination: proxy.udp_relay.Destination,

    fn address(self: *const Relay) *const Io.net.IpAddress {
        return &self.association.relay.address;
    }

    fn wrap(self: *const Relay, request: []const u8, output: []u8) ![]const u8 {
        return self.association.relay.wrap(output, self.destination.endpoint(), request);
    }

    fn unwrap(self: *const Relay, from: Io.net.IpAddress, bytes: []const u8) ![]const u8 {
        const datagram = try self.association.relay.unwrap_named(from, bytes);
        if (!self.destination.matches(datagram.source)) return error.UnexpectedDestination;
        return datagram.payload;
    }
};

pub const OpenOptions = struct {
    address: Io.net.IpAddress,
    hostname: []const u8 = &.{},
    config: ?proxy.Config,
    finish: Io.Clock.Timestamp,
};

pub const Session = struct {
    socket: Io.net.Socket,
    address: Io.net.IpAddress,
    key: u32,
    connection: ?u64 = null,
    connection_received_ms: i64 = 0,
    last_transaction: ?u32 = null,
    announce_attempted: bool = false,
    relay: ?Relay = null,
    timing: Timing = .{},

    pub fn init(io: Io, address: Io.net.IpAddress) !Session {
        if (address.getPort() == 0) return error.InvalidPort;
        if (unspecified(address)) return error.UnresolvedAddress;
        return .{
            .socket = try wildcard(address).bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .address = address,
            .key = random_u32(io),
        };
    }

    pub fn open(
        io: Io,
        address: Io.net.IpAddress,
        config: ?proxy.Config,
        finish: Io.Clock.Timestamp,
    ) !Session {
        return open_host(io, .{ .address = address, .config = config, .finish = finish });
    }

    pub fn open_host(io: Io, options: OpenOptions) !Session {
        const active = options.config orelse return init(io, options.address);
        return switch (active.route(.tracker_udp)) {
            .direct => init(io, options.address),
            .udp_relay => init_relayed(io, options, active),
            .deny, .tunnel => error.SourceRouteDenied,
        };
    }

    fn init_relayed(io: Io, options: OpenOptions, config: proxy.Config) !Session {
        const address = options.address;
        if (address.getPort() == 0) return error.InvalidPort;
        if (config.policy.kind != .socks5) return error.SourceRouteDenied;
        const remote_name = unspecified(address);
        if (remote_name and (config.policy.dns != .proxy or options.hostname.len == 0 or
            numeric_host(options.hostname))) return error.LocalResolutionRequired;
        const destination = try proxy.udp_relay.Destination.init(
            address,
            if (remote_name) options.hostname else &.{},
        );
        const socket = try wildcard(config.address).bind(io, .{ .mode = .dgram, .protocol = .udp });
        errdefer socket.close(io);
        const association = try proxy.udp_relay.Association.open(io, .{
            .config = config,
            .source = socket.address,
            .deadline = options.finish,
        });
        return .{
            .socket = socket,
            .address = address,
            .key = random_u32(io),
            .relay = .{ .association = association, .destination = destination },
        };
    }

    pub fn relay_lost(self: *const Session, io: Io) bool {
        const relay = self.relay orelse return false;
        return proxy.udp_relay.control_lost(io, relay.association.control);
    }

    pub fn deinit(self: *Session, io: Io) void {
        self.socket.close(io);
        if (self.relay) |*relay| relay.association.close(io);
        self.relay = null;
        self.connection = null;
    }

    pub fn announce(
        self: *Session,
        io: Io,
        options: Options,
        buffers: Buffers,
    ) !codec.AnnounceResponse {
        self.announce_attempted = false;
        try validate_options(options, buffers);
        if (!options.address.eql(&self.address)) return error.InvalidTrackerAddress;
        return self.announce_connected(io, options, buffers) catch |err| {
            if (err != error.Canceled) self.connection = null;
            return err;
        };
    }

    fn announce_connected(
        self: *Session,
        io: Io,
        options: Options,
        buffers: Buffers,
    ) !codec.AnnounceResponse {
        var endpoint = Endpoint{
            .io = io,
            .socket = self.socket,
            .address = self.address,
            .relay = if (self.relay) |*relay| relay else null,
            .deadline_ms = try deadline_ms(io, options),
            .retry_base_ms = self.timing.retry_base_ms,
        };
        var request: [98 + udp_options.output_bytes_max]u8 = undefined;
        while (now_ms(io) < endpoint.deadline_ms) {
            const connection = try self.ensure_connection(endpoint, buffers.packet);
            if (connection == .failure) return .{ .failure = connection.failure };
            const transaction = self.next_transaction(io);
            const announce_bytes = try encode_announce(options, .{
                .connection = connection.success,
                .transaction = transaction,
                .key = options.key orelse self.key,
            }, &request);
            endpoint.connection_expires_ms = self.connection_received_ms +|
                self.timing.token_expiry_ms;
            self.announce_attempted = true;
            const response = endpoint.exchange(
                announce_bytes,
                transaction,
                buffers.packet,
            ) catch |err| {
                if (err != error.ConnectionExpired) return err;
                self.connection = null;
                endpoint.connection_expires_ms = null;
                continue;
            };
            const decoded = try codec.announce_response(response, .{
                .transaction_id = transaction,
                .family = if (self.address == .ip4) .ipv4 else .ipv6,
            }, buffers.peers);
            if (decoded == .failure) self.connection = null;
            return decoded;
        }
        return error.Timeout;
    }

    pub fn scrape(
        self: *Session,
        io: Io,
        options: ScrapeOptions,
        buffers: ScrapeBuffers,
    ) !codec.ScrapeResponse {
        try validate_scrape(options, buffers);
        if (!options.address.eql(&self.address)) return error.InvalidTrackerAddress;
        return self.scrape_connected(io, options, buffers) catch |err| {
            if (err != error.Canceled) self.connection = null;
            return err;
        };
    }

    fn scrape_connected(
        self: *Session,
        io: Io,
        options: ScrapeOptions,
        buffers: ScrapeBuffers,
    ) !codec.ScrapeResponse {
        var endpoint = Endpoint{
            .io = io,
            .socket = self.socket,
            .address = self.address,
            .relay = if (self.relay) |*relay| relay else null,
            .deadline_ms = try bounded_deadline_ms(io, options.timeout_ms, options.deadline),
            .retry_base_ms = self.timing.retry_base_ms,
        };
        var request: [16 + codec.scrape_hashes_max * 20]u8 = undefined;
        while (now_ms(io) < endpoint.deadline_ms) {
            const connection = try self.ensure_connection(endpoint, buffers.packet);
            if (connection == .failure) return .{ .failure = connection.failure };
            const transaction = self.next_transaction(io);
            const scrape_bytes = try codec.scrape_request(.{
                .connection_id = connection.success,
                .transaction_id = transaction,
            }, options.info_hashes, &request);
            endpoint.connection_expires_ms = self.connection_received_ms +|
                self.timing.token_expiry_ms;
            const reply = endpoint.exchange(scrape_bytes, transaction, buffers.packet) catch |err| {
                if (err != error.ConnectionExpired) return err;
                self.connection = null;
                endpoint.connection_expires_ms = null;
                continue;
            };
            const decoded = try codec.scrape_response(reply, .{
                .transaction_id = transaction,
                .hash_count = @intCast(options.info_hashes.len),
            }, buffers.stats);
            if (decoded == .failure) self.connection = null;
            return decoded;
        }
        return error.Timeout;
    }

    fn ensure_connection(self: *Session, endpoint: Endpoint, packet: []u8) !codec.ConnectResponse {
        if (self.connection_valid(now_ms(endpoint.io))) return .{ .success = self.connection.? };
        self.connection = null;
        const transaction = self.next_transaction(endpoint.io);
        var request: [16]u8 = undefined;
        const response = try codec.connect_response(try endpoint.exchange(
            try codec.connect_request(transaction, &request),
            transaction,
            packet,
        ), transaction);
        if (response == .success) {
            self.connection = response.success;
            self.connection_received_ms = now_ms(endpoint.io);
        }
        return response;
    }

    fn connection_valid(self: *const Session, current_ms: i64) bool {
        const elapsed_ms = @as(i128, current_ms) - self.connection_received_ms;
        return self.connection != null and elapsed_ms >= 0 and
            elapsed_ms < self.timing.token_expiry_ms;
    }

    fn next_transaction(self: *Session, io: Io) u32 {
        var value = random_u32(io);
        if (self.last_transaction == value) value ^= 1;
        self.last_transaction = value;
        return value;
    }
};

fn deadline_ms(io: Io, options: Options) !i64 {
    return bounded_deadline_ms(io, options.timeout_ms, options.deadline);
}

fn bounded_deadline_ms(io: Io, timeout_ms: u32, bound: ?Io.Clock.Timestamp) !i64 {
    const now = now_ms(io);
    const finish = now + timeout_ms;
    const supplied = bound orelse return finish;
    if (supplied.clock != .awake) return error.InvalidDeadline;
    const milliseconds = @divTrunc(supplied.raw.nanoseconds, std.time.ns_per_ms);
    const result = @min(@as(i96, finish), milliseconds);
    if (result <= now) return error.Timeout;
    return @intCast(result);
}

const AnnounceIdentity = struct { connection: u64, transaction: u32, key: u32 };

fn encode_announce(options: Options, identity: AnnounceIdentity, output: []u8) ![]const u8 {
    _ = try codec.announce_request(.{
        .connection_id = identity.connection,
        .transaction_id = identity.transaction,
        .info_hash = options.info_hash,
        .peer_id = options.peer_id,
        .left_bytes = options.left_bytes,
        .downloaded_bytes = options.downloaded_bytes,
        .uploaded_bytes = options.uploaded_bytes,
        .event = options.event,
        .key = identity.key,
        .num_want = options.num_want,
        .port = options.port,
        .family = if (options.address == .ip4) .ipv4 else .ipv6,
    }, output);
    const extra = try udp_options.encode_url_data(options.url_data, output[98..]);
    return output[0 .. 98 + extra.len];
}

const Endpoint = struct {
    io: Io,
    socket: Io.net.Socket,
    address: Io.net.IpAddress,
    relay: ?*const Relay = null,
    deadline_ms: i64,
    connection_expires_ms: ?i64 = null,
    retry_base_ms: u32 = retry_base_ms_default,

    fn send(self: Endpoint, request: []const u8, finish_ms: i64) !void {
        const relay = self.relay orelse
            return udp_send.send(
                self.io,
                &self.socket,
                &self.address,
                request,
                deadline(finish_ms),
            );
        var wrapped: [relay_packet_bytes_max]u8 = undefined;
        const bytes = try relay.wrap(request, &wrapped);
        try udp_send.send(self.io, &self.socket, relay.address(), bytes, deadline(finish_ms));
    }

    fn accept(self: Endpoint, message: Io.net.IncomingMessage) ?[]const u8 {
        const relay = self.relay orelse {
            if (!message.from.eql(&self.address)) return null;
            return message.data;
        };
        if (!message.from.eql(relay.address())) return null;
        return relay.unwrap(message.from, message.data) catch null;
    }

    fn exchange(
        self: Endpoint,
        request: []const u8,
        transaction: u32,
        packet: []u8,
    ) ![]const u8 {
        var attempt: u8 = 0;
        var packets: u32 = 0;
        const finish_ms = if (self.connection_expires_ms) |expires|
            @min(expires, self.deadline_ms)
        else
            self.deadline_ms;
        while (now_ms(self.io) < finish_ms) {
            try self.send(request, finish_ms);
            const delay_ms = retry_delay_base_ms(self.retry_base_ms, attempt);
            const retry_ms = @min(finish_ms, now_ms(self.io) + delay_ms);
            while (now_ms(self.io) < retry_ms) {
                const message = self.socket.receiveTimeout(
                    self.io,
                    packet,
                    deadline(retry_ms),
                ) catch |err| switch (err) {
                    error.Timeout => break,
                    else => return err,
                };
                packets += 1;
                if (packets > packets_max) return error.TooManyPackets;
                const data = self.accept(message) orelse continue;
                if (message.flags.trunc) return error.PacketTooLarge;
                if (data.len < 8) continue;
                const received = std.mem.readInt(u32, data[4..8], .big);
                if (received != transaction) continue;
                return data;
            }
            if (retry_ms == finish_ms) break;
            attempt = @min(attempt + 1, 8);
        }
        if (finish_ms < self.deadline_ms) return error.ConnectionExpired;
        return error.Timeout;
    }
};

pub fn retry_delay_ms(attempt: u8) u32 {
    return retry_delay_base_ms(retry_base_ms_default, attempt);
}

pub fn retry_delay_base_ms(base_ms: u32, attempt: u8) u32 {
    const shift: u5 = @intCast(@min(attempt, 8));
    return std.math.shlExact(u32, base_ms, shift) catch std.math.maxInt(u32);
}

fn wildcard(address: Io.net.IpAddress) Io.net.IpAddress {
    return switch (address) {
        .ip4 => .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
        .ip6 => .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } },
    };
}

fn unspecified(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
}

fn numeric_host(name: []const u8) bool {
    _ = Io.net.IpAddress.parse(name, 0) catch return false;
    return true;
}

fn timestamp_ms(milliseconds: i64) Io.Clock.Timestamp {
    return .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, milliseconds) * std.time.ns_per_ms),
    };
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn deadline(milliseconds: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, milliseconds) * std.time.ns_per_ms),
    } };
}

fn random_u32(io: Io) u32 {
    var bytes: [4]u8 = undefined;
    io.random(&bytes);
    return std.mem.readInt(u32, &bytes, .big);
}

pub fn peer_address(peer: codec.Peer) Io.net.IpAddress {
    return switch (peer) {
        .ipv4 => |value| .{ .ip4 = .{ .bytes = value.address, .port = value.port } },
        .ipv6 => |value| .{ .ip6 = .{ .bytes = value.address, .port = value.port } },
    };
}

test {
    _ = @import("session_stop_test.zig");
}

test "tracker UDP client: retry delays follow bounded exponential schedule" {
    for (0..9) |attempt| {
        const shift: u5 = @intCast(attempt);
        try std.testing.expectEqual(@as(u32, 15000) << shift, retry_delay_ms(@intCast(attempt)));
    }
    try std.testing.expectEqual(@as(u32, 3840000), retry_delay_ms(255));
}

test "tracker UDP client: invalid options fail before socket creation" {
    var packet: [20]u8 = undefined;
    var peers: [1]codec.Peer = undefined;
    const buffers = Buffers{ .packet = &packet, .peers = &peers };
    var options = Options{
        .address = .{ .ip4 = .loopback(6969) },
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .left_bytes = 0,
        .port = 6881,
        .timeout_ms = 0,
    };
    try std.testing.expectError(error.InvalidTimeout, discover(testing_io, options, buffers));
    options.timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, discover(testing_io, options, buffers));
    options.timeout_ms = 100;
    options.port = 0;
    try std.testing.expectError(error.InvalidPort, discover(testing_io, options, buffers));
    options.port = 6881;
    options.num_want = -2;
    try std.testing.expectError(error.InvalidNumWant, discover(testing_io, options, buffers));
    options.num_want = 1;
    try std.testing.expectError(error.BufferTooSmall, discover(testing_io, options, .{
        .packet = packet[0..19],
        .peers = &peers,
    }));
}

test "tracker UDP client: extreme absolute deadlines stay bounded without conversion overflow" {
    var options = Options{
        .address = .{ .ip4 = .loopback(6969) },
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .left_bytes = 1,
        .port = 6881,
        .timeout_ms = 100,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(std.math.maxInt(i96)) },
    };
    const bounded = try deadline_ms(testing_io, options);
    try std.testing.expect(bounded <= now_ms(testing_io) + options.timeout_ms);
    options.deadline = .{ .clock = .awake, .raw = .fromNanoseconds(std.math.minInt(i96)) };
    try std.testing.expectError(error.Timeout, deadline_ms(testing_io, options));
}

test "tracker UDP client: session connection lifetime excludes the exact minute boundary" {
    var session = Session{
        .socket = undefined,
        .address = .{ .ip4 = .loopback(6969) },
        .key = 1,
    };
    try std.testing.expect(!session.connection_valid(0));
    session.connection = 123;
    session.connection_received_ms = 1000;
    try std.testing.expect(session.connection_valid(1000));
    try std.testing.expect(session.connection_valid(60999));
    try std.testing.expect(!session.connection_valid(61000));
    try std.testing.expect(!session.connection_valid(999));
    session.connection_received_ms = std.math.minInt(i64);
    try std.testing.expect(!session.connection_valid(std.math.maxInt(i64)));
    session.connection_received_ms = std.math.maxInt(i64);
    try std.testing.expect(!session.connection_valid(std.math.minInt(i64)));
}

test "tracker UDP client: token expiry and retransmit base follow the session timing" {
    var session = Session{
        .socket = undefined,
        .address = .{ .ip4 = .loopback(6969) },
        .key = 1,
        .timing = .{ .token_expiry_ms = 5000, .retry_base_ms = 2000 },
    };
    session.connection = 9;
    session.connection_received_ms = 1000;
    try std.testing.expect(session.connection_valid(5999));
    try std.testing.expect(!session.connection_valid(6000));
    try std.testing.expectEqual(@as(u32, 8000), retry_delay_base_ms(2000, 2));
    try std.testing.expectEqual(std.math.maxInt(u32), retry_delay_base_ms(0x0100_0000, 8));
}

test "tracker UDP client: public counters events and session key reach the wire unchanged" {
    var output: [98 + udp_options.output_bytes_max]u8 = undefined;
    const options = Options{
        .address = .{ .ip4 = .loopback(6969) },
        .info_hash = @splat(0x12),
        .peer_id = @splat(0x34),
        .left_bytes = 0,
        .downloaded_bytes = std.math.maxInt(u64),
        .uploaded_bytes = 0x123456789abcdef0,
        .event = .stopped,
        .port = 6881,
        .url_data = "/announce?auth=a%2Bb",
    };
    const identity = AnnounceIdentity{ .connection = 123, .transaction = 456, .key = 789 };
    const bytes = try encode_announce(options, identity, &output);
    try std.testing.expect(bytes.len > 98);
    try std.testing.expectEqual(@as(u64, 123), std.mem.readInt(u64, bytes[0..8], .big));
    try std.testing.expectEqual(@as(u32, 456), std.mem.readInt(u32, bytes[12..16], .big));
    try std.testing.expectEqualSlices(u8, &options.info_hash, bytes[16..36]);
    try std.testing.expectEqualSlices(u8, &options.peer_id, bytes[36..56]);
    try std.testing.expectEqual(
        options.downloaded_bytes,
        std.mem.readInt(u64, bytes[56..64], .big),
    );
    try std.testing.expectEqual(@as(u64, 0), std.mem.readInt(u64, bytes[64..72], .big));
    try std.testing.expectEqual(options.uploaded_bytes, std.mem.readInt(u64, bytes[72..80], .big));
    try std.testing.expectEqual(@as(u32, 3), std.mem.readInt(u32, bytes[80..84], .big));
    try std.testing.expectEqual(identity.key, std.mem.readInt(u32, bytes[88..92], .big));
    try std.testing.expectEqual(options.port, std.mem.readInt(u16, bytes[96..98], .big));
}

test "tracker UDP client: session rejects endpoint changes before using its socket" {
    var session = Session{
        .socket = undefined,
        .address = .{ .ip4 = .loopback(6969) },
        .key = 1,
    };
    var packet: [20]u8 = undefined;
    var peers: [1]codec.Peer = undefined;
    const options = Options{
        .address = .{ .ip4 = .loopback(6970) },
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .left_bytes = 0,
        .port = 6881,
    };
    try std.testing.expectError(
        error.InvalidTrackerAddress,
        session.announce(testing_io, options, .{
            .packet = &packet,
            .peers = &peers,
        }),
    );
    const first = session.next_transaction(testing_io);
    try std.testing.expect(first != session.next_transaction(testing_io));
}

fn answer_once(io: Io, socket: Io.net.Socket) !void {
    const limit: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
    var bytes: [16]u8 = undefined;
    const request = try socket.receiveTimeout(io, &bytes, limit);
    try socket.sendTimeout(io, &request.from, request.data, limit);
}

test "tracker UDP client: a request refused for lack of system buffers is sent again" {
    const testing = @import("../io/testing.zig");
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const remote = try local.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
    defer remote.close(testing_io);
    const socket = try local.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(testing_io);
    var future = try testing_io.concurrent(answer_once, .{ testing_io, remote });
    defer future.cancel(testing_io) catch {};
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 2 });
    defer refusal.uninstall();
    const endpoint: Endpoint = .{
        .io = io,
        .socket = socket,
        .address = remote.address,
        .deadline_ms = now_ms(io) + 5000,
        .retry_base_ms = 50,
    };
    var packet: [16]u8 = undefined;
    const answer = try endpoint.exchange("\x00\x00\x00\x00\x00\x00\x00\x07", 7, &packet);
    try std.testing.expectEqual(@as(usize, 8), answer.len);
    try std.testing.expectEqual(@as(u32, 1), refusal.refused_count());
}

test "tracker UDP client: requests refused for lack of system buffers end at the deadline" {
    const testing = @import("../io/testing.zig");
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(testing_io);
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 1 });
    defer refusal.uninstall();
    const endpoint: Endpoint = .{
        .io = io,
        .socket = socket,
        .address = socket.address,
        .deadline_ms = now_ms(io) + 1000,
        .retry_base_ms = 50,
    };
    var packet: [16]u8 = undefined;
    const cpu = testing.CpuUse.start();
    try std.testing.expectError(error.Timeout, endpoint.exchange("request", 7, &packet));
    try cpu.expect_mostly_idle();
    const wake_early_ms_max = 50;
    try std.testing.expect(now_ms(io) + wake_early_ms_max >= endpoint.deadline_ms);
    const refused = refusal.refused_count();
    errdefer std.debug.print("{d} requests refused\n", .{refused});
    try std.testing.expect(refused >= 2 and refused <= 5);
}

const TestScrapeTracker = struct {
    socket: Io.net.Socket,
    scrapes: u32 = 0,

    fn serve(self: *TestScrapeTracker, io: Io) !void {
        var bytes: [128]u8 = undefined;
        for (0..2) |_| {
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            var reply: [32]u8 = @splat(0);
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            @memcpy(reply[4..8], message.data[12..16]);
            var length: usize = 16;
            if (action == 0) {
                std.mem.writeInt(u64, reply[8..16], 77, .big);
            } else {
                try std.testing.expectEqual(@as(u32, 2), action);
                const connection = std.mem.readInt(u64, message.data[0..8], .big);
                try std.testing.expectEqual(@as(u64, 77), connection);
                try std.testing.expectEqual(@as(usize, 36), message.data.len);
                std.mem.writeInt(u32, reply[0..4], 2, .big);
                std.mem.writeInt(u32, reply[8..12], 5, .big);
                std.mem.writeInt(u32, reply[12..16], 6, .big);
                std.mem.writeInt(u32, reply[16..20], 7, .big);
                length = 20;
                self.scrapes += 1;
            }
            try self.socket.sendTimeout(io, &message.from, reply[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }
};

test "tracker UDP client: BEP 15 scrape connects then decodes ordered statistics" {
    const io = testing_io;
    var remote = TestScrapeTracker{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(TestScrapeTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var packet: [64]u8 = undefined;
    var stats: [1]codec.Scrape = undefined;
    const response = try scrape(io, .{
        .address = remote.socket.address,
        .info_hashes = &.{@as([20]u8, @splat(9))},
        .timeout_ms = 2000,
    }, .{ .packet = &packet, .stats = &stats });
    try std.testing.expectEqualDeep(
        codec.Scrape{ .seeders = 5, .completed = 6, .leechers = 7 },
        response.success[0],
    );
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), remote.scrapes);
}

test "tracker UDP client: scrape validates counts timeouts and buffers before sockets" {
    var packet: [64]u8 = undefined;
    var stats: [2]codec.Scrape = undefined;
    const hashes: [2][20]u8 = @splat(@splat(0));
    var options = ScrapeOptions{
        .address = .{ .ip4 = .loopback(6969) },
        .info_hashes = &hashes,
    };
    const buffers = ScrapeBuffers{ .packet = &packet, .stats = &stats };
    try std.testing.expectError(error.BufferTooSmall, scrape(testing_io, options, .{
        .packet = &packet,
        .stats = stats[0..1],
    }));
    try std.testing.expectError(error.BufferTooSmall, scrape(testing_io, options, .{
        .packet = packet[0..31],
        .stats = &stats,
    }));
    options.info_hashes = hashes[0..0];
    try std.testing.expectError(error.InvalidScrapeCount, scrape(testing_io, options, buffers));
    options.info_hashes = &hashes;
    options.timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, scrape(testing_io, options, buffers));
    options.timeout_ms = 100;
    options.address = .{ .ip4 = .loopback(0) };
    try std.testing.expectError(error.InvalidPort, scrape(testing_io, options, buffers));
}

const TestUdpRelay = struct {
    control: Io.net.Server,
    socket: Io.net.Socket,
    tracker: Io.net.IpAddress,
    relayed: u32 = 0,

    fn serve(self: *TestUdpRelay, io: Io) !void {
        const stream = try self.control.accept(io);
        defer stream.close(io);
        var greeting: [10]u8 = undefined;
        try test_read(io, stream, greeting[0..3]);
        try std.testing.expectEqualSlices(u8, "\x05\x01\x00", greeting[0..3]);
        try test_write(io, stream, "\x05\x00");
        try test_read(io, stream, &greeting);
        try std.testing.expectEqualSlices(u8, "\x05\x03\x00\x01\x00\x00\x00\x00", greeting[0..8]);
        var reply: [10]u8 = .{ 5, 0, 0, 1, 127, 0, 0, 1, 0, 0 };
        std.mem.writeInt(u16, reply[8..10], self.socket.address.getPort(), .big);
        try test_write(io, stream, &reply);
        for (0..2) |_| try self.forward(io);
    }

    fn forward(self: *TestUdpRelay, io: Io) !void {
        const limit: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
        var bytes: [256]u8 = undefined;
        const request = try self.socket.receiveTimeout(io, &bytes, limit);
        const client = request.from;
        try std.testing.expectEqualSlices(u8, "\x00\x00\x00\x01", request.data[0..4]);
        const port = std.mem.readInt(u16, request.data[8..10], .big);
        try std.testing.expectEqual(self.tracker.getPort(), port);
        try self.socket.sendTimeout(io, &self.tracker, request.data[10..], limit);
        var answer: [256]u8 = undefined;
        const response = try self.socket.receiveTimeout(io, answer[10..], limit);
        try std.testing.expect(response.from.eql(&self.tracker));
        @memcpy(answer[0..10], request.data[0..10]);
        try self.socket.sendTimeout(io, &client, answer[0 .. 10 + response.data.len], limit);
        self.relayed += 1;
    }
};

fn test_read(io: Io, stream: Io.net.Stream, bytes: []u8) !void {
    var reader_buffer: [64]u8 = undefined;
    var reader = stream.reader(io, &reader_buffer);
    try reader.interface.readSliceAll(bytes);
}

fn test_write(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var writer_buffer: [64]u8 = undefined;
    var writer = stream.writer(io, &writer_buffer);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

test "tracker UDP client: SOCKS5 UDP association relays scrape without direct tracker packets" {
    const io = testing_io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var tracker = TestScrapeTracker{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
    };
    defer tracker.socket.close(io);
    var relay: TestUdpRelay = .{
        .control = try loopback.listen(io, .{}),
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .tracker = tracker.socket.address,
    };
    defer relay.control.deinit(io);
    defer relay.socket.close(io);
    var tracker_future = try io.concurrent(TestScrapeTracker.serve, .{ &tracker, io });
    defer _ = tracker_future.cancel(io) catch {};
    var relay_future = try io.concurrent(TestUdpRelay.serve, .{ &relay, io });
    defer _ = relay_future.cancel(io) catch {};
    var packet: [64]u8 = undefined;
    var stats: [1]codec.Scrape = undefined;
    const response = try scrape(io, .{
        .address = tracker.socket.address,
        .info_hashes = &.{@as([20]u8, @splat(9))},
        .timeout_ms = 3000,
        .proxy = .{
            .address = relay.control.socket.address,
            .policy = .{ .kind = .socks5, .udp_associate = true },
        },
    }, .{ .packet = &packet, .stats = &stats });
    try std.testing.expectEqual(@as(u32, 5), response.success[0].seeders);
    try relay_future.await(io);
    try tracker_future.await(io);
    try std.testing.expectEqual(@as(u32, 2), relay.relayed);
}

test "tracker UDP client: required proxy without UDP association denies before sockets" {
    var packet: [64]u8 = undefined;
    var stats: [1]codec.Scrape = undefined;
    try std.testing.expectError(error.SourceRouteDenied, scrape(testing_io, .{
        .address = .{ .ip4 = .loopback(6969) },
        .info_hashes = &.{@as([20]u8, @splat(9))},
        .proxy = .{ .address = .{ .ip4 = .loopback(1080) }, .policy = .{ .kind = .socks5 } },
    }, .{ .packet = &packet, .stats = &stats }));
}

test "tracker UDP client: a direct session never sends to an unspecified address" {
    const io = testing_io;
    const finish: Io.Clock.Timestamp = .{ .clock = .awake, .raw = .fromNanoseconds(0) };
    for ([_]Io.net.IpAddress{
        .{ .ip4 = .{ .bytes = @splat(0), .port = 6969 } },
        .{ .ip6 = .{ .bytes = @splat(0), .port = 6969 } },
    }) |placeholder| {
        try std.testing.expectError(error.UnresolvedAddress, Session.open_host(io, .{
            .address = placeholder,
            .hostname = "tracker.test",
            .config = null,
            .finish = finish,
        }));
        try std.testing.expectError(error.UnresolvedAddress, Session.open_host(io, .{
            .address = placeholder,
            .hostname = "tracker.test",
            .config = .{
                .address = .{ .ip4 = .loopback(1080) },
                .policy = .{ .kind = .socks5, .trackers = false, .require_proxy = false },
            },
            .finish = finish,
        }));
    }
}
