const std = @import("std");
const rtc = @import("net/webrtc/transport.zig");
const ice = @import("net/ice/agent.zig");
const socket_gather = @import("net/ice/socket_gather.zig");
const dtls = @import("net/dtls/root.zig");
const stun = @import("net/stun/packet.zig");
const sctp = @import("net/sctp/root.zig");
const turn = @import("net/turn/client.zig");
const runtime_module = @import("io/runtime.zig");
const Io = std.Io;
const receive_total_bytes = 524288;
const turn_mtu_bytes = 1152;
const turn_sctp_bytes = (turn_mtu_bytes - dtls.record.header_bytes -
    dtls.record.expansion_bytes) / 4 * 4;
const Workspaces = struct {
    dtls: *rtc.Workspace,
    receive: ?*sctp.receive.Workspace,
    send: ?*sctp.send.Workspace,
};

const Arguments = struct {
    address: Io.net.IpAddress,
    local: ice.Credentials,
    remote: ice.Credentials,
    fingerprint: dtls.identity.Fingerprint,
    timeout_ms: u32 = 18000,
    role: ice.Role = .controlled,
    dtls_role: dtls.keys.Side = .client,
    stun_server: ?Io.net.IpAddress = null,
    turn_server: ?Io.net.IpAddress = null,
    turn_credentials: ?turn.wire.Credentials = null,
    turn_peer: ?Io.net.IpAddress = null,
    tiebreaker: ?u64 = null,
    drop_first_dtls: bool = false,
    inspect_sctp: bool = false,
    sctp_role: ?sctp.establish.Role = null,
    sctp_drop_kind: ?u8 = null,
    receive_data: bool = false,
    receive_loss: bool = false,
    receive_reorder: bool = false,
    send_data: bool = false,
    send_loss: bool = false,
    send_reorder: bool = false,
    channel_mode: enum { none, browser, native } = .none,
    reset_mode: enum { none, browser, native, reuse } = .none,
    reset_loss: bool = false,
    association_mode: enum {
        none,
        normal,
        data_loss,
        shutdown_loss,
        complete_loss,
        cancel,
    } = .none,

    fn parse(args: []const [:0]const u8) !Arguments {
        if (args.len < 7 or (args.len > 13 and args.len != 16)) return error.InvalidArguments;
        var result: Arguments = .{
            .address = try Io.net.IpAddress.parseLiteral(args[1]),
            .local = try ice.Credentials.init(.{ .ufrag = args[2], .password = args[3] }),
            .remote = try ice.Credentials.init(.{ .ufrag = args[4], .password = args[5] }),
            .fingerprint = try dtls.identity.Fingerprint.parse(args[6]),
        };
        if (args.len >= 8) result.timeout_ms = try std.fmt.parseInt(u32, args[7], 10);
        if (result.timeout_ms == 0 or result.timeout_ms > 60000) return error.IceInvalidTimeout;
        if (args.len >= 9) {
            result.role = if (std.mem.eql(u8, args[8], "controlling"))
                .controlling
            else if (std.mem.eql(u8, args[8], "controlled"))
                .controlled
            else
                return error.IceInvalidRole;
        }
        if (args.len >= 10) result.tiebreaker = try std.fmt.parseInt(u64, args[9], 10);
        if (args.len >= 11) try result.parse_mode(args[10]);
        if (args.len >= 12) {
            result.dtls_role = if (std.mem.eql(u8, args[11], "server"))
                .server
            else if (std.mem.eql(u8, args[11], "client"))
                .client
            else
                return error.DtlsInvalidRole;
        }
        if (args.len == 13) result.stun_server = try Io.net.IpAddress.parseLiteral(args[12]);
        if (args.len == 16) {
            result.turn_server = try Io.net.IpAddress.parseLiteral(args[12]);
            result.turn_credentials = .{ .username = args[13], .password = args[14] };
            result.turn_peer = try Io.net.IpAddress.parseLiteral(args[15]);
        }
        return result;
    }

    fn parse_mode(self: *Arguments, mode: []const u8) !void {
        if (std.mem.eql(u8, mode, "dtls-only")) return;
        if (self.parse_association_mode(mode)) return;
        if (self.parse_reset_mode(mode)) return;
        if (try self.parse_channel_mode(mode)) return;
        if (std.mem.eql(u8, mode, "sctp-duplex") or
            std.mem.eql(u8, mode, "sctp-duplex-loss") or
            std.mem.eql(u8, mode, "sctp-duplex-reorder"))
        {
            self.sctp_role = .responder;
            self.receive_data = true;
            self.send_data = true;
            self.send_loss = std.mem.eql(u8, mode, "sctp-duplex-loss");
            self.send_reorder = std.mem.eql(u8, mode, "sctp-duplex-reorder");
            return;
        }
        if (std.mem.eql(u8, mode, "sctp-receive") or
            std.mem.eql(u8, mode, "sctp-receive-loss") or
            std.mem.eql(u8, mode, "sctp-receive-reorder"))
        {
            self.sctp_role = .responder;
            self.receive_data = true;
            self.receive_loss = std.mem.eql(u8, mode, "sctp-receive-loss");
            self.receive_reorder = std.mem.eql(u8, mode, "sctp-receive-reorder");
            return;
        }
        if (std.mem.eql(u8, mode, "drop-first-dtls")) {
            self.drop_first_dtls = true;
        } else if (std.mem.eql(u8, mode, "inspect-sctp")) {
            self.inspect_sctp = true;
        } else if (std.mem.eql(u8, mode, "sctp-responder")) {
            self.sctp_role = .responder;
        } else if (std.mem.eql(u8, mode, "sctp-initiator")) {
            self.sctp_role = .initiator;
        } else if (std.mem.eql(u8, mode, "sctp-drop-init-ack")) {
            self.sctp_role = .responder;
            self.sctp_drop_kind = 2;
        } else if (std.mem.eql(u8, mode, "sctp-drop-cookie-ack")) {
            self.sctp_role = .responder;
            self.sctp_drop_kind = 11;
        } else return error.InvalidArguments;
    }

    fn parse_channel_mode(self: *Arguments, mode: []const u8) !bool {
        const browser = std.mem.eql(u8, mode, "sctp-channel-browser") or
            std.mem.eql(u8, mode, "sctp-channel-browser-loss");
        const native = std.mem.eql(u8, mode, "sctp-channel-native") or
            std.mem.eql(u8, mode, "sctp-channel-native-loss");
        if (!browser and !native) return false;
        self.sctp_role = .responder;
        self.receive_data = true;
        self.send_data = true;
        self.send_loss = std.mem.endsWith(u8, mode, "-loss");
        self.channel_mode = if (browser) .browser else .native;
        return true;
    }

    fn parse_association_mode(self: *Arguments, mode: []const u8) bool {
        const prefix = "sctp-channel-association";
        if (std.mem.eql(u8, mode, "sctp-channel-cancel")) {
            self.association_mode = .cancel;
        } else if (std.mem.eql(u8, mode, prefix)) {
            self.association_mode = .normal;
        } else if (std.mem.eql(u8, mode, prefix ++ "-data-loss")) {
            self.association_mode = .data_loss;
        } else if (std.mem.eql(u8, mode, prefix ++ "-shutdown-loss")) {
            self.association_mode = .shutdown_loss;
        } else if (std.mem.eql(u8, mode, prefix ++ "-complete-loss")) {
            self.association_mode = .complete_loss;
        } else return false;
        self.sctp_role = .responder;
        self.receive_data = true;
        self.send_data = true;
        self.channel_mode = .browser;
        return true;
    }

    fn parse_reset_mode(self: *Arguments, mode: []const u8) bool {
        const browser = std.mem.eql(u8, mode, "sctp-channel-close-browser") or
            std.mem.eql(u8, mode, "sctp-channel-close-browser-loss");
        const native = std.mem.eql(u8, mode, "sctp-channel-close-native") or
            std.mem.eql(u8, mode, "sctp-channel-close-native-loss");
        const reuse = std.mem.eql(u8, mode, "sctp-channel-close-reuse");
        if (!browser and !native and !reuse) return false;
        self.sctp_role = .responder;
        self.receive_data = true;
        self.send_data = true;
        self.channel_mode = if (native) .native else .browser;
        self.reset_mode = if (reuse) .reuse else if (native) .native else .browser;
        self.reset_loss = std.mem.endsWith(u8, mode, "-loss");
        return true;
    }
};

pub fn main(init: std.process.Init) !void {
    const args = try Arguments.parse(try init.minimal.args.toSlice(init.arena.allocator()));
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const socket = try args.address.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
        .ip6_only = if (args.address == .ip6) true else null,
    });
    defer socket.close(io);
    var seeds: [9][32]u8 = undefined;
    defer std.crypto.secureZero(u8, std.mem.asBytes(&seeds));
    io.random(std.mem.asBytes(&seeds));
    const wall = std.math.cast(u64, Io.Clock.real.now(io).toSeconds()) orelse
        return error.DtlsInvalidIdentityTime;
    var identity = try dtls.identity.Identity.init(.{ .private_seed = seeds[0], .now_sec = wall });
    defer identity.clear();
    const workspace = try init.arena.allocator().create(rtc.Workspace);
    const receive_workspace = if (args.receive_data)
        try init.arena.allocator().create(sctp.receive.Workspace)
    else
        null;
    const now = try now_ms(io);
    const send_workspace = if (args.send_data)
        try init.arena.allocator().create(sctp.send.Workspace)
    else
        null;
    var service = try Service.init(io, socket, args, &identity, .{
        .dtls = workspace,
        .receive = receive_workspace,
        .send = send_workspace,
    }, &seeds, now);
    defer service.transport.cancel();
    defer if (service.turn_client) |*client| client.abort();
    defer if (service.sctp_handshake) |*handshake| handshake.cancel();
    defer if (service.receiver) |*receiver| receiver.cancel();
    defer if (service.sender) |*sender| sender.cancel();
    defer if (service.channel) |*channel| channel.cancel();
    defer if (service.reset) |*reset| reset.cancel();
    defer if (service.shutdown) |*shutdown| shutdown.cancel();
    var buffer: [4096]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &buffer);
    const before = runtime.pool.snapshot();
    service.prepare_network(args, now, &writer.interface) catch |err| {
        service.close_turn(&writer.interface) catch {};
        return err;
    };
    try service.report_start(&writer.interface, &identity);
    service.run(&writer.interface) catch |err| {
        service.transport.cancel();
        service.close_turn(&writer.interface) catch {};
        return err;
    };
    service.transport.cancel();
    try service.close_turn(&writer.interface);
    const after = runtime.pool.snapshot();
    try service.report_finish(&writer.interface, .{
        .pool_calls_after_start = after.calls - before.calls,
        .pool_used = after.used,
    });
}

const Service = struct {
    io: Io,
    socket: Io.net.Socket,
    transport: rtc.Transport,
    turn_client: ?turn.Client = null,
    turn_output: [2048]u8 = undefined,
    turn_ready: bool = false,
    deadline_ms: u64,
    input: [65508]u8 = undefined,
    output: [2048]u8 = undefined,
    sent: u32 = 0,
    received: u32 = 0,
    ignored: u32 = 0,
    application_bytes: u64 = 0,
    nominated_consent_ms: ?u64 = null,
    connected: bool = false,
    renewed: bool = false,
    role_conflicts_sent: u32 = 0,
    dtls_role: dtls.keys.Side,
    drop_first_dtls: bool,
    dropped_dtls: u32 = 0,
    inspect_sctp: bool,
    inspected_sctp: bool = false,
    sctp_handshake: ?sctp.establish.Handshake,
    sctp_packet: [sctp.establish.datagram_bytes_max]u8 = undefined,
    sctp_indices: [sctp.packet.chunks_max]sctp.packet.Chunk = undefined,
    sctp_received: [4096]u8 = undefined,
    sctp_reported: bool = false,
    dcep_reported: bool = false,
    sctp_drop_kind: ?u8,
    sctp_dropped: bool = false,
    receive_workspace: ?*sctp.receive.Workspace,
    receiver: ?sctp.receive.Receiver = null,
    send_workspace: ?*sctp.send.Workspace,
    sender: ?sctp.send.Sender = null,
    channel_mode: @FieldType(Arguments, "channel_mode"),
    channel: ?sctp.channel.Channel = null,
    channel_reported: bool = false,
    reset_mode: @FieldType(Arguments, "reset_mode"),
    association_mode: @FieldType(Arguments, "association_mode"),
    shutdown: ?sctp.shutdown.Controller = null,
    shutdown_dropped: bool = false,
    shutdown_closed_at_ms: ?u64 = null,
    shutdown_reported: bool = false,
    shutdown_pending_reported: bool = false,
    cancel_ready: bool = false,
    cancel_requested: bool = false,
    reset: ?sctp.reconfiguration.Controller = null,
    reset_drop_remaining: u8,
    reset_dropped: u8 = 0,
    reset_received: u32 = 0,
    closed_count: u32 = 0,
    closed_at_ms: ?u64 = null,
    reused_received: bool = false,
    reused_generated: bool = false,
    reused_acked: bool = false,
    send_kind: enum { none, control, small, payload, reuse } = .none,
    send_small_generated: u8 = 0,
    send_small_acked: u8 = 0,
    receive_small: u8 = 0,
    dropped_control: bool = false,
    send_timeout_errors_peak: u8 = 0,
    send_generated: u32 = 0,
    send_acked: u32 = 0,
    send_reported: bool = false,
    send_hasher: std.crypto.hash.sha2.Sha256 = .init(.{}),
    send_loss: bool,
    send_reorder: bool,
    send_fault_used: bool = false,
    held_send_packet: [sctp.establish.datagram_bytes_max]u8 = undefined,
    held_send_len: u16 = 0,
    receive_hasher: std.crypto.hash.sha2.Sha256 = .init(.{}),
    receive_bytes: u64 = 0,
    receive_messages: u32 = 0,
    receive_reported: bool = false,
    receive_sacks: u32 = 0,
    receive_gap_sacks: u32 = 0,
    receive_duplicates: u32 = 0,
    receive_loss: bool,
    receive_reorder: bool,
    receive_fault_used: bool = false,
    held_payload: [sctp.receive.fragment_bytes_max]u8 = undefined,
    held_data: ?struct {
        tsn: u32,
        stream: u16,
        sequence: u16,
        ppid: u32,
        flags: u8,
        length: u16,
    } = null,

    fn init(
        io: Io,
        socket: Io.net.Socket,
        args: Arguments,
        identity: *const dtls.identity.Identity,
        workspace: Workspaces,
        seeds: *const [9][32]u8,
        now: u64,
    ) !Service {
        return .{
            .io = io,
            .socket = socket,
            .deadline_ms = now + args.timeout_ms,
            .turn_client = if (args.turn_server) |server| try turn.Client.init(.{
                .server = server,
                .family = if (socket.address == .ip6) .ip6 else .ip4,
                .credentials = args.turn_credentials orelse return error.InvalidArguments,
                .seed = seeds[8],
                .now_ms = now,
                .connect_timeout_ms = args.timeout_ms,
            }) else null,
            .drop_first_dtls = args.drop_first_dtls,
            .dtls_role = args.dtls_role,
            .inspect_sctp = args.inspect_sctp,
            .sctp_drop_kind = args.sctp_drop_kind,
            .sctp_handshake = try init_sctp(args, seeds, now),
            .receive_workspace = workspace.receive,
            .send_workspace = workspace.send,
            .channel_mode = args.channel_mode,
            .reset_mode = args.reset_mode,
            .association_mode = args.association_mode,
            .reset_drop_remaining = if (args.reset_loss) 2 else 0,
            .send_loss = args.send_loss,
            .send_reorder = args.send_reorder,
            .receive_loss = args.receive_loss,
            .receive_reorder = args.receive_reorder,
            .transport = try rtc.Transport.init(workspace.dtls, .{
                .ice = .{
                    .local = args.local,
                    .remote = args.remote,
                    .seed = seeds[1],
                    .tiebreaker = args.tiebreaker orelse
                        std.mem.readInt(u64, seeds[2][0..8], .big),
                    .role = args.role,
                    .now_ms = now,
                    .connect_timeout_ms = args.timeout_ms,
                },
                .dtls_role = args.dtls_role,
                .server_cookie_key = if (args.dtls_role == .server) seeds[7] else null,
                .dtls = .{
                    .identity = identity,
                    .trusted_peer = args.fingerprint,
                    .random = seeds[3],
                    .ephemeral_seed = seeds[4],
                    .now_ms = now,
                    .timeout_ms = args.timeout_ms,
                    .mtu_bytes = if (args.turn_server != null) turn_mtu_bytes else 1200,
                },
            }),
        };
    }

    fn prepare_network(self: *Service, args: Arguments, now: u64, writer: *Io.Writer) !void {
        if (self.turn_client) |*client| {
            const peer = args.turn_peer orelse return error.InvalidArguments;
            const slot = try client.allow_peer(peer);
            while (try now_ms(self.io) < self.deadline_ms) {
                const time = try now_ms(self.io);
                try self.pump_turn(time);
                if (client.state == .active and try client.permission_ready(peer, time)) {
                    const allocation = client.allocation orelse return error.TurnNotAllocated;
                    _ = try self.transport.add_local(.{
                        .address = allocation.relayed,
                        .kind = .relay,
                        .priority = 16777215,
                        .foundation = 3,
                    });
                    try writer.print(
                        "{{\"event\":\"turn-ready\",\"relayed\":\"{f}\",\"mapped\":\"{f}\"," ++
                            "\"client_bytes\":{d},\"lifetime_secs\":{d}}}\n",
                        .{
                            allocation.relayed,
                            allocation.mapped,
                            @sizeOf(turn.Client),
                            allocation.lifetime_secs,
                        },
                    );
                    try writer.flush();
                    self.turn_ready = true;
                    return;
                }
                if (client.permissions[slot].state == .denied) return error.TurnPermissionDenied;
                try self.receive_turn();
            }
            return error.TurnTimeout;
        }
        _ = try self.transport.add_local(.{ .address = self.socket.address });
        try self.collect_candidate(args, now, writer);
    }

    fn pump_turn(self: *Service, now: u64) !void {
        if (self.turn_client) |*client| {
            const packet = try client.poll(now, &self.turn_output) orelse return;
            try self.socket.sendTimeout(self.io, &packet.destination, packet.bytes, deadline(
                now + 100,
            ));
        }
    }

    fn receive_turn(self: *Service) !void {
        const packet = self.socket.receiveTimeout(self.io, &self.input, deadline(
            try now_ms(self.io) + 25,
        )) catch |err| switch (err) {
            error.Timeout => return,
            else => return err,
        };
        if (self.turn_client) |*client| {
            _ = client.receive(.{
                .source = packet.from,
                .bytes = packet.data,
                .now_ms = try now_ms(self.io),
            }) catch |err| {
                if (client.failure != null) return err;
                return;
            };
        }
    }

    fn close_turn(self: *Service, writer: *Io.Writer) !void {
        if (self.turn_client) |*client| {
            try client.close(try now_ms(self.io));
            while (client.state != .closed and client.state != .failed) {
                self.pump_turn(try now_ms(self.io)) catch |err| {
                    if (client.state == .failed) break;
                    return err;
                };
                self.receive_turn() catch |err| {
                    if (client.state == .failed) break;
                    if (client.failure == null) return err;
                };
            }
            if (self.turn_ready) {
                try writer.print(
                    "{{\"event\":\"turn-closed\",\"state\":\"{s}\",\"controls\":{d}," ++
                        "\"data_sent\":{d},\"data_received\":{d},\"refreshes\":{d}," ++
                        "\"keys_cleared\":{}}}\n",
                    .{
                        @tagName(client.state),
                        client.controls_sent,
                        client.data_sent,
                        client.data_received,
                        client.allocation_refreshes,
                        std.mem.allEqual(u8, &client.key, 0) and
                            std.mem.allEqual(u8, &client.seed, 0) and
                            std.mem.allEqual(u8, &client.password, 0),
                    },
                );
                try writer.flush();
            }
            if (client.failure) |err| return err;
        }
    }

    fn collect_candidate(self: *Service, args: Arguments, now: u64, writer: *Io.Writer) !void {
        if (args.stun_server) |server| {
            const result = try socket_gather.collect(self.io, self.socket, .{
                .server = server,
                .now_ms = now,
                .timeout_ms = args.timeout_ms,
            });
            _ = try self.transport.add_local(result.candidate);
            try writer.print(
                "{{\"event\":\"gathered\",\"mapped\":\"{f}\",\"attempts\":{d}," ++
                    "\"ignored\":{d},\"local_candidates\":{d}}}\n",
                .{
                    result.candidate.address,
                    result.attempts,
                    result.ignored,
                    self.transport.ice.local_count,
                },
            );
        }
    }

    fn report_start(
        self: *Service,
        writer: *Io.Writer,
        identity: *const dtls.identity.Identity,
    ) !void {
        var fingerprint: [dtls.identity.fingerprint_text_bytes]u8 = undefined;
        try writer.print(
            "{{\"event\":\"listening\",\"port\":{d},\"fingerprint\":\"{s}\"," ++
                "\"transport_bytes\":{d},\"workspace_bytes\":{d}," ++
                "\"dtls_role\":\"{s}\",\"datachannel\":false}}\n",
            .{
                self.socket.address.getPort(),
                try identity.fingerprint.encode(&fingerprint),
                @sizeOf(rtc.Transport),
                @sizeOf(rtc.Workspace),
                @tagName(self.dtls_role),
            },
        );
        try writer.flush();
    }

    fn report_finish(self: *Service, writer: *Io.Writer, counters: struct {
        pool_calls_after_start: usize,
        pool_used: u32,
    }) !void {
        try writer.print(
            "{{\"event\":\"finished\",\"sent\":{d},\"received\":{d},\"ignored\":{d}," ++
                "\"consent_renewed\":{},\"application_bytes\":{d},\"role_conflicts_sent\":{d}," ++
                "\"pool_calls_after_start\":{d},\"pool_used\":{d},\"dropped_dtls\":{d}," ++
                "\"receive_sacks\":{d},\"receive_gap_sacks\":{d},\"receive_duplicates\":{d}," ++
                "\"closed_cycles\":{d},\"stream_reused\":{}," ++
                "\"datachannel\":{}}}\n",
            .{
                self.sent,
                self.received,
                self.ignored,
                self.renewed,
                self.application_bytes,
                self.role_conflicts_sent,
                counters.pool_calls_after_start,
                counters.pool_used,
                self.dropped_dtls,
                self.receive_sacks,
                self.receive_gap_sacks,
                self.receive_duplicates,
                self.closed_count,
                self.reused_received and self.reused_acked,
                if (self.channel) |channel| channel.phase == .open else false,
            },
        );
        try writer.flush();
    }

    fn run(self: *Service, writer: *Io.Writer) !void {
        while (try now_ms(self.io) < self.deadline_ms) {
            try self.pump_turn(try now_ms(self.io));
            for (0..32) |_| {
                const datagram = try self.transport.poll(
                    try now_ms(self.io),
                    &self.output,
                ) orelse break;
                try self.send(datagram);
            }
            const now = try now_ms(self.io);
            if (self.transport.connected(now)) try self.flush_sctp(writer);
            if (self.cancel_ready and self.cancel_requested) {
                try self.cancel_network(writer, now);
                return;
            }
            if (self.transport.ice.selected_pair(now)) |selected| {
                if (self.nominated_consent_ms) |initial| {
                    self.renewed = selected.consent_ms > initial;
                } else {
                    self.nominated_consent_ms = selected.consent_ms;
                    try self.report_selected(writer, selected);
                    try writer.flush();
                }
            }
            if (!self.connected and self.transport.connected(now)) {
                self.connected = true;
                const cookies = switch (self.transport.dtls) {
                    inline else => |*peer| peer.cookie_count,
                };
                try writer.print("{{\"event\":\"dtls-connected\",\"dtls_role\":\"{s}\"," ++
                    "\"cookie_challenges\":{d},\"datachannel\":false}}\n", .{
                    @tagName(self.dtls_role), cookies,
                });
                try writer.flush();
            }
            if (self.connected and self.renewed and self.application_bytes > 0 and
                (self.sctp_handshake == null or self.dcep_reported or self.receive_reported) and
                (self.send_workspace == null or self.send_reported) and self.closure_ready(now))
            {
                try self.finish_association(now);
                try self.send(try self.transport.close(now, &self.output));
                return;
            }
            try self.receive_one(writer);
        }
        return error.RtcProbeTimeout;
    }

    fn report_selected(self: *const Service, writer: *Io.Writer, selected: ice.Selected) !void {
        try writer.print(
            "{{\"event\":\"nominated\",\"role\":\"{s}\",\"local\":\"{f}\"," ++
                "\"remote\":\"{f}\",\"local_kind\":\"{s}\",\"datachannel\":false}}\n",
            .{
                @tagName(self.transport.ice.options.role),
                selected.local.address,
                selected.remote.address,
                @tagName(selected.local.kind),
            },
        );
    }

    fn cancel_network(self: *Service, writer: *Io.Writer, now: u64) !void {
        const handshake = &self.sctp_handshake.?;
        const bytes = try handshake.abort_with_reason(.{
            .now_ms = now,
            .reason = "fixture cancellation",
        }, &self.sctp_packet);
        try self.send(try self.transport.write_application(.{
            .bytes = bytes,
            .now_ms = now,
        }, &self.output));
        self.sender.?.cancel();
        self.receiver.?.cancel();
        self.channel.?.cancel();
        self.shutdown.?.cancel();
        const cleared = std.mem.allEqual(u8, &self.send_workspace.?.bytes, 0) and
            std.mem.allEqual(u8, std.mem.asBytes(self.receive_workspace.?), 0) and
            std.mem.allEqual(u8, &handshake.options.authentication.key, 0);
        if (!cleared) return error.RtcCanceledDataNotCleared;
        try writer.print("{{\"event\":\"network-canceled\",\"cleared\":{}," ++
            "\"generated\":{d},\"acked\":{d},\"abort_hex\":\"{x}\"}}\n", .{
            cleared, self.send_generated, self.send_acked, bytes,
        });
        try writer.flush();
        try Io.sleep(self.io, .fromMilliseconds(1000), .awake);
        try self.send(try self.transport.close(try now_ms(self.io), &self.output));
    }

    fn finish_association(self: *Service, now: u64) !void {
        const handshake = if (self.sctp_handshake) |*value| value else return;
        if (self.shutdown != null) {
            if (handshake.phase != .closed) try handshake.finish();
            self.sender.?.cancel();
            self.receiver.?.cancel();
            self.channel.?.cancel();
            return;
        }
        const bytes = try handshake.abort(now, &self.sctp_packet);
        try self.send(try self.transport.write_application(.{
            .bytes = bytes,
            .now_ms = now,
        }, &self.output));
    }

    fn send(self: *Service, datagram: rtc.Datagram) !void {
        if (self.drop_first_dtls and self.dropped_dtls == 0 and datagram.protocol == .dtls) {
            self.dropped_dtls += 1;
            return;
        }
        const send_before_ms = @min(
            self.deadline_ms,
            datagram.send_before_ms orelse self.deadline_ms,
        );
        if (try now_ms(self.io) >= send_before_ms) return error.RtcSendExpired;
        if (self.turn_client) |*client| {
            const outer = try client.send(.{
                .peer = datagram.destination,
                .bytes = datagram.bytes,
                .now_ms = try now_ms(self.io),
            }, &self.turn_output);
            try self.socket.sendTimeout(
                self.io,
                &outer.destination,
                outer.bytes,
                deadline(send_before_ms),
            );
        } else {
            try self.socket.sendTimeout(
                self.io,
                &datagram.destination,
                datagram.bytes,
                deadline(send_before_ms),
            );
        }
        if (datagram.protocol == .stun) {
            var attributes: [stun.attributes_max]stun.Attribute = undefined;
            const message = try stun.parse(datagram.bytes, &attributes);
            if (message.header.class == .failure) self.role_conflicts_sent += 1;
        }
        self.sent += 1;
    }

    fn receive_inner(
        self: *Service,
        source: Io.net.IpAddress,
        inner: []const u8,
        writer: *Io.Writer,
    ) !void {
        var offset: usize = 0;
        var count: usize = 0;
        while (offset < inner.len) {
            if (count == 32) return error.RtcRecordsFull;
            const fed = self.transport.receive(.{
                .local_socket = 0,
                .from = source,
                .bytes = inner[offset..],
                .now_ms = try now_ms(self.io),
            }) catch |err| {
                if (self.transport.failure != null) return err;
                self.ignored += 1;
                if (self.ignored == 1) {
                    try writer.print(
                        "{{\"event\":\"ignored\",\"reason\":\"{s}\"}}\n",
                        .{@errorName(err)},
                    );
                    try writer.flush();
                }
                return;
            };
            count += 1;
            offset += fed.consumed;
            if (fed.application) |bytes| {
                if (self.inspect_sctp and !self.inspected_sctp) {
                    try inspect_sctp_init(bytes, writer);
                    self.inspected_sctp = true;
                }
                if (self.sctp_handshake) |*handshake| {
                    if (handshake.phase == .closed and self.shutdown_reported) {
                        try self.reply_closed_sctp(bytes, writer);
                        self.application_bytes += bytes.len;
                        try self.transport.release();
                        continue;
                    }
                    const feed = try handshake.receive(.{
                        .bytes = bytes,
                        .now_ms = try now_ms(self.io),
                    }, &self.sctp_indices);
                    if (feed.remaining) |message| {
                        if (self.receive_workspace != null) {
                            try self.receive_message(message, writer);
                        } else try self.inspect_dcep(message, writer);
                    }
                }
                self.application_bytes += bytes.len;
                try self.transport.release();
                try self.flush_sctp(writer);
            }
        }
    }

    fn receive_one(self: *Service, writer: *Io.Writer) !void {
        const now = try now_ms(self.io);
        const timeout = deadline(@min(self.deadline_ms, now + 25));
        const packet = self.socket.receiveTimeout(self.io, &self.input, timeout) catch |err|
            switch (err) {
                error.Timeout => return,
                else => return err,
            };
        if (self.received == 8192) return error.RtcRecordsFull;
        self.received += 1;
        if (packet.flags.trunc) {
            self.ignored += 1;
            return;
        }
        var source = packet.from;
        var inner: []const u8 = packet.data;
        if (self.turn_client) |*client| {
            const decoded = client.receive(.{
                .source = source,
                .bytes = inner,
                .now_ms = try now_ms(self.io),
            }) catch |err| {
                if (client.failure != null) return err;
                self.ignored += 1;
                return;
            } orelse return;
            source = decoded.peer;
            inner = decoded.bytes;
        }
        try self.receive_inner(source, inner, writer);
    }

    fn flush_sctp(self: *Service, writer: *Io.Writer) !void {
        const handshake = if (self.sctp_handshake) |*value| value else return;
        if (handshake.phase == .closed) return;
        for (0..4) |_| {
            const bytes = try handshake.poll(try now_ms(self.io), &self.sctp_packet) orelse break;
            if (!self.sctp_dropped and self.sctp_drop_kind == bytes[12]) {
                self.sctp_dropped = true;
                continue;
            }
            try self.send(try self.transport.write_application(.{
                .bytes = bytes,
                .now_ms = try now_ms(self.io),
            }, &self.output));
        }
        try self.flush_receive_sack();
        if (handshake.phase == .established) try self.flush_sender(writer);
        if (handshake.phase == .established) try self.flush_reset(writer);
        if (handshake.phase == .established) try self.flush_shutdown(writer);
        if (handshake.phase == .established and !self.sctp_reported) {
            self.sctp_reported = true;
            const state = handshake.negotiated.?;
            try writer.print(
                "{{\"event\":\"sctp-established\",\"local_tag\":{d},\"remote_tag\":{d}," ++
                    "\"outbound_streams\":{d},\"inbound_streams\":{d},\"handshake_bytes\":{d}," ++
                    "\"dropped_handshake\":{},\"reconfiguration\":{},\"datachannel\":false}}\n",
                .{
                    state.local_tag,
                    state.remote_tag,
                    state.outbound_streams,
                    state.inbound_streams,
                    @sizeOf(sctp.establish.Handshake),
                    self.sctp_dropped,
                    state.reconfiguration,
                },
            );
            try writer.flush();
        }
    }

    fn receive_message(self: *Service, message: sctp.packet.Message, writer: *Io.Writer) !void {
        if (self.receiver == null) {
            const state = self.sctp_handshake.?.negotiated.?;
            self.receiver = try sctp.receive.Receiver.init(self.receive_workspace.?, .{
                .initial_tsn = state.remote_tsn,
                .streams = state.inbound_streams,
            });
        }
        try self.init_sender(try now_ms(self.io));
        for (message.chunks) |chunk| {
            const value = message.value(chunk);
            switch (chunk.kind) {
                0 => try self.accept_data(try sctp.chunks.decode_data(value)),
                3 => try self.receive_sack(value),
                130 => try self.receive_reset(value, writer),
                7, 8, 14 => try self.receive_shutdown(value, writer),
                else => return error.RtcUnexpectedSctpChunk,
            }
        }
        if (self.shutdown) |*shutdown| try shutdown.peer_activity(.{
            .now_ms = try now_ms(self.io),
            .rto_ms = self.sender.?.rto_ms,
            .data = for (message.chunks) |chunk| {
                if (chunk.kind == 0) break true;
            } else false,
        });
        try self.apply_reset_events(writer);
        for (0..sctp.receive.slots_max + sctp.receive.messages_max) |_| {
            const loan = try self.receiver.?.next_message() orelse break;
            try self.receive_loan(loan);
            try self.receiver.?.release(loan.token);
        }
        try self.report_receive(writer);
    }

    fn receive_loan(self: *Service, loan: sctp.receive.Borrow) !void {
        if (self.channel) |*channel| {
            const event = try channel.receive(.{
                .stream = loan.stream,
                .ppid = loan.ppid,
                .unordered = loan.unordered,
                .bytes = loan.bytes,
            });
            switch (event) {
                .none => {},
                .opened => |value| {
                    if (!std.mem.eql(u8, value.label, "zigtorrent-browser") or
                        value.protocol.len != 0) return error.RtcUnexpectedChannel;
                    self.channel_reported = false;
                },
                .data => |value| try self.receive_user(value),
            }
            return;
        }
        if (loan.stream != 1 or loan.ppid != 53 or loan.unordered or
            loan.bytes.len != 65536) return error.RtcUnexpectedReceiveMessage;
        try self.receive_user(.{ .bytes = loan.bytes, .kind = .binary });
    }

    fn receive_user(self: *Service, value: sctp.channel.User) !void {
        if (self.association_mode == .cancel and value.kind == .text and
            std.mem.eql(u8, value.bytes, "cancel-now"))
        {
            if (self.cancel_requested) return error.RtcDuplicateCancellation;
            self.cancel_requested = true;
            return;
        }
        if (self.reset_mode == .reuse and self.closed_count == 1 and value.kind == .text and
            std.mem.eql(u8, value.bytes, "reuse"))
        {
            if (self.reused_received) return error.RtcDuplicateSmallMessage;
            self.reused_received = true;
            return;
        }
        if (value.bytes.len == 65536 and value.kind == .binary) {
            self.receive_hasher.update(value.bytes);
            self.receive_bytes += value.bytes.len;
            self.receive_messages += 1;
            return;
        }
        if (self.channel == null) return error.RtcUnexpectedReceiveMessage;
        const flag: u8 = if (value.bytes.len == 0)
            (if (value.kind == .text) @as(u8, 1) else @as(u8, 4))
        else if (value.kind == .text and std.mem.eql(u8, value.bytes, "caf\xc3\xa9 / \xe6\xbc\xa2"))
            2
        else
            return error.RtcUnexpectedReceiveMessage;
        if (self.receive_small & flag != 0) return error.RtcDuplicateSmallMessage;
        self.receive_small |= flag;
    }

    fn report_receive(self: *Service, writer: *Io.Writer) !void {
        if (self.receive_bytes > receive_total_bytes) return error.RtcReceiveTooLarge;
        if (self.receive_bytes == receive_total_bytes and !self.receive_reported) {
            if (self.channel != null and self.receive_small != 7)
                return error.RtcMissingSmallMessages;
            self.receive_reported = true;
            var digest: [32]u8 = undefined;
            self.receive_hasher.final(&digest);
            try writer.print(
                "{{\"event\":\"data-received\",\"bytes\":{d},\"messages\":{d}," ++
                    "\"sha256\":\"{s}\",\"receiver_bytes\":{d},\"workspace_bytes\":{d}," ++
                    "\"fault_used\":{},\"small_messages\":{d},\"channel_mode\":\"{s}\"}}\n",
                .{
                    self.receive_bytes,
                    self.receive_messages,
                    std.fmt.bytesToHex(digest, .lower),
                    @sizeOf(sctp.receive.Receiver),
                    @sizeOf(sctp.receive.Workspace),
                    self.receive_fault_used,
                    @popCount(self.receive_small),
                    if (self.channel != null) "dcep-duplex" else "out-of-band-receive-only",
                },
            );
            try writer.flush();
        }
    }

    fn accept_data(self: *Service, data: sctp.chunks.Data) !void {
        if (!self.receive_fault_used and self.receive_loss) {
            self.receive_fault_used = true;
            return;
        }
        if (!self.receive_fault_used and self.receive_reorder) {
            if (data.payload.len > self.held_payload.len) return error.RtcReceiveTooLarge;
            self.receive_fault_used = true;
            @memcpy(self.held_payload[0..data.payload.len], data.payload);
            self.held_data = .{
                .tsn = data.tsn,
                .stream = data.stream,
                .sequence = data.stream_sequence,
                .ppid = data.ppid,
                .flags = data.flags,
                .length = @intCast(data.payload.len),
            };
            return;
        }
        const admitted = try self.receiver.?.receive(data);
        if (admitted == .invalid_stream) return error.RtcReceiveWrongStream;
        if (admitted == .duplicate) self.receive_duplicates += 1;
        if (self.held_data) |held| {
            _ = try self.receiver.?.receive(.{
                .tsn = held.tsn,
                .stream = held.stream,
                .stream_sequence = held.sequence,
                .ppid = held.ppid,
                .flags = held.flags,
                .payload = self.held_payload[0..held.length],
            });
            self.held_data = null;
        }
    }

    fn receive_sack(self: *Service, value: sctp.packet.Input) !void {
        if (self.sender) |*sender| {
            if (try sender.acknowledge(.{
                .chunk = value,
                .now_ms = try now_ms(self.io),
            }) == .completed) {
                self.acknowledge_message();
            }
        } else return error.RtcSenderNotReady;
    }

    fn acknowledge_message(self: *Service) void {
        switch (self.send_kind) {
            .payload => self.send_acked += 1,
            .small => self.send_small_acked += 1,
            .reuse => self.reused_acked = true,
            .control, .none => {},
        }
        self.send_kind = .none;
    }

    fn flush_sender(self: *Service, writer: *Io.Writer) !void {
        if (self.send_workspace == null) return;
        const state = self.sctp_handshake.?.negotiated.?;
        const now = try now_ms(self.io);
        if (self.cancel_ready) return;
        try self.init_sender(now);
        if (self.sender.?.available()) try self.enqueue_next(now);
        if (self.shutdown) |*shutdown| {
            if (shutdown.phase == .pending and !self.shutdown_pending_reported) {
                self.shutdown_pending_reported = true;
                try writer.print("{{\"event\":\"shutdown-pending\",\"retained_chunks\":{d}}}\n", .{
                    self.sender.?.count,
                });
                try writer.flush();
            }
        }
        var body: [sctp.send.mtu_bytes_max]u8 = undefined;
        for (0..4) |_| {
            const chunk = try self.sender.?.poll(now, &body) orelse break;
            self.send_timeout_errors_peak = @max(
                self.send_timeout_errors_peak,
                self.sender.?.timeout_errors,
            );
            const bytes = try sctp.packet.encode(.{
                .header = .{
                    .source_port = state.local_port,
                    .destination_port = state.remote_port,
                    .verification_tag = state.remote_tag,
                },
                .chunks = &.{chunk},
            }, &self.sctp_packet);
            try self.send_data_packet(bytes);
        }
        if (self.association_mode == .cancel and self.send_generated == 1)
            self.cancel_ready = true;
        try self.report_channel(writer);
        if (self.send_acked == 8 and !self.send_reported) try self.report_sender(writer);
    }

    fn init_sender(self: *Service, now: u64) !void {
        const workspace = self.send_workspace orelse return;
        const state = self.sctp_handshake.?.negotiated.?;
        if (self.sender == null) self.sender = try sctp.send.Sender.init(workspace, .{
            .initial_tsn = state.local_tsn,
            .streams = state.outbound_streams,
            .receiver_window_bytes = state.remote_window_bytes,
            .mtu_bytes = if (self.turn_client != null) turn_sctp_bytes else 1160,
            .now_ms = now,
            .ipv6 = self.socket.address == .ip6,
        });
        if (self.association_mode != .none and self.shutdown == null)
            self.shutdown = try sctp.shutdown.Controller.init(.{ .now_ms = now });
        if (self.reset_mode != .none and self.reset == null) {
            if (!state.reconfiguration) return error.RtcResetNotNegotiated;
            self.reset = try sctp.reconfiguration.Controller.init(.{
                .local_initial_tsn = state.local_tsn,
                .remote_initial_tsn = state.remote_tsn,
                .outbound_streams = state.outbound_streams,
                .inbound_streams = state.inbound_streams,
                .negotiated = state.reconfiguration,
                .now_ms = now,
            });
        }
        if (self.channel_mode == .none or self.channel != null) return;
        self.channel = try sctp.channel.Channel.init(.{
            .role = if (self.dtls_role == .client) .client else .server,
            .inbound_streams = state.inbound_streams,
            .outbound_streams = state.outbound_streams,
        });
        const stream: u16 = if (self.dtls_role == .client) 0 else 1;
        if (self.channel_mode == .native) try self.channel.?.open(stream, .{
            .channel_type = .reliable,
            .priority = 256,
            .reliability_parameter = 0,
            .label = "zigtorrent-native",
            .protocol = "",
        });
    }

    fn enqueue_next(self: *Service, now: u64) !void {
        if (self.shutdown) |*shutdown| {
            if (!shutdown.accepts_user_data()) return;
        }
        if (self.channel) |*channel| {
            if (channel.next_control()) |control| {
                try self.sender.?.enqueue(control, now);
                self.send_kind = .control;
                try channel.admit_control();
                return;
            }
            if (channel.phase != .open) return;
            if (self.reused_received and !self.reused_generated) {
                try self.sender.?.enqueue(try channel.user_message(.{
                    .bytes = "reuse-ok",
                    .kind = .text,
                }), now);
                self.reused_generated = true;
                self.send_kind = .reuse;
                return;
            }
            if (self.send_small_generated < 3) {
                const values = [_][]const u8{ "", "caf\xc3\xa9 / \xe6\xbc\xa2", "" };
                const message = try channel.user_message(.{
                    .bytes = values[self.send_small_generated],
                    .kind = if (self.send_small_generated == 2) .binary else .text,
                });
                try self.sender.?.enqueue(message, now);
                self.send_small_generated += 1;
                self.send_kind = .small;
                return;
            }
        }
        if (self.send_generated < 8) try self.enqueue_pattern(now);
    }

    fn enqueue_pattern(self: *Service, now: u64) !void {
        var payload: [65536]u8 = undefined;
        const base = @as(u64, self.send_generated) * payload.len;
        for (&payload, 0..) |*byte, index| byte.* = @intCast(((base + index) * 53 + 7) % 251);
        const message = if (self.channel) |*channel|
            try channel.user_message(.{ .bytes = &payload, .kind = .binary })
        else
            sctp.send.Message{ .bytes = &payload, .stream = 1, .ppid = 53 };
        try self.sender.?.enqueue(message, now);
        self.send_kind = .payload;
        self.send_hasher.update(&payload);
        self.send_generated += 1;
        if (self.send_generated == 8) {
            if (self.shutdown) |*shutdown| try shutdown.request(now);
        }
    }

    fn send_data_packet(self: *Service, bytes: []const u8) !void {
        if (self.association_mode == .data_loss and self.send_generated == 8 and
            !self.send_fault_used)
        {
            self.send_fault_used = true;
            return;
        }
        if (!self.send_fault_used and self.send_loss) {
            self.send_fault_used = true;
            self.dropped_control = std.mem.readInt(u32, bytes[24..28], .big) == 50;
            return;
        }
        if (!self.send_fault_used and self.send_reorder) {
            self.send_fault_used = true;
            @memcpy(self.held_send_packet[0..bytes.len], bytes);
            self.held_send_len = @intCast(bytes.len);
            return;
        }
        try self.send(try self.transport.write_application(.{
            .bytes = bytes,
            .now_ms = try now_ms(self.io),
        }, &self.output));
        if (self.held_send_len != 0) {
            try self.send(try self.transport.write_application(.{
                .bytes = self.held_send_packet[0..self.held_send_len],
                .now_ms = try now_ms(self.io),
            }, &self.output));
            self.held_send_len = 0;
        }
    }

    fn report_sender(self: *Service, writer: *Io.Writer) !void {
        var digest: [32]u8 = undefined;
        self.send_hasher.final(&digest);
        try writer.print(
            "{{\"event\":\"data-acked\",\"bytes\":524288,\"messages\":{d}," ++
                "\"sha256\":\"{s}\",\"sender_bytes\":{d},\"workspace_bytes\":{d}," ++
                "\"retransmitted\":{d},\"fault_used\":{},\"dropped_control\":{}," ++
                "\"timeout_errors_peak\":{d}," ++
                "\"small_messages\":{d},\"channel_mode\":\"{s}\"}}\n",
            .{
                self.send_acked,
                std.fmt.bytesToHex(digest, .lower),
                @sizeOf(sctp.send.Sender),
                @sizeOf(sctp.send.Workspace),
                self.sender.?.retransmitted,
                self.send_fault_used,
                self.dropped_control,
                self.send_timeout_errors_peak,
                self.send_small_acked,
                if (self.channel != null) "dcep-duplex" else "out-of-band-duplex",
            },
        );
        try writer.flush();
        self.send_reported = true;
    }

    fn report_channel(self: *Service, writer: *Io.Writer) !void {
        const channel = if (self.channel) |*value| value else return;
        if (channel.phase != .open or self.channel_reported) return;
        try writer.print(
            "{{\"event\":\"dcep-ready\",\"stream\":{d},\"local_opener\":{}," ++
                "\"ack_received\":{},\"channel_bytes\":{d},\"datachannel\":true}}\n",
            .{
                channel.stream.?,
                channel.local_opener,
                channel.ack_received,
                @sizeOf(sctp.channel.Channel),
            },
        );
        try writer.flush();
        self.channel_reported = true;
    }

    fn receive_reset(self: *Service, value: sctp.packet.Input, writer: *Io.Writer) !void {
        const reset = if (self.reset) |*current| current else return error.RtcResetNotNegotiated;
        if (self.reset_received < 8) {
            try writer.print("{{\"event\":\"reset-received\",\"bytes\":{d},\"hex\":\"", .{
                value.value.len,
            });
            for (value.value[0..@min(value.value.len, 160)]) |byte|
                try writer.print("{x:0>2}", .{byte});
            try writer.writeAll("\"}\n");
            try writer.flush();
        }
        self.reset_received += 1;
        try reset.receive(.{ .chunk = value, .now_ms = try now_ms(self.io) });
        try self.apply_reset_events(writer);
    }

    fn apply_reset_events(self: *Service, writer: *Io.Writer) !void {
        const reset = if (self.reset) |*current| current else return;
        if (self.receiver == null) return;
        if (reset.incoming) |pending| {
            if (self.channel.?.stream) |stream| {
                if (pending.streams_mask & (@as(u32, 1) << @intCast(stream)) != 0)
                    try self.channel.?.close();
            }
            try self.receiver.?.begin_reset(.{
                .mask = pending.streams_mask,
                .last_tsn = pending.last_tsn,
            });
            if (try reset.incoming_ready(self.receiver.?.cumulative_tsn)) |mask|
                try self.apply_incoming_reset(mask, writer);
        }
        if (reset.outgoing_mask != 0) {
            const mask = reset.outgoing_mask;
            self.sender.?.reset_streams(mask) catch |err| {
                if (err == error.SctpSendQueueFull) return;
                return err;
            };
            try reset.confirm_outgoing(mask);
            if (self.channel.?.stream) |stream| {
                if (mask & (@as(u32, 1) << @intCast(stream)) != 0 and
                    try self.channel.?.reset(.outgoing)) try self.report_closed(writer);
            }
        }
    }

    fn apply_incoming_reset(self: *Service, mask: u32, writer: *Io.Writer) !void {
        self.receiver.?.reset_streams(mask) catch |err| {
            if (err == error.SctpResetBusy) return;
            return err;
        };
        try self.reset.?.complete_incoming(.{
            .cumulative_tsn = self.receiver.?.cumulative_tsn,
            .now_ms = try now_ms(self.io),
        });
        if (self.channel.?.stream) |stream| {
            if (mask & (@as(u32, 1) << @intCast(stream)) != 0 and
                try self.channel.?.reset(.incoming)) try self.report_closed(writer);
        }
    }

    fn flush_reset(self: *Service, writer: *Io.Writer) !void {
        const reset = if (self.reset) |*current| current else return;
        try self.apply_reset_events(writer);
        if (reset.outgoing_denied != null) return error.RtcResetDenied;
        const channel = &self.channel.?;
        if (self.reset_mode == .native and self.closed_count == 0 and
            self.receive_reported and self.send_reported and channel.phase == .open)
            try channel.close();
        if (channel.phase == .closing and !channel.outgoing_reset and reset.flight == null and
            reset.outgoing_mask == 0 and reset.incoming == null and self.sender.?.available())
        {
            try reset.request(.{
                .streams_mask = @as(u32, 1) << @intCast(channel.stream.?),
                .last_tsn = self.sender.?.next_tsn -% 1,
                .now_ms = try now_ms(self.io),
                .rto_ms = self.sender.?.rto_ms,
            });
        }
        var body: [sctp.reconfiguration.bytes_max]u8 = undefined;
        for (0..4) |_| {
            const chunk = try reset.poll(try now_ms(self.io), &body) orelse break;
            if (self.reset_drop_remaining != 0) {
                self.reset_drop_remaining -= 1;
                self.reset_dropped += 1;
                continue;
            }
            const state = self.sctp_handshake.?.negotiated.?;
            const bytes = try sctp.packet.encode(.{
                .header = .{
                    .source_port = state.local_port,
                    .destination_port = state.remote_port,
                    .verification_tag = state.remote_tag,
                },
                .chunks = &.{chunk},
            }, &self.sctp_packet);
            try self.send(try self.transport.write_application(.{
                .bytes = bytes,
                .now_ms = try now_ms(self.io),
            }, &self.output));
        }
    }

    fn report_closed(self: *Service, writer: *Io.Writer) !void {
        self.closed_count += 1;
        const stream = self.channel.?.stream.?;
        try writer.print(
            "{{\"event\":\"channel-closed\",\"stream\":{d},\"cycle\":{d}," ++
                "\"receiver_ssn\":{d},\"sender_ssn\":{d},\"reset_bytes\":{d}," ++
                "\"dropped\":{d},\"retransmitted\":{d},\"datachannel\":false}}\n",
            .{
                stream,
                self.closed_count,
                self.receiver.?.expected_sequences[stream],
                self.sender.?.sequences[stream],
                @sizeOf(sctp.reconfiguration.Controller),
                self.reset_dropped,
                self.reset.?.retransmitted,
            },
        );
        try writer.flush();
    }

    fn reset_finished(self: *const Service) bool {
        if (self.reset_mode == .none) return true;
        const reset = if (self.reset) |*value| value else return false;
        const count: u32 = if (self.reset_mode == .reuse) 2 else 1;
        if (self.closed_count != count or reset.flight != null or reset.incoming != null or
            reset.replies_count != 0) return false;
        if (self.reset_mode == .reuse and (!self.reused_received or !self.reused_acked)) {
            return false;
        }
        return true;
    }

    fn closure_ready(self: *Service, now: u64) bool {
        if (self.shutdown) |*shutdown| {
            if (shutdown.phase != .closed or shutdown.complete_pending) return false;
            return now - (self.shutdown_closed_at_ms orelse return false) >= 4000;
        }
        if (!self.reset_finished()) return false;
        if (self.reset_mode == .none) return true;
        if (self.closed_at_ms == null) self.closed_at_ms = now;
        return now - self.closed_at_ms.? >= 1000;
    }

    fn receive_shutdown(self: *Service, chunk: sctp.packet.Input, writer: *Io.Writer) !void {
        const shutdown = if (self.shutdown) |*value| value else return error.RtcUnexpectedSctpChunk;
        const result = try shutdown.receive(.{
            .chunk = chunk,
            .now_ms = try now_ms(self.io),
        }, &self.sender.?);
        if (result.acked == .completed) self.acknowledge_message();
        try writer.print("{{\"event\":\"shutdown-received\",\"kind\":{d}}}\n", .{chunk.kind});
        try writer.flush();
    }

    fn flush_shutdown(self: *Service, writer: *Io.Writer) !void {
        const shutdown = if (self.shutdown) |*value| value else return;
        const receiver = if (self.receiver) |*value| value else return;
        const sender = &self.sender.?;
        const now = try now_ms(self.io);
        var body: [4]u8 = undefined;
        const chunk = try shutdown.poll(.{
            .now_ms = now,
            .cumulative_tsn = receiver.cumulative_tsn,
            .outbound_drained = sender.available(),
            .inbound_drained = receiver.buffered_bytes == 0 and receiver.borrowed == null,
            .rto_ms = sender.rto_ms,
        }, &body);
        if (chunk) |value| {
            const dropping = !self.shutdown_dropped and
                ((self.association_mode == .shutdown_loss and value.kind == 7) or
                    (self.association_mode == .complete_loss and value.kind == 14));
            try self.send_shutdown(value, dropping);
            try writer.print("{{\"event\":\"shutdown-sent\",\"kind\":{d}," ++
                "\"dropped\":{},\"acked_messages\":{d}}}\n", .{
                value.kind, dropping, self.send_acked,
            });
            try writer.flush();
        }
        if (shutdown.phase == .closed and !self.shutdown_reported) {
            self.shutdown_reported = true;
            self.shutdown_closed_at_ms = now;
            try self.sctp_handshake.?.finish();
            self.sender.?.cancel();
            self.receiver.?.cancel();
            self.channel.?.cancel();
            try writer.print("{{\"event\":\"association-closed\",\"graceful\":true," ++
                "\"retransmitted\":{d},\"controller_bytes\":{d}}}\n", .{
                shutdown.retransmitted, @sizeOf(sctp.shutdown.Controller),
            });
            try writer.flush();
        }
    }

    fn reply_closed_sctp(self: *Service, bytes: []const u8, writer: *Io.Writer) !void {
        const message = try sctp.packet.parse(bytes, &self.sctp_indices);
        for (message.chunks) |chunk| {
            if (chunk.kind != 8) continue;
            try sctp.shutdown.validate(message.value(chunk));
            const reply = try sctp.packet.encode(.{
                .header = .{
                    .source_port = message.header.destination_port,
                    .destination_port = message.header.source_port,
                    .verification_tag = message.header.verification_tag,
                },
                .chunks = &.{.{ .kind = 14, .flags = 1, .value = "" }},
            }, &self.sctp_packet);
            try self.send(try self.transport.write_application(.{
                .bytes = reply,
                .now_ms = try now_ms(self.io),
            }, &self.output));
            try writer.writeAll("{\"event\":\"shutdown-sent\",\"kind\":14," ++
                "\"dropped\":false,\"reflected\":true,\"acked_messages\":8}\n");
            try writer.flush();
            return;
        }
    }

    fn send_shutdown(self: *Service, chunk: sctp.packet.Input, dropping: bool) !void {
        if (dropping) {
            self.shutdown_dropped = true;
            return;
        }
        const state = self.sctp_handshake.?.negotiated.?;
        const bytes = try sctp.packet.encode(.{
            .header = .{
                .source_port = state.local_port,
                .destination_port = state.remote_port,
                .verification_tag = state.remote_tag,
            },
            .chunks = &.{chunk},
        }, &self.sctp_packet);
        try self.send(try self.transport.write_application(.{
            .bytes = bytes,
            .now_ms = try now_ms(self.io),
        }, &self.output));
    }

    fn flush_receive_sack(self: *Service) !void {
        const receiver = if (self.receiver) |*value| value else return;
        var body: [512]u8 = undefined;
        const had_gaps = receiver.seen != 0;
        const chunk = try receiver.sack(&body) orelse return;
        const state = self.sctp_handshake.?.negotiated.?;
        const bytes = try sctp.packet.encode(.{
            .header = .{
                .source_port = state.local_port,
                .destination_port = state.remote_port,
                .verification_tag = state.remote_tag,
            },
            .chunks = &.{chunk},
        }, &self.sctp_packet);
        try self.send(try self.transport.write_application(.{
            .bytes = bytes,
            .now_ms = try now_ms(self.io),
        }, &self.output));
        self.receive_sacks += 1;
        if (had_gaps) self.receive_gap_sacks += 1;
    }

    fn inspect_dcep(self: *Service, message: sctp.packet.Message, writer: *Io.Writer) !void {
        const state = self.sctp_handshake.?.negotiated.?;
        for (message.chunks) |chunk| {
            const data = try sctp.chunks.decode_data(message.value(chunk));
            if (data.stream >= state.inbound_streams or data.stream % 2 != 1 or
                data.tsn != state.remote_tsn or data.stream_sequence != 0 or
                data.flags & 7 != 3 or data.ppid != sctp.dcep.ppid)
                return error.RtcInspectExpectedDcep;
            const opened = try sctp.dcep.decode(data.payload);
            if (opened != .open or opened.open.channel_type != .reliable)
                return error.RtcInspectExpectedDcep;
            if (message.bytes.len > self.sctp_received.len) return error.RtcInspectLimit;
            if (self.dcep_reported) continue;
            @memcpy(self.sctp_received[0..message.bytes.len], message.bytes);
            self.dcep_reported = true;
            try writer.print(
                "{{\"event\":\"dcep-open\",\"stream\":{d},\"ppid\":{d}," ++
                    "\"label_bytes\":{d},\"protocol_bytes\":{d},\"datachannel\":false}}\n",
                .{ data.stream, data.ppid, opened.open.label.len, opened.open.protocol.len },
            );
            try writer.flush();
        }
    }
};

fn inspect_sctp_init(bytes: []const u8, writer: *Io.Writer) !void {
    if (bytes.len > 1024) return error.RtcInspectLimit;
    var indices: [sctp.packet.chunks_max]sctp.packet.Chunk = undefined;
    var parameters: [sctp.packet.parameters_max]sctp.packet.Parameter = undefined;
    const message = try sctp.packet.parse(bytes, &indices);
    if (message.chunks.len != 1 or message.header.verification_tag != 0)
        return error.RtcInspectExpectedInit;
    const initial = try sctp.chunks.decode_init(message.value(message.chunks[0]), &parameters);
    if (message.chunks[0].kind != 1) return error.RtcInspectExpectedInit;
    try sctp.chunks.validate_dtls_init(initial);
    try writer.print(
        "{{\"event\":\"sctp-init\",\"source_port\":{d},\"destination_port\":{d}," ++
            "\"initiate_tag\":{d},\"receiver_window_bytes\":{d},\"outbound_streams\":{d}," ++
            "\"inbound_streams\":{d},\"initial_tsn\":{d},\"parameters\":{d},\"hex\":\"",
        .{
            message.header.source_port,
            message.header.destination_port,
            initial.initiate_tag,
            initial.receiver_window_bytes,
            initial.outbound_streams,
            initial.inbound_streams,
            initial.initial_tsn,
            initial.parameters.items.len,
        },
    );
    for (bytes) |byte| try writer.print("{x:0>2}", .{byte});
    try writer.writeAll("\",\"datachannel\":false}\n");
    try writer.flush();
}

fn now_ms(io: Io) !u64 {
    return std.math.cast(u64, Io.Clock.awake.now(io).toMilliseconds()) orelse
        error.ClockWentBackwards;
}

fn init_sctp(args: Arguments, seeds: *const [9][32]u8, now: u64) !?sctp.establish.Handshake {
    const role = args.sctp_role orelse return null;
    var random: [32]u8 = undefined;
    defer std.crypto.secureZero(u8, &random);
    std.crypto.auth.hmac.sha2.HmacSha256.create(&random, "SCTP initial parameters", &seeds[5]);
    const local_tag = std.mem.readInt(u32, random[0..4], .big);
    return try sctp.establish.Handshake.init(.{
        .authentication = .{ .key = seeds[5], .binding = seeds[6] },
        .local_port = 5000,
        .remote_port = 5000,
        .local_tag = if (local_tag == 0) 1 else local_tag,
        .initial_tsn = std.mem.readInt(u32, random[4..8], .big),
        .now_ms = now,
        .timeout_ms = args.timeout_ms,
        .role = role,
        .receiver_window_bytes = if (args.receive_data) sctp.receive.window_bytes else 4096,
        .reconfiguration = args.reset_mode != .none,
    });
}

fn deadline(finish_ms: u64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}
