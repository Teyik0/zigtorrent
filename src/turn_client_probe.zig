const std = @import("std");
const turn = @import("net/turn/client.zig");
const address_policy = @import("net/utp/address.zig");
const runtime_module = @import("io/runtime.zig");
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 6) return error.InvalidArguments;
    const address = try Io.net.IpAddress.parseLiteral(args[1]);
    const server = try Io.net.IpAddress.parseLiteral(args[2]);
    const peer = try Io.net.IpAddress.parseLiteral(args[5]);
    const credentials: turn.wire.Credentials = .{ .username = args[3], .password = args[4] };
    try credentials.validate();
    try address_policy.validate_peer(server);
    try address_policy.validate_peer(peer);
    if (!address_policy.same_family(address, server)) return error.TurnAddressFamily;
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
    var seed: [32]u8 = undefined;
    io.random(&seed);
    const now = try now_ms(io);
    var service: Service = .{
        .io = io,
        .socket = socket,
        .peer = peer,
        .deadline_ms = now + 20000,
        .client = try turn.Client.init(.{
            .server = server,
            .family = if (peer == .ip6) .ip6 else .ip4,
            .credentials = credentials,
            .seed = seed,
            .now_ms = now,
        }),
    };
    defer service.client.abort();
    std.crypto.secureZero(u8, &seed);
    _ = try service.client.allow_peer(peer);
    for (&service.payload, 0..) |*byte, index| byte.* = @intCast((index * 37 + 17) % 251);
    var buffer: [4096]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &buffer);
    const baseline = runtime.pool.snapshot();
    try service.run(&writer.interface);
    const after = runtime.pool.snapshot();
    try writer.interface.print(
        "{{\"event\":\"finished\",\"pool_calls_after_start\":{d},\"pool_used\":{d}," ++
            "\"stale_retries\":{d},\"allocation_refreshes\":{d},\"keys_cleared\":{}}}\n",
        .{
            after.calls - baseline.calls,
            after.used,
            service.client.nonce_updates - 1,
            service.client.allocation_refreshes,
            std.mem.allEqual(u8, &service.client.key, 0),
        },
    );
    try writer.interface.flush();
}

const Service = struct {
    io: Io,
    socket: Io.net.Socket,
    peer: Io.net.IpAddress,
    client: turn.Client,
    deadline_ms: u64,
    operation_error: ?anyerror = null,
    input: [2049]u8 = undefined,
    output: [2048]u8 = undefined,
    payload: [turn.wire.payload_bytes_max]u8 = undefined,
    echo_index: u8 = 0,
    waiting_echo: bool = false,
    allocated_reported: bool = false,
    refreshed_secs: u32 = 0,

    fn run(self: *Service, writer: *Io.Writer) !void {
        while (self.client.state != .closed and self.client.state != .failed) {
            const now = try now_ms(self.io);
            if (now >= self.deadline_ms and self.operation_error == null) {
                self.operation_error = error.TurnTimeout;
                try self.client.close(now);
            }
            if (try self.poll(now)) |packet|
                try self.socket.sendTimeout(self.io, &packet.destination, packet.bytes, deadline(
                    now + 100,
                ));
            if (self.client.state == .active) try self.advance(now, writer);
            try self.receive_one(writer);
        }
        if (self.client.failure) |err| return err;
        if (self.operation_error) |err| return err;
        try writer.print(
            "{{\"event\":\"released\",\"refreshed_secs\":{d},\"remaining_secs\":0}}\n",
            .{self.refreshed_secs},
        );
        try writer.flush();
    }

    fn poll(self: *Service, now: u64) !?turn.Datagram {
        return self.client.poll(now, &self.output) catch |err| {
            if (self.client.failure != null) return null;
            return err;
        };
    }

    fn advance(self: *Service, now: u64, writer: *Io.Writer) !void {
        const allocation = self.client.allocation orelse return error.TurnNotAllocated;
        if (!self.allocated_reported) {
            try writer.print(
                "{{\"event\":\"allocated\",\"relayed\":\"{f}\",\"mapped\":\"{f}\"," ++
                    "\"lifetime_secs\":{d},\"client_bytes\":{d}}}\n",
                .{
                    allocation.relayed,
                    allocation.mapped,
                    allocation.lifetime_secs,
                    @sizeOf(turn.Client),
                },
            );
            try writer.flush();
            self.allocated_reported = true;
        }
        if (self.echo_index == 3) {
            if (self.client.allocation_refreshes > 0) {
                self.refreshed_secs = allocation.lifetime_secs;
                try self.client.close(now);
            }
            return;
        }
        if (self.waiting_echo or !try self.client.permission_ready(self.peer, now)) return;
        const lengths = [_]usize{ 0, 1024, turn.wire.payload_bytes_max };
        const packet = try self.client.send(.{
            .peer = self.peer,
            .bytes = self.payload[0..lengths[self.echo_index]],
            .now_ms = now,
        }, &self.output);
        try self.socket.sendTimeout(
            self.io,
            &packet.destination,
            packet.bytes,
            deadline(now + 100),
        );
        self.waiting_echo = true;
    }

    fn receive_one(self: *Service, writer: *Io.Writer) !void {
        if (self.client.state == .closed or self.client.state == .failed) return;
        const now = try now_ms(self.io);
        const timeout = deadline(now + 25);
        const packet = self.socket.receiveTimeout(self.io, &self.input, timeout) catch |err|
            switch (err) {
                error.Timeout => return,
                else => return err,
            };
        const data = self.client.receive(.{
            .source = packet.from,
            .bytes = packet.data,
            .now_ms = try now_ms(self.io),
        }) catch return;
        const accepted = data orelse return;
        if (!self.waiting_echo or !accepted.peer.eql(&self.peer)) return error.TurnWrongPeer;
        const lengths = [_]usize{ 0, 1024, turn.wire.payload_bytes_max };
        if (!std.mem.eql(u8, accepted.bytes, self.payload[0..lengths[self.echo_index]]))
            return error.TurnPayloadMismatch;
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(accepted.bytes, &hash, .{});
        try writer.print("{{\"event\":\"echo\",\"bytes\":{d},\"sha256\":\"{s}\"}}\n", .{
            accepted.bytes.len, std.fmt.bytesToHex(&hash, .lower),
        });
        try writer.flush();
        self.echo_index += 1;
        self.waiting_echo = false;
    }
};

fn now_ms(io: Io) !u64 {
    return std.math.cast(u64, Io.Clock.awake.now(io).toMilliseconds()) orelse
        error.ClockWentBackwards;
}

fn deadline(finish_ms: u64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}
