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
const file_look = @import("../storage/file_look.zig");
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
const lazy_memory = @import("../io/lazy_memory.zig");
const failure_scope = @import("../net/peer_failure.zig");
const mse = @import("../net/mse/root.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const ip_filter = @import("../net/ip_filter_controller.zig");
const announcer = @import("../tracker/announcer.zig");
const tracker_monitor = @import("../tracker/monitor.zig");
const dht_announcer = @import("../dht/announcer.zig");
const dht_monitor = @import("../dht/monitor.zig");
const job_pool = @import("../io/job_pool.zig");
const in_place = @import("../io/in_place.zig");
const progress_module = @import("progress.zig");

pub const active_connections_max = seed_server.active_connections_max;

pub const Update = struct {
    storage: files_module.Storage,
    peer_id: [20]u8,
    available: []const u8,
};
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
            if (self.arena) |arena| return seed_peers.peer(PeerWorkspace, arena, index);
            std.debug.assert(index < active_connections_max);
            return &peers(self).peers[index];
        }

        pub fn claim_peer(self: *Workspace, options: seed_peers.Claim) bool {
            const arena = self.arena orelse return true;
            seed_peers.claim(PeerWorkspace, arena, options) catch return false;
            return true;
        }

        pub fn release_peer(self: *Workspace, options: seed_peers.Claim) void {
            if (self.arena) |arena| return seed_peers.release(PeerWorkspace, arena, options);
            lazy_memory.discard(std.mem.asBytes(self.peer(options.index)));
        }

        pub fn transport(self: *Workspace, index: usize) *utp.Workspace {
            std.debug.assert(self.phase == .peers);
            if (self.arena) |arena| return seed_peers.transport(PeerWorkspace, arena, index);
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

pub const SourceRange = struct { start_bytes: u64, length_bytes: u64 };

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
            storage_lock: ?*Io.Mutex = null,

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

        pub const Session = struct {
            io: Io,
            storage: files_module.Storage,
            torrent: Torrent,
            workspace: *Format.Workspace,
            options: seed.Options,
            service: metadata_service.Service,
            layout: wire.Layout,
            peer_id: [20]u8,
            timeout: Io.Timeout,
            downloaded_bytes: ?*const std.atomic.Value(u64) = null,
            discovery_info_hash: ?[20]u8 = null,
            key: ?u32 = null,
            available: ?[]const u8 = null,
            left_bytes: u64 = 0,
            dynamic_live: ?*const stream_module.Live = null,
            relay: ?*seed_relay.Relay = null,
            publication: ?*pex_publish.Registry = null,
            handoff: ?*seed_handoff.Stash = null,
        };

        pub const Verification = struct {
            available: ?[]const u8 = null,
            workspace: *Format.Workspace,
            live: ?*stream_module.Live,
            progress: ?*progress_module.Progress,
            storage_lock: ?*Io.Mutex = null,
        };

        pub const Prepared = struct {
            session: Session,
            busy: std.atomic.Value(bool) = .init(false),
            attached: ?*seed_server.Server = null,
            mux_initialized: bool = false,

            pub fn attach_server(self: *Prepared, server: *seed_server.Server) !void {
                try self.enter();
                defer self.busy.store(false, .release);
                if (server.closed) return error.InvalidTransportState;
                if (self.attached) |attached| {
                    if (attached != server) return error.InvalidTransportState;
                    return;
                }
                const options = self.session.options;
                if (seed.relayed_utp(options) and server.relay == null)
                    return error.ProxyExposureDenied;
                try server.validate_peer_filter(options.peer_filter);
                switch (options.transport) {
                    .tcp => if (server.transport != .tcp and server.transport != .routed_tcp)
                        return error.InvalidTransportState,
                    .utp => {
                        if (server.transport != .udp) return error.InvalidTransportState;
                        const multiplexer = &self.session.workspace.peers().multiplexer;
                        if (!self.mux_initialized) {
                            in_place.assign_defaults(@TypeOf(multiplexer.*), multiplexer);
                            self.mux_initialized = true;
                        }
                        try server.attach_utp(self.session.io, multiplexer);
                    },
                }
                server.peer_filter = options.peer_filter;
                self.attached = server;
            }

            pub fn update(self: *Prepared, update_value: Update) !void {
                try self.enter();
                defer self.busy.store(false, .release);
                const session = &self.session;
                const left_bytes = try Format.left_bytes(session.torrent, update_value.available);
                if (seed.super_seed_enabled(session.options) and left_bytes != 0)
                    return error.SuperSeedingRequiresComplete;
                const available = try availability.copy(.{
                    .piece_count = session.layout.piece_count,
                    .available = update_value.available,
                }, &session.workspace.available);
                @memset(session.workspace.available[available.len..], 0);
                session.storage = update_value.storage;
                session.peer_id = update_value.peer_id;
                session.available = available;
                session.left_bytes = left_bytes;
                session.timeout = duration_ms(session.options.timeout_ms).toDeadline(session.io);
            }

            pub fn run(self: *Prepared, server: *seed_server.Server) !void {
                try self.enter();
                defer self.busy.store(false, .release);
                if (self.attached != server or server.closed) return error.InvalidTransportState;
                try Format.serve_prepared(self.session, server);
            }

            fn enter(self: *Prepared) !void {
                if (self.busy.cmpxchgStrong(false, true, .acquire, .monotonic) != null)
                    return error.EngineBusy;
            }
        };

        pub fn serve_existing(
            io: Io,
            torrent: Torrent,
            storage: files_module.Storage,
            existing: Format.ExistingOptions,
            workspace: *Format.Workspace,
        ) !void {
            var hosted = false;
            defer if (!hosted) if (existing.handoff) |stash| stash.close_stored(io);
            const prepared = try prepare_existing(io, torrent, storage, existing, workspace);
            if (existing.options.host) |host| {
                Format.adopt(host, prepared.session, null);
                hosted = true;
                return;
            }
            try serve_bound(prepared.session);
        }

        pub fn prepare_existing(
            io: Io,
            torrent: Torrent,
            storage: files_module.Storage,
            existing: Format.ExistingOptions,
            workspace: *Format.Workspace,
        ) !Prepared {
            const options = existing.options;
            try validate_session(torrent, options);
            try Format.check_existing(torrent, existing);
            const layout = try Format.upload_layout(torrent);
            const output = &workspace.available;
            const available = try Format.existing_available(torrent, existing, output);
            @memset(workspace.available[available.len..], 0);
            try begin_startup(io, options, layout, available, workspace);
            workspace.tracker.catalog = existing.catalog;
            workspace.tracker.completion.reset();
            if (existing.completion) |value| workspace.tracker.completion.copy(value);
            const service = try startup_service(torrent, options, workspace);
            if (existing.verify_existing) {
                const storage_lock = live_storage_lock(options);
                if (existing.available == null) try validate_lengths(io, storage, storage_lock);
                try Format.verify_file(io, storage, torrent, .{
                    .workspace = workspace,
                    .live = null,
                    .progress = null,
                    .available = available,
                    .storage_lock = storage_lock,
                });
            }
            return .{ .session = .{
                .io = io,
                .storage = storage,
                .torrent = torrent,
                .workspace = workspace,
                .options = options,
                .service = service,
                .layout = layout,
                .peer_id = existing.peer_id,
                .timeout = duration_ms(options.timeout_ms).toDeadline(io),
                .publication = Format.existing_publication(existing),
                .downloaded_bytes = existing.downloaded_bytes,
                .discovery_info_hash = Format.existing_discovery_hash(existing),
                .key = existing.key,
                .available = available,
                .left_bytes = try Format.left_bytes(torrent, available),
                .dynamic_live = existing.dynamic_live,
                .handoff = existing.handoff,
            } };
        }

        fn live_storage_lock(options: seed.Options) ?*Io.Mutex {
            const live = options.live orelse return null;
            return &live.storage_mutex;
        }

        fn validate_lengths(
            io: Io,
            storage: files_module.Storage,
            storage_lock: ?*Io.Mutex,
        ) !void {
            if (storage_lock) |lock| try lock.lock(io);
            defer if (storage_lock) |lock| lock.unlock(io);
            try storage.validate_lengths(io);
        }

        fn begin_startup(
            io: Io,
            options: seed.Options,
            layout: wire.Layout,
            trusted: ?[]const u8,
            workspace: *Format.Workspace,
        ) !void {
            try workspace.super_seed_start.begin(&workspace.super_seed, .{
                .enabled = seed.super_seed_enabled(options),
                .piece_count = layout.piece_count,
                .available = trusted,
            });
            workspace.phase = .startup;
            try prepare_upload_policy(io, options, layout.piece_count, workspace);
        }

        fn startup_service(
            torrent: Torrent,
            options: seed.Options,
            workspace: *Format.Workspace,
        ) !metadata_service.Service {
            workspace.tracker.reset_records();
            lazy_memory.reset_defaults(@TypeOf(workspace.dht), &workspace.dht);
            const nodes = seed.startup_buffer(options, workspace.startup_nodes());
            const service = try Format.create_service(torrent, options, nodes);
            workspace.enter_peers(options.peer_arena);
            seed.release_startup_nodes(options, torrent.source.len);
            return service;
        }

        pub fn serve_with_workspace(
            io: Io,
            torrent: Torrent,
            options: seed.Options,
            workspace: *Format.Workspace,
        ) !void {
            var monitor: monitor_module.Monitor = .{};
            if (options.monitor == null) try monitor.set_connection_limit(
                try seed_peers.active_limit(.{
                    .peers_max = options.peers_max,
                    .arena = options.peer_arena,
                    .monitor_limit = null,
                }),
            );
            var effective = options;
            effective.monitor = options.monitor orelse &monitor;
            return serve_session(io, torrent, effective, workspace);
        }

        fn serve_session(
            io: Io,
            torrent: Torrent,
            options: seed.Options,
            workspace: *Format.Workspace,
        ) !void {
            try validate_session(torrent, options);
            const layout = try Format.upload_layout(torrent);
            const trusted = try trusted_available(torrent, options, &workspace.available);
            const available = trusted orelse
                try Format.untrusted_available(torrent, &workspace.available);
            try begin_startup(io, options, layout, trusted, workspace);
            const nodes = seed.startup_buffer(options, workspace.startup_nodes());
            workspace.tracker.completion.reset();
            workspace.tracker.catalog = if (options.announce_trackers)
                try Format.tracker_catalog(torrent, nodes)
            else
                .{};
            const service = try startup_service(torrent, options, workspace);
            if (options.live) |live| Format.publish_metadata(live, torrent);
            if (options.progress) |progress| {
                progress.metadata(torrent.length_bytes, Format.piece_count(torrent));
                progress.verifying();
            }
            const storage = try Format.open_storage(io, torrent, options, &workspace.storage);
            defer if (options.live == null) storage.close(io);
            if (options.live) |live| live.publish_storage(storage);
            try Format.verify_startup(io, storage, torrent, .{
                .workspace = workspace,
                .live = options.live,
                .progress = options.progress,
                .available = trusted,
            }, options);
            const session: Session = .{
                .io = io,
                .storage = storage,
                .torrent = torrent,
                .workspace = workspace,
                .options = options,
                .service = service,
                .layout = layout,
                .peer_id = seed.session_peer_id(io, options.peer_fingerprint),
                .timeout = duration_ms(options.timeout_ms).toDeadline(io),
                .available = available,
                .left_bytes = if (trusted) |bits| try Format.left_bytes(torrent, bits) else 0,
            };
            if (options.host) |host| return Format.adopt(host, session, options.progress);
            try serve_bound(session);
            if (options.progress) |progress| progress.completed();
        }

        pub fn validate_session(torrent: Torrent, options: seed.Options) !void {
            try seed.validate_options(options);
            if (torrent.private_torrent and options.dht_bootstrap != null)
                return error.PrivateTorrentDhtForbidden;
        }

        fn trusted_available(torrent: Torrent, options: seed.Options, output: []u8) !?[]const u8 {
            const bits = options.verified_pieces orelse return null;
            const piece_count = Format.piece_count(torrent);
            const trusted = try seed.trusted_bitfield(piece_count, bits);
            const left_bytes = try Format.left_bytes(torrent, trusted);
            if (seed.super_seed_enabled(options) and left_bytes != 0)
                return error.SuperSeedingRequiresComplete;
            const available = try availability.copy(.{
                .piece_count = piece_count,
                .available = trusted,
            }, output);
            @memset(output[available.len..], 0);
            return available;
        }

        pub fn publish_trusted(
            torrent: Torrent,
            bits: []const u8,
            verification: Verification,
        ) !void {
            var verified_bytes: u64 = 0;
            for (0..Format.piece_count(torrent)) |index| {
                if (!availability.has(bits, @intCast(index))) continue;
                const info = try Format.piece_info(torrent, @intCast(index));
                if (verification.live) |live| try live.mark_verified(@intCast(index));
                verified_bytes += info.length_bytes;
                if (verification.progress) |progress| progress.set_verified_bytes(verified_bytes);
            }
        }

        pub fn prepare_upload_policy(
            io: Io,
            options: seed.Options,
            piece_count: u32,
            workspace: *Format.Workspace,
        ) !void {
            if (options.seed_mode) try workspace.lazy.reset(piece_count);
            try workspace.verified.reset(piece_count);
            var seed_bytes: [8]u8 = undefined;
            io.random(&seed_bytes);
            try workspace.choker.reset(
                options.choking orelse .{},
                std.mem.readInt(u64, &seed_bytes, .little),
            );
            workspace.choker.settings_live = options.settings_live;
            workspace.choker.limits = if (options.live) |live| &live.limits else null;
        }

        pub fn assume_verified(torrent: Torrent, options: seed.Options) !void {
            if (options.live) |live| {
                for (0..Format.piece_count(torrent)) |index|
                    try live.mark_verified(@intCast(index));
            }
            if (options.progress) |progress| progress.set_verified_bytes(torrent.length_bytes);
        }

        pub fn bind_server(session: Session) !seed_server.Server {
            const options = session.options;
            if (options.incoming_listener) |binding| {
                if (options.transport != .tcp) return error.InvalidTransportState;
                const hashes = session_hashes(session.torrent);
                const route = try binding.owner.acquire(session.io, .{
                    .handle = binding.handle,
                    .hashes = hashes.slice(),
                });
                return .{ .peer_filter = options.peer_filter, .transport = .{ .routed_tcp = .{
                    .queue = route.queue,
                    .ticket = route.ticket,
                    .address = route.address,
                    .listener = binding.owner,
                } } };
            }
            if (options.transport == .tcp) return .{
                .peer_filter = options.peer_filter,
                .transport = .{
                    .tcp = try @import("../net/tcp_listener.zig").listen(session.io, .{
                        .address = seed.listen_address(options),
                    }),
                },
            };
            const finish_us: ?u64 = if (options.persistent)
                null
            else
                try finish_us_for(session.io, session.timeout);
            const multiplexer = &session.workspace.peers().multiplexer;
            return seed_server.bind_utp(session.io, seed.utp_bind(options, multiplexer, finish_us));
        }

        pub fn serve_bound(session: Session) !void {
            var hosted: Hosted = undefined;
            hosted.session = session;
            hosted.open() catch |err| {
                hosted.abandon();
                return err;
            };
            return hosted.close(hosted.run());
        }

        pub const Hosted = struct {
            session: Session,
            server: seed_server.Server,
            primary: AnnounceFutures,
            secondary: AnnounceFutures,
            registry: Format.HostedRegistry,
            state: seed_server.State(Session, serve_client),

            pub fn open(self: *Hosted) !void {
                const io = self.session.io;
                const options = self.session.options;
                self.server = try bind_server(self.session);
                errdefer self.server.stop(io) catch {};
                const address = try self.server.address(io);
                if (options.progress) |progress| progress.seeding();
                if (options.monitor) |monitor| monitor.publish_listening(address);
                errdefer if (options.monitor) |monitor| monitor.stop_listening();
                if (options.status) |status| {
                    try status.print("listening: {f}\n", .{address});
                    try status.flush();
                }
                try self.start_all_announces(address);
                errdefer self.stop_announces();
                const published = try Format.published(self.session, &self.registry, address);
                try seed_server.open(&self.state, published, &self.server);
            }

            fn start_all_announces(self: *Hosted, address: Io.net.IpAddress) !void {
                const session = self.session;
                const monitor = session.options.monitor orelse return error.InvalidSeedOptions;
                const targets = announce_targets(session, monitor, address);
                self.primary = try start_announces(session, targets.primary);
                errdefer self.primary.cancel(session.io);
                self.secondary = if (targets.secondary) |target|
                    try start_announces(session, target)
                else
                    .{};
                const target = targets.secondary orelse return;
                monitor.tracker.mirror.store(target.tracker_monitor, .release);
            }

            pub fn abandon(self: *const Hosted) void {
                const session = self.session;
                const monitor = session.options.monitor orelse return;
                if (session.workspace.tracker.completion.records_used == 0) return;
                const address = seed.listen_address(session.options);
                const targets = announce_targets(session, monitor, address);
                if (targets.secondary) |target| announce_task(session, target, monitor).stop();
                announce_task(session, targets.primary, monitor).stop();
            }

            fn stop_announces(self: *Hosted) void {
                const io = self.session.io;
                if (self.session.options.monitor) |monitor|
                    monitor.tracker.mirror.store(null, .release);
                self.secondary.cancel(io);
                self.primary.cancel(io);
            }

            pub fn step(self: *Hosted, entry: ?*job_pool.Entry) !seed_server.Served {
                return seed_server.step(&self.state, entry);
            }

            fn run(self: *Hosted) anyerror!void {
                const served = try self.step(null);
                std.debug.assert(served == .finished);
            }

            pub fn close(self: *Hosted, served: anyerror!void) anyerror!void {
                const io = self.session.io;
                seed_server.close(&self.state);
                self.stop_announces();
                const drained = if (served) |_| self.server.drain(io) else |_| {};
                const stopped = self.server.stop(io);
                if (self.session.options.monitor) |monitor| monitor.stop_listening();
                try served;
                try drained;
                try stopped;
            }
        };

        pub const AnnounceHashes = struct { primary: [20]u8, secondary: ?[20]u8 };

        pub fn announce_hashes(session: Session) AnnounceHashes {
            const own = Format.info_hash(session.torrent);
            const primary = session.discovery_info_hash orelse own;
            const alternate = Format.alternate_hash(session.torrent) orelse
                return .{ .primary = primary, .secondary = null };
            const secondary = if (std.mem.eql(u8, &primary, &own)) alternate else own;
            return .{ .primary = primary, .secondary = secondary };
        }

        const AnnounceTargets = struct { primary: AnnounceTarget, secondary: ?AnnounceTarget };

        fn announce_targets(
            session: Session,
            monitor: *monitor_module.Monitor,
            address: Io.net.IpAddress,
        ) AnnounceTargets {
            const hashes = announce_hashes(session);
            return .{
                .secondary = if (hashes.secondary) |hash|
                    Format.secondary_target(session, hash, address)
                else
                    null,
                .primary = .{
                    .tracker = &session.workspace.tracker,
                    .tracker_monitor = &monitor.tracker,
                    .dht = &session.workspace.dht,
                    .dht_monitor = &monitor.dht,
                    .info_hash = hashes.primary,
                    .address = address,
                },
            };
        }

        pub const AnnounceTarget = struct {
            tracker: *announcer.Workspace,
            tracker_monitor: *tracker_monitor.Monitor,
            dht: *dht_announcer.Workspace,
            dht_monitor: *dht_monitor.Monitor,
            info_hash: [20]u8,
            address: Io.net.IpAddress,
        };

        pub const AnnounceFutures = struct {
            tracker: ?announcer.Handle = null,
            dht: ?Io.Future(void) = null,

            fn cancel(self: *AnnounceFutures, io: Io) void {
                if (self.dht) |*task| task.cancel(io);
                if (self.tracker) |*task| task.cancel(io);
                self.* = .{};
            }
        };

        fn start_tracker(session: Session, target: AnnounceTarget) !?announcer.Handle {
            const options = session.options;
            if (!options.announce_trackers) return null;
            const monitor = options.monitor orelse return error.InvalidSeedOptions;
            return announce_task(session, target, monitor).start();
        }

        fn announce_task(
            session: Session,
            target: AnnounceTarget,
            monitor: *monitor_module.Monitor,
        ) announcer.Task {
            const options = session.options;
            const policy = options.tracker_policy;
            return .{
                .io = session.io,
                .workspace = target.tracker,
                .tls_root_der = options.tls_root_der,
                .monitor = target.tracker_monitor,
                .uploaded_bytes = &monitor.uploaded_bytes,
                .downloaded_bytes = session.downloaded_bytes,
                .left_bytes = session.left_bytes,
                .info_hash = target.info_hash,
                .peer_id = session.peer_id,
                .address = target.address,
                .timeout_ms = options.tracker_timeout_ms,
                .key = session.key orelse std.mem.readInt(u32, session.peer_id[0..4], .little),
                .fanout = policy.fanout,
                .dns_policy = policy.dns_policy,
                .scrape_interval_ms = policy.scrape_interval_ms,
                .announce_interval_s_min = policy.announce_interval_s_min,
                .external_address = policy.external_address,
                .network = policy.network,
                .ip_filter = seed.tracker_filter(options),
                .private = session.torrent.private_torrent,
                .jobs = policy.jobs,
            };
        }

        fn start_dht(session: Session, target: AnnounceTarget) !?Io.Future(void) {
            const bootstrap = session.options.dht_bootstrap orelse return null;
            var node_id: [20]u8 = undefined;
            session.io.random(&node_id);
            return try (dht_announcer.Task{
                .io = session.io,
                .workspace = target.dht,
                .monitor = target.dht_monitor,
                .info_hash = target.info_hash,
                .node_id = node_id,
                .bootstrap = bootstrap,
                .address = target.address,
                .timeout_ms = session.options.dht_timeout_ms,
            }).start();
        }

        fn start_announces(session: Session, target: AnnounceTarget) !AnnounceFutures {
            var futures: AnnounceFutures = .{ .tracker = try start_tracker(session, target) };
            errdefer futures.cancel(session.io);
            futures.dht = try start_dht(session, target);
            return futures;
        }

        pub const SessionHashes = struct {
            hashes: [2][20]u8,
            length: usize,

            pub fn slice(self: *const SessionHashes) []const [20]u8 {
                return self.hashes[0..self.length];
            }
        };

        pub fn session_hashes(torrent: Torrent) SessionHashes {
            var result: SessionHashes = .{ .hashes = undefined, .length = 1 };
            result.hashes[0] = Format.info_hash(torrent);
            if (Format.alternate_hash(torrent)) |alternate| {
                result.hashes[1] = alternate;
                result.length = 2;
            }
            return result;
        }

        pub fn serve_scope(err: anyerror) failure_scope.Scope {
            return failure_scope.scope(Format.ServeFatal, err);
        }

        pub fn serve_client(
            session: Session,
            connection: seed_server.Connection,
            index: u8,
            timeout: Io.Timeout,
        ) !void {
            const monitor = session.options.monitor;
            const claim: seed_peers.Claim = .{
                .index = index,
                .utp = seed.utp_required(session.options, connection),
            };
            const claimed = seed.incoming_admitted(session.options, connection) and
                session.workspace.claim_peer(claim);
            defer if (claimed) session.workspace.release_peer(claim);
            const report = session.options.peer_failed;
            const address = if (report != null) connection.remote_address(session.io) else null;
            const result = if (claimed)
                serve_claimed(session, connection, index, timeout)
            else
                connection.close(session.io);
            if (monitor) |value| value.disconnected();
            result catch |err| {
                if (!isolates_peers(session) or serve_scope(err) == .transfer) return err;
                if (monitor) |value| try value.peer_failed(session.io);
                if (report) |peer_failed| peer_failed(address, err);
            };
        }

        fn isolates_peers(session: Session) bool {
            if (session.options.persistent) return true;
            if (session.options.connections_limit == 1) return false;
            const remaining = session.timeout.toDurationFromNow(session.io) orelse return true;
            return remaining.raw.nanoseconds > 0;
        }

        fn serve_claimed(
            session: Session,
            connection: seed_server.Connection,
            index: u8,
            timeout: Io.Timeout,
        ) !void {
            return switch (connection) {
                .tcp => |connection_value| serve_tcp(session, .{
                    .stream = connection_value.stream,
                    .filter_lease = connection_value.filter_lease,
                    .origin_after_prefix = seed.relay_candidate(
                        session.options,
                        connection_value.stream,
                    ),
                }, index, timeout),
                .routed_tcp => |accepted| serve_tcp(session, .{
                    .stream = accepted.stream,
                    .prefix = accepted.prefix,
                    .filter_lease = accepted.filter_lease,
                    .slot = accepted.encryption,
                    .origin = accepted.remote_override,
                }, index, timeout),
                .utp => |handle| serve_utp(session, handle, index, timeout),
                .outgoing => |address| serve_outgoing(session, address, index, timeout),
                .handoff => |handed| serve_handoff(session, handed, index, timeout),
            };
        }

        fn serve_outgoing(
            session: Session,
            address: Io.net.IpAddress,
            index: u8,
            timeout: Io.Timeout,
        ) !void {
            try seed.refuse_banned(session.options, address, null);
            var source = try peer_source(session, index, timeout);
            source.outgoing_address = address;
            try serve_outgoing_once(session, source, index, timeout);
            if (!super_seed_mode_changed(source)) return;
            const inbox = seed.outgoing_inbox(session.options) orelse return;
            try inbox.push(session.io, address);
        }

        fn outgoing_encryption(
            session: Session,
            duplex: *mse.duplex.Duplex,
        ) ?tcp_peer.Encryption {
            return tcp_peer.encryption_for(
                session.options.encryption,
                Format.info_hash(session.torrent),
                duplex,
                null,
            );
        }

        fn serve_outgoing_once(
            session: Session,
            source: Source,
            index: u8,
            timeout: Io.Timeout,
        ) !void {
            const address = source.outgoing_address orelse return error.InvalidSeedOptions;
            const duplex = &session.workspace.peer(index).encryption;
            if (!seed.outgoing_utp(session.options)) {
                var connection = try seed.open_outgoing(session.io, session.options, .{
                    .address = address,
                    .timeout = timeout,
                    .peer_filter = session.options.peer_filter,
                    .encryption = outgoing_encryption(session, duplex),
                    .proxy = session.options.proxy,
                });
                defer connection.close(session.io);
                const network: tcp.Network = .{
                    .io = session.io,
                    .stream = connection.stream,
                    .timeout = timeout,
                };
                return serve_connection(.{
                    .network = network,
                    .ip_filter_lease = connection.filter_lease,
                    .frame = &session.workspace.peer(index).frame,
                    .layout = session.layout,
                    .encryption = connection.channel_encryption(),
                }, source, session.service);
            }
            var transport = try connect_outgoing_utp(session, address, index, timeout);
            defer transport.deinit();
            errdefer abort_best_effort(&transport);
            defer duplex.clear();
            const outcome = try tcp_peer.secure_utp(session.io, &transport, .{
                .encryption = outgoing_encryption(session, duplex),
                .address = address,
                .timeout = bounded_peer_timeout(session, timeout),
            });
            if (outcome == .retry_plaintext) {
                transport.deinit();
                transport = try connect_outgoing_utp(session, address, index, timeout);
            }
            try serve_connection(.{
                .utp = &transport,
                .utp_timeout = timeout,
                .frame = &session.workspace.peer(index).frame,
                .layout = session.layout,
                .encryption = if (outcome == .encrypted) outcome.encrypted else null,
            }, source, session.service);
            try transport.finish();
        }

        fn connect_outgoing_utp(
            session: Session,
            address: Io.net.IpAddress,
            index: u8,
            timeout: Io.Timeout,
        ) !utp.Stream {
            return seed_server.connect_utp(session.io, address, .{
                .timeout = timeout,
                .timeout_ms = session.options.peer_timeout_ms,
                .persistent = session.options.persistent,
                .relay = if (seed.relayed_utp(session.options))
                    &session.workspace.peers().multiplexer
                else
                    null,
            }, session.workspace.transport(index));
        }

        fn bounded_peer_timeout(session: Session, timeout: Io.Timeout) Io.Timeout {
            return if (timeout == .none) duration_ms(session.options.peer_timeout_ms) else timeout;
        }

        pub fn peer_source(session: Session, index: u8, timeout: Io.Timeout) !Source {
            const options = session.options;
            const live = options.live orelse session.dynamic_live;
            const mode = if (live) |value| &value.super_seed_mode else null;
            const revision = if (mode) |value| value.current() else 0;
            const requested = if (revision == 0) options.super_seeding else revision & 1 != 0;
            const complete = if (session.dynamic_live) |value| value.verified_complete() else true;
            const workspace = session.workspace;
            return .{
                .super_seed_mode = mode,
                .mode_revision = revision,
                .super_seed = if (requested and complete and session.layout.piece_count > 1)
                    try workspace.super_seed_start.controller(session.io, &workspace.super_seed)
                else
                    null,
                .super_seed_index = index,
                .rate_scope = if (live) |value| value.rate_scope else null,
                .io = session.io,
                .storage = session.storage,
                .torrent = session.torrent,
                .workspace = workspace.peer(index),
                .available = session.available,
                .dynamic_live = session.dynamic_live,
                .peer_id = session.peer_id,
                .deadline = if (options.persistent)
                    null
                else
                    timeout.toTimestamp(session.io) orelse return error.InvalidTimeout,
                .operation_timeout_ms = options.peer_timeout_ms,
                .monitor = options.monitor,
                .lazy = if (options.seed_mode) &workspace.lazy else null,
                .verified = &workspace.verified,
                .choker = if (options.choking != null) &workspace.choker else null,
                .upload_requests_max = options.upload_requests_max,
                .class_limiter = options.class_limiter,
                .hooks = seed.options_hooks(options),
                .relay = session.relay,
                .publication = session.publication,
                .publication_index = index,
                .storage_lock = live_storage_lock(options),
            };
        }

        pub fn with_origin(source: Source, origin: ?relay_origins.Origin) Source {
            var result = source;
            result.origin = origin;
            return result;
        }

        const TcpInput = struct {
            stream: Io.net.Stream,
            prefix: ?[handshake.prefix_bytes_len]u8 = null,
            filter_lease: ?ip_filter.TcpLease = null,
            slot: ?*mse.duplex.Slot = null,
            origin: ?relay_origins.Origin = null,
            origin_after_prefix: bool = false,
        };

        fn serve_tcp(session: Session, input: TcpInput, index: u8, timeout: Io.Timeout) !void {
            defer input.stream.close(session.io);
            defer if (input.filter_lease) |lease| lease.release();
            defer if (input.slot) |slot| slot.release();
            try seed.refuse_banned(session.options, input.stream.socket.address, input.origin);
            const duplex = &session.workspace.peer(index).encryption;
            defer if (input.slot == null) duplex.clear();
            var prefix = input.prefix;
            var encryption: ?*mse.duplex.Duplex = if (input.slot) |slot| &slot.duplex else null;
            const detect = input.origin_after_prefix or
                session.options.encryption.in_policy != .disabled;
            if (prefix == null and detect) {
                const hashes = session_hashes(session.torrent);
                const incoming = try tcp_peer.accept_incoming(session.io, input.stream, .{
                    .settings = session.options.encryption,
                    .info_hashes = hashes.slice(),
                    .state = duplex,
                    .timeout = bounded_peer_timeout(session, timeout),
                });
                prefix = incoming.prefix;
                encryption = incoming.encryption;
            }
            var origin = input.origin;
            if (input.origin_after_prefix) {
                origin = seed.listener_origin(session.io, session.options, input.stream);
                try seed.refuse_banned(session.options, input.stream.socket.address, origin);
            }
            const source = try peer_source(session, index, timeout);
            try serve_connection(.{
                .ip_filter_lease = input.filter_lease,
                .network = .{ .io = session.io, .stream = input.stream, .timeout = timeout },
                .handshake_prefix = prefix,
                .frame = &session.workspace.peer(index).frame,
                .layout = session.layout,
                .encryption = encryption,
            }, with_origin(source, origin), session.service);
        }

        fn serve_utp(session: Session, handle: mux.Handle, index: u8, timeout: Io.Timeout) !void {
            var transport = try utp.Stream.from_multiplexer(session.io, handle, .{
                .close_on_eof = true,
                .timeout_ms = session.options.peer_timeout_ms,
                .finish_us = if (session.options.persistent)
                    null
                else
                    try finish_us_for(session.io, timeout),
            }, session.workspace.transport(index));
            defer transport.deinit();
            errdefer abort_best_effort(&transport);
            try seed.refuse_banned(session.options, transport.address, null);
            const duplex = &session.workspace.peer(index).encryption;
            defer duplex.clear();
            var prefix: ?[handshake.prefix_bytes_len]u8 = null;
            var encryption: ?*mse.duplex.Duplex = null;
            if (session.options.encryption.in_policy != .disabled) {
                const hashes = session_hashes(session.torrent);
                const incoming = try tcp_peer.accept_incoming_utp(session.io, &transport, .{
                    .settings = session.options.encryption,
                    .info_hashes = hashes.slice(),
                    .state = duplex,
                    .timeout = bounded_peer_timeout(session, timeout),
                });
                prefix = incoming.prefix;
                encryption = incoming.encryption;
            }
            try serve_connection(.{
                .utp = &transport,
                .utp_timeout = timeout,
                .handshake_prefix = prefix,
                .frame = &session.workspace.peer(index).frame,
                .layout = session.layout,
                .encryption = encryption,
            }, try peer_source(session, index, timeout), session.service);
            try transport.finish();
        }

        fn serve_handoff(
            session: Session,
            handed: *seed_handoff.Peer,
            index: u8,
            timeout: Io.Timeout,
        ) !void {
            defer handed.close(session.io);
            var source = with_origin(try peer_source(session, index, timeout), handed.origin());
            if (handed.outgoing) source.outgoing_address = handed.address;
            source.carried_uploads = &handed.uploads;
            track_adopt(source, handed);
            const channel = handed.channel(session.io, .{
                .frame = &source.workspace.frame,
                .layout = session.layout,
                .timeout = timeout,
                .timeout_ms = session.options.peer_timeout_ms,
            });
            serve_handed(channel, source, handed, session.service) catch |err| {
                track_disconnect(source, err);
                return err;
            };
            track_disconnect(source, null);
        }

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
                if (source.monitor) |monitor| monitor.damage_served.store(true, .release);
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
            if (source.storage_lock) |lock| try lock.lock(source.io);
            defer if (source.storage_lock) |lock| lock.unlock(source.io);
            const verified = source.verified orelse
                return read_checked_block(source, info, request);
            const watched: WatchedFiles = .{
                .io = source.io,
                .storage = source.storage,
                .torrent = source.torrent,
                .verified = verified,
            };
            const piece = Format.piece_range(source.torrent, info);
            const revision = verified.revision.load(.acquire);
            if (verified.has(info.index)) {
                const block = try Format.read_trusted_block(source, info, request);
                if (watched.settled(block_range(piece, request)) == revision) return block;
            }
            const settled = watched.settled(piece);
            const reads_files = !Format.stage_holds(source, info);
            const block = try read_checked_block(source, info, request);
            if (settled) |value| if (reads_files) verified.mark(source.io, info.index, value);
            return block;
        }

        fn read_checked_block(source: Source, info: Piece, request: wire.Request) ![]const u8 {
            if (Format.staged(source.torrent, info))
                return Format.read_staged_block(source, info, request);
            return Format.read_piece_block(source, info, request);
        }

        fn block_range(piece: SourceRange, request: wire.Request) SourceRange {
            const begin_bytes = @min(request.begin_bytes, piece.length_bytes);
            return .{
                .start_bytes = piece.start_bytes + begin_bytes,
                .length_bytes = @min(request.length_bytes, piece.length_bytes - begin_bytes),
            };
        }

        pub const WatchedFiles = struct {
            io: Io,
            storage: files_module.Storage,
            torrent: Torrent,
            verified: *seed_mode.Verified,

            pub fn settled(self: WatchedFiles, range: SourceRange) ?u32 {
                const protection = self.io.swapCancelProtection(.blocked);
                defer _ = self.io.swapCancelProtection(protection);
                var revision = self.verified.revision.load(.acquire);
                const asked: file_look.Now = .read(self.io);
                const quiet = switch (self.storage) {
                    .single => |file| self.observe(&revision, &self.verified.single, .{
                        .stat = file.stat(self.io) catch return null,
                        .asked = asked,
                        .file = .{ .start_bytes = 0, .length_bytes = std.math.maxInt(u64) },
                    }),
                    .multi => |workspace| self.entries_settled(&revision, workspace, range),
                };
                return if (quiet) revision else null;
            }

            fn entries_settled(
                self: WatchedFiles,
                revision: *u32,
                workspace: *files_module.Workspace,
                range: SourceRange,
            ) bool {
                const entries = workspace.active_entries();
                const end_bytes = range.start_bytes +| range.length_bytes;
                var quiet = true;
                const first = files_module.first_entry_at(entries, range.start_bytes);
                for (entries[first..], first..) |*entry, index| {
                    if (entry.offset_bytes >= end_bytes) break;
                    if (entry.virtual or entry.length_bytes == 0) continue;
                    const asked: file_look.Now = .read(self.io);
                    const stat = files_module.entry_stat(self.io, workspace, index) catch {
                        quiet = false;
                        continue;
                    };
                    const entry_quiet = self.observe(revision, &entry.look, .{
                        .stat = stat,
                        .asked = asked,
                        .file = .{
                            .start_bytes = entry.offset_bytes,
                            .length_bytes = entry.length_bytes,
                        },
                    });
                    if (!entry_quiet) quiet = false;
                }
                return quiet;
            }

            fn observe(
                self: WatchedFiles,
                revision: *u32,
                look: *file_look.Look,
                seen: struct { stat: Io.File.Stat, asked: file_look.Now, file: SourceRange },
            ) bool {
                self.verified.mutex.lockUncancelable(self.io);
                defer self.verified.mutex.unlock(self.io);
                const outcome = look.observe(seen.stat, seen.asked.answered(self.io));
                if (outcome.invalidates) {
                    const current = self.verified.revision.load(.acquire) == revision.*;
                    self.verified.forget(Format.pieces_within(self.torrent, seen.file));
                    if (current) revision.* = self.verified.revision.load(.acquire);
                }
                return outcome.settled;
            }
        };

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
