const std = @import("std");
const gather = @import("net/ice/gather.zig");
const ice = @import("net/ice/agent.zig");
const runtime_module = @import("io/runtime.zig");
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3 or args.len > 4) return error.InvalidArguments;
    const address = try Io.net.IpAddress.parseLiteral(args[1]);
    const server = try Io.net.IpAddress.parseLiteral(args[2]);
    const timeout_ms = if (args.len == 4) try std.fmt.parseInt(u32, args[3], 10) else 5000;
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
    var transaction: [12]u8 = undefined;
    io.random(&transaction);
    var service: Service = .{
        .io = io,
        .socket = socket,
        .binding = try gather.Binding.init(.{
            .local_socket = 0,
            .local = socket.address,
            .server = server,
            .transaction = transaction,
            .now_ms = try now_ms(io),
            .timeout_ms = timeout_ms,
        }),
    };
    defer service.binding.cancel();
    var output: [4096]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &output);
    try writer.interface.print(
        "{{\"event\":\"listening\",\"local\":\"{f}\",\"binding_bytes\":{d}}}\n",
        .{ socket.address, @sizeOf(gather.Binding) },
    );
    try writer.interface.flush();
    const baseline = runtime.pool.snapshot();
    service.run() catch |err| {
        if (service.binding.failure == null) return err;
    };
    const after = runtime.pool.snapshot();
    try service.report(&writer.interface, after.calls - baseline.calls);
}

const Service = struct {
    io: Io,
    socket: Io.net.Socket,
    binding: gather.Binding,
    input: [2049]u8 = undefined,
    output: [2048]u8 = undefined,
    received: u32 = 0,
    ignored: u32 = 0,
    first_ignored: ?anyerror = null,

    fn run(self: *Service) !void {
        while (self.binding.state == .waiting) {
            const now = try now_ms(self.io);
            if (try self.binding.poll(now, &self.output)) |packet| {
                try self.socket.sendTimeout(self.io, &packet.destination, packet.bytes, deadline(
                    @min(self.binding.deadline_ms, now + 100),
                ));
            }
            const packet = self.socket.receiveTimeout(self.io, &self.input, deadline(
                @min(self.binding.deadline_ms, now + 25),
            )) catch |err| switch (err) {
                error.Timeout => continue,
                else => return err,
            };
            self.received += 1;
            if (packet.flags.trunc) {
                self.ignored += 1;
                continue;
            }
            self.binding.receive(.{
                .local_socket = 0,
                .source = packet.from,
                .bytes = packet.data,
                .now_ms = try now_ms(self.io),
            }) catch |err| {
                if (self.first_ignored == null) self.first_ignored = err;
                self.ignored += 1;
            };
        }
    }

    fn report(self: *Service, writer: *Io.Writer, calls: usize) !void {
        try writer.print(
            "{{\"event\":\"finished\",\"state\":\"{s}\",\"attempts\":{d}," ++
                "\"received\":{d},\"ignored\":{d},\"pool_calls_after_start\":{d}," ++
                "\"failure\":\"{s}\",\"first_ignored\":\"{s}\"",
            .{
                @tagName(self.binding.state),
                self.binding.attempts,
                self.received,
                self.ignored,
                calls,
                if (self.binding.failure) |err| @errorName(err) else "",
                if (self.first_ignored) |err| @errorName(err) else "",
            },
        );
        if (self.binding.state == .mapped) {
            const candidate = try self.binding.candidate(.{
                .priority = 1694498815,
                .foundation = 2,
            });
            const credentials = try ice.Credentials.init(.{
                .ufrag = "gatherTest",
                .password = "gatherTestPassword123456789",
            });
            var agent = try ice.Agent.init(.{
                .local = credentials,
                .remote = credentials,
                .seed = @splat(1),
                .tiebreaker = 1,
                .role = .controlled,
                .now_ms = self.binding.last_ms,
            });
            defer agent.cancel();
            _ = try agent.add_local(.{ .address = self.socket.address });
            const slot = try agent.add_local(candidate);
            try writer.print(
                ",\"mapped\":\"{f}\",\"candidate_slot\":{d},\"local_candidates\":{d}",
                .{ candidate.address, slot, agent.local_count },
            );
        }
        try writer.writeAll("}\n");
        try writer.flush();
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
