const std = @import("std");
const dtls = @import("net/dtls/root.zig");
const runtime_module = @import("io/runtime.zig");
const addresses = @import("net/utp/address.zig");
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3 or args.len > 5) return error.InvalidArguments;
    const peer = try Io.net.IpAddress.parseLiteral(args[1]);
    try addresses.validate_peer(peer);
    const trusted = try dtls.identity.Fingerprint.parse(args[2]);
    const timeout_ms = if (args.len >= 4) try std.fmt.parseInt(u32, args[3], 10) else 15000;
    const peer_closes = args.len == 5 and std.mem.eql(u8, args[4], "client");
    if (args.len == 5 and !peer_closes and !std.mem.eql(u8, args[4], "server"))
        return error.InvalidArguments;
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const address: Io.net.IpAddress = if (peer == .ip6)
        .{ .ip6 = .loopback(0) }
    else
        .{ .ip4 = .loopback(0) };
    const socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var seeds: [4][32]u8 = undefined;
    defer std.crypto.secureZero(u8, std.mem.asBytes(&seeds));
    io.random(std.mem.asBytes(&seeds));
    const wall_sec = std.math.cast(u64, Io.Clock.real.now(io).toSeconds()) orelse
        return error.DtlsInvalidIdentityTime;
    var identity = try dtls.identity.Identity.init(.{
        .private_seed = seeds[0],
        .now_sec = wall_sec,
    });
    defer identity.clear();
    const workspace = try init.arena.allocator().create(dtls.client.Workspace);
    const now = try now_ms(io);
    var endpoint_bytes: [128]u8 = undefined;
    const endpoint = try std.fmt.bufPrint(&endpoint_bytes, "{f}", .{peer});
    var binding: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(endpoint, &binding, .{});
    var service: Service = .{
        .io = io,
        .socket = socket,
        .peer = peer,
        .peer_closes = peer_closes,
        .deadline_ms = now + timeout_ms,
        .server = try dtls.server.Server.init(workspace, .{
            .dtls = .{
                .identity = &identity,
                .trusted_peer = trusted,
                .random = seeds[1],
                .ephemeral_seed = seeds[2],
                .now_ms = now,
                .timeout_ms = timeout_ms,
            },
            .cookie_key = seeds[3],
            .endpoint_binding = binding,
        }),
    };
    defer service.server.cancel();
    const before = runtime.pool.snapshot();
    var output: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &output);
    try service.report_start(&stdout.interface, &identity);
    try service.run(&stdout.interface);
    const after = runtime.pool.snapshot();
    try service.report_finish(&stdout.interface, .{
        .pool_calls_after_start = after.calls - before.calls,
        .pool_used = after.used,
    });
}

const Service = struct {
    io: Io,
    socket: Io.net.Socket,
    peer: Io.net.IpAddress,
    server: dtls.server.Server,
    deadline_ms: u64,
    peer_closes: bool,
    input: [65508]u8 = undefined,
    output: [dtls.client.mtu_bytes_max]u8 = undefined,
    sent: u32 = 0,
    received: u32 = 0,
    ignored: u32 = 0,
    connected: bool = false,
    replied: bool = false,

    fn report_finish(self: *Service, writer: *Io.Writer, counters: struct {
        pool_calls_after_start: usize,
        pool_used: u32,
    }) !void {
        const erased = std.mem.allEqual(u8, &self.server.master, 0) and
            std.mem.allEqual(u8, &self.server.cookie_key, 0) and
            std.mem.allEqual(u8, &self.server.ephemeral.x_secret, 0) and
            std.mem.allEqual(u8, &self.server.ephemeral.p_secret, 0) and
            std.mem.allEqual(u8, std.mem.asBytes(&self.server.sender.?.material), 0) and
            std.mem.allEqual(u8, std.mem.asBytes(&self.server.receiver.?.material), 0) and
            std.mem.allEqual(u8, &self.server.workspace.decrypted, 0);
        if (!erased) return error.DtlsSecretsNotErased;
        try writer.print(
            "{{\"event\":\"finished\",\"sent\":{d},\"received\":{d},\"ignored\":{d}," ++
                "\"pool_calls_after_start\":{d},\"pool_used\":{d}," ++
                "\"secrets_erased\":{},\"datachannel\":false}}\n",
            .{
                self.sent,
                self.received,
                self.ignored,
                counters.pool_calls_after_start,
                counters.pool_used,
                erased,
            },
        );
        try writer.flush();
    }

    fn report_start(
        self: *Service,
        writer: *Io.Writer,
        identity: *const dtls.identity.Identity,
    ) !void {
        var fingerprint: [dtls.identity.fingerprint_text_bytes]u8 = undefined;
        try writer.print(
            "{{\"event\":\"listening\",\"local\":\"{f}\",\"peer\":\"{f}\"," ++
                "\"fingerprint\":\"{s}\",\"certificate\":\"{x}\"," ++
                "\"server_bytes\":{d},\"workspace_bytes\":{d},\"datachannel\":false}}\n",
            .{
                self.socket.address,
                self.peer,
                try identity.fingerprint.encode(&fingerprint),
                try identity.certificate_bytes(),
                @sizeOf(dtls.server.Server),
                @sizeOf(dtls.client.Workspace),
            },
        );
        try writer.flush();
    }

    fn run(self: *Service, writer: *Io.Writer) !void {
        while (try now_ms(self.io) < self.deadline_ms) {
            for (0..32) |_| {
                if (self.server.state == .closed) break;
                const bytes = try self.server.poll(try now_ms(self.io), &self.output) orelse break;
                try self.send(bytes);
            }
            if (self.server.state == .closed) {
                if (!self.replied) return error.DtlsMissingApplication;
                return;
            }
            if (!self.connected and self.server.state == .connected) {
                try writer.print(
                    "{{\"event\":\"connected\",\"group\":\"{s}\",\"datachannel\":false}}\n",
                    .{@tagName(self.server.group)},
                );
                try writer.flush();
                self.connected = true;
            }
            try self.receive_one(writer);
        }
        return error.DtlsProbeTimeout;
    }

    fn send(self: *Service, bytes: []const u8) !void {
        try self.socket.sendTimeout(self.io, &self.peer, bytes, deadline(self.deadline_ms));
        self.sent += 1;
    }

    fn receive_one(self: *Service, writer: *Io.Writer) !void {
        const now = try now_ms(self.io);
        const timeout = deadline(@min(self.deadline_ms, now + 25));
        const packet = self.socket.receiveTimeout(
            self.io,
            &self.input,
            timeout,
        ) catch |err| switch (err) {
            error.Timeout => return,
            else => return err,
        };
        if (self.received == 8192) return error.DtlsRecordsFull;
        self.received += 1;
        if (!packet.from.eql(&self.peer) or packet.flags.trunc) {
            self.ignored += 1;
            return;
        }
        var offset: usize = 0;
        var count: usize = 0;
        while (offset < packet.data.len) {
            if (count == 32) return error.DtlsRecordsFull;
            const fed = self.server.receive(.{
                .bytes = packet.data[offset..],
                .now_ms = try now_ms(self.io),
            }) catch |err| {
                if (self.server.failure != null) return err;
                self.ignored += 1;
                return;
            };
            count += 1;
            offset += fed.consumed;
            if (fed.application) |bytes| {
                if (!std.mem.eql(u8, bytes, "independent-dtls-client\n"))
                    return error.DtlsApplicationMismatch;
                self.replied = true;
                try self.server.release();
                try self.send(try self.server.write_application(.{
                    .bytes = "native-dtls-server\n",
                    .now_ms = try now_ms(self.io),
                }, &self.output));
                try writer.print(
                    "{{\"event\":\"application\",\"verified_bytes\":{d}," ++
                        "\"datachannel\":false}}\n",
                    .{bytes.len},
                );
                try writer.flush();
                if (!self.peer_closes) {
                    try self.send(try self.server.close(try now_ms(self.io), &self.output));
                    return;
                }
            }
        }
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
