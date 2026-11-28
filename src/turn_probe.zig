const std = @import("std");
const wire = @import("net/turn/wire.zig");
const address_policy = @import("net/utp/address.zig");
const runtime_module = @import("io/runtime.zig");
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 6) return error.InvalidArguments;
    const address = try Io.net.IpAddress.parseLiteral(args[1]);
    const server = try Io.net.IpAddress.parseLiteral(args[2]);
    const peer = try Io.net.IpAddress.parseLiteral(args[5]);
    try address_policy.validate_listen(address);
    try address_policy.validate_peer(server);
    try address_policy.validate_peer(peer);
    if (!address_policy.same_family(address, server)) return error.TurnAddressFamily;
    const credentials: wire.Credentials = .{ .username = args[3], .password = args[4] };
    try credentials.validate();
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const socket = try address.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
        .ip6_only = if (address == .ip6) true else null,
    });
    defer socket.close(io);
    var service: Service = .{
        .io = io,
        .socket = socket,
        .server = server,
        .peer = peer,
        .credentials = credentials,
        .deadline_ms = try now_ms(io) + 20000,
    };
    defer if (service.authentication) |*auth| std.crypto.secureZero(u8, &auth.key);
    var bytes: [4096]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &bytes);
    const baseline = runtime.pool.snapshot();
    try service.run(&writer.interface);
    const after = runtime.pool.snapshot();
    try writer.interface.print(
        "{{\"event\":\"finished\",\"pool_calls_after_start\":{d},\"pool_used\":{d}," ++
            "\"received\":{d},\"ignored\":{d},\"stale_retries\":{d}}}\n",
        .{
            after.calls - baseline.calls,
            after.used,
            service.received,
            service.ignored,
            service.stale_retries,
        },
    );
    try writer.interface.flush();
}

const Service = struct {
    io: Io,
    socket: Io.net.Socket,
    server: Io.net.IpAddress,
    peer: Io.net.IpAddress,
    credentials: wire.Credentials,
    authentication: ?wire.Authentication = null,
    challenge: wire.Challenge = undefined,
    input: [2049]u8 = undefined,
    output: [2048]u8 = undefined,
    attributes: [wire.stun.attributes_max]wire.stun.Attribute = undefined,
    deadline_ms: u64,
    received: u16 = 0,
    ignored: u16 = 0,
    stale_retries: u8 = 0,

    fn run(self: *Service, writer: *Io.Writer) !void {
        const first = try self.exchange(.allocate, 600);
        self.challenge = try wire.decode_challenge(first);
        self.authentication = try self.challenge.authenticate(self.credentials);
        const allocated = try wire.decode_allocation(try self.control(.allocate, 600));
        if ((allocated.relayed == .ip6) != (self.peer == .ip6))
            return error.TurnAddressFamily;
        if ((allocated.mapped == .ip6) != (self.socket.address == .ip6))
            return error.TurnAddressFamily;
        try writer.print(
            "{{\"event\":\"allocated\",\"relayed\":\"{f}\",\"mapped\":\"{f}\"," ++
                "\"lifetime_secs\":{d}}}\n",
            .{ allocated.relayed, allocated.mapped, allocated.lifetime_secs },
        );
        try writer.flush();
        try wire.decode_permission(try self.control(.create_permission, 0));
        var payload: [wire.payload_bytes_max]u8 = undefined;
        for (&payload, 0..) |*byte, index| byte.* = @intCast((index * 37 + 17) % 251);
        for ([_]usize{ 0, 1024, wire.payload_bytes_max }) |length|
            try self.echo(payload[0..length], writer);
        const refreshed = try wire.decode_lifetime(try self.control(.refresh, 120));
        if (refreshed == 0) return error.TurnInvalidLifetime;
        const released = try wire.decode_lifetime(try self.control(.refresh, 0));
        if (released != 0) return error.TurnReleaseFailed;
        try writer.print(
            "{{\"event\":\"released\",\"refreshed_secs\":{d},\"remaining_secs\":{d}}}\n",
            .{ refreshed, released },
        );
        try writer.flush();
    }

    fn control(self: *Service, method: wire.stun.Method, lifetime_secs: u32) !wire.stun.Checked {
        for (0..3) |_| {
            const response = try self.exchange(method, lifetime_secs);
            if (response.message.header.class == .success) return response;
            if (try wire.error_code(response) != 438) return error.TurnServerRejected;
            const next = try wire.decode_challenge(response);
            if (!std.mem.eql(u8, next.realm(), self.challenge.realm()))
                return error.TurnRealmChanged;
            self.challenge = next;
            self.authentication = try self.challenge.authenticate(self.credentials);
            self.stale_retries += 1;
        }
        return error.TurnChallengeLimit;
    }

    fn exchange(self: *Service, method: wire.stun.Method, lifetime_secs: u32) !wire.stun.Checked {
        var transaction: [12]u8 = undefined;
        self.io.random(&transaction);
        const request = try self.encode(method, transaction, lifetime_secs);
        var attempts: u8 = 0;
        var next_ms: u64 = 0;
        while (try now_ms(self.io) < self.deadline_ms) {
            const now = try now_ms(self.io);
            if (now >= next_ms) {
                if (attempts == 7) return error.TurnTimeout;
                try self.socket.sendTimeout(self.io, &self.server, request, deadline(
                    @min(self.deadline_ms, now + 100),
                ));
                attempts += 1;
                const delay = retry_delay(attempts);
                next_ms = now + delay;
            }
            const bytes = try self.receive() orelse continue;
            const message = wire.stun.parse_method(bytes, &self.attributes, method) catch {
                self.ignored += 1;
                continue;
            };
            if (!std.mem.eql(u8, &message.header.transaction, &transaction)) {
                self.ignored += 1;
                continue;
            }
            if (message.header.class != .success and message.header.class != .failure)
                return error.TurnUnexpectedClass;
            return message.verify(.{
                .key = if (self.authentication) |*auth| &auth.key else null,
                .integrity_required = message.header.class == .success,
                .fingerprint_required = false,
            });
        }
        return error.TurnTimeout;
    }

    fn encode(
        self: *Service,
        method: wire.stun.Method,
        transaction: [12]u8,
        secs: u32,
    ) ![]const u8 {
        return switch (method) {
            .allocate => wire.allocate(.{
                .transaction = transaction,
                .authentication = self.authentication,
                .family = if (self.peer == .ip6) .ip6 else .ip4,
                .lifetime_secs = secs,
            }, &self.output),
            .refresh => wire.refresh(.{
                .transaction = transaction,
                .authentication = self.authentication orelse
                    return error.TurnNotAuthenticated,
                .lifetime_secs = secs,
            }, &self.output),
            .create_permission => wire.permission(.{
                .transaction = transaction,
                .authentication = self.authentication orelse
                    return error.TurnNotAuthenticated,
                .peer = self.peer,
            }, &self.output),
            else => error.TurnUnsupportedMethod,
        };
    }

    fn echo(self: *Service, payload: []const u8, writer: *Io.Writer) !void {
        var transaction: [12]u8 = undefined;
        self.io.random(&transaction);
        const bytes = try wire.send(.{
            .transaction = transaction,
            .peer = self.peer,
            .bytes = payload,
        }, &self.output);
        try self.socket.sendTimeout(self.io, &self.server, bytes, deadline(self.deadline_ms));
        while (try now_ms(self.io) < self.deadline_ms) {
            const received = try self.receive() orelse continue;
            const message = try wire.stun.parse_method(received, &self.attributes, .data);
            const checked = try message.verify(.{
                .integrity_required = false,
                .fingerprint_required = false,
            });
            const data = try wire.decode_data(checked);
            if (!data.peer.eql(&self.peer)) return error.TurnWrongPeer;
            if (!std.mem.eql(u8, payload, data.bytes)) return error.TurnPayloadMismatch;
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(data.bytes, &hash, .{});
            try writer.print("{{\"event\":\"echo\",\"bytes\":{d},\"sha256\":\"{s}\"}}\n", .{
                data.bytes.len, std.fmt.bytesToHex(&hash, .lower),
            });
            try writer.flush();
            return;
        }
        return error.TurnTimeout;
    }

    fn receive(self: *Service) !?[]const u8 {
        const now = try now_ms(self.io);
        const packet = self.socket.receiveTimeout(self.io, &self.input, deadline(
            @min(self.deadline_ms, now + 25),
        )) catch |err| switch (err) {
            error.Timeout => return null,
            else => return err,
        };
        if (self.received == 4096) return error.TurnPacketsFull;
        self.received += 1;
        if (packet.flags.trunc or !self.server.eql(&packet.from)) {
            self.ignored += 1;
            return null;
        }
        return packet.data;
    }
};

fn retry_delay(attempts: u8) u64 {
    if (attempts == 7) return 8000;
    return @as(u64, 500) << @as(u6, @intCast(attempts - 1));
}

fn now_ms(io: Io) !u64 {
    const now = std.math.cast(u64, Io.Clock.awake.now(io).toMilliseconds()) orelse
        return error.ClockWentBackwards;
    if (now > std.math.maxInt(u64) - 120000) return error.InvalidClock;
    return now;
}

fn deadline(finish_ms: u64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}
