const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const seed_peers = @import("seed_peers.zig");
const seed_server = @import("seed_server.zig");
const utp = @import("../net/utp/stream.zig");
const mux = @import("../net/utp/multiplexer.zig");
const tcp = @import("../net/tcp.zig");
const state = @import("../peer/state.zig");
const wire = @import("../peer/message.zig");
const handshake = @import("../peer/handshake.zig");
const extension = @import("../peer/extension.zig");
const metadata_service = @import("../peer/metadata_service.zig");
const files_module = @import("../storage/files.zig");
const availability = @import("seed_availability.zig");
const seed_receive = @import("seed_receive.zig");
const seed_relay = @import("seed_relay.zig");
const seed_mode = @import("seed_mode.zig");
const super_seed = @import("super_seed.zig");
const choker_module = @import("choker.zig");
const transfer_rates = @import("transfer_rates.zig");
const class_rates = @import("class_rates.zig");
const peer_classes = @import("peer_classes.zig");
const upload_rates = @import("upload_rates.zig");
const stream_module = @import("stream.zig");
const monitor_module = @import("seed_monitor.zig");
const peer_hooks = @import("peer_hooks.zig");
const peer_stats = @import("peer_stats.zig");
const relay_origins = @import("relay_origins.zig");
const pex_publish = @import("v2_pex_publish.zig");
const seed_handoff = @import("seed_handoff.zig");
const seed = @import("seed.zig");

pub const active_connections_max = seed_server.active_connections_max;
pub const StartupNodes = [65536]bencode.Node;

pub fn PeerWorkspaces(comptime PeerWorkspace: type) type {
    return struct {
        peers: [active_connections_max]PeerWorkspace,
        transports: [active_connections_max]utp.Workspace,
        multiplexer: mux.Multiplexer,
    };
}

pub fn scratch_bytes_max(comptime PeerWorkspace: type) usize {
    return @max(@sizeOf(StartupNodes), @sizeOf(PeerWorkspaces(PeerWorkspace)));
}

pub fn scratch_alignment(comptime PeerWorkspace: type) usize {
    return @max(@alignOf(StartupNodes), @alignOf(PeerWorkspaces(PeerWorkspace)));
}

pub fn WorkspaceMethods(comptime Workspace: type, comptime PeerWorkspace: type) type {
    return struct {
        pub fn begin_startup(self: *Workspace) *StartupNodes {
            self.phase = .startup;
            return startup_nodes(self);
        }

        pub fn startup_nodes(self: *Workspace) *StartupNodes {
            std.debug.assert(self.phase == .startup);
            return @ptrCast(&self.scratch);
        }

        pub fn enter_peers(self: *Workspace, arena: ?seed_peers.Arena) void {
            self.phase = .peers;
            self.arena = arena;
        }

        pub fn peer(self: *Workspace, index: usize) *PeerWorkspace {
            std.debug.assert(self.phase == .peers);
            if (self.arena) |arena| return &seed_peers.peers(PeerWorkspace, arena)[index];
            std.debug.assert(index < active_connections_max);
            return &peers(self).peers[index];
        }

        pub fn transport(self: *Workspace, index: usize) *utp.Workspace {
            std.debug.assert(self.phase == .peers);
            if (self.arena) |arena| return &seed_peers.transports(PeerWorkspace, arena)[index];
            std.debug.assert(index < active_connections_max);
            return &peers(self).transports[index];
        }

        pub fn peers(self: *Workspace) *PeerWorkspaces(PeerWorkspace) {
            std.debug.assert(self.phase == .peers);
            return @ptrCast(&self.scratch);
        }
    };
}

pub fn duration_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

pub fn finish_us_for(io: Io, timeout: Io.Timeout) !u64 {
    const nanos = (try utp.timeout_finish_ns(io, timeout)) orelse return error.InvalidTimeout;
    if (nanos <= 0 or nanos > @as(i96, std.math.maxInt(u64)) * 1000)
        return error.InvalidTimeout;
    return @intCast(@divTrunc(nanos, 1000));
}

pub fn abort_best_effort(transport: *utp.Stream) void {
    const previous = transport.io.swapCancelProtection(.blocked);
    defer _ = transport.io.swapCancelProtection(previous);
    const finish = Io.Clock.awake.now(transport.io).nanoseconds + 25000000;
    if (finish < 0 or finish > @as(i96, std.math.maxInt(u64)) * 1000) return;
    transport.abort_until(@intCast(@divTrunc(finish, 1000))) catch {};
}

pub fn full_bitfield(count: u32, output: []u8) ![]const u8 {
    const length = count / 8 + @intFromBool(count % 8 != 0);
    if (output.len < length) return error.BufferTooSmall;
    const bits = output[0..length];
    @memset(bits, 0xff);
    const remainder: u3 = @intCast(count % 8);
    if (remainder != 0) bits[bits.len - 1] = ~(@as(u8, 0xff) >> remainder);
    return bits;
}

const SourceRange = struct { start_bytes: u64, length_bytes: u64 };

fn entries_unchanged(
    io: Io,
    workspace: *files_module.Workspace,
    verified: *const seed_mode.Verified,
    range: SourceRange,
) bool {
    const entries = workspace.active_entries();
    const end_bytes = range.start_bytes +| range.length_bytes;
    var index = files_module.first_entry_at(entries, range.start_bytes);
    while (index < entries.len and entries[index].offset_bytes < end_bytes) : (index += 1) {
        const entry = entries[index];
        if (entry.virtual or entry.length_bytes == 0) continue;
        const stat = files_module.entry_stat(io, workspace, index) catch return false;
        if (!verified.unchanged(stat)) return false;
    }
    return true;
}

fn receive_frame(
    channel: tcp.Channel,
    io: Io,
    receiver: ?*seed_receive.Receiver,
) !?[]const u8 {
    if (receiver) |active| return active.poll_frame(io, channel);
    return try channel.receive_frame();
}

pub fn Seeder(comptime Format: type) type {
    return struct {
        pub const Torrent = Format.Torrent;
        pub const PeerWorkspace = Format.PeerWorkspace;
        pub const Piece = Format.Piece;

        pub const Source = struct {
            upload_peer: ?*state.Peer = null,
            super_seed_mode: ?*const super_seed.Mode = null,
            mode_revision: u64 = 0,
            super_seed: ?*super_seed.Controller = null,
            super_seed_index: u8 = 0,
            super_seed_lease: ?super_seed.Lease = null,
            outgoing_address: ?Io.net.IpAddress = null,
            rate_scope: ?transfer_rates.Scope = null,
            class_limiter: ?*class_rates.Limiter = null,
            class_scope: ?class_rates.Scope = null,
            dynamic_live: ?*const stream_module.Live = null,
            available: ?[]const u8 = null,
            lazy: ?*seed_mode.Shared = null,
            verified: ?*seed_mode.Verified = null,
            choker: ?*choker_module.Shared = null,
            upload_requests_max: u32 = upload_rates.requests_max,
            io: Io,
            storage: files_module.Storage,
            torrent: Torrent,
            workspace: *PeerWorkspace,
            peer_id: [20]u8,
            deadline: ?Io.Clock.Timestamp,
            operation_timeout_ms: u32 = 30000,
            monitor: ?*monitor_module.Monitor = null,
            hooks: peer_hooks.Hooks = .{},
            origin: ?relay_origins.Origin = null,
            relay: ?*seed_relay.Relay = null,
            publication: ?*pex_publish.Registry = null,
            publication_index: u8 = 0,
            carried_uploads: ?*const upload_rates.Queue = null,

            pub fn has_piece(self: Source, index: u32) bool {
                if (index >= Format.piece_count(self.torrent)) return false;
                if (self.dynamic_live) |live| {
                    const byte = live.verified[index / 8].load(.acquire);
                    return byte & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0;
                }
                return if (self.available) |bits| availability.has(bits, index) else true;
            }

            pub fn check_deadline(self: Source) !void {
                const limit = self.deadline orelse return;
                if (limit.clock.now(self.io).nanoseconds >= limit.raw.nanoseconds)
                    return error.Timeout;
            }
        };

        pub fn serve_connection(
            channel_value: tcp.Channel,
            source: Source,
            template: metadata_service.Service,
        ) !void {
            track_reset(source);
            serve_tracked(channel_value, source, template) catch |err| {
                track_disconnect(source, err);
                return err;
            };
            track_disconnect(source, null);
        }

        fn begin_peer(workspace: *PeerWorkspace) void {
            workspace.stage_cache = null;
            workspace.withdrawn_piece = null;
            workspace.choke_uploaded_bytes = 0;
        }

        fn end_peer(workspace: *PeerWorkspace) void {
            if (workspace.stage_cache) |*stage| stage.close();
            workspace.stage_cache = null;
        }

        const Advertised = struct { source: Source, bits: []const u8 };

        fn advertise(source: Source, channel: tcp.Channel) !Advertised {
            try Format.check_channel_layout(source.torrent, channel.layout);
            const output = &source.workspace.advertised;
            const bits = try Format.advertised(source, channel.layout, output);
            var effective = source;
            effective.available = bits;
            bind_class(&effective, channel);
            return .{ .source = effective, .bits = bits };
        }

        fn exchange_handshake(channel: tcp.Channel, source: Source) !handshake.Handshake {
            const hello: handshake.Handshake = .{
                .reserved = local_reserved(source),
                .info_hash = Format.info_hash(source.torrent),
                .peer_id = source.peer_id,
            };
            if (source.outgoing_address == null) {
                if (Format.alternate_hash(source.torrent)) |alternate|
                    return channel.accept_handshake(hello, alternate);
            }
            const remote = try channel.exchange_handshake_features(hello);
            if (source.outgoing_address != null and
                std.mem.eql(u8, &remote.peer_id, &source.peer_id))
                return error.PeerIdMismatch;
            return remote;
        }

        fn serve_tracked(
            channel_value: tcp.Channel,
            source: Source,
            template: metadata_service.Service,
        ) !void {
            var channel = channel_value;
            const advertised = try advertise(source, channel);
            var effective = advertised.source;
            begin_peer(source.workspace);
            defer end_peer(source.workspace);
            var pending: [0]?state.Pending = .{};
            var peer = try state.Peer.init(channel.layout, &source.workspace.available, &pending);
            var service = template;
            service.request_queue_max = advertised_request_queue(effective, false);
            service.upload_only = seed.local_upload_only(source.dynamic_live);
            const remote = try exchange_handshake(channel, source);
            if (super_seed_mode_changed(source)) return;
            if (source.super_seed) |controller| {
                effective.super_seed_lease = try controller.register(source.io, .{
                    .index = source.super_seed_index,
                    .peer_id = remote.peer_id,
                });
                effective.available = if (source.dynamic_live != null) null else source.available;
                @memset(source.workspace.advertised[0..advertised.bits.len], 0);
            }
            defer if (effective.super_seed_lease) |lease|
                source.super_seed.?.unregister(source.io, lease);
            track_connect(channel, source, remote);
            try seed_relay.register(channel, source, remote);
            defer seed_relay.unregister(source);
            const reserved = local_reserved(source);
            try peer.negotiate_fast(.{ .local = reserved, .remote = remote.reserved });
            channel.fast_enabled = peer.fast_enabled;
            effective.upload_peer = &peer;
            if (peer.fast_enabled) {
                service.request_queue_max = advertised_request_queue(effective, true);
                try channel.send(.{ .bitfield = advertised.bits });
            }
            peer.extensions_enabled = handshake.supports_extensions(remote.reserved);
            if (peer.extensions_enabled) {
                const payload = try service.handshake(&source.workspace.metadata_output);
                try channel.send(.{ .extended = .{ .id = 0, .payload = payload } });
            }
            if (!peer.fast_enabled) try channel.send(.{ .bitfield = advertised.bits });
            try seed.send_allowed_fast(channel, &peer, Format.info_hash(source.torrent));
            try serve_requests(channel, &peer, effective, &service);
        }

        pub fn serve_handed(
            channel_value: tcp.Channel,
            source: Source,
            handed: *const seed_handoff.Peer,
            template: metadata_service.Service,
        ) !void {
            var channel = channel_value;
            var effective = (try advertise(source, channel)).source;
            if (super_seed_mode_changed(source)) return;
            if (source.super_seed) |controller| {
                effective.super_seed_lease = try controller.register(source.io, .{
                    .index = source.super_seed_index,
                    .peer_id = handed.remote_peer_id,
                });
                effective.available = if (source.dynamic_live != null) null else source.available;
            }
            defer if (effective.super_seed_lease) |lease|
                source.super_seed.?.unregister(source.io, lease);
            begin_peer(source.workspace);
            defer end_peer(source.workspace);
            var pending: [0]?state.Pending = .{};
            var peer = try handed.adopt(.{
                .layout = channel.layout,
                .available = &source.workspace.available,
                .pending = &pending,
            });
            var service = template;
            service.remote = handed.remote;
            service.request_queue_max = advertised_request_queue(effective, peer.fast_enabled);
            service.upload_only = seed.local_upload_only(source.dynamic_live);
            channel.fast_enabled = peer.fast_enabled;
            try seed_relay.register(channel, source, handed.remote_handshake());
            defer seed_relay.unregister(source);
            effective.upload_peer = &peer;
            if (peer.extensions_enabled) {
                const payload = try service.handshake(&source.workspace.metadata_output);
                try channel.send(.{ .extended = .{ .id = 0, .payload = payload } });
                try seed_relay.extension_handshake(source, &service.remote);
            }
            try serve_requests(channel, &peer, effective, &service);
        }

        fn local_reserved(source: Source) [8]u8 {
            var reserved: [8]u8 = @splat(0);
            reserved[5] = 0x10;
            const fast_capable = source.super_seed == null and source.dynamic_live == null and
                source.super_seed_mode == null;
            if (fast_capable) reserved[7] |= 0x04;
            return reserved;
        }

        pub const WakeContext = struct {
            source: Source,
            peer: *const state.Peer,
            service: *const metadata_service.Service,
            publisher: *const pex_publish.Publisher,
            uploads: *const upload_rates.Queue,
            announced_last: usize,
        };

        pub fn serve_requests(
            channel: tcp.Channel,
            peer: *state.Peer,
            source: Source,
            service: *metadata_service.Service,
        ) !void {
            var uploads = upload_queue(source);
            seed.adopt_uploads(&uploads, source.carried_uploads);
            var publisher: pex_publish.Publisher = .{};
            defer if (source.choker) |choker| choker.disconnect(source.io, source.super_seed_index);
            var receiver = try upload_receiver(channel, source, polling_required(source));
            var announced: seed_receive.Announcement = .{};
            var frames: Format.FrameState = .{};
            while (true) {
                if (super_seed_mode_changed(source)) return;
                try publish_super_seed(channel, peer, source, .{
                    .dont_have_id = service.remote.dont_have_id,
                });
                try exchange_peers(channel, peer, source, service, &publisher);
                try refresh_upload_choke(channel, peer, source);
                if (seed.uploads_idle(peer)) uploads.clear();
                try flush_uploads(channel, source, &uploads);
                if (uploads.gate.waiting) if (receiver) |*active| {
                    if (active.buffered_bytes == 0)
                        active.last_receive_ns = Io.Clock.awake.now(source.io).nanoseconds;
                };
                try source.check_deadline();
                if (source.super_seed == null) if (source.dynamic_live) |live| {
                    try announced.publish(
                        source.io,
                        channel,
                        live,
                        source.workspace.advertised[0..channel.layout.bitfield_bytes_len()],
                    );
                };
                seed_receive.schedule(&receiver, source.io, connection_wake(.{
                    .source = source,
                    .peer = peer,
                    .service = service,
                    .publisher = &publisher,
                    .uploads = &uploads,
                    .announced_last = announced.sent_last,
                }));
                const active_receiver = if (receiver) |*active| active else null;
                const frame = receive_frame(channel, source.io, active_receiver) catch |err| {
                    if (err == error.EndOfStream) return;
                    return err;
                } orelse continue;
                defer if (receiver) |*active| active.release();
                if (try Format.serve_frame(channel, source, peer, frame, &frames)) continue;
                if (try serve_message(channel, peer, source, service, .{
                    .uploads = &uploads,
                    .frame = frame,
                }) == .redundant) return;
            }
        }

        const Received = struct { uploads: *upload_rates.Queue, frame: []const u8 };
        const Served = enum { continued, redundant };

        fn serve_message(
            channel: tcp.Channel,
            peer: *state.Peer,
            source: Source,
            service: *metadata_service.Service,
            received: Received,
        ) !Served {
            const message = (try wire.decode_with_options(received.frame, channel.layout, .{
                .fast_enabled = channel.fast_enabled,
            })).message;
            const event = try peer.receive(message);
            try update_upload_choke(channel, peer, source);
            if (event == .extended) {
                try serve_extension(channel, source, service, event.extended);
            } else try serve_upload_event(channel, source, received.uploads, event);
            if (seed.redundant_seed_peer(peer, .{
                .local_upload_only = service.upload_only,
                .remote_upload_only = service.remote.upload_only,
                .message = message,
            })) return .redundant;
            return .continued;
        }

        pub fn polling_required(source: Source) bool {
            return source.dynamic_live != null or upload_limited(source) or
                source.super_seed != null or source.super_seed_mode != null or
                source.choker != null or source.relay != null or
                (source.publication != null and !source.torrent.private_torrent);
        }

        fn serve_extension(
            channel: tcp.Channel,
            source: Source,
            service: *metadata_service.Service,
            message: wire.Extended,
        ) !void {
            if (seed_relay.extension_message(source, message)) return;
            if (try service.receive(message, .{
                .nodes = &source.workspace.nodes,
                .output = &source.workspace.metadata_output,
            })) |response| try channel.send(.{ .extended = response });
            if (message.id != 0) return;
            track_version(source, &service.remote);
            try seed_relay.extension_handshake(source, &service.remote);
        }

        fn serve_upload_event(
            channel: tcp.Channel,
            source: Source,
            uploads: *upload_rates.Queue,
            event: state.Event,
        ) !void {
            if (event == .upload_cancel) _ = uploads.cancel(event.upload_cancel);
            if (source.upload_peer) |peer| try peer.send_upload_rejects(channel);
            if (event != .upload_request) return;
            try Format.accept_request(channel, source, event.upload_request);
            if (upload_limited(source)) {
                try uploads.push(channel.layout, event.upload_request);
            } else try serve_block(channel, source, event.upload_request);
        }

        pub fn flush_uploads(
            channel: tcp.Channel,
            source: Source,
            uploads: *upload_rates.Queue,
        ) !void {
            if (source.super_seed != null) {
                if (source.workspace.withdrawn_piece) |index| uploads.cancel_piece(index);
            }
            for (0..upload_rates.requests_max) |_| {
                const request = try uploads.take() orelse return;
                try serve_block(channel, source, request);
            }
        }

        pub fn serve_block(channel: tcp.Channel, source: Source, request: wire.Request) !void {
            serve_block_unchecked(channel, source, request) catch |err| {
                if (err != error.UploadPieceUnavailable) return err;
                const peer = source.upload_peer orelse return err;
                if (!peer.fast_enabled) return err;
                var ledger = peer.upload_ledger();
                ledger.cancel(request);
                try peer.send_upload_rejects(channel);
            };
        }

        pub fn serve_block_unchecked(
            channel: tcp.Channel,
            source: Source,
            request: wire.Request,
        ) !void {
            const index = request.piece_index;
            const advertised = &source.workspace.advertised;
            if (source.super_seed != null and source.workspace.withdrawn_piece == index) return;
            if (source.super_seed != null and !availability.has(advertised, index))
                return error.UploadPieceUnavailable;
            const info = try Format.servable_piece(channel, source, request);
            if (!try lazy_servable(source, index)) return error.UploadPieceUnavailable;
            const block = read_upload_block(source, info, request) catch |err| {
                if (err != error.HashMismatch) return err;
                const lazy = source.lazy orelse return err;
                _ = try lazy.record(source.io, index, false);
                return error.UploadPieceUnavailable;
            };
            try lazy_passed(source, index);
            try seed.send_upload(channel, source.upload_peer, .{ .piece = .{
                .piece_index = index,
                .begin_bytes = request.begin_bytes,
                .block = block,
            } });
            try record_upload(source, request);
        }

        pub fn read_upload_block(
            source: Source,
            info: Piece,
            request: wire.Request,
        ) ![]const u8 {
            if (verified_known(source, info.index)) {
                if (try Format.read_trusted_block(source, info, request)) |block| return block;
            }
            const block = if (Format.staged(source.torrent, info))
                try Format.read_staged_block(source, info, request)
            else
                try Format.read_piece_block(source, info, request);
            mark_verified(source, info.index);
            return block;
        }

        pub fn track_reset(source: Source) void {
            source.workspace.stats = .{};
            source.workspace.uploaded_total_bytes = 0;
            source.workspace.downloaded_total_bytes = 0;
        }

        pub fn track_adopt(source: Source, handed: *seed_handoff.Peer) void {
            source.workspace.stats = handed.stats;
            source.workspace.uploaded_total_bytes = handed.uploaded_total_bytes;
            source.workspace.downloaded_total_bytes = handed.downloaded_total_bytes;
            handed.stats = .{};
        }

        pub fn track_connect(
            channel: tcp.Channel,
            source: Source,
            remote: handshake.Handshake,
        ) void {
            const routed = source.origin;
            const transport: ?relay_origins.Transport =
                if (routed) |origin| origin.transport else null;
            const endpoint = if (routed) |origin| origin.address else null;
            const address = endpoint orelse
                seed_relay.remote_endpoint(channel, source.outgoing_address) orelse return;
            const encryption = channel.encryption;
            source.workspace.stats.connect(source.io, source.hooks, .{
                .endpoint = address,
                .utp = channel.utp != null or transport == .utp,
                .ssl = transport == .ssl,
                .i2p = transport == .i2p,
                .rtc = transport == .rtc,
                .outgoing = source.outgoing_address != null or
                    if (routed) |origin| !origin.flags.incoming else false,
                .encrypted = encryption != null,
                .rc4 = if (encryption) |duplex| duplex.mode == .rc4 else false,
                .source = if (source.outgoing_address == null) peer_stats.Source.incoming else 0,
            });
            source.workspace.stats.identify(source.io, &remote.peer_id, "");
        }

        pub fn track_update(source: Source, peer: *const state.Peer) void {
            source.workspace.stats.update(source.io, peer, .{
                .uploaded_bytes = source.workspace.uploaded_total_bytes,
                .downloaded_bytes = source.workspace.downloaded_total_bytes,
            });
        }

        pub fn track_disconnect(source: Source, failure: ?anyerror) void {
            source.workspace.stats.disconnect(source.io, failure);
        }

        pub fn track_version(source: Source, remote: *const extension.State) void {
            source.workspace.stats.identify_version(source.io, remote.client_version());
        }

        pub fn bind_class(source: *Source, channel: tcp.Channel) void {
            const limiter = source.class_limiter orelse return;
            const routed = source.origin;
            const override = if (routed) |origin| origin.address else null;
            const address = source.outgoing_address orelse override orelse
                seed.remote_address(channel) orelse return;
            const routed_utp = if (routed) |origin| origin.transport == .utp else false;
            const transport: peer_classes.Transport =
                if (channel.utp != null or routed_utp) .utp else .tcp;
            const effective = limiter.resolve(source.io, address, transport);
            source.class_scope = .{ .limiter = limiter, .mask = effective.mask };
            if (effective.ignore_unchoke_slots) source.choker = null;
        }

        pub fn upload_limited(source: Source) bool {
            return source.rate_scope != null or source.class_scope != null;
        }

        pub fn upload_queue(source: Source) upload_rates.Queue {
            var queue = upload_rates.Queue.init(source.io, source.rate_scope);
            queue.limit = upload_requests_limit(source);
            queue.gate.class = source.class_scope;
            return queue;
        }

        pub fn upload_requests_limit(source: Source) u16 {
            const limit = std.math.clamp(source.upload_requests_max, 1, upload_rates.requests_max);
            return @intCast(limit);
        }

        pub fn advertised_request_queue(source: Source, fast_enabled: bool) ?u16 {
            const limited: ?u16 =
                if (upload_limited(source)) upload_requests_limit(source) else null;
            if (!fast_enabled) return limited;
            const fast_max: u16 = @import("../peer/fast.zig").uploads_max;
            return if (limited) |limit| @min(limit, fast_max) else fast_max;
        }

        pub fn upload_receiver(
            channel: tcp.Channel,
            source: Source,
            polling: bool,
        ) !?seed_receive.Receiver {
            if (!polling) return null;
            return try seed_receive.Receiver.init(
                source.io,
                channel.layout,
                &source.workspace.receive,
                .{ .deadline = source.deadline, .timeout_ms = source.operation_timeout_ms },
            );
        }

        pub fn connection_wake(context: WakeContext) seed_receive.Wake {
            const source = context.source;
            const live_pending =
                if (source.dynamic_live) |live| !live.verified_complete() else false;
            const busy = context.uploads.count != 0 or context.uploads.gate.waiting or
                context.announced_last != 0 or source.super_seed != null or live_pending;
            const pex_enabled = context.peer.extensions_enabled and
                !source.torrent.private_torrent and
                context.service.pex_id != 0 and source.publication != null;
            const choker_ms: ?u64 =
                if (source.choker) |choker| choker.next_round_ms(source.io) else null;
            const pex_ms: ?u64 = if (pex_enabled) context.publisher.due_ms(
                source.io,
                context.service.remote.pex_id,
                seed.pex_recheck_ms,
            ) else null;
            return .{
                .busy = busy,
                .signaled = source.relay != null or source.super_seed_mode != null,
                .deadlines_ms = .{ choker_ms, pex_ms },
            };
        }

        pub fn exchange_peers(
            channel: tcp.Channel,
            peer: *const state.Peer,
            source: Source,
            service: *const metadata_service.Service,
            publisher: *pex_publish.Publisher,
        ) !void {
            track_update(source, peer);
            if (!peer.extensions_enabled or source.torrent.private_torrent) return;
            try seed_relay.flush(channel, source);
            if (service.pex_id == 0) return;
            const registry = source.publication orelse return;
            try publisher.send(source.io, channel, .{
                .registry = registry,
                .index = source.publication_index,
                .remote_id = service.remote.pex_id,
            });
        }

        pub fn refresh_upload_choke(
            channel: tcp.Channel,
            peer: *state.Peer,
            source: Source,
        ) !void {
            if (source.choker == null) return;
            return update_upload_choke(channel, peer, source);
        }

        pub fn update_upload_choke(
            channel: tcp.Channel,
            peer: *state.Peer,
            source: Source,
        ) !void {
            const shared = source.choker orelse {
                if (peer.remote_interested and peer.local_choking) {
                    try channel.send(.unchoke);
                    peer.local_choking = false;
                }
                return;
            };
            const uploaded_bytes = source.workspace.choke_uploaded_bytes;
            source.workspace.choke_uploaded_bytes = 0;
            var pieces_have: u32 = 0;
            for (peer.available) |byte| pieces_have += @popCount(byte);
            const unchoked = try shared.decide(source.io, .{
                .slot = source.super_seed_index,
                .interested = peer.remote_interested,
                .seeding = true,
                .uploaded_bytes = uploaded_bytes,
                .pieces_have = pieces_have,
                .piece_count = channel.layout.piece_count,
                .piece_length_bytes = channel.layout.piece_length_bytes,
            });
            if (unchoked == !peer.local_choking) return;
            if (unchoked) {
                try channel.send(.unchoke);
                peer.local_choking = false;
                return;
            }
            try channel.send(.choke);
            peer.upload_choke();
            try peer.send_upload_rejects(channel);
        }

        pub fn super_seed_mode_changed(source: Source) bool {
            const mode = source.super_seed_mode orelse return false;
            const revision = mode.current();
            if (revision != source.mode_revision) return true;
            const live = source.dynamic_live orelse return false;
            if (revision == 0 or Format.piece_count(source.torrent) <= 1) return false;
            const active = revision & 1 != 0 and live.verified_complete();
            return active != (source.super_seed != null);
        }

        pub fn publish_super_seed(
            channel: tcp.Channel,
            peer: *state.Peer,
            source: Source,
            options: struct { dont_have_id: u8 },
        ) !void {
            const controller = source.super_seed orelse return;
            const bitfield_bytes_len = channel.layout.bitfield_bytes_len();
            try controller.publish(
                source.io,
                source.super_seed_lease orelse return error.InvalidSeedOptions,
                channel,
                .{
                    .available = peer.available,
                    .advertised = source.workspace.advertised[0..bitfield_bytes_len],
                    .dont_have_id = options.dont_have_id,
                    .withdrawn_piece = &source.workspace.withdrawn_piece,
                },
            );
        }

        pub fn verified_known(source: Source, index: u32) bool {
            const verified = source.verified orelse return false;
            return verified.has(index);
        }

        pub fn mark_verified(source: Source, index: u32) void {
            if (source.verified) |verified| verified.mark(index);
        }

        pub fn source_unchanged(source: Source, start_bytes: u64, length_bytes: u64) bool {
            const verified = source.verified orelse return false;
            return switch (source.storage) {
                .single => |file| verified.unchanged(file.stat(source.io) catch return false),
                .multi => |workspace| entries_unchanged(source.io, workspace, verified, .{
                    .start_bytes = start_bytes,
                    .length_bytes = length_bytes,
                }),
            };
        }

        pub fn lazy_servable(source: Source, index: u32) !bool {
            const lazy = source.lazy orelse return true;
            return lazy.servable(source.io, index);
        }

        pub fn lazy_passed(source: Source, index: u32) !void {
            const lazy = source.lazy orelse return;
            if (try lazy.needs_check(source.io, index)) _ = try lazy.record(source.io, index, true);
        }

        pub fn record_upload(source: Source, request: wire.Request) !void {
            source.workspace.choke_uploaded_bytes +|= request.length_bytes;
            source.workspace.uploaded_total_bytes +|= request.length_bytes;
            if (source.monitor) |monitor| try monitor.sent(source.io, request.length_bytes);
            if (source.super_seed) |controller| try controller.mark_uploaded(
                source.io,
                source.super_seed_lease orelse return error.InvalidSeedOptions,
                request.piece_index,
            );
        }
    };
}

test "seed core: duration timeouts use the awake clock" {
    const timeout = duration_ms(1500);
    try std.testing.expectEqual(Io.Clock.awake, timeout.duration.clock);
    try std.testing.expectEqual(@as(i64, 1500), timeout.duration.raw.toMilliseconds());
}
