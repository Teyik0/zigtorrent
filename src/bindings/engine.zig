const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const errors = @import("errors.zig");
const trust_abi = @import("trust.zig");
const trust_store = @import("../session/trust_store.zig");
const engine_module = @import("../session/engine.zig");
const metadata_abi = @import("metadata.zig");
const metadata_v2_abi = @import("metadata_v2.zig");
const metainfo_v2 = @import("../torrent/metainfo_v2.zig");
const listener_abi = @import("dht_listener.zig");
const file_policy_abi = @import("file_policy.zig");
const availability_abi = @import("availability.zig");
const torrent_export = @import("torrent_export.zig");
const reservations = @import("../session/stream_reservations.zig");
const fences = @import("../session/stream_fences.zig");
const transfer_rates = @import("../session/transfer_rates.zig");
const torrent_limits = @import("../session/torrent_limits.zig");
const creation_abi = @import("creation.zig");
const creation = @import("../session/creation.zig");
const file_path_abi = @import("file_paths.zig");
const file_paths = @import("../storage/file_paths.zig");
const lsd_abi = @import("lsd.zig");
const tcp_listener_abi = @import("tcp_listener.zig");
const webseed_abi = @import("webseeds.zig");
const natpmp_abi = @import("natpmp.zig");
const port_mapping_abi = @import("port_mapping.zig");
const controls_abi = @import("session_controls.zig");
const settings_abi = @import("network_settings.zig");
const rtc_abi = @import("rtc.zig");
const filter_rules = @import("../net/ip_filter_rules.zig");
const feeds_abi = @import("feeds.zig");
const feed_subscriptions = @import("feed_subscriptions.zig");
const alerts_abi = @import("alerts.zig");
const storage_abi = @import("storage_ops.zig");
const trackers_abi = @import("trackers.zig");
const create_files = @import("../torrent/create_files.zig");
const torrent_staging = @import("torrent_staging.zig");
const piece_abi = @import("piece_api.zig");

const request_header_bytes = 40;
const result_header_bytes = 200;
const legacy_request_bytes_max = @max(
    torrent_export.request_bytes_max,
    72 + engine_module.tls_root_bytes_max + engine_module.torrent_bytes_max +
        engine_module.path_bytes_max + 3 * engine_module.listen_address_bytes_max +
        engine_module.v2_selection_words_max * 8,
);
const base_request_bytes_max = legacy_request_bytes_max + file_path_abi.extension_bytes_max +
    webseed_abi.extension_bytes_max;
const extension_overhead_bytes = controls_abi.header_bytes + controls_abi.extension_block_bytes +
    128 + engine_module.resume_bytes_max + controls_abi.file_priorities_max;
pub const request_bytes_max = @max(
    base_request_bytes_max + extension_overhead_bytes,
    controls_abi.request_bytes_max,
);
const lease_reserved = std.math.maxInt(u32);

fn lease_next(generation: u32) u32 {
    return if (generation >= lease_reserved - 1) 1 else generation + 1;
}
const peer_records_max = engine_module.peer_stats.peers_capacity_max;
pub const output_bytes_max = 24 + metadata_abi.source_bytes_max +
    @max(metadata_abi.output_bytes_max, metadata_v2_abi.output_bytes_max);

comptime {
    if (legacy_request_bytes_max > file_path_abi.inner_bytes_max)
        @compileError("MappedInnerCapacityTooSmall");
    if (torrent_export.header_bytes + @import("../session/torrent_envelope.zig")
        .inline_bytes_max > output_bytes_max) @compileError("TorrentExportExceedsOutputCapacity");
    if (file_policy_abi.header_bytes + 2 * @import("../session/file_policy.zig")
        .files_capacity_max > output_bytes_max)
        @compileError("FilePolicyExceedsEngineOutputCapacity");
    if (availability_abi.output_bytes_max > output_bytes_max)
        @compileError("AvailabilityExceedsEngineOutputCapacity");
    if (creation_abi.output_bytes_max > output_bytes_max)
        @compileError("CreationExceedsEngineOutputCapacity");
    if (creation_abi.request_bytes_max > request_bytes_max)
        @compileError("CreationExceedsEngineRequestCapacity");
    if (listener_abi.operation_request_bytes_max > request_bytes_max or
        listener_abi.operation_output_bytes_max > output_bytes_max)
        @compileError("DhtOperationExceedsEngineCapacity");
    if (natpmp_abi.request_bytes_max > request_bytes_max or
        natpmp_abi.output_bytes_max > output_bytes_max)
        @compileError("NatPmpExceedsEngineCapacity");
    if (port_mapping_abi.request_bytes_max > request_bytes_max or
        port_mapping_abi.output_bytes_max > output_bytes_max)
        @compileError("PortMappingExceedsEngineCapacity");
    if (controls_abi.resume_header_bytes + engine_module.resume_bytes_max > output_bytes_max)
        @compileError("ResumeDataExceedsEngineOutputCapacity");
    if (24 + metadata_v2_abi.source_bytes_max + metadata_v2_abi.output_bytes_max > output_bytes_max)
        @compileError("V2MetadataExceedsEngineOutputCapacity");
    if (settings_abi.request_bytes_max > base_request_bytes_max or
        settings_abi.output_bytes_max > output_bytes_max)
        @compileError("SessionSettingsExceedEngineCapacity");
    if (feeds_abi.request_bytes_max > base_request_bytes_max)
        @compileError("FeedRequestExceedsEngineCapacity");
    if (rtc_abi.request_bytes_max > base_request_bytes_max or
        rtc_abi.snapshot_bytes > output_bytes_max)
        @compileError("RtcRequestExceedsEngineCapacity");
    if (trust_abi.output_bytes_max > output_bytes_max) @compileError("TrustExceedsOutputCapacity");
    if (alerts_abi.output_bytes_max > output_bytes_max)
        @compileError("AlertOutputExceedsEngineCapacity");
    if (piece_abi.output_bytes_max > output_bytes_max or
        piece_abi.request_bytes_max > base_request_bytes_max)
        @compileError("PieceApiExceedsEngineCapacity");
    if (trackers_abi.output_bytes_max > output_bytes_max or
        trackers_abi.request_bytes_max > base_request_bytes_max)
        @compileError("TrackerListingExceedsEngineCapacity");
}

const Request = struct {
    dht_operation: ?listener_abi.OperationCommand = null,
    feed_request: ?feeds_abi.Command = null,
    natpmp_request: ?natpmp_abi.Request = null,
    port_mapping_request: ?port_mapping_abi.Request = null,
    control_request: ?controls_abi.Request = null,
    settings_request: ?settings_abi.Request = null,
    rtc_request: ?rtc_abi.Request = null,
    alerts_request: ?alerts_abi.Request = null,
    tracker_request: ?trackers_abi.Request = null,
    piece_request: ?piece_abi.Request = null,
    webseed_request: ?webseed_abi.Request = null,
    tcp_listener_request: ?tcp_listener_abi.Request = null,
    lsd_request: ?lsd_abi.Request = null,
    super_seeding: ?bool = null,
    mapping_request: ?file_path_abi.Request = null,
    init_options: engine_module.InitOptions = .{},
    storage_request: ?storage_abi.Request = null,
    trust_source: []const u8 = &.{},
    trust_bundled: bool = false,
    rate_limits: ?transfer_rates.Limits = null,
    torrent_limits: ?torrent_limits.Values = null,
    creation_request: ?creation_abi.Request = null,
    creation_jobs: u32 = creation.jobs_default,
    operation: u32,
    handle: u32,
    session: u32,
    options: engine_module.Start,
    range: engine_module.FileRange = .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 0 },
    seed_options: ?engine_module.StartSeed = null,
    v2_options: ?engine_module.StartV2 = null,
    v2_selection_words: []const u8 = &.{},
    listener_options: ?engine_module.DhtListen = null,
    policy_request: ?file_policy_abi.Request = null,
    reservation_options: ?engine_module.ReserveRange = null,
    reserved_read: ?engine_module.ReservedRead = null,
    peer_address: ?std.Io.net.IpAddress = null,
    token: u64 = 0,
    staging: ?torrent_staging.Command = null,
    staged_torrent: bool = false,
};

const operation_pause: u32 = 3;
const operation_remove: u32 = 5;

const CallWait = enum { blocking, immediate };

const State = struct {
    ip_rules_input: [filter_rules.rules_max]filter_rules.Rule = undefined,
    port_rules_input: [filter_rules.port_rules_max]filter_rules.PortRule = undefined,
    webseed_input: [32]engine_module.WebseedSource = undefined,
    mapping_input: file_paths.Mapping = .{},
    v2_selection_input: [engine_module.v2_selection_words_max]u64 = undefined,
    mapping_entries: [file_paths.entries_max]file_paths.Entry = undefined,
    staging: torrent_staging.Region = .{},
    owner: std.atomic.Value(u32) = .init(0),
    generation: u32 = 0,
    session: u32 = 0,
    engine: engine_module.Engine = .{},
    creation_jobs: creation.Pool = .{},
    status: u32 = 1,
    error_name: []const u8 = "",
    output: [output_bytes_max]u8 = undefined,
    output_length: usize = 0,
    alert_records: [engine_module.alerts.pop_max]engine_module.alerts.Alert = undefined,
    peer_records: [peer_records_max]engine_module.peer_stats.Info = undefined,
    tracker_entries: [engine_module.tracker_list_max]engine_module.TrackerEntry = undefined,
    tracker_edits: [engine_module.tracker_status.records_max]engine_module.TrackerEdit = undefined,
    similar_entries: [engine_module.transfers_capacity_max]engine_module.SimilarTorrent = undefined,
    piece_scratch: piece_abi.Scratch = .{},

    fn prepare(self: *State) void {
        in_place.assign_defaults(State, self);
    }

    fn begin(self: *State, source: ?[*]const u8, length: usize) u32 {
        return self.begin_waiting(source, length, .blocking);
    }

    fn begin_waiting(self: *State, source: ?[*]const u8, length: usize, wait: CallWait) u32 {
        if (self.owner.cmpxchgStrong(0, lease_reserved, .acquire, .monotonic) != null) return 0;
        switch (wait) {
            .blocking => {
                self.wait_farewell_room(source, length);
                self.engine.lock_calls();
            },
            .immediate => if (!self.engine.try_lock_calls()) {
                self.owner.store(0, .release);
                return 0;
            },
        }
        defer self.engine.unlock_calls();
        self.generation = lease_next(self.generation);
        self.status = 1;
        self.error_name = "";
        self.output_length = 0;
        self.execute(source, length) catch |err| {
            self.error_name = @errorName(err);
            self.owner.store(self.generation, .release);
            return self.generation;
        };
        self.status = 0;
        self.owner.store(self.generation, .release);
        return self.generation;
    }

    fn wait_farewell_room(self: *State, source: ?[*]const u8, length: usize) void {
        const bytes = source orelse return;
        if (length < request_header_bytes) return;
        const operation = std.mem.readInt(u32, bytes[4..8], .little);
        if (operation != operation_pause and operation != operation_remove) return;
        self.engine.farewells.wait_room(std.Io.Threaded.global_single_threaded.io());
    }

    fn execute(self: *State, source: ?[*]const u8, length: usize) !void {
        if (length > request_bytes_max) return error.InputTooLarge;
        if (source == null or length < request_header_bytes) return error.InvalidEngineRequest;
        var request = try decode_request(source.?[0..length]);
        if (request.operation == 0) {
            if (request.session != 0) return error.InvalidEngineSession;
            if (self.engine.initialized) return error.EngineAlreadyOpen;
            if (self.session == std.math.maxInt(u32)) return error.GenerationExhausted;
            try self.engine.init_with_options(request.init_options);
            errdefer self.engine.deinit();
            try self.attach_creation(request.init_options, request.creation_jobs);
            errdefer self.release_creation();
            self.staging = try torrent_staging.Region.init(
                std.heap.page_allocator,
                self.engine.torrent_bytes_capacity(),
            );
            errdefer self.staging.deinit(std.heap.page_allocator);
            try self.engine.start_ticker(engine_module.tick_interval_ms_default);
            self.session += 1;
            self.encode(null);
            return;
        }
        if (!self.engine.initialized) return error.EngineClosed;
        if (request.session == 0 or request.session != self.session) {
            return error.InvalidEngineSession;
        }
        try self.prepare_file_paths(&request);
        try self.prepare_webseeds(&request);
        self.prepare_v2_selection(&request);
        if (request.staging != null) return self.execute_staging(request);
        if (request.staged_torrent) request.options.torrent = try self.staging.staged();
        if (try self.execute_service(request)) return;
        if (request.operation == 43 or request.operation == 44)
            return self.execute_super_seed(request);
        if (try self.execute_limits(request)) return;
        if (request.operation >= 18 and request.operation <= 20)
            return self.execute_listener(request);
        if (request.operation == 21 or request.operation == 22)
            return self.execute_file_policy(request);
        if (request.operation >= 23 and request.operation <= 28)
            return self.execute_reservation(request);
        if (request.operation == 29) return self.encode_availability(request.handle);
        if (request.operation == 30) return self.encode_torrent(request.handle);
        if (request.operation == 7) return self.encode_metadata(request.handle);
        if (request.operation == 9) return self.encode_read(request);
        if (request.operation == 8) {
            try self.engine.prioritize(request.handle, request.range);
            self.encode(try self.engine.snapshot(request.handle));
            return;
        }
        const snapshot: ?engine_module.Snapshot = switch (request.operation) {
            1, 31 => try self.engine.snapshot(try self.engine.start(request.options)),
            15 => try self.engine.snapshot(try self.engine.start_v2(
                request.v2_options orelse return error.InvalidEngineRequest,
            )),
            2 => try self.engine.snapshot(request.handle),
            3 => try self.engine.request_pause(request.handle),
            4 => try self.engine.request_resume(request.handle),
            32 => try self.engine.admit_storage(request.handle),
            33 => try self.engine.reannounce(request.handle),
            34 => try self.engine.connect_peer(
                request.handle,
                request.peer_address orelse return error.InvalidEngineRequest,
            ),
            10 => try self.engine.snapshot(try self.engine.start_seed(
                request.seed_options orelse return error.InvalidEngineRequest,
            )),
            5 => result: {
                try self.engine.remove(request.handle);
                break :result null;
            },
            6 => result: {
                self.release_session_resources();
                try self.engine.close();
                break :result null;
            },
            else => return error.InvalidEngineOperation,
        };
        self.encode(snapshot);
    }

    fn attach_creation(self: *State, options: engine_module.InitOptions, jobs: u32) !void {
        const memory: ?create_files.MemoryOptions =
            if (options.files_capacity <= create_files.files_inline_max) null else .{
                .files_capacity = options.files_capacity,
                .file_pool_size = options.file_pool_size,
            };
        self.creation_jobs = try creation.Pool.init(std.heap.page_allocator, .{
            .jobs = jobs,
            .memory = memory,
        });
    }

    fn release_creation(self: *State) void {
        self.creation_jobs.deinit(std.heap.page_allocator, self.engine.runtime.io());
    }

    fn release_session_resources(self: *State) void {
        self.release_creation();
        self.staging.deinit(std.heap.page_allocator);
        feed_subscriptions.release_session(self.session);
    }

    fn execute_storage(self: *State, command: storage_abi.Request) !void {
        const engine = &self.engine;
        const handle = command.handle;
        const bytes = switch (command.command) {
            .move_storage => |move| storage_abi.encode_move(
                &self.output,
                self.session,
                handle,
                try engine.move_storage(handle, move.path, move.flags),
            ),
            .rename_file => |rename| result: {
                try engine.rename_file(handle, rename.index, rename.name);
                break :result storage_abi.encode_move(&self.output, self.session, handle, .{});
            },
            .add_web_seed => |seed| result: {
                const added = try engine.add_web_seed(handle, .{
                    .url = seed.url,
                    .kind = seed.kind,
                    .address = seed.address,
                });
                break :result storage_abi.encode_listing(&self.output, self.session, .{
                    .handle = handle,
                    .added = added,
                    .snapshot = try engine.web_seeds(handle),
                });
            },
            .remove_web_seed => |seed| result: {
                try engine.remove_web_seed(handle, seed.url, seed.kind);
                break :result self.encode_web_seeds(handle);
            },
            .web_seeds => self.encode_web_seeds(handle),
        };
        self.output_length = (try bytes).len;
    }

    fn encode_web_seeds(self: *State, handle: u32) ![]const u8 {
        return storage_abi.encode_listing(&self.output, self.session, .{
            .handle = handle,
            .snapshot = try self.engine.web_seeds(handle),
        });
    }

    fn execute_service(self: *State, request: Request) !bool {
        const operation = request.operation;
        if (operation >= storage_abi.operation_first and operation <= storage_abi.operation_last) {
            try self.execute_storage(request.storage_request orelse
                return error.InvalidEngineRequest);
        } else if (operation >= 52 and operation <= 54) {
            try self.execute_natpmp(request);
        } else if (operation >= 58 and operation <= 60) {
            try self.execute_port_mapping(request);
        } else if (operation >= controls_abi.operation_first and
            operation <= controls_abi.operation_last)
        {
            try self.execute_control(request);
        } else if (operation >= settings_abi.operation_first and
            operation <= settings_abi.operation_last)
        {
            try self.execute_settings(request);
        } else if (operation >= listener_abi.operation_start and
            operation <= listener_abi.operation_release)
        {
            try self.execute_dht_operation(request);
        } else if (operation >= rtc_abi.operation_first and
            operation <= rtc_abi.operation_last)
        {
            const command = request.rtc_request orelse return error.InvalidEngineRequest;
            const status = if (operation == rtc_abi.operation_configure)
                try self.engine.set_rtc_trackers(command.config())
            else
                try self.engine.rtc_snapshot();
            self.output_length = rtc_abi.encode(&self.output, self.session, status).len;
        } else if (operation >= feeds_abi.operation_first and
            operation <= feeds_abi.operation_last)
        {
            const command = request.feed_request orelse return error.InvalidEngineRequest;
            self.output_length = (try feeds_abi.execute(command, &self.output)).len;
        } else if (alerts_abi.is_operation(operation)) {
            try self.execute_alerts(request.alerts_request orelse
                return error.InvalidEngineRequest);
        } else if (operation >= trackers_abi.operation_first and
            operation <= trackers_abi.operation_last)
        {
            try self.execute_trackers(request.tracker_request orelse
                return error.InvalidEngineRequest);
        } else if (operation >= piece_abi.operation_first and
            operation <= piece_abi.operation_last)
        {
            const command = request.piece_request orelse return error.InvalidEngineRequest;
            const bytes = try piece_abi.execute(
                &self.engine,
                command,
                &self.piece_scratch,
                &self.output,
            );
            self.output_length = bytes.len;
        } else if (operation >= 38 and operation <= 40) {
            try self.execute_creation(request);
        } else if (operation == 37) {
            try self.execute_trust(request);
        } else if (operation >= 45 and operation <= 47) {
            try self.execute_lsd(request);
        } else if (operation >= 48 and operation <= 50) {
            try self.execute_tcp_listener(request);
        } else return false;
        return true;
    }

    fn execute_alerts(self: *State, command: alerts_abi.Request) !void {
        const engine = &self.engine;
        const bytes = switch (command.command) {
            .pop_alerts => |count| alerts_abi.encode_alerts(
                &self.output,
                self.session,
                try engine.pop_alerts(self.alert_records[0..count]),
                .{ .engine = engine },
            ),
            .peer_info => alerts_abi.encode_peers(
                &self.output,
                self.session,
                command.handle,
                try engine.peer_info(command.handle, &self.peer_records),
            ),
            .torrent_status => alerts_abi.encode_status(
                &self.output,
                self.session,
                try engine.torrent_status(command.handle),
            ),
            .session_stats => alerts_abi.encode_stats(
                &self.output,
                self.session,
                try engine.session_stats(),
            ),
            .queue => |queue| alerts_abi.encode_queue(
                &self.output,
                self.session,
                try engine.queue_control(command.handle, queue),
            ),
            .post_alerts => |kind| alerts_abi.encode_post(
                &self.output,
                self.session,
                kind,
                try post_alerts(engine, kind),
            ),
        };
        self.output_length = bytes.len;
    }

    fn execute_trackers(self: *State, command: trackers_abi.Request) !void {
        const engine = &self.engine;
        const handle = command.handle;
        var added = false;
        switch (command.command) {
            .similar_torrents => {
                const entries = try engine.similar_torrents(handle, &self.similar_entries);
                self.output_length = trackers_abi.encode_similar(
                    &self.output,
                    self.session,
                    handle,
                    entries,
                ).len;
                return;
            },
            .trackers => {},
            .scrape_tracker => |index| try engine.scrape_tracker(handle, index),
            .add_tracker => |edit| added = try engine.add_tracker(handle, edit.url, edit.tier),
            .replace_trackers => |replacement| try engine.replace_trackers(
                handle,
                try trackers_abi.prepare(replacement, &self.tracker_edits),
            ),
        }
        const entries = try engine.trackers(handle, &self.tracker_entries);
        self.output_length = trackers_abi.encode(&self.output, .{
            .session = self.session,
            .handle = handle,
            .added = added,
            .now_ms = std.Io.Clock.awake.now(engine.runtime.io()).toMilliseconds(),
            .entries = entries,
        }).len;
    }

    fn prepare_webseeds(self: *State, request: *Request) !void {
        const command = request.webseed_request orelse return;
        const sources = try webseed_abi.prepare(command, &self.webseed_input);
        request.options.webseeds = sources;
        if (request.v2_options) |*options| options.webseeds = sources;
    }

    fn prepare_v2_selection(self: *State, request: *Request) void {
        const options = if (request.v2_options) |*options| options else return;
        if (request.v2_selection_words.len == 0) return;
        options.selected_set = copy_selection_words(
            request.v2_selection_words,
            &self.v2_selection_input,
        );
    }

    fn prepare_file_paths(self: *State, request: *Request) !void {
        const mapping = request.mapping_request orelse return;
        try file_path_abi.prepare(mapping, &self.mapping_input, &self.mapping_entries);
        request.options.file_paths = &self.mapping_input;
        if (request.seed_options) |*options| options.file_paths = &self.mapping_input;
        if (request.v2_options) |*options| options.file_paths = &self.mapping_input;
    }

    fn execute_creation(self: *State, request: Request) !void {
        const command = request.creation_request orelse return error.InvalidEngineRequest;
        const io = self.engine.runtime.io();
        if (command.operation == 38) {
            const id = try self.creation_jobs.start(
                io,
                command.options orelse return error.InvalidEngineRequest,
            );
            return self.encode_creation(id, .running, "");
        }
        if (command.operation == 40) {
            try self.creation_jobs.release(io, command.job);
            return self.encode_creation(command.job, .released, "");
        }
        const bytes = try self.creation_jobs.poll(io, command.job) orelse
            return self.encode_creation(command.job, .running, "");
        defer self.creation_jobs.close_job(io, command.job);
        try self.encode_creation(command.job, .complete, bytes);
    }

    fn encode_creation(
        self: *State,
        id: u32,
        phase: creation_abi.Phase,
        bytes: []const u8,
    ) !void {
        self.output_length = (try creation_abi.encode(&self.output, .{
            .session = self.session,
            .job = id,
            .phase = phase,
        }, bytes)).len;
    }

    fn execute_staging(self: *State, request: Request) !void {
        switch (request.staging.?) {
            .stage => |command| {
                try self.staging.stage(command);
                self.encode(null);
            },
            .export_chunk => |command| {
                if (command.offset == 0) {
                    const bytes = try self.engine.export_torrent(command.handle, self.staging.bytes);
                    self.staging.store_export(command.handle, bytes.len);
                }
                self.output_length = (try torrent_staging.encode_chunk(&self.output, .{
                    .session = self.session,
                    .handle = command.handle,
                    .format = try self.torrent_format(command.handle),
                }, &self.staging, command.offset)).len;
            },
        }
    }

    fn torrent_format(self: *State, handle: u32) !u32 {
        return if (self.engine.metadata_v2(handle)) |_| 1 else |err| switch (err) {
            error.UnsupportedFormat => 0,
            else => err,
        };
    }

    fn encode_torrent(self: *State, handle: u32) !void {
        const format: u32 = if (self.engine.metadata_v2(handle)) |_| 1 else |err| switch (err) {
            error.UnsupportedFormat => 0,
            else => return err,
        };
        const bytes = try self.engine.export_torrent(
            handle,
            self.output[torrent_export.header_bytes..],
        );
        self.output_length = (try torrent_export.encode(&self.output, .{
            .session = self.session,
            .handle = handle,
            .format = format,
        }, bytes)).len;
    }

    fn execute_limits(self: *State, request: Request) !bool {
        if (request.operation == 35 or request.operation == 36) {
            try self.execute_rate_limits(request);
            return true;
        }
        if (request.operation != operation_torrent_limits and
            request.operation != operation_set_torrent_limits) return false;
        try self.execute_torrent_limits(request);
        return true;
    }

    fn execute_torrent_limits(self: *State, request: Request) !void {
        const values = if (request.operation == operation_set_torrent_limits)
            try self.engine.set_torrent_limits(
                request.handle,
                request.torrent_limits orelse return error.InvalidEngineRequest,
            )
        else
            try self.engine.torrent_limits(request.handle);
        self.output_length = 24;
        @memset(self.output[0..24], 0);
        @memcpy(self.output[0..4], "ZTN1");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, request.handle);
        std.mem.writeInt(i32, self.output[12..16], values.max_connections, .little);
        std.mem.writeInt(i32, self.output[16..20], values.max_uploads, .little);
    }

    fn execute_rate_limits(self: *State, request: Request) !void {
        const limits = if (request.operation == 36)
            try self.engine.set_rate_limits(
                request.handle,
                request.rate_limits orelse return error.InvalidEngineRequest,
            )
        else
            try self.engine.rate_limits(request.handle);
        self.output_length = 24;
        @memset(self.output[0..24], 0);
        @memcpy(self.output[0..4], "ZTL1");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, request.handle);
        std.mem.writeInt(i32, self.output[12..16], limits.download_limit_bytes_s, .little);
        std.mem.writeInt(i32, self.output[16..20], limits.upload_limit_bytes_s, .little);
    }

    fn encode_availability(self: *State, handle: u32) !void {
        const value = try self.engine.availability(
            handle,
            self.output[availability_abi.header_bytes..],
        );
        self.output_length = (try availability_abi.encode(
            &self.output,
            self.session,
            handle,
            value,
        )).len;
    }

    fn execute_natpmp(self: *State, request: Request) !void {
        const command = request.natpmp_request orelse return error.InvalidEngineRequest;
        const status = switch (request.operation) {
            52 => try self.engine.natpmp_start(command.config orelse
                return error.InvalidEngineRequest),
            53 => try self.engine.natpmp_snapshot(),
            54 => try self.engine.natpmp_stop(),
            else => return error.InvalidEngineOperation,
        };
        self.output_length = (try natpmp_abi.encode(&self.output, self.session, status)).len;
    }

    fn execute_port_mapping(self: *State, request: Request) !void {
        const command = request.port_mapping_request orelse return error.InvalidEngineRequest;
        const status = switch (request.operation) {
            58 => try self.engine.port_mapping_start(command.config orelse
                return error.InvalidEngineRequest),
            59 => try self.engine.port_mapping_snapshot(),
            60 => try self.engine.port_mapping_stop(),
            else => return error.InvalidEngineOperation,
        };
        self.output_length = (try port_mapping_abi.encode(&self.output, self.session, status)).len;
    }

    fn execute_settings(self: *State, request: Request) !void {
        const command = request.settings_request orelse return error.InvalidEngineRequest;
        switch (command.command) {
            .i2p_start, .i2p_snapshot, .i2p_stop, .connect_i2p_peer => {
                return self.execute_i2p(command);
            },
            .save_state => {},
            .load_state => |source| try self.engine.load_state(source),
            .set_ssl_certificate => |pair| {
                try self.engine.set_ssl_certificate(
                    command.handle,
                    pair.certificate_pem,
                    pair.private_key_pem,
                );
                self.output_length = settings_abi.encode_header(
                    &self.output,
                    self.session,
                    command.handle,
                    0,
                ).len;
                return;
            },
        }
        const saved = try self.engine.save_state(self.output[settings_abi.output_header_bytes..]);
        self.output_length = settings_abi.encode_header(
            &self.output,
            self.session,
            0,
            saved.len,
        ).len;
    }

    fn execute_i2p(self: *State, command: settings_abi.Request) !void {
        const engine = &self.engine;
        const snapshot = switch (command.command) {
            .i2p_start => |nickname| try engine.i2p_start(nickname),
            .i2p_stop => blk: {
                try engine.i2p_stop();
                break :blk try engine.i2p_snapshot();
            },
            .connect_i2p_peer => |peer| blk: {
                _ = try engine.connect_i2p_peer(command.handle, peer);
                break :blk try engine.i2p_snapshot();
            },
            else => try engine.i2p_snapshot(),
        };
        const torrent_is_i2p: ?bool = if (command.handle != 0)
            try engine.torrent_is_i2p(command.handle)
        else
            null;
        self.output_length = settings_abi.encode_i2p(&self.output, self.session, command.handle, .{
            .snapshot = snapshot,
            .torrent_is_i2p = torrent_is_i2p,
        }).len;
    }

    fn execute_control(self: *State, request: Request) !void {
        const command = request.control_request orelse return error.InvalidEngineRequest;
        const engine = &self.engine;
        switch (command.command) {
            .set_ip_rules => |payload| self.encode_filter(try engine.set_ip_filter(
                try controls_abi.ip_rules(payload, &self.ip_rules_input),
            )),
            .set_port_rules => |payload| self.encode_filter(try engine.set_port_filter(
                try controls_abi.port_rules(payload, &self.port_rules_input),
            )),
            .ip_filter_snapshot => self.encode_filter(try engine.ip_filter_snapshot()),
            .set_peer_class => |value| self.encode_class(
                value.class,
                try engine.set_peer_class(value.class, value.info),
            ),
            .peer_class => |class| self.encode_class(class, try engine.peer_class(class)),
            .save_resume_data => try self.encode_resume(command.handle),
            .set_resume_directory => |path| {
                try engine.set_resume_directory(path);
                self.output_length = controls_abi.encode_resume_header(
                    &self.output,
                    self.session,
                    0,
                    0,
                ).len;
            },
            else => try self.execute_check(command),
        }
    }

    fn execute_check(self: *State, command: controls_abi.Request) !void {
        const handle = command.handle;
        const engine = &self.engine;
        const result: controls_abi.CheckResult = switch (command.command) {
            .force_recheck => |priority| .{
                .handle = handle,
                .position = try engine.force_recheck(handle, priority),
            },
            .check_position => .{ .handle = handle, .position = try engine.check_position(handle) },
            .cancel_check => .{ .handle = handle, .cancelled = try engine.cancel_check(handle) },
            .set_check_paused => |paused| .{
                .handle = handle,
                .position = try engine.set_check_paused(handle, paused),
            },
            .set_active_checking => |limit| result: {
                try engine.set_active_checking(limit);
                break :result .{ .handle = 0 };
            },
            else => return error.InvalidEngineOperation,
        };
        self.output_length = controls_abi.encode_check(&self.output, self.session, result).len;
    }

    fn encode_filter(
        self: *State,
        status: @import("../net/ip_filter_controller.zig").Snapshot,
    ) void {
        self.output_length = controls_abi.encode_filter(&self.output, self.session, status).len;
    }

    fn encode_class(
        self: *State,
        class: @import("../session/peer_classes.zig").Class,
        info: @import("../session/peer_classes.zig").Info,
    ) void {
        self.output_length = controls_abi.encode_class(&self.output, self.session, class, info).len;
    }

    fn encode_resume(self: *State, handle: u32) !void {
        const start = controls_abi.resume_header_bytes;
        const bytes = try self.engine.save_resume_data(
            handle,
            self.output[start..][0..engine_module.resume_bytes_max],
        );
        self.output_length = controls_abi.encode_resume_header(
            &self.output,
            self.session,
            handle,
            bytes.len,
        ).len;
    }

    fn execute_lsd(self: *State, request: Request) !void {
        const command = request.lsd_request orelse return error.InvalidEngineRequest;
        const status = switch (request.operation) {
            45 => try self.engine.lsd_start(command.config()),
            46 => try self.engine.lsd_snapshot(),
            47 => try self.engine.lsd_stop(),
            else => return error.InvalidEngineOperation,
        };
        self.output_length = (try lsd_abi.encode(&self.output, self.session, status)).len;
    }

    fn execute_tcp_listener(self: *State, request: Request) !void {
        const command = request.tcp_listener_request orelse return error.InvalidEngineRequest;
        const status = switch (command.operation) {
            48 => try self.engine.listen_tcp(command.address orelse
                return error.InvalidEngineRequest),
            49 => try self.engine.listen_tcp_snapshot(),
            50 => stopped: {
                try self.engine.listen_tcp_stop();
                break :stopped try self.engine.listen_tcp_snapshot();
            },
            else => return error.InvalidEngineOperation,
        };
        const relay = try self.engine.utp_relay_snapshot();
        self.output_length = (try tcp_listener_abi.encode_with_proxy(
            &self.output,
            self.session,
            status,
            relay.association,
        )).len;
    }

    fn execute_dht_operation(self: *State, request: Request) !void {
        const command = request.dht_operation orelse return error.InvalidEngineRequest;
        if (command.operation == listener_abi.operation_start) {
            const id = try self.engine.dht_operation_start(
                command.request orelse return error.InvalidEngineRequest,
            );
            return self.encode_dht_operation(id, .running, null);
        }
        if (command.operation == listener_abi.operation_release) {
            try self.engine.dht_operation_release(command.job);
            return self.encode_dht_operation(command.job, .released, null);
        }
        const outcome = try self.engine.dht_operation_poll(command.job) orelse
            return self.encode_dht_operation(command.job, .running, null);
        defer self.engine.dht_job.close(self.engine.runtime.io());
        try self.encode_dht_operation(command.job, .complete, outcome);
    }

    fn encode_dht_operation(
        self: *State,
        id: u32,
        phase: listener_abi.OperationPhase,
        outcome: ?engine_module.dht_operations.Outcome,
    ) !void {
        self.output_length = (try listener_abi.encode_operation(&self.output, .{
            .session = self.session,
            .job = id,
            .phase = phase,
        }, outcome)).len;
    }

    fn execute_listener(self: *State, request: Request) !void {
        const status = switch (request.operation) {
            18 => try self.engine.dht_start_listen(
                request.listener_options orelse return error.InvalidEngineRequest,
            ),
            19 => try self.engine.dht_snapshot(),
            20 => try self.engine.dht_stop(),
            else => return error.InvalidEngineOperation,
        };
        const relay = try self.engine.dht_relay_snapshot();
        self.output_length = (try listener_abi.encode_with_proxy(
            &self.output,
            self.session,
            status,
            relay.association,
        )).len;
    }

    fn execute_file_policy(self: *State, request: Request) !void {
        const command = request.policy_request orelse return error.InvalidEngineRequest;
        const current = if (command.operation == 21)
            try self.engine.set_file_priorities(
                command.handle,
                command.priorities,
                command.first_last,
            )
        else
            try self.engine.file_policy(command.handle);
        const count: usize = current.files_count;
        if (count > file_policy_abi.tables_capacity(&self.output)) return error.OutputTooSmall;
        const value = try self.engine.file_policy_tables(
            command.handle,
            file_policy_abi.requested_table(&self.output, count),
            file_policy_abi.applied_table(&self.output, count),
        );
        self.output_length = (try file_policy_abi.encode_placed(
            &self.output,
            self.session,
            command.handle,
            value,
        )).len;
    }

    fn execute_reservation(self: *State, request: Request) !void {
        switch (request.operation) {
            23 => self.encode_reservation(request.handle, try self.engine.reserve_range(
                request.handle,
                request.reservation_options orelse return error.InvalidEngineRequest,
            )),
            24 => self.encode_reservation(request.handle, try self.engine.reservation_snapshot(
                request.handle,
                request.token,
            )),
            25 => {
                const released = try self.engine.release_range(request.handle, request.token);
                @memcpy(self.output[0..4], "ZRR1");
                write_u32(&self.output, 4, self.session);
                write_u32(&self.output, 8, request.handle);
                write_u32(&self.output, 12, @intFromBool(released));
                self.output_length = 16;
            },
            26 => self.encode_fence(request.handle, try self.engine.request_read_fence(
                request.handle,
                request.token,
            )),
            27 => self.encode_fence(request.handle, try self.engine.read_fence(
                request.handle,
                request.token,
            )),
            28 => try self.encode_reserved_read(request),
            else => return error.InvalidEngineOperation,
        }
    }

    fn encode_reservation(self: *State, handle: u32, value: reservations.Snapshot) void {
        @memset(self.output[0..96], 0);
        @memcpy(self.output[0..4], "ZRS1");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, handle);
        write_u32(&self.output, 12, value.file_index);
        std.mem.writeInt(u64, self.output[16..24], value.token, .little);
        std.mem.writeInt(u64, self.output[24..32], value.revision, .little);
        std.mem.writeInt(u64, self.output[32..40], value.applied_revision, .little);
        std.mem.writeInt(i64, self.output[40..48], value.expires_ms, .little);
        std.mem.writeInt(u64, self.output[48..56], value.offset_bytes, .little);
        std.mem.writeInt(u64, self.output[56..64], value.length_bytes, .little);
        write_u32(&self.output, 64, value.required_first_piece);
        write_u32(&self.output, 68, value.required_end_piece);
        write_u32(&self.output, 72, value.urgent_first_piece);
        write_u32(&self.output, 76, value.urgent_end_piece);
        write_u32(&self.output, 80, @backingInt(value.status));
        if (value.failure) |failure|
            write_u32(&self.output, 84, @backingInt(errors.from_name(@errorName(failure))) + 1);
        self.output_length = 96;
    }

    fn encode_fence(self: *State, handle: u32, value: fences.Snapshot) void {
        @memset(self.output[0..48], 0);
        @memcpy(self.output[0..4], "ZRF1");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, handle);
        write_u32(&self.output, 12, @backingInt(value.status));
        std.mem.writeInt(u64, self.output[16..24], value.ticket, .little);
        std.mem.writeInt(u64, self.output[24..32], value.owner_reservation, .little);
        std.mem.writeInt(u64, self.output[32..40], value.revision, .little);
        if (value.failure) |failure|
            write_u32(&self.output, 40, @backingInt(errors.from_name(@errorName(failure))) + 1);
        self.output_length = 48;
    }

    fn encode_reserved_read(self: *State, request: Request) !void {
        const range = request.reserved_read orelse return error.InvalidEngineRequest;
        const bytes = try self.engine.read_reserved(request.handle, range, self.output[32..]);
        const owner = try self.engine.reservation_snapshot(request.handle, range.reservation);
        @memcpy(self.output[0..4], "ZTR1");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, request.handle);
        write_u32(&self.output, 12, @intCast(bytes.len));
        std.mem.writeInt(u64, self.output[16..24], range.offset_bytes, .little);
        write_u32(&self.output, 24, owner.file_index);
        write_u32(&self.output, 28, 0);
        self.output_length = 32 + bytes.len;
    }

    fn encode(self: *State, snapshot: ?engine_module.Snapshot) void {
        @memset(self.output[0..result_header_bytes], 0);
        @memcpy(self.output[0..4], "ZTS7");
        write_u32(&self.output, 4, self.session);
        if (snapshot) |value| {
            write_u32(&self.output, 8, value.handle);
            write_u32(&self.output, 12, @backingInt(value.state));
            write_u32(&self.output, 16, @backingInt(value.progress.phase));
            write_u32(&self.output, 20, value.progress.piece_count);
            std.mem.writeInt(u64, self.output[24..32], value.progress.total_bytes, .little);
            std.mem.writeInt(u64, self.output[32..40], value.progress.verified_bytes, .little);
            std.mem.writeInt(u64, self.output[40..48], value.progress.written_bytes, .little);
            encode_network(&self.output, value);
            std.mem.writeInt(u64, self.output[164..172], value.network.received_bytes, .little);
            encode_scrape(&self.output, value.network.tracker);
            if (value.state == .failed) {
                write_u32(&self.output, 52, @backingInt(errors.from_name(value.error_name)) + 1);
            }
            const error_length = @min(value.error_name.len, 128);
            write_u32(&self.output, 48, @intCast(error_length));
            @memcpy(
                self.output[result_header_bytes..][0..error_length],
                value.error_name[0..error_length],
            );
            const tracker_end = encode_tracker(
                &self.output,
                value,
                result_header_bytes + error_length,
            );
            self.output_length = encode_dht(&self.output, value, tracker_end);
        } else {
            self.output_length = result_header_bytes;
        }
    }

    fn execute_super_seed(self: *State, request: Request) !void {
        const enabled = if (request.super_seeding) |value|
            try self.engine.set_super_seeding(request.handle, value)
        else
            try self.engine.super_seeding(request.handle);
        @memcpy(self.output[0..4], "ZTSM");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, request.handle);
        write_u32(&self.output, 12, @intFromBool(enabled));
        self.output_length = 16;
    }

    fn execute_trust(self: *State, request: Request) !void {
        const source = request.trust_source;
        const encoded = try trust_abi.encode(self.session, source, &self.output);
        self.output_length = encoded.len;
        var parts: [trust_abi.roots_max]trust_store.Part = undefined;
        const accepted = trust_abi.accepted(encoded, &parts);
        if (!request.trust_bundled) return self.engine.admit_default_trust(source, accepted);
        const digests = try trust_abi.append_digests(source, encoded, self.output[encoded.len..]);
        self.output_length += digests.len;
        const complete = accepted.len == trust_abi.record_count(encoded);
        if (complete) return self.engine.use_default_trust(source);
        self.engine.admit_default_trust(source, accepted);
    }

    fn valid(self: *const State, lease: u32) bool {
        return lease != 0 and lease != lease_reserved and self.owner.load(.acquire) == lease;
    }

    fn shutdown_owned(self: *State, session: u32) error{EngineBusy}!void {
        if (session == 0) return;
        if (self.owner.cmpxchgStrong(0, lease_reserved, .acquire, .monotonic) != null)
            return error.EngineBusy;
        defer self.owner.store(0, .release);
        self.engine.lock_calls();
        defer self.engine.unlock_calls();
        if (self.session != session or !self.engine.initialized) return;
        self.release_session_resources();
        self.engine.deinit();
        self.output_length = 0;
        self.status = 1;
        self.error_name = "EngineClosed";
    }

    fn encode_metadata(self: *State, handle: u32) !void {
        const torrent = self.engine.metadata_v2(handle) catch |err| {
            if (err == error.UnsupportedFormat) return self.encode_metadata_v1(handle);
            return err;
        };
        return self.encode_metadata_v2(handle, torrent);
    }

    fn encode_metadata_v1(self: *State, handle: u32) !void {
        const torrent = try self.engine.metadata(handle);
        if (torrent.source.len > metadata_abi.source_bytes_max) return error.InputTooLarge;
        const records_start = 24 + torrent.source.len;
        const records = try metadata_abi.encode_torrent(torrent, self.output[records_start..]);
        @memcpy(self.output[0..4], "ZTM1");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, handle);
        write_u32(&self.output, 12, @intFromBool(torrent.multi_file));
        write_u32(&self.output, 16, @intCast(torrent.source.len));
        write_u32(&self.output, 20, @intCast(records.len));
        @memcpy(self.output[24..records_start], torrent.source);
        self.output_length = records_start + records.len;
    }

    fn encode_metadata_v2(self: *State, handle: u32, torrent: metainfo_v2.Torrent) !void {
        if (torrent.source.len > metadata_v2_abi.source_bytes_max) return error.InputTooLarge;
        const records_start = 24 + torrent.source.len;
        const records = try metadata_v2_abi.encode_torrent(torrent, self.output[records_start..]);
        @memcpy(self.output[0..4], "ZTM2");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, handle);
        const flags = 1 | (@as(u32, @intFromBool(torrent.private_torrent)) << 1);
        write_u32(&self.output, 12, flags);
        write_u32(&self.output, 16, @intCast(torrent.source.len));
        write_u32(&self.output, 20, @intCast(records.len));
        @memcpy(self.output[24..records_start], torrent.source);
        self.output_length = records_start + records.len;
    }

    fn encode_read(self: *State, request: Request) !void {
        const bytes = try self.engine.read(request.handle, request.range, self.output[32..]);
        @memcpy(self.output[0..4], "ZTR1");
        write_u32(&self.output, 4, self.session);
        write_u32(&self.output, 8, request.handle);
        write_u32(&self.output, 12, @intCast(bytes.len));
        std.mem.writeInt(u64, self.output[16..24], request.range.offset_bytes, .little);
        write_u32(&self.output, 24, request.range.file_index);
        write_u32(&self.output, 28, 0);
        self.output_length = 32 + bytes.len;
    }
};

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn encode_network(bytes: []u8, snapshot: engine_module.Snapshot) void {
    const network = snapshot.network;
    write_u32(bytes, 56, @backingInt(snapshot.mode));
    write_u32(bytes, 60, @intFromBool(network.listening));
    std.mem.writeInt(u64, bytes[64..72], network.uploaded_bytes, .little);
    write_u32(bytes, 72, network.connections_accepted);
    write_u32(bytes, 76, network.peer_errors);
    write_u32(bytes, 80, network.active_connections);
    if (network.bound_address) |address| {
        write_u32(bytes, 84, address.getPort());
        switch (address) {
            .ip4 => |value| {
                write_u32(bytes, 88, 4);
                @memcpy(bytes[96..100], &value.bytes);
            },
            .ip6 => |value| {
                write_u32(bytes, 88, 6);
                @memcpy(bytes[96..112], &value.bytes);
            },
        }
    }
}

fn encode_scrape(bytes: []u8, tracker: @import("../tracker/monitor.zig").Snapshot) void {
    write_u32(bytes, 172, tracker.scrapes);
    write_u32(bytes, 176, tracker.scrape_failures);
    const swarm = tracker.swarm orelse return;
    write_u32(bytes, 180, 1);
    write_u32(bytes, 184, swarm.complete);
    write_u32(bytes, 188, swarm.incomplete);
    write_u32(bytes, 192, swarm.downloaded);
}

fn encode_tracker(bytes: []u8, snapshot: engine_module.Snapshot, start: usize) usize {
    const tracker = snapshot.network.tracker;
    write_u32(bytes, 112, @intFromBool(tracker.phase != .disabled));
    write_u32(bytes, 116, tracker.announces);
    write_u32(bytes, 120, tracker.failures);
    write_u32(bytes, 128, @backingInt(tracker.phase));
    const length = @min(tracker.error_name.len, 128);
    if (length != 0) {
        write_u32(bytes, 124, @backingInt(errors.from_name(tracker.error_name)) + 1);
        @memcpy(bytes[start..][0..length], tracker.error_name[0..length]);
    }
    write_u32(bytes, 132, @intCast(length));
    return start + length;
}

fn encode_dht(bytes: []u8, snapshot: engine_module.Snapshot, start: usize) usize {
    const dht = snapshot.network.dht;
    write_u32(bytes, 136, @intFromBool(dht.phase != .disabled));
    write_u32(bytes, 140, dht.lookups);
    write_u32(bytes, 144, dht.announces);
    write_u32(bytes, 148, dht.failures);
    write_u32(bytes, 156, @backingInt(dht.phase));
    const length = @min(dht.error_name.len, 128);
    if (length != 0) {
        write_u32(bytes, 152, @backingInt(errors.from_name(dht.error_name)) + 1);
        @memcpy(bytes[start..][0..length], dht.error_name[0..length]);
    }
    write_u32(bytes, 160, @intCast(length));
    return start + length;
}

pub const dht_autostart_bytes_max = 64;

fn decode_dht_autostart(bytes: []const u8) !?engine_module.DhtListen {
    if (bytes.len == request_header_bytes) return null;
    if (bytes.len < request_header_bytes + 4) return error.InvalidEngineRequest;
    const length = read_u32(bytes, request_header_bytes);
    if (length == 0 or length > dht_autostart_bytes_max or
        bytes.len != request_header_bytes + 4 + length) return error.InvalidEngineRequest;
    const text = bytes[request_header_bytes + 4 ..];
    const address = std.Io.net.IpAddress.parseLiteral(text) catch
        return error.InvalidEngineRequest;
    return switch (address) {
        .ip4 => .{ .address_ip4 = address },
        .ip6 => .{ .address_ip6 = address },
    };
}

pub const capacity_autostart_off_bit: u32 = 0x8000_0000;

fn decode_capacity_request(bytes: []const u8) !Request {
    const active = read_u32(bytes, 36);
    if (active > engine_module.transfers_capacity_max) return error.InvalidEngineRequest;
    const limit = read_u32(bytes, 12);
    if (limit == 0 or limit > engine_module.transfers_capacity_max)
        return error.InvalidEngineRequest;
    const capacity = read_u32(bytes, 24);
    const peers = read_u32(bytes, 32) & 0xffff;
    const creation_jobs = (read_u32(bytes, 32) >> 16) & 0xff;
    const download_peers = read_u32(bytes, 32) >> 24;
    if (capacity > engine_module.transfers_capacity_max or creation_jobs > creation.jobs_max)
        return error.InvalidEngineRequest;
    var options: engine_module.InitOptions = .{
        .transfers_limit = @intCast(limit),
        .transfers_capacity = @intCast(capacity),
        .active_transfers_max = @intCast(active),
    };
    if (read_u32(bytes, 16) != 0) options.files_capacity = read_u32(bytes, 16);
    const pool_word = read_u32(bytes, 20);
    if (pool_word & 0xffff != 0) options.file_pool_size = pool_word & 0xffff;
    if (pool_word >> 16 != 0) options.piece_deadlines_max = pool_word >> 16;
    if (read_u32(bytes, 28) != 0) options.pieces_capacity = read_u32(bytes, 28);
    if (peers & 0xff != 0) options.seed_connections_max = @intCast(peers & 0xff);
    if (peers >> 8 != 0) options.v2_peers_max = @intCast(peers >> 8);
    if (download_peers != 0) options.download_peers_max = @intCast(download_peers);
    const metadata_word = read_u32(bytes, 8);
    const metadata_bytes = metadata_word & ~capacity_autostart_off_bit;
    if (metadata_bytes != 0) options.metadata_bytes_max = metadata_bytes;
    if (metadata_word & capacity_autostart_off_bit != 0) options.network_autostart = false;
    options.dht_autostart = try decode_dht_autostart(bytes);
    return .{
        .operation = 0,
        .handle = 0,
        .session = 0,
        .init_options = options,
        .creation_jobs = if (creation_jobs == 0) creation.jobs_default else creation_jobs,
        .options = .{ .magnet = "", .output_path = "" },
    };
}

fn decode_webseed_request(bytes: []const u8) !Request {
    const command = try webseed_abi.decode(bytes);
    const operation = read_u32(command.inner, 4);
    var request = switch (operation) {
        42 => try decode_mapped_request(command.inner),
        31 => try decode_torrent_request(command.inner),
        15 => try decode_v2_request(command.inner),
        17 => try decode_v2_auto_seed_request(command.inner),
        else => return error.InvalidEngineOperation,
    };
    if (request.operation != 31 and request.operation != 15 and request.operation != 17)
        return error.InvalidEngineOperation;
    if (request.session != command.session) return error.InvalidEngineSession;
    request.webseed_request = command;
    return request;
}

fn decode_mapped_request(bytes: []const u8) !Request {
    const mapping = try file_path_abi.decode(bytes);
    const operation = read_u32(mapping.inner, 4);
    var request = switch (operation) {
        1 => try decode_legacy_request(mapping.inner, operation),
        10, 12, 14 => try decode_seed_request(mapping.inner),
        11, 13 => try decode_dht_request(mapping.inner),
        15 => try decode_v2_request(mapping.inner),
        16 => try decode_auto_seed_request(mapping.inner),
        17 => try decode_v2_auto_seed_request(mapping.inner),
        31 => try decode_torrent_request(mapping.inner),
        else => return error.InvalidEngineRequest,
    };
    if (request.session != mapping.session) return error.InvalidEngineSession;
    request.mapping_request = mapping;
    return request;
}

fn decode_tcp_listener_request(bytes: []const u8) !Request {
    const command = try tcp_listener_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .tcp_listener_request = command,
    };
}

fn decode_dht_operation_request(bytes: []const u8) !Request {
    const command = try listener_abi.decode_operation(bytes);
    return .{
        .operation = command.operation,
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .dht_operation = command,
    };
}

fn decode_lsd_request(bytes: []const u8) !Request {
    const command = try lsd_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .lsd_request = command,
    };
}

fn decode_rtc_request(bytes: []const u8) !Request {
    const command = try rtc_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .rtc_request = command,
    };
}

fn decode_feed_request(bytes: []const u8) !Request {
    const command = try feeds_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .feed_request = command,
    };
}

fn decode_storage_request(bytes: []const u8) !Request {
    const command = try storage_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = command.handle,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .storage_request = command,
    };
}

fn post_alerts(engine: *engine_module.Engine, kind: alerts_abi.PostKind) !u32 {
    switch (kind) {
        .torrent_updates => return engine.post_torrent_updates(),
        .session_stats => try engine.post_session_stats(),
        .dht_stats => try engine.post_dht_stats(),
    }
    return 1;
}

fn decode_alerts_request(bytes: []const u8) !Request {
    const command = try alerts_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = command.handle,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .alerts_request = command,
    };
}

fn decode_piece_request(bytes: []const u8) !Request {
    const command = try piece_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = command.handle,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .piece_request = command,
    };
}

fn decode_trackers_request(bytes: []const u8) !Request {
    const command = try trackers_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = command.handle,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .tracker_request = command,
    };
}

fn decode_natpmp_request(bytes: []const u8) !Request {
    const command = try natpmp_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .natpmp_request = command,
    };
}

fn decode_request(bytes: []const u8) !Request {
    if (bytes.len < request_header_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    if (read_u32(bytes, 4) == controls_abi.operation_extended)
        return decode_extended_request(bytes);
    if (bytes.len > base_request_bytes_max and
        (read_u32(bytes, 4) < controls_abi.operation_first or
            read_u32(bytes, 4) > controls_abi.operation_last)) return error.InputTooLarge;
    return decode_base_request(bytes);
}

fn decode_extended_request(bytes: []const u8) !Request {
    const extension = try controls_abi.decode_extension(bytes);
    if (extension.inner.len > base_request_bytes_max) return error.InputTooLarge;
    const inner_operation = read_u32(extension.inner, 4);
    if (inner_operation == controls_abi.operation_extended) return error.InvalidEngineRequest;
    var request = try decode_base_request(extension.inner);
    if (request.session != extension.session) return error.InvalidEngineSession;
    if (extension.file_priorities.len != 0 and
        (request.seed_options != null or request.v2_options != null))
        return error.InvalidEngineRequest;
    if (request.seed_options) |*options| {
        if (extension.swarm != null or extension.sequential_download)
            return error.InvalidSeedOptions;
        if (extension.tracker) |tracker| options.tracker = tracker;
        options.seed_mode = extension.seed_mode;
        options.choking = extension.seed_choking;
        options.resume_data = extension.resume_data;
        return request;
    }
    if (extension.seed_mode or extension.seed_choking != null) return error.InvalidSeedOptions;
    if (request.v2_options) |*options| {
        if (extension.swarm) |swarm| options.swarm = swarm;
        if (extension.tracker) |tracker| options.tracker = tracker;
        options.resume_data = extension.resume_data;
        options.sequential_download = extension.sequential_download;
        return request;
    }
    if (request.operation != 1 and request.operation != 31) return error.InvalidEngineOperation;
    if (extension.tracker) |tracker| request.options.tracker = tracker;
    if (extension.swarm) |swarm| request.options.swarm = swarm;
    request.options.resume_data = extension.resume_data;
    request.options.file_priorities = extension.file_priorities;
    request.options.sequential_download = extension.sequential_download;
    return request;
}

fn decode_control_request(bytes: []const u8) !Request {
    const command = try controls_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = command.handle,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .control_request = command,
    };
}

fn decode_settings_request(bytes: []const u8) !Request {
    const command = try settings_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = command.handle,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .settings_request = command,
    };
}

fn decode_port_mapping_request(bytes: []const u8) !Request {
    const command = try port_mapping_abi.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .port_mapping_request = command,
    };
}

const BaseDecoder = *const fn ([]const u8) anyerror!Request;

fn decode_base_request(bytes: []const u8) anyerror!Request {
    const decode = base_decoder(read_u32(bytes, 4));
    return decode(bytes);
}

fn base_decoder(operation: u32) BaseDecoder {
    if (operation >= controls_abi.operation_first and operation <= controls_abi.operation_last)
        return decode_control_request;
    if (operation >= 58 and operation <= 60) return decode_port_mapping_request;
    if (operation >= settings_abi.operation_first and operation <= settings_abi.operation_last)
        return decode_settings_request;
    if (operation >= 52 and operation <= 54) return decode_natpmp_request;
    if (operation >= listener_abi.operation_start and operation <= listener_abi.operation_release)
        return decode_dht_operation_request;
    if (operation >= 48 and operation <= 50) return decode_tcp_listener_request;
    if (operation >= feeds_abi.operation_first and operation <= feeds_abi.operation_last)
        return decode_feed_request;
    if (operation >= rtc_abi.operation_first and operation <= rtc_abi.operation_last)
        return decode_rtc_request;
    if (alerts_abi.is_operation(operation)) return decode_alerts_request;
    if (operation >= storage_abi.operation_first and operation <= storage_abi.operation_last)
        return decode_storage_request;
    if (operation >= trackers_abi.operation_first and operation <= trackers_abi.operation_last)
        return decode_trackers_request;
    if (operation >= piece_abi.operation_first and operation <= piece_abi.operation_last)
        return decode_piece_request;
    return session_decoder(operation);
}

fn session_decoder(operation: u32) BaseDecoder {
    if (operation == 51) return decode_webseed_request;
    if (operation == 42) return decode_mapped_request;
    if (operation == 41) return decode_capacity_request;
    if (operation >= 38 and operation <= 40) return decode_creation_request;
    if (operation == 37) return decode_trust_request;
    if (operation >= 45 and operation <= 47) return decode_lsd_request;
    if (operation == 35 or operation == 36) return decode_rate_limits_request;
    if (operation == operation_torrent_limits or operation == operation_set_torrent_limits)
        return decode_torrent_limits_request;
    if (operation == 43 or operation == 44) return decode_super_seed_request;
    if (operation == 34) return decode_peer_request;
    if (operation == 32 or operation == 33) return decode_handle_control_request;
    if (operation == 30 or operation == 31) return decode_torrent_request;
    if (operation == torrent_staging.operation_stage or
        operation == torrent_staging.operation_export_chunk) return decode_staging_request;
    if (operation == 29) return decode_availability_request;
    if (operation >= 23 and operation <= 28) return decode_reservation_request;
    if (operation == 21 or operation == 22) return decode_policy_request;
    if (operation >= 18 and operation <= 20) return decode_listener_request;
    if (operation == 16) return decode_auto_seed_request;
    if (operation == 17) return decode_v2_auto_seed_request;
    if (operation == 15) return decode_v2_request;
    if (operation == 10 or operation == 12 or operation == 14) return decode_seed_request;
    if (operation == 11 or operation == 13) return decode_dht_request;
    return decode_operation_request;
}

fn decode_creation_request(bytes: []const u8) !Request {
    const command = try creation_abi.decode(bytes);
    return .{
        .operation = read_u32(bytes, 4),
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .creation_request = command,
    };
}

fn decode_trust_request(bytes: []const u8) !Request {
    const command = try trust_abi.decode(bytes);
    return .{
        .operation = read_u32(bytes, 4),
        .handle = 0,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
        .trust_source = command.source,
        .trust_bundled = command.bundled,
    };
}

fn decode_listener_request(bytes: []const u8) !Request {
    const request = try listener_abi.decode(bytes);
    return .{
        .operation = request.operation,
        .handle = 0,
        .session = request.session,
        .options = .{ .magnet = "", .output_path = "" },
        .listener_options = request.config,
    };
}

fn decode_operation_request(bytes: []const u8) !Request {
    return decode_legacy_request(bytes, read_u32(bytes, 4));
}

fn decode_legacy_request(bytes: []const u8, operation: u32) !Request {
    const flags = read_u32(bytes, 24);
    const uri_length: usize = read_u32(bytes, 28);
    const path_length: usize = read_u32(bytes, 32);
    if (operation > 9) return error.InvalidEngineOperation;
    if (flags & ~@as(u32, 119) != 0 or flags & 66 == 66 or uri_length > 65536 or
        path_length > engine_module.path_bytes_max)
    {
        return error.InvalidEngineRequest;
    }
    const range_operation = operation == 8 or operation == 9;
    const expected_length = request_header_bytes + uri_length + path_length +
        @as(usize, if (range_operation) 24 else 0);
    if (bytes.len != expected_length) {
        return error.InvalidEngineRequest;
    }
    if (operation != 1 and (uri_length != 0 or path_length != 0 or flags != 0)) {
        return error.InvalidEngineRequest;
    }
    if (range_operation and read_u32(bytes, 44) != 0) return error.InvalidEngineRequest;
    return .{
        .operation = operation,
        .handle = read_u32(bytes, 8),
        .session = read_u32(bytes, 36),
        .range = if (range_operation) .{
            .file_index = read_u32(bytes, 40),
            .offset_bytes = std.mem.readInt(u64, bytes[48..56], .little),
            .length_bytes = std.mem.readInt(u64, bytes[56..64], .little),
        } else .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 0 },
        .options = .{
            .magnet = bytes[request_header_bytes..][0..uri_length],
            .output_path = bytes[request_header_bytes + uri_length ..][0..path_length],
            .timeout_ms = read_u32(bytes, 12),
            .peer_timeout_ms = read_u32(bytes, 16),
            .source_timeout_ms = read_u32(bytes, 20),
            .resume_existing = flags & 1 != 0,
            .transport = if (flags & 2 != 0) .utp else .tcp,
            .transport_fallback = flags & 64 != 0,
            .dynamic_selection = flags & 4 != 0,
            .defer_storage = flags & 16 != 0,
            .keep_discovering = flags & 32 != 0,
        },
    };
}

fn decode_policy_request(bytes: []const u8) !Request {
    const request = try file_policy_abi.decode(bytes);
    return .{
        .operation = request.operation,
        .handle = request.handle,
        .session = request.session,
        .options = .{ .magnet = "", .output_path = "" },
        .policy_request = request,
    };
}

fn decode_torrent_request(bytes: []const u8) !Request {
    const command = try torrent_export.decode(bytes);
    return .{
        .operation = command.operation,
        .handle = command.handle,
        .session = command.session,
        .options = command.options,
        .staged_torrent = command.staged_torrent,
    };
}

fn decode_staging_request(bytes: []const u8) !Request {
    const command = try torrent_staging.decode(bytes);
    return .{
        .operation = read_u32(bytes, 4),
        .handle = switch (command) {
            .stage => 0,
            .export_chunk => |value| value.handle,
        },
        .session = switch (command) {
            .stage => |value| value.session,
            .export_chunk => |value| value.session,
        },
        .options = .{ .magnet = "", .output_path = "" },
        .staging = command,
    };
}

fn decode_peer_request(bytes: []const u8) !Request {
    const length = read_u32(bytes, 12);
    if (length == 0 or length > engine_module.listen_address_bytes_max or
        bytes.len != request_header_bytes + length) return error.InvalidEngineRequest;
    for ([_]usize{ 16, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const address = std.Io.net.IpAddress.parseLiteral(bytes[request_header_bytes..]) catch
        return error.InvalidEngineRequest;
    if (address.getPort() == 0) return error.InvalidPort;
    return .{
        .operation = 34,
        .handle = read_u32(bytes, 8),
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
        .peer_address = address,
    };
}

fn decode_super_seed_request(bytes: []const u8) !Request {
    if (bytes.len != request_header_bytes) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    for ([_]usize{ 16, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const enabled = read_u32(bytes, 12);
    if (enabled > 1 or (operation == 43 and enabled != 0)) return error.InvalidEngineRequest;
    return .{
        .operation = operation,
        .handle = read_u32(bytes, 8),
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
        .super_seeding = if (operation == 44) enabled == 1 else null,
    };
}

fn decode_rate_limits_request(bytes: []const u8) !Request {
    if (bytes.len != request_header_bytes) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    for ([_]usize{ 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const limits: transfer_rates.Limits = .{
        .download_limit_bytes_s = std.mem.readInt(i32, bytes[12..16], .little),
        .upload_limit_bytes_s = std.mem.readInt(i32, bytes[16..20], .little),
    };
    if (operation == 35 and (read_u32(bytes, 12) != 0 or read_u32(bytes, 16) != 0))
        return error.InvalidEngineRequest;
    if (operation == 36 and
        (limits.download_limit_bytes_s < -1 or limits.upload_limit_bytes_s < -1))
        return error.InvalidRateLimit;
    return .{
        .operation = operation,
        .handle = read_u32(bytes, 8),
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
        .rate_limits = if (operation == 36) limits else null,
    };
}

pub const operation_torrent_limits = 122;
pub const operation_set_torrent_limits = 123;

fn decode_torrent_limits_request(bytes: []const u8) !Request {
    if (bytes.len != request_header_bytes) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    for ([_]usize{ 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const values: torrent_limits.Values = .{
        .max_connections = std.mem.readInt(i32, bytes[12..16], .little),
        .max_uploads = std.mem.readInt(i32, bytes[16..20], .little),
    };
    const setting = operation == operation_set_torrent_limits;
    if (!setting and (read_u32(bytes, 12) != 0 or read_u32(bytes, 16) != 0))
        return error.InvalidEngineRequest;
    if (setting and (values.max_connections < -1 or values.max_uploads < -1))
        return error.InvalidPeerLimit;
    return .{
        .operation = operation,
        .handle = read_u32(bytes, 8),
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
        .torrent_limits = if (setting) values else null,
    };
}

fn decode_handle_control_request(bytes: []const u8) !Request {
    if (bytes.len != request_header_bytes) return error.InvalidEngineRequest;
    for ([_]usize{ 12, 16, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    return .{
        .operation = read_u32(bytes, 4),
        .handle = read_u32(bytes, 8),
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
    };
}

test "storage admission: native control rejects all payload and reserved fields" {
    var bytes: [41]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    for ([_]u32{ 32, 33 }) |operation| {
        write_u32(&bytes, 4, operation);
        write_u32(&bytes, 8, 2);
        write_u32(&bytes, 36, 7);
        const request = try decode_request(bytes[0..40]);
        try std.testing.expectEqual(operation, request.operation);
        try std.testing.expectEqual(@as(u32, 2), request.handle);
        try std.testing.expectEqual(@as(u32, 7), request.session);
        for (0..40) |length| try std.testing.expectError(
            error.InvalidEngineRequest,
            decode_request(bytes[0..length]),
        );
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
        for ([_]usize{ 12, 16, 20, 24, 28, 32 }) |offset| {
            write_u32(&bytes, offset, 1);
            try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..40]));
            write_u32(&bytes, offset, 0);
        }
    }
}

fn decode_availability_request(bytes: []const u8) !Request {
    const command = try availability_abi.decode(bytes);
    return .{
        .operation = 29,
        .handle = command.handle,
        .session = command.session,
        .options = .{ .magnet = "", .output_path = "" },
    };
}

fn decode_reservation_request(bytes: []const u8) !Request {
    const operation = read_u32(bytes, 4);
    const expected: usize = if (operation == 28) 64 else 48;
    if (bytes.len != expected or read_u32(bytes, 44) != 0)
        return error.InvalidEngineRequest;
    var result: Request = .{
        .operation = operation,
        .handle = read_u32(bytes, 8),
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
    };
    if (operation == 23) {
        result.reservation_options = .{
            .file_index = read_u32(bytes, 12),
            .offset_bytes = std.mem.readInt(u64, bytes[16..24], .little),
            .length_bytes = std.mem.readInt(u64, bytes[24..32], .little),
            .lookahead_bytes = read_u32(bytes, 32),
            .ttl_ms = read_u32(bytes, 40),
        };
        return result;
    }
    if (read_u32(bytes, 12) != 0 or read_u32(bytes, 32) != 0 or
        read_u32(bytes, 40) != 0) return error.InvalidEngineRequest;
    result.token = std.mem.readInt(u64, bytes[16..24], .little);
    if (operation == 28) {
        result.reserved_read = .{
            .reservation = result.token,
            .fence = std.mem.readInt(u64, bytes[24..32], .little),
            .offset_bytes = std.mem.readInt(u64, bytes[48..56], .little),
            .length_bytes = std.mem.readInt(u64, bytes[56..64], .little),
        };
    } else if (std.mem.readInt(u64, bytes[24..32], .little) != 0) {
        return error.InvalidEngineRequest;
    }
    return result;
}

fn decode_auto_seed_request(bytes: []const u8) !Request {
    if (bytes.len < 64 or read_u32(bytes, 8) != 0 or read_u32(bytes, 24) & ~@as(u32, 119) != 0 or
        read_u32(bytes, 24) & 66 == 66 or
        read_u32(bytes, 60) != 0) return error.InvalidEngineRequest;
    const uri_length: usize = read_u32(bytes, 28);
    const path_length: usize = read_u32(bytes, 32);
    const bootstrap_length: usize = read_u32(bytes, 40);
    const root_length: usize = read_u32(bytes, 44);
    const listen_length: usize = read_u32(bytes, 48);
    if (uri_length == 0 or uri_length > 65536 or path_length == 0 or
        path_length > engine_module.path_bytes_max or
        bootstrap_length > engine_module.listen_address_bytes_max or
        root_length > engine_module.tls_root_bytes_max or listen_length == 0 or
        listen_length > engine_module.listen_address_bytes_max)
    {
        return error.InvalidEngineRequest;
    }
    const path_start = 64 + uri_length;
    const bootstrap_start = path_start + path_length;
    const root_start = bootstrap_start + bootstrap_length;
    const listen_start = root_start + root_length;
    if (bytes.len != listen_start + listen_length) return error.InvalidEngineRequest;
    const address = std.Io.net.IpAddress.parseLiteral(bytes[listen_start..]) catch
        return error.InvalidListenAddress;
    return .{
        .operation = 1,
        .handle = 0,
        .session = read_u32(bytes, 36),
        .options = .{
            .magnet = bytes[64..path_start],
            .output_path = bytes[path_start..bootstrap_start],
            .timeout_ms = read_u32(bytes, 12),
            .peer_timeout_ms = read_u32(bytes, 16),
            .source_timeout_ms = read_u32(bytes, 20),
            .dynamic_selection = read_u32(bytes, 24) & 4 != 0,
            .defer_storage = read_u32(bytes, 24) & 16 != 0,
            .keep_discovering = read_u32(bytes, 24) & 32 != 0,
            .resume_existing = read_u32(bytes, 24) & 1 != 0,
            .transport = if (read_u32(bytes, 24) & 2 != 0) .utp else .tcp,
            .transport_fallback = read_u32(bytes, 24) & 64 != 0,
            .dht_bootstrap = try parse_bootstrap(bytes[bootstrap_start..root_start]),
            .tls_root_der = bytes[root_start..listen_start],
            .seed_after_download = .{
                .address = address,
                .peer_timeout_ms = read_u32(bytes, 52),
                .tracker_timeout_ms = read_u32(bytes, 56),
            },
        },
    };
}

fn decode_v2_auto_seed_request(bytes: []const u8) !Request {
    if (bytes.len < 72 or read_u32(bytes, 8) != 0 or read_u32(bytes, 24) & ~@as(u32, 255) != 0 or
        read_u32(bytes, 68) != 0)
        return error.InvalidEngineRequest;
    const flags = read_u32(bytes, 24);
    if (flags & 132 == 132) return error.InvalidEngineRequest;
    const selection = try decode_v2_selection(bytes, flags);
    const source_length: usize = read_u32(bytes, 28);
    const path_length: usize = read_u32(bytes, 32);
    const peer_length: usize = read_u32(bytes, 40);
    const listen_length: usize = read_u32(bytes, 48);
    const bootstrap_length: usize = read_u32(bytes, 60);
    const root_length: usize = read_u32(bytes, 64);
    if (source_length == 0 or source_length > engine_module.torrent_bytes_max or
        path_length == 0 or path_length > engine_module.path_bytes_max or
        peer_length == 0 or peer_length > engine_module.listen_address_bytes_max or
        listen_length == 0 or listen_length > engine_module.listen_address_bytes_max or
        bootstrap_length > engine_module.listen_address_bytes_max or
        root_length > engine_module.tls_root_bytes_max) return error.InvalidEngineRequest;
    const path_start = 72 + source_length;
    const peer_start = path_start + path_length;
    const listen_start = peer_start + peer_length;
    const bootstrap_start = listen_start + listen_length;
    const root_start = bootstrap_start + bootstrap_length;
    const root_end = root_start + root_length;
    if (bytes.len != root_end + selection.words_bytes) return error.InvalidEngineRequest;
    const peer = std.Io.net.IpAddress.parseLiteral(bytes[peer_start..listen_start]) catch
        return error.InvalidListenAddress;
    const listen = std.Io.net.IpAddress.parseLiteral(bytes[listen_start..bootstrap_start]) catch
        return error.InvalidListenAddress;
    return .{
        .operation = 15,
        .handle = 0,
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
        .v2_options = .{
            .torrent = bytes[72..path_start],
            .output_path = bytes[path_start..peer_start],
            .address = peer,
            .timeout_ms = read_u32(bytes, 12),
            .dynamic_selection = flags & 8 != 0,
            .defer_storage = flags & 16 != 0,
            .keep_discovering = flags & 32 != 0,
            .resume_existing = flags & 1 != 0,
            .transport = if (flags & 4 != 0) .utp else .tcp,
            .transport_fallback = flags & 128 != 0,
            .selected_files = selection.mask,
            .seed_after_download = .{
                .address = listen,
                .peer_timeout_ms = read_u32(bytes, 52),
                .tracker_timeout_ms = read_u32(bytes, 56),
            },
            .dht_bootstrap = try parse_bootstrap(bytes[bootstrap_start..root_start]),
            .tls_root_der = bytes[root_start..root_end],
        },
        .v2_selection_words = bytes[root_end..],
    };
}

fn copy_selection_words(bytes: []const u8, output: []u64) []const u64 {
    std.debug.assert(bytes.len % 8 == 0 and bytes.len / 8 <= output.len);
    const words = output[0 .. bytes.len / 8];
    for (words, 0..) |*word, index|
        word.* = std.mem.readInt(u64, bytes[index * 8 ..][0..8], .little);
    return words;
}

const v2_selection_flag = 2;
const v2_selection_words_flag = 64;
const V2Selection = struct { mask: ?u64 = null, words_bytes: usize = 0 };

fn decode_v2_selection(bytes: []const u8, flags: u32) !V2Selection {
    const mask = std.mem.readInt(u64, bytes[16..24], .little);
    const words_count: usize = read_u32(bytes, 44);
    if (flags & v2_selection_flag == 0) {
        if (mask != 0 or words_count != 0 or flags & v2_selection_words_flag != 0)
            return error.InvalidEngineRequest;
        return .{};
    }
    if (flags & v2_selection_words_flag == 0) {
        if (words_count != 0) return error.InvalidEngineRequest;
        return .{ .mask = mask };
    }
    if (mask != 0 or words_count == 0) return error.InvalidEngineRequest;
    if (words_count > engine_module.v2_selection_words_max) return error.TooManyFiles;
    return .{ .words_bytes = words_count * 8 };
}

fn decode_v2_request(bytes: []const u8) !Request {
    if (bytes.len < 48 or read_u32(bytes, 8) != 0 or read_u32(bytes, 24) & ~@as(u32, 255) != 0)
        return error.InvalidEngineRequest;
    const flags = read_u32(bytes, 24);
    if (flags & 132 == 132) return error.InvalidEngineRequest;
    const selection = try decode_v2_selection(bytes, flags);
    const source_length: usize = read_u32(bytes, 28);
    const path_length: usize = read_u32(bytes, 32);
    const address_length: usize = read_u32(bytes, 40);
    if (source_length == 0 or source_length > engine_module.torrent_bytes_max or
        path_length == 0 or path_length > engine_module.path_bytes_max or
        address_length == 0 or address_length > engine_module.listen_address_bytes_max)
    {
        return error.InvalidEngineRequest;
    }
    const path_start = 48 + source_length;
    const address_start = path_start + path_length;
    const address_end = address_start + address_length;
    if (bytes.len != address_end + selection.words_bytes) return error.InvalidEngineRequest;
    const address = std.Io.net.IpAddress.parseLiteral(bytes[address_start..address_end]) catch
        return error.InvalidListenAddress;
    return .{
        .operation = 15,
        .handle = 0,
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
        .v2_options = .{
            .torrent = bytes[48..path_start],
            .dynamic_selection = flags & 8 != 0,
            .defer_storage = flags & 16 != 0,
            .keep_discovering = flags & 32 != 0,
            .output_path = bytes[path_start..address_start],
            .address = address,
            .timeout_ms = read_u32(bytes, 12),
            .resume_existing = flags & 1 != 0,
            .transport = if (flags & 4 != 0) .utp else .tcp,
            .transport_fallback = flags & 128 != 0,
            .selected_files = selection.mask,
        },
        .v2_selection_words = bytes[address_end..],
    };
}

fn decode_dht_request(bytes: []const u8) !Request {
    if (bytes.len < 48 or read_u32(bytes, 8) != 0 or read_u32(bytes, 24) & ~@as(u32, 119) != 0 or
        read_u32(bytes, 24) & 66 == 66)
    {
        return error.InvalidEngineRequest;
    }
    const with_tls = read_u32(bytes, 4) == 13;
    const root_length: usize = read_u32(bytes, 44);
    if ((!with_tls and root_length != 0) or
        (with_tls and (root_length == 0 or root_length > engine_module.tls_root_bytes_max)))
    {
        return error.InvalidEngineRequest;
    }
    const uri_length: usize = read_u32(bytes, 28);
    const path_length: usize = read_u32(bytes, 32);
    const bootstrap_length: usize = read_u32(bytes, 40);
    if (uri_length == 0 or uri_length > 65536 or path_length == 0 or
        path_length > engine_module.path_bytes_max or (!with_tls and bootstrap_length == 0) or
        bootstrap_length > engine_module.listen_address_bytes_max)
    {
        return error.InvalidEngineRequest;
    }
    if (bytes.len != 48 + uri_length + path_length + bootstrap_length + root_length) {
        return error.InvalidEngineRequest;
    }
    const path_start = 48 + uri_length;
    const address_start = path_start + path_length;
    const root_start = address_start + bootstrap_length;
    const address = bytes[address_start..root_start];
    const bootstrap = try parse_bootstrap(address);
    return .{
        .operation = 1,
        .handle = 0,
        .session = read_u32(bytes, 36),
        .options = .{
            .magnet = bytes[48..path_start],
            .output_path = bytes[path_start..][0..path_length],
            .timeout_ms = read_u32(bytes, 12),
            .peer_timeout_ms = read_u32(bytes, 16),
            .source_timeout_ms = read_u32(bytes, 20),
            .resume_existing = read_u32(bytes, 24) & 1 != 0,
            .transport = if (read_u32(bytes, 24) & 2 != 0) .utp else .tcp,
            .transport_fallback = read_u32(bytes, 24) & 64 != 0,
            .dht_bootstrap = bootstrap,
            .dynamic_selection = read_u32(bytes, 24) & 4 != 0,
            .defer_storage = read_u32(bytes, 24) & 16 != 0,
            .keep_discovering = read_u32(bytes, 24) & 32 != 0,
            .tls_root_der = bytes[root_start..],
        },
    };
}

fn parse_bootstrap(bytes: []const u8) !?std.Io.net.IpAddress {
    if (bytes.len == 0) return null;
    return std.Io.net.IpAddress.parseLiteral(bytes) catch error.InvalidDhtBootstrap;
}

fn decode_seed_request(bytes: []const u8) !Request {
    const with_tls = read_u32(bytes, 4) == 14;
    const with_dht = read_u32(bytes, 4) == 12 or with_tls;
    const header_bytes: usize = if (with_tls) 64 else if (with_dht) 56 else 48;
    if (bytes.len < header_bytes or read_u32(bytes, 8) != 0 or read_u32(bytes, 20) > 60000 or
        read_u32(bytes, 24) & ~@as(u32, 79) != 0 or read_u32(bytes, 24) & 66 == 66 or
        read_u32(bytes, 44) != 0)
    {
        return error.InvalidEngineRequest;
    }
    const root_length: usize = if (with_tls) read_u32(bytes, 56) else 0;
    if (with_tls and (root_length == 0 or root_length > engine_module.tls_root_bytes_max or
        read_u32(bytes, 60) != 0)) return error.InvalidEngineRequest;
    const torrent_length: usize = read_u32(bytes, 28);
    const path_length: usize = read_u32(bytes, 32);
    const address_length: usize = read_u32(bytes, 40);
    const dht_length: usize = if (with_dht) read_u32(bytes, 48) else 0;
    if (torrent_length > engine_module.torrent_bytes_max or
        path_length > engine_module.path_bytes_max or address_length == 0 or
        address_length > engine_module.listen_address_bytes_max or
        ((with_dht and !with_tls and dht_length == 0) or
            dht_length > engine_module.listen_address_bytes_max))
    {
        return error.InvalidEngineRequest;
    }
    const expected_bytes = header_bytes + torrent_length + path_length +
        address_length + dht_length + root_length;
    if (bytes.len != expected_bytes) {
        return error.InvalidEngineRequest;
    }
    return seed_request(bytes, .{ .bytes = header_bytes, .dht = with_dht });
}

const SeedHeader = struct { bytes: usize, dht: bool };

fn seed_request(bytes: []const u8, header: SeedHeader) !Request {
    const header_bytes = header.bytes;
    const with_dht = header.dht;
    const torrent_length: usize = read_u32(bytes, 28);
    const path_length: usize = read_u32(bytes, 32);
    const address_length: usize = read_u32(bytes, 40);
    const dht_length: usize = if (with_dht) read_u32(bytes, 48) else 0;
    const connections = read_u32(bytes, 16);
    if (connections > 128) return error.InvalidConnectionLimit;
    const path_start = header_bytes + torrent_length;
    const address_start = path_start + path_length;
    const dht_start = address_start + address_length;
    const parsed = std.Io.net.IpAddress.parseLiteral(bytes[address_start..dht_start]) catch
        return error.InvalidListenAddress;
    const root_start = dht_start + dht_length;
    const bootstrap = if (dht_length != 0)
        std.Io.net.IpAddress.parseLiteral(bytes[dht_start..root_start]) catch
            return error.InvalidDhtBootstrap
    else
        null;
    return .{
        .operation = 10,
        .handle = 0,
        .session = read_u32(bytes, 36),
        .options = .{ .magnet = "", .output_path = "" },
        .seed_options = .{
            .torrent = bytes[header_bytes..path_start],
            .source_path = bytes[path_start..][0..path_length],
            .address = parsed,
            .peer_timeout_ms = read_u32(bytes, 12),
            .connections_limit = @intCast(connections),
            .announce_trackers = read_u32(bytes, 24) & 1 != 0,
            .super_seeding = read_u32(bytes, 24) & 4 != 0,
            .transport = if (read_u32(bytes, 24) & 2 != 0) .utp else .tcp,
            .check_full = read_u32(bytes, 24) & 8 != 0,
            .transport_auto = read_u32(bytes, 24) & 64 != 0,
            .tracker_timeout_ms = if (read_u32(bytes, 20) == 0) 3000 else read_u32(bytes, 20),
            .dht_bootstrap = bootstrap,
            .dht_timeout_ms = if (with_dht) read_u32(bytes, 52) else 3000,
            .tls_root_der = bytes[root_start..],
        },
    };
}

pub const bridge_stack_bytes = 1024 * 1024;
pub const storage_bytes = @sizeOf(State);
var state_fallback: State = undefined;
var state: *State = &state_fallback;
var state_phase: std.atomic.Value(u8) = .init(0);

fn shared_state() *State {
    if (state_phase.load(.acquire) == 2) return state;
    if (state_phase.cmpxchgStrong(0, 1, .acquire, .acquire) == null) {
        state = reserve_state();
        state_phase.store(2, .release);
        return state;
    }
    while (state_phase.load(.acquire) != 2) std.atomic.spinLoopHint();
    return state;
}

fn reserve_state() *State {
    const allocator = std.heap.page_allocator;
    const reserved = lazy_memory.alloc(allocator, State, 1) catch {
        state_fallback.prepare();
        return &state_fallback;
    };
    lazy_memory.assign_defaults(allocator, State, &reserved[0]);
    return &reserved[0];
}

test "native trust: engine admission is session scoped and failures cannot publish stale output" {
    const root = @embedFile("../crypto/testing/public_chains/letsencrypt-x1-root.der");
    var open: [40]u8 = @splat(0);
    @memcpy(open[0..4], "ZTE1");
    const opened = zt_engine_begin(&open, open.len);
    try std.testing.expectEqual(@as(u32, 0), zt_engine_status(opened));
    const session = read_u32(&shared_state().output, 4);
    try std.testing.expectEqual(@as(u32, 0), zt_engine_release(opened));
    defer {
        write_u32(&open, 4, 6);
        write_u32(&open, 36, session);
        const closing = zt_engine_begin(&open, open.len);
        _ = zt_engine_release(closing);
    }
    var request: [40 + root.len]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 37);
    write_u32(&request, 12, root.len);
    write_u32(&request, 36, session);
    @memcpy(request[40..], root);
    const admitted = zt_engine_begin(&request, request.len);
    try std.testing.expectEqual(@as(u32, 0), zt_engine_status(admitted));
    try std.testing.expectEqualSlices(u8, "ZTA1", shared_state().output[0..4]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(&shared_state().output, 8));
    try std.testing.expectEqual(@as(u32, 0), read_u32(&shared_state().output, 24));
    try std.testing.expectEqualSlices(u8, root, shared_state().engine.trust_default);
    try std.testing.expectEqual(@as(u32, 0), zt_engine_release(admitted));
    var bundled: [40]u8 = @splat(0);
    @memcpy(bundled[0..4], "ZTE1");
    write_u32(&bundled, 4, 37);
    write_u32(&bundled, 8, 1);
    write_u32(&bundled, 36, session);
    const embedded = zt_engine_begin(&bundled, bundled.len);
    try std.testing.expectEqual(@as(u32, 0), zt_engine_status(embedded));
    const count = read_u32(&shared_state().output, 8);
    const embedded_length = 16 + trust_abi.record_bytes * count + trust_abi.digest_bytes;
    try std.testing.expectEqual(embedded_length, zt_engine_result_len(embedded));
    const trust_default = shared_state().engine.trust_default;
    try std.testing.expectEqual(trust_abi.bundled_roots.ptr, trust_default.ptr);
    try std.testing.expectEqual(@as(u32, 0), zt_engine_release(embedded));
    write_u32(&request, 36, session + 1);
    const stale = zt_engine_begin(&request, request.len);
    try std.testing.expectEqual(@as(u32, 1), zt_engine_status(stale));
    try std.testing.expectEqual(@as(u32, 0), zt_engine_result_len(stale));
    try std.testing.expectEqual(@as(usize, 0), zt_engine_result_ptr(stale));
    try std.testing.expectEqualStrings("InvalidEngineSession", shared_state().error_name);
    try std.testing.expectEqual(@as(u32, 0), zt_engine_release(stale));
}

pub export fn zt_engine_begin(source: ?[*]const u8, length: usize) callconv(.c) u32 {
    return shared_state().begin(source, length);
}

pub export fn zt_engine_try_begin(source: ?[*]const u8, length: usize) callconv(.c) u32 {
    return shared_state().begin_waiting(source, length, .immediate);
}

pub export fn zt_engine_empty() callconv(.c) u32 {
    return shared_state().begin(null, 0);
}

pub export fn zt_engine_status(lease: u32) callconv(.c) u32 {
    return if (shared_state().valid(lease)) shared_state().status else 2;
}

pub export fn zt_engine_result_ptr(lease: u32) callconv(.c) usize {
    if (!shared_state().valid(lease) or shared_state().status != 0) return 0;
    return @intFromPtr(&shared_state().output);
}

pub export fn zt_engine_result_len(lease: u32) callconv(.c) u32 {
    if (!shared_state().valid(lease) or shared_state().status != 0) return 0;
    return @intCast(shared_state().output_length);
}

pub export fn zt_engine_error_ptr(lease: u32) callconv(.c) usize {
    if (!shared_state().valid(lease) or shared_state().error_name.len == 0) return 0;
    return @intFromPtr(shared_state().error_name.ptr);
}

pub export fn zt_engine_error_len(lease: u32) callconv(.c) u32 {
    if (!shared_state().valid(lease)) return 0;
    return @intCast(shared_state().error_name.len);
}

pub export fn zt_engine_release(lease: u32) callconv(.c) u32 {
    if (lease == 0 or lease == lease_reserved) return 2;
    return if (shared_state().owner.cmpxchgStrong(lease, 0, .release, .monotonic) == null) 0 else 2;
}

test "native ABI engine: hostile requests and leases invalidate old output" {
    const first = zt_engine_empty();
    try std.testing.expectEqual(@as(u32, 1), zt_engine_status(first));
    try std.testing.expectEqualStrings("InvalidEngineRequest", shared_state().error_name);
    try std.testing.expectEqual(@as(u32, 0), zt_engine_empty());
    try std.testing.expectEqual(@as(u32, 0), zt_engine_release(first));
    const second = zt_engine_begin(null, request_bytes_max + 1);
    try std.testing.expectEqual(@as(u32, 2), zt_engine_release(first));
    try std.testing.expectEqualStrings("InputTooLarge", shared_state().error_name);
    try std.testing.expectEqual(@as(usize, 0), zt_engine_result_ptr(second));
    try std.testing.expectEqual(@as(u32, 0), zt_engine_result_len(second));
    try std.testing.expectEqual(@as(u32, 0), zt_engine_release(second));
}

test "native ABI engine: request lengths flags and operation are validated" {
    var request: [request_header_bytes]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    for (0..request.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(request[0..length]));
    }
    _ = try decode_request(&request);
    write_u32(&request, 4, std.math.maxInt(u32));
    try std.testing.expectError(error.InvalidEngineOperation, decode_request(&request));
    write_u32(&request, 4, 1);
    write_u32(&request, 24, 8);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&request));
    write_u32(&request, 24, 0);
    write_u32(&request, 28, std.math.maxInt(u32));
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&request));
}

test "native ABI engine: bounded request decoder fuzzing" {
    try std.testing.fuzz({}, fuzz_request, .{});
}

test "native ABI engine: v2 automatic seed payload preserves full selection trust and addresses" {
    const source = "de";
    const path = "destination";
    const peer = "127.0.0.1:5000";
    const listen = "127.0.0.1:0";
    const bootstrap = "127.0.0.1:4000";
    const root = "der";
    const payload = source ++ path ++ peer ++ listen ++ bootstrap ++ root;
    var bytes: [72 + payload.len]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 17);
    write_u32(&bytes, 12, 30000);
    std.mem.writeInt(u64, bytes[16..24], @as(u64, 1) << 63, .little);
    write_u32(&bytes, 24, 3);
    write_u32(&bytes, 28, source.len);
    write_u32(&bytes, 32, path.len);
    write_u32(&bytes, 36, 21);
    write_u32(&bytes, 40, peer.len);
    write_u32(&bytes, 48, listen.len);
    write_u32(&bytes, 52, 45000);
    write_u32(&bytes, 56, 9000);
    write_u32(&bytes, 60, bootstrap.len);
    write_u32(&bytes, 64, root.len);
    @memcpy(bytes[72..], payload);
    for (0..bytes.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    }
    const request = try decode_request(&bytes);
    const options = request.v2_options orelse return error.TestUnexpectedResult;
    const automatic = options.seed_after_download orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 15), request.operation);
    try std.testing.expectEqual(@as(u32, 21), request.session);
    try std.testing.expectEqualStrings(source, options.torrent);
    try std.testing.expectEqualStrings(path, options.output_path);
    try std.testing.expectEqualStrings(root, options.tls_root_der);
    try std.testing.expectEqual(@as(u64, 1) << 63, options.selected_files.?);
    try std.testing.expectEqual(@as(u16, 5000), options.address.getPort());
    try std.testing.expectEqual(@as(u16, 0), automatic.address.getPort());
    try std.testing.expectEqual(@as(u16, 4000), options.dht_bootstrap.?.getPort());
    try std.testing.expect(options.resume_existing);
    for ([_]usize{ 8, 24, 28, 32, 40, 44, 48, 60, 64, 68 }) |offset| {
        var invalid = bytes;
        write_u32(&invalid, offset, std.math.maxInt(u32));
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(&invalid));
    }
    write_u32(&bytes, 24, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
}

test "native ABI engine: automatic seed start preserves trust and independent bounded address" {
    const uri = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000";
    const path = "destination";
    const bootstrap = "127.0.0.1:4000";
    const root = "der";
    const listen = "127.0.0.1:0";
    const payload = uri ++ path ++ bootstrap ++ root ++ listen;
    var bytes: [64 + payload.len]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 16);
    write_u32(&bytes, 12, 30000);
    write_u32(&bytes, 16, 3000);
    write_u32(&bytes, 20, 3000);
    write_u32(&bytes, 24, 1);
    write_u32(&bytes, 28, uri.len);
    write_u32(&bytes, 32, path.len);
    write_u32(&bytes, 36, 19);
    write_u32(&bytes, 40, @intCast(bootstrap.len));
    write_u32(&bytes, 44, @intCast(root.len));
    write_u32(&bytes, 48, listen.len);
    write_u32(&bytes, 52, 45000);
    write_u32(&bytes, 56, 9000);
    @memcpy(bytes[64..], payload);
    for (0..bytes.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    }
    const request = try decode_request(&bytes);
    const options = request.options;
    const automatic = options.seed_after_download orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), request.operation);
    try std.testing.expectEqual(@as(u32, 19), request.session);
    try std.testing.expectEqualStrings(uri, options.magnet);
    try std.testing.expectEqualStrings(path, options.output_path);
    try std.testing.expectEqualStrings(root, options.tls_root_der);
    try std.testing.expectEqual(@as(u16, 4000), options.dht_bootstrap.?.getPort());
    try std.testing.expect(options.resume_existing);
    try std.testing.expectEqual(@as(u16, 0), automatic.address.getPort());
    try std.testing.expectEqual(@as(u32, 45000), automatic.peer_timeout_ms);
    try std.testing.expectEqual(@as(u32, 9000), automatic.tracker_timeout_ms);
    for ([_]usize{ 8, 24, 28, 32, 40, 44, 48, 60 }) |offset| {
        var invalid = bytes;
        write_u32(&invalid, offset, std.math.maxInt(u32));
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(&invalid));
    }
    for ([_]u32{ 2, 3 }) |flags| {
        write_u32(&bytes, 24, flags);
        const selected = try decode_request(&bytes);
        try std.testing.expectEqual(flags & 1 != 0, selected.options.resume_existing);
        try std.testing.expect(selected.options.transport == .utp);
    }
    write_u32(&bytes, 24, 1);
    bytes[bytes.len - 1] = 'x';
    try std.testing.expectError(error.InvalidListenAddress, decode_request(&bytes));
}

test "native ABI engine: range payloads preserve u64 values and reject trailing data" {
    var request: [65]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 9);
    write_u32(&request, 40, std.math.maxInt(u32));
    std.mem.writeInt(u64, request[48..56], std.math.maxInt(u64), .little);
    std.mem.writeInt(u64, request[56..64], std.math.maxInt(u64), .little);
    for (request_header_bytes..64) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(request[0..length]));
    }
    const decoded = try decode_request(request[0..64]);
    try std.testing.expectEqual(std.math.maxInt(u32), decoded.range.file_index);
    try std.testing.expectEqual(std.math.maxInt(u64), decoded.range.offset_bytes);
    try std.testing.expectEqual(std.math.maxInt(u64), decoded.range.length_bytes);
    try std.testing.expectEqual(@as(usize, 0), decoded.options.output_path.len);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&request));
    write_u32(&request, 44, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(request[0..64]));
    write_u32(&request, 44, 0);
    write_u32(&request, 24, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(request[0..64]));
}

test "native ABI engine: seed request bounds are checked before parsing borrowed fields" {
    const address = "127.0.0.1:0";
    var bytes: [48 + 3 + address.len]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 10);
    write_u32(&bytes, 12, 30000);
    write_u32(&bytes, 28, 2);
    write_u32(&bytes, 32, 1);
    write_u32(&bytes, 40, address.len);
    @memcpy(bytes[48..51], "dex");
    @memcpy(bytes[51..], address);
    for (0..bytes.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    }
    const decoded = try decode_request(&bytes);
    const options = decoded.seed_options orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("de", options.torrent);
    try std.testing.expectEqualStrings("x", options.source_path);
    try std.testing.expectEqual(@as(u16, 0), options.address.getPort());
    try std.testing.expect(!options.announce_trackers);
    write_u32(&bytes, 20, 100);
    write_u32(&bytes, 24, 1);
    const announcing = (try decode_request(&bytes)).seed_options.?;
    try std.testing.expect(announcing.announce_trackers);
    try std.testing.expectEqual(@as(u32, 100), announcing.tracker_timeout_ms);
    for ([_]u32{ 2, 3 }) |flags| {
        write_u32(&bytes, 24, flags);
        const selected = (try decode_request(&bytes)).seed_options.?;
        try std.testing.expect(selected.transport == .utp);
        try std.testing.expectEqual(flags & 1 != 0, selected.announce_trackers);
    }
    write_u32(&bytes, 24, 4);
    try std.testing.expect((try decode_request(&bytes)).seed_options.?.super_seeding);
    write_u32(&bytes, 24, 8);
    try std.testing.expect((try decode_request(&bytes)).seed_options.?.check_full);
    write_u32(&bytes, 24, 16);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 24, 0);
    write_u32(&bytes, 20, 60001);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 20, 0);
    write_u32(&bytes, 16, 129);
    try std.testing.expectError(error.InvalidConnectionLimit, decode_request(&bytes));
    write_u32(&bytes, 16, 0);
    write_u32(&bytes, 28, std.math.maxInt(u32));
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
}

fn fuzz_request(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    var length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        @memset(bytes[0..request_header_bytes], 0);
        @memcpy(bytes[0..4], "ZTE1");
        const operation: u32 = @intCast(smith.index(18));
        write_u32(&bytes, 4, operation);
        write_u32(&bytes, 24, @intCast(smith.index(8)));
        if (operation == 1) {
            const uri_length = smith.index(129);
            const path_length = smith.index(129);
            length = request_header_bytes + uri_length + path_length;
            for (bytes[request_header_bytes..length]) |*byte| byte.* = smith.value(u8);
            write_u32(&bytes, 28, @intCast(uri_length));
            write_u32(&bytes, 32, @intCast(path_length));
        } else if (operation == 16) {
            length = fuzz_auto_seed_request(&bytes, smith);
        } else if (operation == 17) {
            length = fuzz_v2_auto_seed_request(&bytes, smith);
        } else if (operation == 10) {
            const address = "127.0.0.1:0";
            const torrent_length = smith.index(129);
            const path_length = smith.index(65);
            length = 48 + torrent_length + path_length + address.len;
            @memset(bytes[40..length], 'x');
            write_u32(&bytes, 16, @intCast(smith.index(130)));
            write_u32(&bytes, 28, @intCast(torrent_length));
            write_u32(&bytes, 32, @intCast(path_length));
            write_u32(&bytes, 40, address.len);
            write_u32(&bytes, 44, 0);
            @memcpy(bytes[48 + torrent_length + path_length .. length], address);
        } else if (operation == 8 or operation == 9) {
            length = request_header_bytes + 24;
            for (bytes[request_header_bytes..length]) |*byte| byte.* = smith.value(u8);
            if (smith.value(bool)) write_u32(&bytes, 44, 0);
        } else {
            length = request_header_bytes;
        }
    }
    const request = decode_request(bytes[0..length]) catch return;
    try validate_fuzz_request(request, bytes[0..length]);
}

fn validate_fuzz_request(request: Request, bytes: []const u8) !void {
    try std.testing.expect(request.operation <= 22);
    if (request.operation >= 21) {
        const command = request.policy_request orelse return error.InvalidEngineRequest;
        try std.testing.expect(command.priorities.len <= 64);
        try std.testing.expectEqual(request.session, command.session);
        try std.testing.expectEqual(request.handle, command.handle);
        return;
    }
    if (request.operation >= 18) {
        try std.testing.expectEqual(@as(u32, 0), request.handle);
        if (request.listener_options) |options| {
            try std.testing.expectEqual(@as(u32, 18), request.operation);
            try std.testing.expect(options.address_ip4 != null or options.address_ip6 != null);
        } else try std.testing.expect(request.operation >= 19);
        return;
    }
    if (request.v2_options) |options| {
        try std.testing.expect(options.torrent.len <= engine_module.torrent_bytes_max);
        try std.testing.expect(options.output_path.len <= engine_module.path_bytes_max);
        try std.testing.expect(options.tls_root_der.len <= engine_module.tls_root_bytes_max);
        return;
    }
    if (request.seed_options) |options| {
        try std.testing.expect(options.torrent.len <= engine_module.torrent_bytes_max);
        try std.testing.expect(options.source_path.len <= engine_module.path_bytes_max);
        try std.testing.expect(options.connections_limit <= 128);
        return;
    }
    try std.testing.expect(request.options.magnet.len <= 65536);
    try std.testing.expect(request.options.output_path.len <= engine_module.path_bytes_max);
    if (request.options.seed_after_download != null) {
        try std.testing.expectEqual(
            bytes.len - 64 - read_u32(bytes, 40) - read_u32(bytes, 44) - read_u32(bytes, 48),
            request.options.magnet.len + request.options.output_path.len,
        );
        return;
    }
    if (read_u32(bytes, 4) == 11 or read_u32(bytes, 4) == 13) return;
    try std.testing.expectEqual(
        bytes.len - request_header_bytes - @as(usize, if (request.operation >= 8) 24 else 0),
        request.options.magnet.len + request.options.output_path.len,
    );
}

fn fuzz_auto_seed_request(bytes: []u8, smith: *std.testing.Smith) usize {
    const address = "127.0.0.1:0";
    const uri_length = smith.index(129);
    const path_length = smith.index(65);
    const address_start = 64 + uri_length + path_length;
    @memset(bytes[40..64], 0);
    for (bytes[64..address_start]) |*byte| byte.* = smith.value(u8);
    write_u32(bytes, 28, @intCast(uri_length));
    write_u32(bytes, 32, @intCast(path_length));
    write_u32(bytes, 48, address.len);
    write_u32(bytes, 52, 30000);
    write_u32(bytes, 56, 3000);
    @memcpy(bytes[address_start..][0..address.len], address);
    return address_start + address.len;
}

fn fuzz_v2_auto_seed_request(bytes: []u8, smith: *std.testing.Smith) usize {
    const address = "127.0.0.1:0";
    const bootstrap = "127.0.0.1:4000";
    const root = "der";
    const source_length = smith.index(129);
    const path_length = smith.index(65);
    const peer_start = 72 + source_length + path_length;
    const listen_start = peer_start + address.len;
    const bootstrap_start = listen_start + address.len;
    const root_start = bootstrap_start + bootstrap.len;
    @memset(bytes[40..72], 0);
    for (bytes[72..peer_start]) |*byte| byte.* = smith.value(u8);
    if (read_u32(bytes, 24) & 2 != 0)
        std.mem.writeInt(u64, bytes[16..24], smith.value(u64), .little);
    write_u32(bytes, 28, @intCast(source_length));
    write_u32(bytes, 32, @intCast(path_length));
    write_u32(bytes, 40, address.len);
    write_u32(bytes, 48, address.len);
    write_u32(bytes, 52, 30000);
    write_u32(bytes, 56, 3000);
    write_u32(bytes, 60, bootstrap.len);
    write_u32(bytes, 64, root.len);
    @memcpy(bytes[peer_start..listen_start], address);
    @memcpy(bytes[listen_start..bootstrap_start], address);
    @memcpy(bytes[bootstrap_start..root_start], bootstrap);
    @memcpy(bytes[root_start..][0..root.len], root);
    return root_start + root.len;
}

pub fn shutdown_owned(session: u32) error{EngineBusy}!void {
    return shared_state().shutdown_owned(session);
}

test "native ABI engine: owned shutdown respects foreign sessions and held leases" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    try local.engine.init();
    defer local.engine.deinit();
    local.session = 2;
    try local.shutdown_owned(1);
    try std.testing.expect(local.engine.initialized);
    local.owner.store(17, .release);
    try std.testing.expectError(error.EngineBusy, local.shutdown_owned(2));
    try std.testing.expect(local.engine.initialized);
    try std.testing.expectEqual(@as(u32, 17), local.owner.load(.acquire));
    local.owner.store(0, .release);
    try local.shutdown_owned(2);
    try std.testing.expect(!local.engine.initialized);
    try std.testing.expectEqual(@as(usize, 0), local.output_length);
    try local.shutdown_owned(2);
    try local.engine.init();
    local.session = 3;
    try local.shutdown_owned(2);
    try std.testing.expect(local.engine.initialized);
    try local.shutdown_owned(3);
}

fn subscribe_until_exhausted(session: u32) !usize {
    var output: [256]u8 = undefined;
    var count: usize = 0;
    while (count < feed_subscriptions.subscriptions_max) : (count += 1) {
        const command: feeds_abi.Command = .{
            .operation = feeds_abi.operation_subscribe,
            .session = session,
            .payload = "",
        };
        _ = feeds_abi.execute(command, &output) catch |err| switch (err) {
            error.FeedSubscriptionsExhausted => return count,
            else => return err,
        };
    }
    return count;
}

test "native ABI engine: owned shutdown releases staging and feed slots like close" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    try local.engine.init();
    defer local.engine.deinit();
    const abandoned_session: u32 = 0x7fff_0001;
    const next_session: u32 = abandoned_session + 1;
    local.session = abandoned_session;
    local.staging = try torrent_staging.Region.init(std.heap.page_allocator, 64 * 1024);
    const subscribed = try subscribe_until_exhausted(abandoned_session);
    defer feed_subscriptions.release_session(next_session);
    try std.testing.expect(subscribed > 0);
    try std.testing.expectEqual(@as(usize, 0), try subscribe_until_exhausted(next_session));
    try local.shutdown_owned(abandoned_session);
    try std.testing.expect(!local.engine.initialized);
    try std.testing.expectEqual(@as(usize, 0), local.staging.bytes.len);
    try std.testing.expectEqual(subscribed, try subscribe_until_exhausted(next_session));
}

test "native ABI engine: lease generations wrap past the reserved sentinel" {
    try std.testing.expectEqual(@as(u32, 2), lease_next(1));
    try std.testing.expectEqual(@as(u32, 1), lease_next(lease_reserved - 1));
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    try local.engine.init();
    defer local.engine.deinit();
    local.generation = lease_reserved - 2;
    const last = local.begin(null, 0);
    try std.testing.expectEqual(@as(u32, lease_reserved - 1), last);
    try std.testing.expectEqual(@as(u32, 0), local.begin(null, 0));
    try std.testing.expect(local.owner.cmpxchgStrong(last, 0, .release, .monotonic) == null);
    const wrapped = local.begin(null, 0);
    try std.testing.expectEqual(@as(u32, 1), wrapped);
    try std.testing.expect(!local.valid(last));
    try std.testing.expect(local.valid(wrapped));
    try std.testing.expect(local.owner.cmpxchgStrong(wrapped, 0, .release, .monotonic) == null);
}

test "native ABI engine: immediate begin returns no lease while the ticker holds calls" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    try local.engine.init();
    defer local.engine.deinit();
    const generation_before = local.generation;
    try std.testing.expect(local.engine.try_lock_calls());
    try std.testing.expectEqual(@as(u32, 0), local.begin_waiting(null, 0, .immediate));
    try std.testing.expectEqual(@as(u32, 0), local.owner.load(.acquire));
    try std.testing.expectEqual(generation_before, local.generation);
    local.engine.unlock_calls();
    const lease = local.begin_waiting(null, 0, .immediate);
    try std.testing.expect(lease != 0);
    try std.testing.expectEqual(lease, local.owner.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), local.status);
    try std.testing.expect(local.engine.try_lock_calls());
    local.engine.unlock_calls();
    local.owner.store(0, .release);
}

test "native ABI engine: bounded DHT bootstrap request normalizes to start" {
    const uri = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567";
    const path = "output";
    const address = "127.0.0.1:6881";
    var bytes: [256]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 11);
    write_u32(&bytes, 12, 5000);
    write_u32(&bytes, 16, 2000);
    write_u32(&bytes, 20, 1000);
    write_u32(&bytes, 28, uri.len);
    write_u32(&bytes, 32, path.len);
    write_u32(&bytes, 36, 17);
    write_u32(&bytes, 40, address.len);
    @memcpy(bytes[48..][0..uri.len], uri);
    @memcpy(bytes[48 + uri.len ..][0..path.len], path);
    @memcpy(bytes[48 + uri.len + path.len ..][0..address.len], address);
    const length = 48 + uri.len + path.len + address.len;
    const request = try decode_request(bytes[0..length]);
    try std.testing.expectEqual(@as(u32, 1), request.operation);
    try std.testing.expectEqual(@as(u32, 17), request.session);
    try std.testing.expectEqualStrings(uri, request.options.magnet);
    try std.testing.expectEqualStrings(path, request.options.output_path);
    try std.testing.expectEqual(@as(u16, 6881), request.options.dht_bootstrap.?.getPort());
    for (0..length) |prefix| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..prefix]));
    }
    write_u32(&bytes, 44, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    write_u32(&bytes, 44, 0);
    write_u32(&bytes, 40, 129);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    write_u32(&bytes, 40, address.len);
    bytes[48 + uri.len + path.len] = 'x';
    try std.testing.expectError(error.InvalidDhtBootstrap, decode_request(bytes[0..length]));
}

test "native ABI engine: DHT seed request has independent bounded bootstrap" {
    const address = "127.0.0.1:0";
    const bootstrap = "127.0.0.1:6881";
    var bytes: [56 + 3 + address.len + bootstrap.len]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 12);
    write_u32(&bytes, 12, 30000);
    write_u32(&bytes, 28, 2);
    write_u32(&bytes, 32, 1);
    write_u32(&bytes, 36, 17);
    write_u32(&bytes, 40, address.len);
    write_u32(&bytes, 48, bootstrap.len);
    write_u32(&bytes, 52, 500);
    @memcpy(bytes[56..59], "dex");
    @memcpy(bytes[59..][0..address.len], address);
    @memcpy(bytes[59 + address.len ..], bootstrap);
    for (0..bytes.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    }
    const decoded = try decode_request(&bytes);
    try std.testing.expectEqual(@as(u32, 10), decoded.operation);
    try std.testing.expectEqual(@as(u32, 17), decoded.session);
    const options = decoded.seed_options orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("de", options.torrent);
    try std.testing.expectEqualStrings("x", options.source_path);
    try std.testing.expectEqual(@as(u16, 0), options.address.getPort());
    try std.testing.expectEqual(@as(u16, 6881), options.dht_bootstrap.?.getPort());
    try std.testing.expectEqual(@as(u32, 500), options.dht_timeout_ms);
    write_u32(&bytes, 44, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 44, 0);
    for ([_]u32{ 0, 129, std.math.maxInt(u32) }) |length| {
        write_u32(&bytes, 48, length);
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    }
    write_u32(&bytes, 48, bootstrap.len);
    bytes[59 + address.len] = 'x';
    try std.testing.expectError(error.InvalidDhtBootstrap, decode_request(&bytes));
}

test "native ABI engine: ZTS7 keeps transfer tracker and DHT errors independent" {
    const monitor_module = @import("../session/seed_monitor.zig");
    var monitor: monitor_module.Monitor = .{};
    try monitor.received(testing_io, 9007199254740993);
    try monitor.dht.begin_lookup();
    try monitor.dht.failed(error.DhtAnnounceRejected);
    try monitor.tracker.failed(error.Timeout);
    const value = engine_module.Snapshot{
        .handle = 9,
        .state = .failed,
        .progress = .{
            .phase = .seeding,
            .total_bytes = 1,
            .verified_bytes = 1,
            .written_bytes = 0,
            .piece_count = 1,
            .output_opened = false,
        },
        .error_name = "InputTooLarge",
        .mode = .seed,
        .network = monitor.snapshot(),
    };
    shared_state().encode(value);
    const transfer_error = "InputTooLarge";
    const tracker_error = "Timeout";
    const dht_error = "DhtAnnounceRejected";
    const tracker_start = result_header_bytes + transfer_error.len;
    const dht_start = tracker_start + tracker_error.len;
    try std.testing.expectEqualStrings("ZTS7", shared_state().output[0..4]);
    const encoded_transfer_error = shared_state().output[result_header_bytes..tracker_start];
    try std.testing.expectEqualStrings(transfer_error, encoded_transfer_error);
    try std.testing.expectEqual(
        @as(u64, 9007199254740993),
        std.mem.readInt(u64, shared_state().output[164..172], .little),
    );
    try std.testing.expectEqualStrings(tracker_error, shared_state().output[tracker_start..dht_start]);
    try std.testing.expectEqualStrings(dht_error, shared_state().output[dht_start..state.output_length]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(&shared_state().output, 136));
    try std.testing.expectEqual(@as(u32, 1), read_u32(&shared_state().output, 140));
    try std.testing.expectEqual(@as(u32, 0), read_u32(&shared_state().output, 144));
    try std.testing.expectEqual(@as(u32, 1), read_u32(&shared_state().output, 148));
    try std.testing.expectEqual(@as(u32, 124), read_u32(&shared_state().output, 152));
    try std.testing.expectEqual(@as(u32, 0), read_u32(&shared_state().output, 180));
    shared_state().encode(null);
    try std.testing.expectEqual(@as(usize, result_header_bytes), shared_state().output_length);
    for (shared_state().output[8..result_header_bytes]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
}

test "native ABI engine: TLS trust payload is bounded and composes with DHT" {
    var request: [48 + 2 + 11 + 3]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 13);
    write_u32(&request, 28, 1);
    write_u32(&request, 32, 1);
    write_u32(&request, 40, 11);
    write_u32(&request, 44, 3);
    @memcpy(request[48..], "mx127.0.0.1:1der");
    const parsed = try decode_request(&request);
    try std.testing.expectEqual(@as(u32, 1), parsed.operation);
    try std.testing.expectEqualStrings("der", parsed.options.tls_root_der);
    try std.testing.expectEqual(@as(u16, 1), parsed.options.dht_bootstrap.?.getPort());
    for (0..request.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(request[0..length]));
    }
    write_u32(&request, 44, engine_module.tls_root_bytes_max + 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&request));
    write_u32(&request, 44, 0);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&request));
}

test "native ABI engine: TLS seed extension retains old operation and rejects reserved data" {
    var request: [64 + 1 + 11 + 3]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 14);
    write_u32(&request, 32, 1);
    write_u32(&request, 40, 11);
    write_u32(&request, 52, 3000);
    write_u32(&request, 56, 3);
    @memcpy(request[64..], "x127.0.0.1:0der");
    const parsed = try decode_request(&request);
    try std.testing.expectEqual(@as(u32, 10), parsed.operation);
    try std.testing.expectEqualStrings("der", parsed.seed_options.?.tls_root_der);
    try std.testing.expect(parsed.seed_options.?.dht_bootstrap == null);
    for (0..request.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(request[0..length]));
    }
    write_u32(&request, 60, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&request));
}

test "native ABI engine: v2 start request bounds address and preserves input slices" {
    var bytes: [48 + 1 + 1 + 11]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 15);
    write_u32(&bytes, 12, 30000);
    write_u32(&bytes, 28, 1);
    write_u32(&bytes, 32, 1);
    write_u32(&bytes, 36, 8);
    write_u32(&bytes, 40, 11);
    @memcpy(bytes[48..], "dx127.0.0.1:1");
    const parsed = try decode_request(&bytes);
    try std.testing.expectEqual(@as(u32, 15), parsed.operation);
    try std.testing.expectEqual(@as(u32, 8), parsed.session);
    try std.testing.expectEqualStrings("d", parsed.v2_options.?.torrent);
    try std.testing.expectEqualStrings("x", parsed.v2_options.?.output_path);
    for (0..bytes.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    }
    write_u32(&bytes, 44, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
}

test "native ABI engine: metadata dispatch preserves full v2 hash private flag and lease errors" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    local.session = 7;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try local.engine.init();
    defer local.engine.deinit();
    var parent: [engine_module.path_bytes_max]u8 = undefined;
    var path: [engine_module.path_bytes_max]u8 = undefined;
    const parent_length = try temporary.dir.realPath(testing_io, &parent);
    const output = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..parent_length]});
    const source = "d4:infod9:file treed5:emptyd0:d6:lengthi0eeee12:meta versioni2e" ++
        "4:name1:t12:piece lengthi16384e7:privatei1ee12:piece layersdee";
    const handle = try local.engine.start_v2(.{
        .torrent = source,
        .address = .{ .ip4 = .loopback(1) },
        .output_path = output,
    });
    var request: [request_header_bytes]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 7);
    write_u32(&request, 8, handle);
    write_u32(&request, 36, local.session);
    const lease = local.begin(&request, request.len);
    try std.testing.expect(lease != 0);
    try std.testing.expectEqual(@as(u32, 0), local.status);
    try std.testing.expectEqualStrings("ZTM2", local.output[0..4]);
    try std.testing.expectEqual(@as(u32, 3), read_u32(&local.output, 12));
    try std.testing.expectEqualStrings(source, local.output[24..][0..source.len]);
    const record_start = 24 + source.len;
    try std.testing.expectEqualStrings("ZT02", local.output[record_start..][0..4]);
    const torrent = try local.engine.metadata_v2(handle);
    try std.testing.expectEqualSlices(
        u8,
        &torrent.info_hash,
        local.output[record_start + 40 ..][0..32],
    );
    local.owner.store(0, .release);
    try local.engine.remove(handle);
    _ = local.begin(&request, request.len);
    try std.testing.expectEqualStrings("InvalidTransferHandle", local.error_name);
    try std.testing.expectEqual(@as(usize, 0), local.output_length);
}

test "native ABI engine: v2 selected mask retains bit63 empty and resume flags" {
    var bytes: [61]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 15);
    write_u32(&bytes, 12, 30000);
    write_u32(&bytes, 28, 1);
    write_u32(&bytes, 32, 1);
    write_u32(&bytes, 40, 11);
    @memcpy(bytes[48..], "dx127.0.0.1:1");
    for (0..8) |flag| {
        write_u32(&bytes, 24, @intCast(flag));
        const options = (try decode_request(&bytes)).v2_options.?;
        try std.testing.expectEqual(flag & 1 != 0, options.resume_existing);
        try std.testing.expectEqual(flag & 4 != 0, options.transport == .utp);
        try std.testing.expectEqual(
            @as(?u64, if (flag & 2 != 0) 0 else null),
            options.selected_files,
        );
    }
    const mask: u64 = (@as(u64, 1) << 63) | 1;
    std.mem.writeInt(u64, bytes[16..24], mask, .little);
    try std.testing.expectEqual(mask, (try decode_request(&bytes)).v2_options.?.selected_files.?);
    write_u32(&bytes, 24, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 24, 4);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
}

test "native ABI engine: v2 selection words carry add-time selections past 64 files" {
    var bytes: [61 + 16]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 15);
    write_u32(&bytes, 12, 30000);
    write_u32(&bytes, 24, 2 | 64);
    write_u32(&bytes, 28, 1);
    write_u32(&bytes, 32, 1);
    write_u32(&bytes, 40, 11);
    write_u32(&bytes, 44, 2);
    @memcpy(bytes[48..61], "dx127.0.0.1:1");
    std.mem.writeInt(u64, bytes[61..69], 1, .little);
    std.mem.writeInt(u64, bytes[69..77], @as(u64, 1) << 6, .little);
    const request = try decode_request(&bytes);
    const options = request.v2_options.?;
    try std.testing.expectEqual(@as(?u64, null), options.selected_files);
    try std.testing.expectEqual(@as(?[]const u64, null), options.selected_set);
    try std.testing.expectEqualStrings("127.0.0.1:1", bytes[50..61]);
    var words: [engine_module.v2_selection_words_max]u64 = undefined;
    const decoded = copy_selection_words(request.v2_selection_words, &words);
    try std.testing.expectEqualSlices(u64, &.{ 1, @as(u64, 1) << 6 }, decoded);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..69]));
    std.mem.writeInt(u64, bytes[16..24], 1, .little);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    std.mem.writeInt(u64, bytes[16..24], 0, .little);
    write_u32(&bytes, 24, 64);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 24, 2);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 24, 2 | 64);
    write_u32(&bytes, 44, 0);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..61]));
    write_u32(&bytes, 44, engine_module.v2_selection_words_max + 1);
    try std.testing.expectError(error.TooManyFiles, decode_request(&bytes));
}

fn listener_request(
    output: []u8,
    operation: u32,
    session: u32,
    address: []const u8,
    path: []const u8,
) []u8 {
    const bytes = output[0 .. request_header_bytes + address.len + path.len];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, operation);
    write_u32(bytes, 12, @intCast(address.len));
    write_u32(bytes, 20, @intCast(path.len));
    write_u32(bytes, 36, session);
    @memcpy(bytes[40..][0..address.len], address);
    @memcpy(bytes[40 + address.len ..], path);
    return bytes;
}

test "native ABI engine: listener dispatch preserves sessions and close owns shutdown" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    local.session = 7;
    try local.engine.init();
    defer local.engine.deinit();
    var storage: [256]u8 = undefined;
    const start = listener_request(&storage, 18, 7, "127.0.0.1:0", "");
    try local.execute(start.ptr, start.len);
    try std.testing.expectEqualStrings("ZTD1", local.output[0..4]);
    try std.testing.expectEqual(@as(u32, 2), read_u32(&local.output, 8));
    const bound_port = read_u32(&local.output, 16);
    try std.testing.expect(bound_port != 0);
    try std.testing.expectError(
        error.DhtListenerAlreadyRunning,
        local.execute(start.ptr, start.len),
    );
    const stale = listener_request(&storage, 19, 6, "", "");
    try std.testing.expectError(error.InvalidEngineSession, local.execute(stale.ptr, stale.len));
    const snapshot = listener_request(&storage, 19, 7, "", "");
    try local.execute(snapshot.ptr, snapshot.len);
    try std.testing.expectEqual(bound_port, read_u32(&local.output, 16));
    const stop = listener_request(&storage, 20, 7, "", "");
    try local.execute(stop.ptr, stop.len);
    try std.testing.expectEqual(@as(u32, 0), read_u32(&local.output, 8));
    try local.execute(stop.ptr, stop.len);
    const close = listener_request(&storage, 6, 7, "", "");
    try local.execute(close.ptr, close.len);
    try std.testing.expectEqualStrings("ZTS7", local.output[0..4]);
    try std.testing.expect(!local.engine.initialized);
}

test "native ABI engine: save state carries the running DHT node state before close" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    local.session = 7;
    try local.engine.init();
    defer local.engine.deinit();
    var storage: [request_header_bytes + 128]u8 = undefined;
    const start = listener_request(&storage, 18, 7, "127.0.0.1:0", "");
    try local.execute(start.ptr, start.len);
    const node_id = local.output[40..60].*;
    const save = listener_request(&storage, settings_abi.operation_save_state, 7, "", "");
    const prefix = "d9:dht stated7:node-id20:";
    const saved = for (0..400) |_| {
        try local.execute(save.ptr, save.len);
        try std.testing.expectEqualStrings("ZTSS", local.output[0..4]);
        const length = read_u32(&local.output, 12);
        const current = local.output[settings_abi.output_header_bytes..][0..length];
        if (std.mem.startsWith(u8, current, prefix)) break current;
        try std.testing.expect(std.mem.indexOf(u8, current, "8:settingsd") != null);
        try local.engine.runtime.io().sleep(.fromMilliseconds(5), .awake);
    } else return error.DhtStateNotPublished;
    try std.testing.expectEqualSlices(u8, &node_id, saved[25..45]);
    const close = listener_request(&storage, 6, 7, "", "");
    try local.execute(close.ptr, close.len);
    try std.testing.expect(!local.engine.initialized);
    try std.testing.expectError(error.EngineClosed, local.execute(close.ptr, close.len));
}

test "native ABI engine: v1 transport flags preserve resume across all start variants" {
    for ([_]u32{ 1, 11, 13 }) |operation| {
        var bytes: [64]u8 = @splat(0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, operation);
        write_u32(&bytes, 28, 1);
        write_u32(&bytes, 32, 1);
        const header: usize = if (operation == 1) 40 else 48;
        const bootstrap = if (operation == 1) "" else "127.0.0.1:1";
        const root = if (operation == 13) "der" else "";
        if (operation != 1) {
            write_u32(&bytes, 40, @intCast(bootstrap.len));
            write_u32(&bytes, 44, @intCast(root.len));
        }
        @memcpy(bytes[header..][0..2], "mx");
        @memcpy(bytes[header + 2 ..][0..bootstrap.len], bootstrap);
        @memcpy(bytes[header + 2 + bootstrap.len ..][0..root.len], root);
        const length = header + 2 + bootstrap.len + root.len;
        for (0..128) |flags| {
            if (flags & 8 != 0 or flags & 66 == 66) continue;
            write_u32(&bytes, 24, @intCast(flags));
            const request = try decode_request(bytes[0..length]);
            try std.testing.expectEqual(flags & 1 != 0, request.options.resume_existing);
            try std.testing.expectEqual(flags & 2 != 0, request.options.transport == .utp);
            try std.testing.expectEqual(flags & 64 != 0, request.options.transport_fallback);
            try std.testing.expectEqual(flags & 4 != 0, request.options.dynamic_selection);
            try std.testing.expectEqual(flags & 16 != 0, request.options.defer_storage);
            try std.testing.expectEqual(flags & 32 != 0, request.options.keep_discovering);
            for (0..length) |prefix| {
                try std.testing.expectError(
                    error.InvalidEngineRequest,
                    decode_request(bytes[0..prefix]),
                );
            }
        }
        for ([_]u32{ 8, 66, 128, 0xffffffff }) |flags| {
            write_u32(&bytes, 24, flags);
            try std.testing.expectError(
                error.InvalidEngineRequest,
                decode_request(bytes[0..length]),
            );
        }
    }
}

test "native ABI engine: controls cannot select a transport or resume flag" {
    var bytes: [64]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    for ([_]u32{ 0, 2, 3, 4, 5, 6, 7, 8, 9 }) |operation| {
        write_u32(&bytes, 4, operation);
        const length: usize = if (operation >= 8) 64 else 40;
        for ([_]u32{ 1, 2, 3 }) |flags| {
            write_u32(&bytes, 24, flags);
            try std.testing.expectError(
                error.InvalidEngineRequest,
                decode_request(bytes[0..length]),
            );
        }
    }
}

test "native ABI engine: automatic v1 service preserves all dynamic and transport flags" {
    const address = "127.0.0.1:0";
    var bytes: [96]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 16);
    write_u32(&bytes, 28, 1);
    write_u32(&bytes, 32, 1);
    write_u32(&bytes, 48, address.len);
    @memcpy(bytes[64..66], "mx");
    @memcpy(bytes[66..][0..address.len], address);
    const length = 66 + address.len;
    for (0..128) |flags| {
        if (flags & 8 != 0 or flags & 66 == 66) continue;
        write_u32(&bytes, 24, @intCast(flags));
        const request = try decode_request(bytes[0..length]);
        try std.testing.expectEqual(flags & 1 != 0, request.options.resume_existing);
        try std.testing.expectEqual(flags & 2 != 0, request.options.transport == .utp);
        try std.testing.expectEqual(flags & 64 != 0, request.options.transport_fallback);
        try std.testing.expectEqual(flags & 4 != 0, request.options.dynamic_selection);
        try std.testing.expectEqual(flags & 16 != 0, request.options.defer_storage);
        try std.testing.expectEqual(flags & 32 != 0, request.options.keep_discovering);
        try std.testing.expect(request.options.seed_after_download != null);
        for (0..length) |prefix| try std.testing.expectError(
            error.InvalidEngineRequest,
            decode_request(bytes[0..prefix]),
        );
    }
    for ([_]u32{ 8, 66, 128, 0xffffffff }) |flags| {
        write_u32(&bytes, 24, flags);
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    }
}

test "native ABI engine: seed transport and announcements retain every header and bound" {
    const address = "127.0.0.1:0";
    const bootstrap = "127.0.0.1:1";
    for ([_]u32{ 10, 12, 14 }) |operation| {
        var bytes: [128]u8 = @splat(0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, operation);
        write_u32(&bytes, 12, 30000);
        write_u32(&bytes, 28, 2);
        write_u32(&bytes, 32, 1);
        write_u32(&bytes, 36, 7);
        write_u32(&bytes, 40, address.len);
        const header: usize = if (operation == 10) 48 else if (operation == 12) 56 else 64;
        @memcpy(bytes[header..][0..3], "dex");
        @memcpy(bytes[header + 3 ..][0..address.len], address);
        var length = header + 3 + address.len;
        if (operation != 10) {
            write_u32(&bytes, 48, bootstrap.len);
            write_u32(&bytes, 52, 3000);
            @memcpy(bytes[length..][0..bootstrap.len], bootstrap);
            length += bootstrap.len;
        }
        if (operation == 14) {
            write_u32(&bytes, 56, 3);
            @memcpy(bytes[length..][0..3], "der");
            length += 3;
        }
        for (0..16) |flags| {
            write_u32(&bytes, 24, @intCast(flags));
            const request = try decode_request(bytes[0..length]);
            const options = request.seed_options orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(flags & 1 != 0, options.announce_trackers);
            try std.testing.expectEqual(flags & 2 != 0, options.transport == .utp);
            try std.testing.expectEqual(flags & 4 != 0, options.super_seeding);
            try std.testing.expectEqual(flags & 8 != 0, options.check_full);
            try std.testing.expect(!options.transport_auto);
            try std.testing.expectEqual(@as(u32, 7), request.session);
            try std.testing.expectEqualStrings("de", options.torrent);
            for (0..length) |prefix| {
                try std.testing.expectError(
                    error.InvalidEngineRequest,
                    decode_request(bytes[0..prefix]),
                );
            }
        }
        write_u32(&bytes, 24, 65);
        const automatic = (try decode_request(bytes[0..length])).seed_options.?;
        try std.testing.expect(automatic.transport_auto and automatic.transport == .tcp);
        for ([_]u32{ 16, 32, 66, 128, 0xffffffff }) |flags| {
            write_u32(&bytes, 24, flags);
            try std.testing.expectError(
                error.InvalidEngineRequest,
                decode_request(bytes[0..length]),
            );
        }
    }
}

test "native ABI engine: v2 transport preserves selected bit63 and all resume combinations" {
    const peer = "127.0.0.1:1";
    const listen = "127.0.0.1:0";
    for ([_]u32{ 15, 17 }) |operation| {
        var bytes: [128]u8 = @splat(0);
        const header: usize = if (operation == 15) 48 else 72;
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, operation);
        write_u32(&bytes, 12, 30000);
        write_u32(&bytes, 28, 1);
        write_u32(&bytes, 32, 1);
        write_u32(&bytes, 36, 7);
        write_u32(&bytes, 40, peer.len);
        @memcpy(bytes[header..][0..2], "dx");
        @memcpy(bytes[header + 2 ..][0..peer.len], peer);
        var length = header + 2 + peer.len;
        if (operation == 17) {
            write_u32(&bytes, 48, listen.len);
            write_u32(&bytes, 52, 30000);
            write_u32(&bytes, 56, 3000);
            @memcpy(bytes[length..][0..listen.len], listen);
            length += listen.len;
        }
        for (0..64) |flags| {
            const mask: u64 = if (flags & 2 != 0) (@as(u64, 1) << 63) | 1 else 0;
            std.mem.writeInt(u64, bytes[16..24], mask, .little);
            write_u32(&bytes, 24, @intCast(flags));
            const request = try decode_request(bytes[0..length]);
            const options = request.v2_options orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(flags & 1 != 0, options.resume_existing);
            try std.testing.expectEqual(flags & 4 != 0, options.transport == .utp);
            try std.testing.expectEqual(flags & 8 != 0, options.dynamic_selection);
            try std.testing.expectEqual(flags & 16 != 0, options.defer_storage);
            try std.testing.expectEqual(flags & 32 != 0, options.keep_discovering);
            try std.testing.expectEqual(
                if (flags & 2 != 0) mask else @as(?u64, null),
                options.selected_files,
            );
            try std.testing.expectEqual(@as(u32, 7), request.session);
            for (0..length) |prefix| {
                try std.testing.expectError(
                    error.InvalidEngineRequest,
                    decode_request(bytes[0..prefix]),
                );
            }
        }
        for ([_]u32{ 8, 64, 0xffffffff }) |flags| {
            if (flags == 8) continue;
            write_u32(&bytes, 24, flags);
            try std.testing.expectError(
                error.InvalidEngineRequest,
                decode_request(bytes[0..length]),
            );
        }
    }
}

test "native ABI stream reservations: every command rejects short trailing and reserved fields" {
    for (23..29) |operation| {
        var bytes: [65]u8 = @splat(0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, @intCast(operation));
        write_u32(&bytes, 8, 2);
        write_u32(&bytes, 36, 17);
        std.mem.writeInt(u64, bytes[16..24], 9007199254740993, .little);
        const length: usize = if (operation == 28) 64 else 48;
        const request = try decode_request(bytes[0..length]);
        try std.testing.expectEqual(@as(u32, @intCast(operation)), request.operation);
        try std.testing.expectEqual(@as(u32, 17), request.session);
        for (0..length) |prefix| {
            try std.testing.expectError(
                error.InvalidEngineRequest,
                decode_request(bytes[0..prefix]),
            );
        }
        try std.testing.expectError(
            error.InvalidEngineRequest,
            decode_request(bytes[0 .. length + 1]),
        );
        for ([_]usize{ 12, 24, 28, 32, 40, 44 }) |offset| {
            if (operation == 23 and offset != 44) continue;
            if (operation == 28 and (offset == 24 or offset == 28)) continue;
            write_u32(&bytes, offset, 1);
            try std.testing.expectError(
                error.InvalidEngineRequest,
                decode_request(bytes[0..length]),
            );
            write_u32(&bytes, offset, 0);
        }
    }
}

test "native ABI stream reservations: reserve and read retain all unsigned request fields" {
    var bytes: [64]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 23);
    write_u32(&bytes, 12, 63);
    write_u32(&bytes, 32, 16777216);
    write_u32(&bytes, 40, 300000);
    std.mem.writeInt(u64, bytes[16..24], 9007199254740993, .little);
    std.mem.writeInt(u64, bytes[24..32], 9007199254740995, .little);
    const range = (try decode_request(bytes[0..48])).reservation_options.?;
    try std.testing.expectEqual(@as(u32, 63), range.file_index);
    try std.testing.expectEqual(@as(u64, 9007199254740993), range.offset_bytes);
    try std.testing.expectEqual(@as(u64, 9007199254740995), range.length_bytes);
    try std.testing.expectEqual(@as(u32, 16777216), range.lookahead_bytes);
    try std.testing.expectEqual(@as(u32, 300000), range.ttl_ms);
    write_u32(&bytes, 4, 28);
    write_u32(&bytes, 12, 0);
    write_u32(&bytes, 32, 0);
    write_u32(&bytes, 40, 0);
    std.mem.writeInt(u64, bytes[48..56], std.math.maxInt(u64), .little);
    std.mem.writeInt(u64, bytes[56..64], 65536, .little);
    const read = (try decode_request(&bytes)).reserved_read.?;
    try std.testing.expectEqual(range.offset_bytes, read.reservation);
    try std.testing.expectEqual(range.length_bytes, read.fence);
    try std.testing.expectEqual(std.math.maxInt(u64), read.offset_bytes);
    try std.testing.expectEqual(@as(u64, 65536), read.length_bytes);
}

test "native ABI stream reservations: replies encode stable envelopes and complete diagnostics" {
    defer shared_state().output_length = 0;
    shared_state().encode_reservation(2, .{
        .token = 9007199254740993,
        .revision = 9007199254740995,
        .applied_revision = 9007199254740996,
        .expires_ms = std.math.maxInt(i64),
        .file_index = 63,
        .required_first_piece = 2,
        .required_end_piece = 3,
        .urgent_first_piece = 1,
        .urgent_end_piece = 65536,
        .offset_bytes = 9007199254740993,
        .length_bytes = 7,
        .status = .failed,
        .failure = error.NoSpaceLeft,
    });
    try std.testing.expectEqual(@as(usize, 96), shared_state().output_length);
    try std.testing.expectEqualStrings("ZRS1", shared_state().output[0..4]);
    try std.testing.expectEqual(@as(u32, 2), read_u32(&shared_state().output, 8));
    try std.testing.expectEqual(@as(u32, 63), read_u32(&shared_state().output, 12));
    try std.testing.expectEqual(
        @as(u64, 9007199254740993),
        std.mem.readInt(u64, shared_state().output[16..24], .little),
    );
    try std.testing.expectEqual(@as(u64, 0), std.mem.readInt(u64, shared_state().output[88..96], .little));
    try std.testing.expectEqual(
        @backingInt(errors.Code.NoSpaceLeft) + 1,
        read_u32(&shared_state().output, 84),
    );
    shared_state().encode_fence(2, .{
        .ticket = 9007199254740994,
        .owner_reservation = 9007199254740993,
        .revision = 9007199254740995,
        .status = .failed,
        .failure = error.StorageFlushFailed,
    });
    try std.testing.expectEqual(@as(usize, 48), shared_state().output_length);
    try std.testing.expectEqualStrings("ZRF1", shared_state().output[0..4]);
    try std.testing.expectEqual(@as(u32, 3), read_u32(&shared_state().output, 12));
    try std.testing.expectEqual(@as(u32, 0), read_u32(&shared_state().output, 44));
    try std.testing.expectEqual(
        @backingInt(errors.Code.StorageFlushFailed) + 1,
        read_u32(&shared_state().output, 40),
    );
}

test "native ABI availability: opcode admits strict header without extra payload" {
    var request: [40]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 29);
    write_u32(&request, 8, 7);
    write_u32(&request, 36, 11);
    const value = try decode_request(&request);
    try std.testing.expectEqual(@as(u32, 29), value.operation);
    try std.testing.expectEqual(@as(u32, 7), value.handle);
    try std.testing.expectEqual(@as(u32, 11), value.session);
}

test "native ABI availability: paused bitmap session guards and failure invalidation" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    try local.engine.allocate_slots(.{});
    defer local.engine.free_slots();
    local.engine.initialized = true;
    local.session = 11;
    const slot = try local.engine.commit_slot();
    slot.state = .paused;
    local.engine.index_handle(slot, 7);
    var request: [40]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 29);
    write_u32(&request, 8, 7);
    write_u32(&request, 36, 11);
    _ = local.begin(&request, request.len);
    try std.testing.expectEqualStrings("MetadataNotReady", local.error_name);
    try std.testing.expectEqual(@as(usize, 0), local.output_length);
    local.owner.store(0, .release);
    const hashes: [40]u8 = @splat(0);
    slot.live.publish_metadata(.{
        .source = &hashes,
        .files = &.{},
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = hashes.len },
        .length_bytes = 5,
        .piece_length_bytes = 4,
        .info_hash = @splat(0),
    });
    try slot.live.publish_verified(&.{0x40});
    _ = local.begin(&request, request.len);
    try std.testing.expectEqual(@as(u32, 0), local.status);
    try std.testing.expectEqual(@as(usize, 49), local.output_length);
    try std.testing.expectEqualStrings("ZTA1", local.output[0..4]);
    try std.testing.expectEqual(@as(u8, 0x40), local.output[48]);
    try std.testing.expectEqual(@as(u32, 0), read_u32(&local.output, 28));
    try std.testing.expectEqual(@as(u64, 1), std.mem.readInt(u64, local.output[40..48], .little));
    local.owner.store(0, .release);
    write_u32(&request, 36, 12);
    _ = local.begin(&request, request.len);
    try std.testing.expectEqualStrings("InvalidEngineSession", local.error_name);
    try std.testing.expectEqual(@as(usize, 0), local.output_length);
    local.owner.store(0, .release);
    write_u32(&request, 36, 11);
    write_u32(&request, 8, 8);
    _ = local.begin(&request, request.len);
    try std.testing.expectEqualStrings("InvalidTransferHandle", local.error_name);
    try std.testing.expectEqual(@as(usize, 0), local.output_length);
    try std.testing.expectError(error.OverlappingBuffers, local.engine.availability(
        7,
        std.mem.asBytes(&local.engine.slots[0]),
    ));
}

test "native ABI torrent export: export opcode admits a strict existing handle" {
    var request: [40]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 30);
    write_u32(&request, 8, 7);
    write_u32(&request, 36, 11);
    const decoded = try decode_request(&request);
    try std.testing.expectEqual(@as(u32, 30), decoded.operation);
    try std.testing.expectEqual(@as(u32, 7), decoded.handle);
}

test "native ABI engine: live peer admission validates numeric address and exact payload" {
    for ([_][]const u8{ "127.0.0.1:1234", "[::1]:1234" }) |address| {
        var bytes: [request_header_bytes + 128]u8 = @splat(0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, 34);
        write_u32(&bytes, 8, 2);
        write_u32(&bytes, 12, @intCast(address.len));
        write_u32(&bytes, 36, 7);
        @memcpy(bytes[request_header_bytes..][0..address.len], address);
        const length = request_header_bytes + address.len;
        const request = try decode_request(bytes[0..length]);
        try std.testing.expectEqual(@as(u16, 1234), request.peer_address.?.getPort());
        try std.testing.expectEqual(@as(u32, 2), request.handle);
        try std.testing.expectEqual(@as(u32, 7), request.session);
        for (0..length) |prefix| try std.testing.expectError(
            error.InvalidEngineRequest,
            decode_request(bytes[0..prefix]),
        );
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0 .. length + 1]));
        for ([_]usize{ 16, 20, 24, 28, 32 }) |offset| {
            write_u32(&bytes, offset, 1);
            try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
            write_u32(&bytes, offset, 0);
        }
    }
    for ([_][]const u8{ "localhost:1234", "127.0.0.1:65536", "::1" }) |address| {
        var bytes: [request_header_bytes + 128]u8 = @splat(0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, 34);
        write_u32(&bytes, 12, @intCast(address.len));
        @memcpy(bytes[request_header_bytes..][0..address.len], address);
        try std.testing.expectError(
            error.InvalidEngineRequest,
            decode_request(bytes[0 .. request_header_bytes + address.len]),
        );
    }
}

test "native ABI engine: live peer admission rejects zero and omitted ports" {
    for ([_][]const u8{ "127.0.0.1", "127.0.0.1:0", "[::1]", "[::1]:0" }) |address| {
        var bytes: [request_header_bytes + 128]u8 = @splat(0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, 34);
        write_u32(&bytes, 12, @intCast(address.len));
        @memcpy(bytes[request_header_bytes..][0..address.len], address);
        try std.testing.expectError(
            error.InvalidPort,
            decode_request(bytes[0 .. request_header_bytes + address.len]),
        );
    }
}

test "torrent limits ABI: signed limits decode and hostile fields are rejected" {
    var bytes: [41]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, operation_set_torrent_limits);
    std.mem.writeInt(i32, bytes[12..16], 40, .little);
    std.mem.writeInt(i32, bytes[16..20], -1, .little);
    const request = try decode_request(bytes[0..40]);
    try std.testing.expectEqual(@as(i32, 40), request.torrent_limits.?.max_connections);
    try std.testing.expectEqual(@as(i32, -1), request.torrent_limits.?.max_uploads);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    std.mem.writeInt(i32, bytes[16..20], -2, .little);
    try std.testing.expectError(error.InvalidPeerLimit, decode_request(bytes[0..40]));
    write_u32(&bytes, 4, operation_torrent_limits);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..40]));
    @memset(bytes[12..20], 0);
    write_u32(&bytes, 24, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..40]));
    write_u32(&bytes, 24, 0);
    try std.testing.expect((try decode_request(bytes[0..40])).torrent_limits == null);
}

test "rate ABI: exact signed bounds and reserved fields reject hostile commands" {
    var bytes: [41]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 36);
    std.mem.writeInt(i32, bytes[12..16], -1, .little);
    std.mem.writeInt(i32, bytes[16..20], std.math.maxInt(i32), .little);
    const request = try decode_request(bytes[0..40]);
    try std.testing.expectEqual(@as(i32, -1), request.rate_limits.?.download_limit_bytes_s);
    try std.testing.expectEqual(std.math.maxInt(i32), request.rate_limits.?.upload_limit_bytes_s);
    for (0..40) |length|
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    for ([_]usize{ 20, 24, 28, 32 }) |offset| {
        write_u32(&bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..40]));
        write_u32(&bytes, offset, 0);
    }
    std.mem.writeInt(i32, bytes[16..20], -2, .little);
    try std.testing.expectError(error.InvalidRateLimit, decode_request(bytes[0..40]));
    write_u32(&bytes, 4, 35);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..40]));
}

test "rate ABI: global limits roundtrip and invalid updates preserve both directions" {
    const instance = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(instance);
    instance.prepare();
    defer instance.engine.deinit();
    var bytes: [40]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    try instance.execute(&bytes, bytes.len);
    write_u32(&bytes, 36, instance.session);
    write_u32(&bytes, 4, 36);
    write_u32(&bytes, 16, 32768);
    try instance.execute(&bytes, bytes.len);
    try std.testing.expectEqualStrings("ZTL1", instance.output[0..4]);
    try std.testing.expectEqual(@as(u32, 0), read_u32(&instance.output, 12));
    try std.testing.expectEqual(@as(u32, 32768), read_u32(&instance.output, 16));
    std.mem.writeInt(i32, bytes[16..20], -2, .little);
    try std.testing.expectError(error.InvalidRateLimit, instance.execute(&bytes, bytes.len));
    write_u32(&bytes, 4, 35);
    write_u32(&bytes, 12, 0);
    write_u32(&bytes, 16, 0);
    try instance.execute(&bytes, bytes.len);
    try std.testing.expectEqual(@as(u32, 32768), read_u32(&instance.output, 16));
    write_u32(&bytes, 8, 999);
    try std.testing.expectError(error.InvalidTransferHandle, instance.execute(&bytes, bytes.len));
}

test "native ABI engine: v2 automatic transport retains flags and rejects conflicts" {
    const peer = "127.0.0.1:1";
    const listen = "127.0.0.1:0";
    for ([_]u32{ 15, 17 }) |operation| {
        var bytes: [128]u8 = @splat(0);
        const header: usize = if (operation == 15) 48 else 72;
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, operation);
        write_u32(&bytes, 12, 30000);
        write_u32(&bytes, 28, 1);
        write_u32(&bytes, 32, 1);
        write_u32(&bytes, 40, peer.len);
        @memcpy(bytes[header..][0..2], "dx");
        @memcpy(bytes[header + 2 ..][0..peer.len], peer);
        var length = header + 2 + peer.len;
        if (operation == 17) {
            write_u32(&bytes, 48, listen.len);
            @memcpy(bytes[length..][0..listen.len], listen);
            length += listen.len;
        }
        for ([_]u32{ 128, 129, 187 }) |flags| {
            write_u32(&bytes, 24, flags);
            const selected: u64 = if (flags & 2 != 0) (@as(u64, 1) << 63) | 1 else 0;
            std.mem.writeInt(u64, bytes[16..24], selected, .little);
            const options = (try decode_request(bytes[0..length])).v2_options.?;
            try std.testing.expect(options.transport_fallback);
            try std.testing.expect(options.transport == .tcp);
            try std.testing.expectEqual(flags & 1 != 0, options.resume_existing);
            try std.testing.expectEqual(flags & 8 != 0, options.dynamic_selection);
            try std.testing.expectEqual(flags & 16 != 0, options.defer_storage);
            try std.testing.expectEqual(flags & 32 != 0, options.keep_discovering);
            const selected_expected: ?u64 = if (flags & 2 != 0) selected else null;
            try std.testing.expectEqual(selected_expected, options.selected_files);
        }
        for ([_]u32{ 64, 132, 256 }) |flags| {
            write_u32(&bytes, 24, flags);
            try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..length]));
        }
    }
}

test "native ABI creation: independent output survives controls and close cancels owned work" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    local.session = 7;
    try local.engine.init();
    defer local.engine.deinit();
    try local.attach_creation(.{ .files_capacity = 64 }, 1);
    defer local.release_creation();
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "sample", .data = "abc" });
    var request: [40 + engine_module.path_bytes_max]u8 = @splat(0);
    const path_length = try temporary.dir.realPathFile(io, "sample", request[40..]);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 38);
    write_u32(&request, 28, @intCast(path_length));
    write_u32(&request, 36, 7);
    try local.execute(&request, 40 + path_length);
    const id = read_u32(&local.output, 8);
    try std.testing.expect(id != 0);
    try std.testing.expectEqualStrings("ZTC1", local.output[0..4]);
    var control: [40]u8 = @splat(0);
    @memcpy(control[0..4], "ZTE1");
    write_u32(&control, 4, 35);
    write_u32(&control, 36, 7);
    try local.execute(&control, control.len);
    try std.testing.expect(local.output_length > 0);
    try std.testing.expectEqual(@as(u32, 1), local.creation_jobs.running());
    write_u32(&control, 4, 39);
    write_u32(&control, 8, id);
    var complete = false;
    for (0..2000) |_| {
        try local.execute(&control, control.len);
        if (read_u32(&local.output, 12) == @backingInt(creation_abi.Phase.complete)) {
            complete = true;
            break;
        }
        try local.engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expect(complete);
    try std.testing.expectEqual(@as(u32, 0), local.creation_jobs.running());
    var nodes: [128]@import("../bencode.zig").Node = undefined;
    var file_buffer: [1]@import("../torrent/metainfo.zig").File = undefined;
    var paths: [1]@import("../bencode.zig").Span = undefined;
    const torrent = try @import("../torrent/metainfo.zig").parse(
        local.output[24..local.output_length],
        .{ .nodes = &nodes, .files = &file_buffer, .path_components = &paths },
    );
    try std.testing.expectEqual(@as(u64, 3), torrent.length_bytes);
    try std.testing.expectError(error.InvalidCreationJob, local.execute(&control, control.len));
    try local.execute(&request, 40 + path_length);
    @memset(control[8..36], 0);
    write_u32(&control, 4, 6);
    try local.execute(&control, control.len);
    try std.testing.expect(local.creation_jobs.jobs.len == 0 and !local.engine.initialized);
    try std.testing.expectEqual(@as(u32, 0), local.engine.generation);
}

const TestCreationGate = struct {
    state: State = undefined,
    vtable: std.Io.VTable = undefined,
    entered: std.Io.Event = .unset,
    blocked: std.Io.Event = .unset,

    fn blocked_read(
        context: ?*anyopaque,
        _: std.Io.File,
        _: []const []u8,
        _: u64,
    ) std.Io.File.ReadPositionalError!usize {
        const threaded: *std.Io.Threaded = @ptrCast(@alignCast(context.?));
        const runtime: *@import("../io/runtime.zig").Runtime =
            @alignCast(@fieldParentPtr("threaded", threaded));
        const engine: *engine_module.Engine = @alignCast(@fieldParentPtr("runtime", runtime));
        const state_value: *State = @alignCast(@fieldParentPtr("engine", engine));
        const self: *TestCreationGate = @alignCast(@fieldParentPtr("state", state_value));
        const io = runtime.io();
        self.entered.set(io);
        try self.blocked.wait(io);
        return error.Canceled;
    }
};

test "native ABI creation: controls and close operate while source read is blocked" {
    const gate = try std.testing.allocator.create(TestCreationGate);
    defer std.testing.allocator.destroy(gate);
    in_place.assign_defaults(TestCreationGate, gate);
    gate.state.prepare();
    gate.state.session = 7;
    try gate.state.engine.init();
    defer gate.state.engine.deinit();
    const runtime_io = gate.state.engine.runtime.io();
    try gate.state.attach_creation(.{ .files_capacity = 64 }, 1);
    defer gate.state.release_creation();
    gate.vtable = runtime_io.vtable.*;
    gate.vtable.fileReadPositional = TestCreationGate.blocked_read;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(testing_io, .{ .sub_path = "sample", .data = "abc" });
    var path: [engine_module.path_bytes_max]u8 = undefined;
    const length = try temporary.dir.realPathFile(testing_io, "sample", &path);
    const job = gate.state.creation_jobs.idle() orelse return error.TestUnexpectedResult;
    _ = try job.start(.{
        .userdata = runtime_io.userdata,
        .vtable = &gate.vtable,
    }, .{ .path = path[0..length] });
    try gate.entered.waitTimeout(runtime_io, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
    });
    try std.testing.expect(!job.done.load(.acquire));
    var control: [40]u8 = @splat(0);
    @memcpy(control[0..4], "ZTE1");
    write_u32(&control, 4, 35);
    write_u32(&control, 36, 7);
    try gate.state.execute(&control, control.len);
    try std.testing.expect(gate.state.output_length > 0);
    try std.testing.expect(!job.done.load(.acquire));
    write_u32(&control, 4, 6);
    try gate.state.execute(&control, control.len);
    try std.testing.expect(gate.state.creation_jobs.jobs.len == 0);
    try std.testing.expect(!gate.state.engine.initialized);
    const pool = gate.state.engine.runtime.pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), pool.used);
    try std.testing.expectEqual(@as(usize, 0), pool.denied);
    try std.testing.expectEqual(pool.calls, pool.releases);
}

test "native capacity ABI: explicit startup bound rejects reserved and invalid fields" {
    var bytes = std.mem.zeroes([request_header_bytes]u8);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 41);
    for ([_]u32{ 1, 2, 5, 16, 600, engine_module.transfers_capacity_max }) |limit| {
        write_u32(&bytes, 12, limit);
        const request = try decode_request(&bytes);
        try std.testing.expectEqual(@as(u32, 0), request.operation);
        try std.testing.expectEqual(limit, request.init_options.transfers_limit);
    }
    for ([_]u32{ 0, engine_module.transfers_capacity_max + 1, std.math.maxInt(u32) }) |limit| {
        write_u32(&bytes, 12, limit);
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    }
    write_u32(&bytes, 12, 5);
    write_u32(&bytes, 36, 3);
    try std.testing.expectEqual(
        @as(u16, 3),
        (try decode_request(&bytes)).init_options.active_transfers_max,
    );
    write_u32(&bytes, 36, engine_module.transfers_capacity_max + 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 36, 0);
    write_u32(&bytes, 8, 2 * 1024 * 1024);
    try std.testing.expectEqual(
        @as(u32, 2 * 1024 * 1024),
        (try decode_request(&bytes)).init_options.metadata_bytes_max,
    );
    write_u32(&bytes, 8, 0);
    write_u32(&bytes, 16, 8192);
    write_u32(&bytes, 20, 16 | 2048 << 16);
    write_u32(&bytes, 24, 8);
    write_u32(&bytes, 28, 4096);
    write_u32(&bytes, 32, 2 | 6 << 8);
    const options = (try decode_request(&bytes)).init_options;
    try std.testing.expectEqual(@as(u32, 8192), options.files_capacity);
    try std.testing.expectEqual(@as(u32, 16), options.file_pool_size);
    try std.testing.expectEqual(@as(u32, 2048), options.piece_deadlines_max);
    try std.testing.expectEqual(@as(u16, 8), options.transfers_capacity);
    try std.testing.expectEqual(@as(u32, 4096), options.pieces_capacity);
    try std.testing.expectEqual(@as(u8, 2), options.seed_connections_max);
    try std.testing.expectEqual(@as(u8, 6), options.v2_peers_max);
    write_u32(&bytes, 24, engine_module.transfers_capacity_max + 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 24, 0);
    write_u32(&bytes, 32, 0);
    try std.testing.expectEqual(creation.jobs_default, (try decode_request(&bytes)).creation_jobs);
    write_u32(&bytes, 32, 9 << 16);
    try std.testing.expectEqual(@as(u32, 9), (try decode_request(&bytes)).creation_jobs);
    write_u32(&bytes, 32, (creation.jobs_max + 1) << 16);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(&bytes, 32, 9 << 16 | 200 << 24);
    const scaled = try decode_request(&bytes);
    try std.testing.expectEqual(@as(u32, 9), scaled.creation_jobs);
    try std.testing.expectEqual(@as(u8, 200), scaled.init_options.download_peers_max);
    write_u32(&bytes, 32, 0);
    try std.testing.expectEqual(
        engine_module.download_peers_default,
        (try decode_request(&bytes)).init_options.download_peers_max,
    );
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..39]));
}

test "native file mapping: wrapper cannot nest commands or cross sessions" {
    var bytes = std.mem.zeroes([89]u8);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 42);
    write_u32(&bytes, 12, 1);
    write_u32(&bytes, 16, 9);
    write_u32(&bytes, 20, 40);
    write_u32(&bytes, 36, 7);
    write_u32(&bytes, 44, 1);
    bytes[48] = 'a';
    @memcpy(bytes[49..53], "ZTE1");
    write_u32(&bytes, 53, 1);
    write_u32(&bytes, 85, 7);
    const request = try decode_request(&bytes);
    try std.testing.expectEqual(@as(u32, 1), request.operation);
    try std.testing.expectEqual(@as(u32, 7), request.session);
    try std.testing.expect(request.mapping_request != null);
    for ([_]u32{ 0, 6, 38, 41, 42 }) |operation| {
        write_u32(&bytes, 53, operation);
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    }
    write_u32(&bytes, 53, 1);
    write_u32(&bytes, 85, 8);
    try std.testing.expectError(error.InvalidEngineSession, decode_request(&bytes));
}

test "native ABI NAT-PMP: foreign commands cannot start stop or inspect the owned service" {
    const state_value = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(state_value);
    state_value.prepare();
    state_value.session = 7;
    try state_value.engine.init();
    defer state_value.engine.deinit();
    const address = "127.0.0.1:9";
    var start: [40 + address.len]u8 = @splat(0);
    @memcpy(start[0..4], "ZTE1");
    write_u32(&start, 4, 52);
    write_u32(&start, 12, address.len);
    write_u32(&start, 20, 6881);
    write_u32(&start, 28, 7200);
    write_u32(&start, 36, 8);
    @memcpy(start[40..], address);
    try std.testing.expectError(error.InvalidEngineSession, state_value.execute(&start, start.len));
    try std.testing.expect(state_value.engine.natpmp.client == null);
    var control: [40]u8 = @splat(0);
    @memcpy(control[0..4], "ZTE1");
    write_u32(&control, 36, 8);
    for ([_]u32{ 53, 54 }) |operation| {
        write_u32(&control, 4, operation);
        try std.testing.expectError(
            error.InvalidEngineSession,
            state_value.execute(&control, control.len),
        );
    }
    write_u32(&control, 36, 7);
    for ([_]u32{ 53, 54 }) |operation| {
        write_u32(&control, 4, operation);
        try state_value.execute(&control, control.len);
        try std.testing.expectEqual(natpmp_abi.result_header_bytes, state_value.output_length);
        try std.testing.expectEqualStrings("ZTNP", state_value.output[0..4]);
        try std.testing.expectEqual(@as(u32, 7), read_u32(&state_value.output, 4));
        try std.testing.expectEqual(@as(u32, 0), read_u32(&state_value.output, 8));
    }
    write_u32(&control, 4, 6);
    try state_value.execute(&control, control.len);
    write_u32(&control, 4, 53);
    try std.testing.expectError(error.EngineClosed, state_value.execute(&control, control.len));
}

test "native ABI LSD: dispatch owns interfaces and rejects foreign session controls" {
    const state_value = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(state_value);
    state_value.prepare();
    state_value.session = 7;
    try state_value.engine.init();
    defer state_value.engine.deinit();
    const address = "127.0.0.1:0";
    var bytes: [56 + address.len]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 45);
    write_u32(&bytes, 12, 1);
    write_u32(&bytes, 16, 1);
    write_u32(&bytes, 36, 7);
    write_u32(&bytes, 40, address.len);
    write_u32(&bytes, 44, 8);
    @memcpy(bytes[56..], address);
    if (!@import("../lsd/socket.zig").multicast_supported) {
        const started = state_value.execute(&bytes, bytes.len);
        return std.testing.expectError(error.LsdMulticastUnsupported, started);
    }
    try state_value.execute(&bytes, bytes.len);
    @memset(&bytes, 0xff);
    var control: [40]u8 = @splat(0);
    @memcpy(control[0..4], "ZTE1");
    write_u32(&control, 4, 47);
    write_u32(&control, 36, 8);
    try std.testing.expectError(
        error.InvalidEngineSession,
        state_value.execute(&control, control.len),
    );
    try std.testing.expectEqual(.running, (try state_value.engine.lsd_snapshot()).phase);
    write_u32(&control, 4, 46);
    write_u32(&control, 36, 7);
    try state_value.execute(&control, control.len);
    try std.testing.expectEqual(lsd_abi.result_header_bytes, state_value.output_length);
    try std.testing.expectEqualStrings("ZTLD", state_value.output[0..4]);
    try std.testing.expectEqual(@as(u32, 7), read_u32(&state_value.output, 4));
    const network = state_value.engine.lsd.networks[0];
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &network.address.ip4.bytes);
    write_u32(&control, 4, 47);
    try state_value.execute(&control, control.len);
    try std.testing.expectEqual(.stopped, (try state_value.engine.lsd_snapshot()).phase);
    write_u32(&control, 4, 6);
    try state_value.execute(&control, control.len);
    write_u32(&control, 4, 46);
    try std.testing.expectError(error.EngineClosed, state_value.execute(&control, control.len));
}

test "native ABI TCP listener: dispatch rejects foreign sessions and preserves stop diagnostics" {
    const value = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(value);
    value.prepare();
    value.session = 7;
    try value.engine.init();
    defer value.engine.deinit();
    const address = "127.0.0.1:0";
    var bytes: [40 + address.len]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 48);
    write_u32(&bytes, 12, address.len);
    write_u32(&bytes, 36, 7);
    @memcpy(bytes[40..], address);
    try value.execute(&bytes, bytes.len);
    try std.testing.expectEqualStrings("ZTLC", value.output[0..4]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(&value.output, 8));
    var control: [40]u8 = @splat(0);
    @memcpy(control[0..4], "ZTE1");
    write_u32(&control, 4, 50);
    write_u32(&control, 36, 8);
    try std.testing.expectError(error.InvalidEngineSession, value.execute(&control, control.len));
    try std.testing.expect((try value.engine.listen_tcp_snapshot()).address != null);
    write_u32(&control, 4, 49);
    write_u32(&control, 36, 7);
    try value.execute(&control, control.len);
    try std.testing.expectEqual(@as(usize, 80), value.output_length);
    write_u32(&control, 4, 50);
    try value.execute(&control, control.len);
    try std.testing.expectEqual(@as(u32, 0), read_u32(&value.output, 8));
    write_u32(&control, 4, 6);
    try value.execute(&control, control.len);
    write_u32(&control, 4, 49);
    try std.testing.expectError(error.EngineClosed, value.execute(&control, control.len));
}

test "ABI super seed mode: independent get set commands reject hostile reserved bytes" {
    for ([_]u32{ 43, 44 }) |operation| {
        var bytes: [request_header_bytes]u8 = @splat(0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, operation);
        write_u32(&bytes, 8, 7);
        write_u32(&bytes, 36, 11);
        const request = try decode_request(&bytes);
        try std.testing.expectEqual(operation, request.operation);
        try std.testing.expectEqual(@as(u32, 7), request.handle);
        try std.testing.expectEqual(@as(u32, 11), request.session);
        try std.testing.expectEqual(if (operation == 43) @as(?bool, null) else false, request.super_seeding);
        write_u32(&bytes, 12, 1);
        if (operation == 43) {
            try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
        } else try std.testing.expectEqual(@as(?bool, true), (try decode_request(&bytes)).super_seeding);
        write_u32(&bytes, 12, 2);
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
        write_u32(&bytes, 12, 0);
        for ([_]usize{ 16, 20, 24, 28, 32 }) |offset| {
            write_u32(&bytes, offset, 1);
            try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
            write_u32(&bytes, offset, 0);
        }
        try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0..39]));
    }
}

test "webseed binding: recursive and unimported inner commands are rejected" {
    var bytes = std.mem.zeroes([80]u8);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 51);
    write_u32(&bytes, 12, 1);
    write_u32(&bytes, 20, 40);
    @memcpy(bytes[40..44], "ZTE1");
    for ([_]u32{ 0, 1, 10, 51 }) |operation| {
        write_u32(&bytes, 44, operation);
        try std.testing.expectError(error.InvalidEngineOperation, decode_webseed_request(&bytes));
    }
}

test "native ABI engine: ZTS7 publishes tracker scrape counters and swarm counts" {
    const monitor_module = @import("../session/seed_monitor.zig");
    var monitor: monitor_module.Monitor = .{};
    try monitor.tracker.scraped(.{
        .complete = 5,
        .incomplete = 6,
        .downloaded = 7,
        .observed_ms = 1,
    });
    try monitor.tracker.scrape_failed();
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    local.session = 3;
    local.encode(.{
        .handle = 4,
        .state = .running,
        .progress = .{
            .phase = .transferring,
            .total_bytes = 1,
            .verified_bytes = 0,
            .written_bytes = 0,
            .piece_count = 1,
            .output_opened = false,
        },
        .error_name = "",
        .mode = .download,
        .network = monitor.snapshot(),
    });
    try std.testing.expectEqualStrings("ZTS7", local.output[0..4]);
    try std.testing.expectEqual(@as(usize, result_header_bytes), local.output_length);
    for ([_]u32{ 1, 1, 1, 5, 6, 7, 0 }, 0..) |expected, index| {
        try std.testing.expectEqual(expected, read_u32(&local.output, 172 + index * 4));
    }
}

test "native ABI engine: DHT operations dispatch through the startup job and stale ids fail" {
    const local = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(local);
    local.prepare();
    local.session = 7;
    try local.engine.init();
    defer local.engine.deinit();
    var request: [listener_abi.operation_fixed_bytes + 14]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, listener_abi.operation_start);
    write_u32(&request, 12, @backingInt(engine_module.dht_operations.Kind.scrape));
    write_u32(&request, 16, 1000);
    write_u32(&request, 20, 100);
    write_u32(&request, 28, 14);
    write_u32(&request, 36, 7);
    @memcpy(request[listener_abi.operation_fixed_bytes..], "127.0.0.1:6881");
    try local.execute(&request, request.len);
    try std.testing.expectEqualStrings("ZTQ1", local.output[0..4]);
    const id = read_u32(&local.output, 8);
    try std.testing.expect(id != 0);
    try std.testing.expectError(error.DhtOperationBusy, local.execute(&request, request.len));
    var control: [40]u8 = @splat(0);
    @memcpy(control[0..4], "ZTE1");
    write_u32(&control, 4, listener_abi.operation_poll);
    write_u32(&control, 8, id + 1);
    write_u32(&control, 36, 7);
    try std.testing.expectError(error.InvalidDhtOperation, local.execute(&control, control.len));
    write_u32(&control, 8, id);
    const failure = for (0..2000) |_| {
        local.execute(&control, control.len) catch |err| break err;
        try std.testing.expectEqual(@as(u32, 0), read_u32(&local.output, 12));
        try local.engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    } else error.TestUnexpectedResult;
    try std.testing.expectEqual(error.DhtListenerNotListening, failure);
    try std.testing.expectError(error.InvalidDhtOperation, local.execute(&control, control.len));
    try local.execute(&request, request.len);
    const second = read_u32(&local.output, 8);
    write_u32(&control, 4, listener_abi.operation_release);
    write_u32(&control, 8, second);
    try local.execute(&control, control.len);
    try std.testing.expectEqual(@as(u32, 2), read_u32(&local.output, 12));
    try std.testing.expect(!local.engine.dht_job.active);
}

test "native ABI session controls: dispatch configures filters classes checks and resume" {
    const state_value = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(state_value);
    state_value.prepare();
    state_value.session = 7;
    try state_value.engine.init();
    defer state_value.engine.deinit();
    var bytes: [40 + controls_abi.ip_rule_bytes]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 61);
    write_u32(&bytes, 16, 1);
    write_u32(&bytes, 36, 8);
    write_u32(bytes[40..], 0, 4);
    write_u32(bytes[40..], 4, 1);
    @memcpy(bytes[48..52], &[_]u8{ 203, 0, 113, 0 });
    @memcpy(bytes[64..68], &[_]u8{ 203, 0, 113, 255 });
    try std.testing.expectError(error.InvalidEngineSession, state_value.execute(&bytes, bytes.len));
    write_u32(&bytes, 36, 7);
    try state_value.execute(&bytes, bytes.len);
    try std.testing.expectEqualStrings("ZTIF", state_value.output[0..4]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(&state_value.output, 16));
    var class: [40]u8 = @splat(0);
    @memcpy(class[0..4], "ZTE1");
    write_u32(&class, 4, 63);
    std.mem.writeInt(i32, class[16..20], 2048, .little);
    std.mem.writeInt(i32, class[20..24], -1, .little);
    write_u32(&class, 28, 100);
    write_u32(&class, 32, 0x0101);
    write_u32(&class, 36, 7);
    try state_value.execute(&class, class.len);
    try std.testing.expectEqualStrings("ZTPC", state_value.output[0..4]);
    try std.testing.expectEqual(
        @as(i32, 2048),
        (try state_value.engine.rate_limits(0)).upload_limit_bytes_s,
    );
    var check: [40]u8 = @splat(0);
    @memcpy(check[0..4], "ZTE1");
    write_u32(&check, 4, 66);
    write_u32(&check, 8, 9);
    write_u32(&check, 36, 7);
    const missing = error.InvalidTransferHandle;
    try std.testing.expectError(missing, state_value.execute(&check, check.len));
    write_u32(&check, 4, 70);
    try std.testing.expectError(missing, state_value.execute(&check, check.len));
}

test "native ABI session controls: extension envelope routes options to inner start requests" {
    var bytes: [40 + controls_abi.extension_block_bytes + 40]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, controls_abi.operation_extended);
    write_u32(&bytes, 8, 1);
    write_u32(&bytes, 12, 40);
    write_u32(&bytes, 36, 7);
    write_u32(bytes[40..], 4, 60000);
    const inner = bytes[40 + controls_abi.extension_block_bytes ..];
    @memcpy(inner[0..4], "ZTE1");
    write_u32(inner, 4, 3);
    write_u32(inner, 8, 2);
    write_u32(inner, 36, 7);
    try std.testing.expectError(error.InvalidEngineOperation, decode_request(&bytes));
    write_u32(inner, 4, controls_abi.operation_extended);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(&bytes));
    write_u32(inner, 4, 2);
    write_u32(inner, 36, 8);
    try std.testing.expectError(error.InvalidEngineSession, decode_request(&bytes));
}

test "native ABI alerts: dispatch pops posted alerts stats and rejects stale handles" {
    const state_value = try std.testing.allocator.create(State);
    defer std.testing.allocator.destroy(state_value);
    state_value.prepare();
    state_value.session = 7;
    try state_value.engine.init();
    defer state_value.engine.deinit();
    var settings = state_value.engine.session_settings();
    settings.alert_mask = engine_module.alerts.mask_all;
    try state_value.engine.apply_settings(settings);
    const failure = if (state_value.engine.start(.{
        .magnet = "invalid",
        .output_path = "unused-alert-abi-output",
    })) |_| return error.TestUnexpectedResult else |err| err;
    var bytes: [40]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, alerts_abi.operation_pop_alerts);
    write_u32(&bytes, 36, 8);
    try std.testing.expectError(error.InvalidEngineSession, state_value.execute(&bytes, bytes.len));
    write_u32(&bytes, 36, 7);
    try state_value.execute(&bytes, bytes.len);
    const output = state_value.output[0..state_value.output_length];
    try std.testing.expectEqualStrings("ZTA1", output[0..4]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(output, 8));
    const record = output[alerts_abi.alert_header_bytes..];
    try std.testing.expectEqual(@as(u8, 1), record[0]);
    try std.testing.expectEqual(
        @backingInt(errors.from_name(@errorName(failure))) + 1,
        read_u32(record, 16),
    );
    write_u32(&bytes, 4, alerts_abi.operation_session_stats);
    try state_value.execute(&bytes, bytes.len);
    try std.testing.expectEqualStrings("ZTC1", state_value.output[0..4]);
    try std.testing.expectEqual(@as(usize, alerts_abi.stats_bytes), state_value.output_length);
    write_u32(&bytes, 4, alerts_abi.operation_torrent_status);
    write_u32(&bytes, 8, 9);
    const missing = error.InvalidTransferHandle;
    try std.testing.expectError(missing, state_value.execute(&bytes, bytes.len));
    write_u32(&bytes, 4, alerts_abi.operation_peer_info);
    try std.testing.expectError(missing, state_value.execute(&bytes, bytes.len));
    write_u32(&bytes, 4, alerts_abi.operation_queue);
    try std.testing.expectError(missing, state_value.execute(&bytes, bytes.len));
}

test {
    _ = torrent_staging;
    _ = settings_abi;
    _ = rtc_abi;
    _ = alerts_abi;
    _ = storage_abi;
    _ = trackers_abi;
}

test "native capacity ABI: the autostart bit opts out without changing metadata size" {
    var bytes = std.mem.zeroes([request_header_bytes]u8);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 41);
    write_u32(&bytes, 12, 2);
    const plain = try decode_request(&bytes);
    try std.testing.expectEqual(
        engine_module.network_autostart_default,
        plain.init_options.network_autostart,
    );
    write_u32(&bytes, 8, capacity_autostart_off_bit | 65536);
    const quiet = try decode_request(&bytes);
    try std.testing.expect(!quiet.init_options.network_autostart);
    try std.testing.expectEqual(@as(u32, 65536), quiet.init_options.metadata_bytes_max);
    write_u32(&bytes, 8, capacity_autostart_off_bit);
    const defaults = try decode_request(&bytes);
    try std.testing.expect(!defaults.init_options.network_autostart);
    try std.testing.expectEqual(
        @import("../session/engine_memory.zig").metadata_bytes_default,
        defaults.init_options.metadata_bytes_max,
    );
}

test "native capacity ABI: optional DHT autostart endpoint selects the listening family" {
    var bytes = std.mem.zeroes([request_header_bytes + 4 + dht_autostart_bytes_max]u8);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 41);
    write_u32(&bytes, 12, 2);
    const plain = try decode_request(bytes[0..request_header_bytes]);
    try std.testing.expect(plain.init_options.dht_autostart == null);
    const ip4 = "127.0.0.1:6881";
    write_u32(&bytes, request_header_bytes, ip4.len);
    @memcpy(bytes[request_header_bytes + 4 ..][0..ip4.len], ip4);
    const length = request_header_bytes + 4 + ip4.len;
    const listen = (try decode_request(bytes[0..length])).init_options.dht_autostart.?;
    try std.testing.expectEqual(@as(u16, 6881), listen.address_ip4.?.getPort());
    try std.testing.expect(listen.address_ip6 == null);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(bytes[0 .. length - 1]));
    const ip6 = "[::1]:7000";
    write_u32(&bytes, request_header_bytes, ip6.len);
    @memcpy(bytes[request_header_bytes + 4 ..][0..ip6.len], ip6);
    const ip6_length = request_header_bytes + 4 + ip6.len;
    const listen6 = (try decode_request(bytes[0..ip6_length])).init_options.dht_autostart.?;
    try std.testing.expectEqual(@as(u16, 7000), listen6.address_ip6.?.getPort());
    write_u32(&bytes, request_header_bytes, 0);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(
        bytes[0 .. request_header_bytes + 4],
    ));
    @memcpy(bytes[request_header_bytes + 4 ..][0..4], "nope");
    write_u32(&bytes, request_header_bytes, 4);
    try std.testing.expectError(error.InvalidEngineRequest, decode_request(
        bytes[0 .. request_header_bytes + 8],
    ));
}
