const std = @import("std");
const ice = @import("net/ice/agent.zig");
const credentials = @import("net/ice/credentials.zig");
const stun = @import("net/stun/packet.zig");
const io_runtime = @import("io/runtime.zig");
const Io = std.Io;
const ice_wire = @import("net/ice/wire.zig");
const Role = ice_wire.Role;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 6 or args.len > 9) return error.InvalidArguments;
    const address = try Io.net.IpAddress.parseLiteral(args[1]);
    const local = try credentials.Credentials.init(.{ .ufrag = args[2], .password = args[3] });
    const remote = try credentials.Credentials.init(.{ .ufrag = args[4], .password = args[5] });
    const timeout_ms = if (args.len >= 7) try std.fmt.parseInt(u32, args[6], 10) else 10000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.IceInvalidTimeout;
    const role: Role = if (args.len >= 8 and std.mem.eql(u8, args[7], "controlling"))
        .controlling
    else if (args.len >= 8 and !std.mem.eql(u8, args[7], "controlled"))
        return error.IceInvalidRole
    else
        .controlled;
    var runtime: io_runtime.Runtime = undefined;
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
    var tie: [8]u8 = undefined;
    io.random(&seed);
    io.random(&tie);
    const tiebreaker = if (args.len == 9)
        try std.fmt.parseInt(u64, args[8], 10)
    else
        std.mem.readInt(u64, &tie, .big);
    const now = try now_ms(io);
    var service: Service = .{
        .io = io,
        .socket = socket,
        .finish_ms = now + timeout_ms,
        .agent = try ice.Agent.init(.{
            .local = local,
            .remote = remote,
            .seed = seed,
            .tiebreaker = tiebreaker,
            .role = role,
            .now_ms = now,
            .connect_timeout_ms = timeout_ms,
        }),
    };
    _ = try service.agent.add_local(.{ .address = socket.address });
    const baseline = runtime.pool.snapshot();
    var output: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &output);
    try service.report_listening(&stdout.interface);
    try service.run(&stdout.interface);
    const after = runtime.pool.snapshot();
    try service.report_finished(&stdout.interface, after.calls - baseline.calls, after.used);
}

const Service = struct {
    io: Io,
    socket: Io.net.Socket,
    agent: ice.Agent,
    finish_ms: u64,
    input: [stun.datagram_bytes_max + 1]u8 = undefined,
    output: [stun.datagram_bytes_max]u8 = undefined,
    sent: u32 = 0,
    received: u32 = 0,
    ignored: u32 = 0,
    nominated: bool = false,
    nominated_consent_ms: u64 = 0,
    first_ignored: ?anyerror = null,
    role_conflicts_sent: u32 = 0,

    fn report_listening(self: *const Service, writer: *Io.Writer) !void {
        try writer.print(
            "{{\"event\":\"listening\",\"address\":\"{f}\",\"port\":{d}," ++
                "\"agent_bytes\":{d},\"workers_max\":{d},\"datachannel\":false}}\n",
            .{
                self.socket.address, self.socket.address.getPort(),
                @sizeOf(ice.Agent),  io_runtime.workers_max,
            },
        );
        try writer.flush();
    }

    fn report_finished(self: *const Service, writer: *Io.Writer, calls: usize, used: u32) !void {
        const selected = self.agent.selected_pair(try now_ms(self.io)) orelse
            return error.IceConsentExpired;
        const renewed = selected.consent_ms > self.nominated_consent_ms;
        try writer.print(
            "{{\"event\":\"finished\",\"sent\":{d},\"received\":{d},\"ignored\":{d}," ++
                "\"pool_calls_after_start\":{d},\"pool_used\":{d}," ++
                "\"consent_renewed\":{},\"role_conflicts_sent\":{d}," ++
                "\"datachannel\":false}}\n",
            .{
                self.sent,
                self.received,
                self.ignored,
                calls,
                used,
                renewed,
                self.role_conflicts_sent,
            },
        );
        try writer.flush();
    }

    fn run(self: *Service, writer: *Io.Writer) !void {
        while (try now_ms(self.io) < self.finish_ms) {
            try self.drain();
            const now = try now_ms(self.io);
            if (!self.nominated) {
                if (self.agent.selected_pair(now)) |selected| {
                    try writer.print(
                        "{{\"event\":\"nominated\",\"remote\":\"{f}\",\"consent\":true," ++
                            "\"role\":\"{s}\",\"datachannel\":false}}\n",
                        .{ selected.remote.address, @tagName(self.agent.options.role) },
                    );
                    try writer.flush();
                    self.nominated = true;
                    self.nominated_consent_ms = selected.consent_ms;
                }
            } else if (self.agent.selected_pair(now)) |selected| {
                if (selected.consent_ms > self.nominated_consent_ms) return;
            }
            try self.receive_one(now, writer);
        }
        if (!self.nominated) return error.IceTimeout;
    }

    fn drain(self: *Service) !void {
        for (0..32) |_| {
            const now = try now_ms(self.io);
            if (now >= self.finish_ms) return;
            const datagram = try self.agent.poll(now, &self.output) orelse return;
            try self.socket.sendTimeout(
                self.io,
                &datagram.destination,
                datagram.bytes,
                deadline(@min(self.finish_ms, now + 100)),
            );
            var attributes: [stun.attributes_max]stun.Attribute = undefined;
            const message = try stun.parse(datagram.bytes, &attributes);
            if (message.header.class == .failure) {
                for (message.attributes) |attribute| {
                    const value = message.value(attribute);
                    if (attribute.kind == ice_wire.error_kind and value.len >= 4 and
                        value[2] == 4 and value[3] == 87) self.role_conflicts_sent += 1;
                }
            }
            self.sent += 1;
        }
        return error.IceActionsFull;
    }

    fn receive_one(self: *Service, start_ms: u64, writer: *Io.Writer) !void {
        if (start_ms >= self.finish_ms) return;
        const packet = self.socket.receiveTimeout(
            self.io,
            &self.input,
            deadline(@min(self.finish_ms, start_ms + 25)),
        ) catch |err| switch (err) {
            error.Timeout => return,
            else => return err,
        };
        if (self.received == 8192) return error.IcePacketsFull;
        self.received += 1;
        if (packet.flags.trunc or packet.data.len > stun.datagram_bytes_max) {
            self.ignored += 1;
            return;
        }
        self.agent.receive(.{
            .local_socket = 0,
            .from = packet.from,
            .bytes = packet.data,
            .now_ms = try now_ms(self.io),
        }) catch |err| {
            switch (err) {
                error.TimeOverflow,
                error.ClockWentBackwards,
                error.IcePacketsFull,
                error.IceCounterExhausted,
                error.IceResponsesFull,
                error.IceLocalCandidatesFull,
                error.IceRemoteCandidatesFull,
                error.IcePairsFull,
                error.IceTimeout,
                error.IceConsentExpired,
                error.IceConsentRevoked,
                error.IceCanceled,
                => return err,
                else => {},
            }
            self.ignored += 1;
            if (self.first_ignored == null) {
                self.first_ignored = err;
                try writer.print(
                    "{{\"event\":\"ignored\",\"reason\":\"{s}\"}}\n",
                    .{@errorName(err)},
                );
                try writer.flush();
            }
        };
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
