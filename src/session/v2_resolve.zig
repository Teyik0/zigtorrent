const std = @import("std");
const in_place = @import("../io/in_place.zig");
const utp_address = @import("../net/utp/address.zig");
const auto_seed_v2 = @import("auto_seed_v2.zig");
const selection = @import("../torrent/selection.zig");
const v2_selection = @import("../torrent/v2_selection.zig");
const progress_module = @import("progress.zig");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const bundle = @import("../torrent/v2_bundle.zig");
const metadata = @import("metadata.zig");
const layers = @import("v2_layers.zig");
const hash_wire = @import("../peer/hash.zig");
const tcp = @import("../net/tcp.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");
const utp = @import("../net/utp/stream.zig");
const mse_policy = @import("../net/mse/policy.zig");
const proxy = @import("../net/proxy/root.zig");
const peer_metadata = @import("../peer/metadata.zig");
const peer_failure = @import("../net/peer_failure.zig");

const exact_source = @import("../webseed/exact_source.zig");

pub const Workspace = struct {
    metadata: metadata.Workspace,
    source: [metainfo.source_bytes_max]u8,
    hashes: [metainfo.source_bytes_max]u8 align(@alignOf(exact_source.Workspace)),
    files: [metainfo.files_max]metainfo.File,
    paths: [4096]bencode.Span,
    layers: [metainfo.files_max]bundle.Layer,
    incoming: [hash_wire.frame_bytes_max]u8,
    outgoing: [hash_wire.header_bytes]u8,

    pub fn exact_workspace(self: *Workspace) *exact_source.Workspace {
        comptime std.debug.assert(@sizeOf(exact_source.Workspace) <= metainfo.source_bytes_max);
        return @ptrCast(&self.hashes);
    }
};

pub const Options = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    encryption: mse_policy.Settings = .{},
    proxy: ?proxy.Config = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    utp_workspace: ?*utp.Workspace = null,
    address: Io.net.IpAddress,
    info_hash: [32]u8,
    info_hash_v1: ?[20]u8 = null,
    timeout_ms: u32 = 30000,
    deadline: ?Io.Clock.Timestamp = null,
    peer_id: ?[20]u8 = null,
    forbid_private: bool = false,
    selected_files: selection.Files = .{},
    require_all_files: bool = false,
    progress: ?*progress_module.Progress = null,
    memory: ?peer_metadata.Memory = null,
    scaled: ?Scaled = null,
};

pub const Scaled = struct {
    files: []metainfo.File,
    path_components: []bencode.Span,
    root_order: []u16,
    source: []u8,
};

pub const Buffers = struct {
    nodes: []bencode.Node,
    source: []u8,
    hashes: []u8,
    files: []metainfo.File,
    path_components: []bencode.Span,
    layers: []bundle.Layer,
    incoming: []u8,
    outgoing: []u8,
    root_order: []u16 = &.{},
};

pub fn fetch(io: Io, options: Options, scratch: *Workspace) !metainfo.Torrent {
    return fetch_peer(io, options, scratch) catch |err| peer_failure.peer_budget_failure(err);
}

fn fetch_peer(io: Io, options: Options, scratch: *Workspace) !metainfo.Torrent {
    const deadline = try resolve_deadline(io, options);
    if (options.transport == .utp or options.transport_fallback) {
        try utp_address.validate_peer(options.address);
        const transport = options.utp_workspace orelse return error.InvalidBuffers;
        if (overlap(std.mem.asBytes(transport), std.mem.asBytes(scratch)))
            return error.BufferOverlap;
    }
    const info = try metadata.fetch_v2(io, .{
        .peer_filter = options.peer_filter,
        .encryption = options.encryption,
        .proxy = options.proxy,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .utp_workspace = options.utp_workspace,
        .address = options.address,
        .info_hash = options.info_hash,
        .info_hash_v1 = options.info_hash_v1,
        .timeout_ms = options.timeout_ms,
        .deadline = deadline,
        .peer_id = options.peer_id,
        .memory = options.memory,
    }, &scratch.metadata);
    var hydrate_options = options;
    hydrate_options.deadline = deadline;
    const scaled = options.scaled;
    return hydrate_peer(io, info, hydrate_options, .{
        .nodes = if (options.memory) |memory| memory.nodes else &scratch.metadata.nodes,
        .source = if (scaled) |value| value.source else &scratch.source,
        .hashes = &scratch.hashes,
        .files = if (scaled) |value| value.files else &scratch.files,
        .path_components = if (scaled) |value| value.path_components else &scratch.paths,
        .layers = &scratch.layers,
        .incoming = &scratch.incoming,
        .outgoing = &scratch.outgoing,
        .root_order = if (scaled) |value| value.root_order else &.{},
    });
}

pub fn hydrate(io: Io, info: []const u8, options: Options, buffers: Buffers) !metainfo.Torrent {
    return hydrate_peer(io, info, options, buffers) catch |err|
        peer_failure.peer_budget_failure(err);
}

fn hydrate_peer(io: Io, info: []const u8, options: Options, buffers: Buffers) !metainfo.Torrent {
    const deadline = try resolve_deadline(io, options);
    try validate_transport(info, options, buffers);
    const expected: Hashes = .{
        .info_hash = options.info_hash,
        .info_hash_v1 = options.info_hash_v1,
    };
    const parser_buffers: metainfo.Buffers = .{
        .nodes = buffers.nodes,
        .files = buffers.files,
        .path_components = buffers.path_components,
        .root_order = buffers.root_order,
    };
    const torrent = try metainfo.parse_info(info, parser_buffers);
    try authenticate(torrent, expected);
    if (torrent.private_torrent and options.forbid_private)
        return error.PrivateTorrentDhtForbidden;
    const selected = try v2_selection.Plan.init_native(torrent, options.selected_files);
    if (options.require_all_files) try auto_seed_v2.validate_full(torrent, selected.files);
    if (options.progress) |progress| {
        progress.metadata(selected.length_bytes, selected.piece_count);
        progress.verifying();
    }
    const plan = try bundle.plan(torrent, buffers.layers, .{
        .metainfo_bytes_max = buffers.source.len,
        .hashes_bytes_max = buffers.hashes.len,
    });
    try validate_wrapped_info(info, buffers.nodes, plan.layers.len);
    try layers.fetch(io, torrent, plan, .{
        .hashes = buffers.hashes,
        .incoming = buffers.incoming,
        .outgoing = buffers.outgoing,
    }, .{
        .peer_filter = options.peer_filter,
        .encryption = options.encryption,
        .proxy = options.proxy,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .utp_workspace = options.utp_workspace,
        .address = options.address,
        .timeout_ms = options.timeout_ms,
        .deadline = deadline,
        .peer_id = options.peer_id,
    });
    try check_deadline(io, deadline);
    const source = try bundle.encode(
        torrent,
        plan,
        buffers.hashes[0..plan.hashes_bytes_len],
        buffers.source,
    );
    const complete = try metainfo.parse(source, parser_buffers);
    try authenticate(complete, expected);
    try check_deadline(io, deadline);
    return complete;
}

fn validate_transport(info: []const u8, options: Options, buffers: Buffers) !void {
    if (options.transport != .utp and !options.transport_fallback) return;
    try utp_address.validate_peer(options.address);
    const transport = options.utp_workspace orelse return error.InvalidBuffers;
    const sources = [_][]const u8{
        info,
        buffers.source,
        buffers.hashes,
        buffers.incoming,
        buffers.outgoing,
        std.mem.sliceAsBytes(buffers.nodes),
        std.mem.sliceAsBytes(buffers.files),
        std.mem.sliceAsBytes(buffers.path_components),
        std.mem.sliceAsBytes(buffers.layers),
    };
    for (sources) |source| {
        if (overlap(std.mem.asBytes(transport), source)) return error.BufferOverlap;
    }
}

fn overlap(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const left_start = @intFromPtr(left.ptr);
    const right_start = @intFromPtr(right.ptr);
    return if (left_start <= right_start)
        right_start - left_start < left.len
    else
        left_start - right_start < right.len;
}

fn resolve_deadline(io: Io, options: Options) !Io.Clock.Timestamp {
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
    const deadline = options.deadline orelse
        (Io.Timeout{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(options.timeout_ms),
        } }).toTimestamp(io).?;
    try check_deadline(io, deadline);
    return deadline;
}

pub const Hashes = struct { info_hash: [32]u8, info_hash_v1: ?[20]u8 = null };

pub fn authenticate(torrent: metainfo.Torrent, expected: Hashes) !void {
    if (!std.mem.eql(u8, &torrent.info_hash, &expected.info_hash)) return error.HashMismatch;
    if (expected.info_hash_v1) |hash| {
        const hybrid = torrent.hybrid orelse return error.HashMismatch;
        if (!std.mem.eql(u8, &hybrid.info_hash, &hash)) return error.HashMismatch;
    }
}

fn check_deadline(io: Io, deadline: Io.Clock.Timestamp) !void {
    try io.checkCancel();
    if (deadline.clock.now(io).nanoseconds >= deadline.raw.nanoseconds) return error.Timeout;
}

fn validate_wrapped_info(info: []const u8, nodes: []bencode.Node, layers_count: usize) !void {
    const tree = try bencode.parse_with_buffer(info, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    if (layers_count > 64 or tree.nodes.len + 2 + layers_count > nodes.len)
        return error.BufferTooSmall;
    var ends: [64]u32 = undefined;
    var depth: usize = 0;
    for (tree.nodes) |node| {
        while (depth > 0 and node.raw.start >= ends[depth - 1]) depth -= 1;
        if (node.data == .dict or node.data == .list) {
            if (depth == ends.len - 1) return error.NestingTooDeep;
            ends[depth] = node.raw.end;
            depth += 1;
        }
    }
}

test "v2 resolve: outer wrapper node and nesting budget fails before layer network" {
    var nodes: [70]bencode.Node = undefined;
    try std.testing.expectError(
        error.BufferTooSmall,
        validate_wrapped_info("d1:ai0ee", nodes[0..3], 0),
    );
    try validate_wrapped_info("d1:ai0ee", nodes[0..5], 0);
    var source: [192]u8 = undefined;
    @memcpy(source[0..4], "d1:x");
    @memset(source[4..67], 'l');
    @memset(source[67..131], 'e');
    try std.testing.expectError(
        error.NestingTooDeep,
        validate_wrapped_info(source[0..131], &nodes, 0),
    );
    @memset(source[4..66], 'l');
    @memset(source[66..129], 'e');
    try validate_wrapped_info(source[0..129], &nodes, 0);
}

test "v2 resolve: invalid timeout starts no network or workspace access" {
    try std.testing.expectError(error.InvalidTimeout, fetch(std.testing.io, .{
        .address = .{ .ip4 = .loopback(1) },
        .info_hash = @splat(0),
        .timeout_ms = 0,
    }, undefined));
}

test "v2 resolve: one peer's expired budget is a peer timeout, not the transfer deadline" {
    const expired: Io.Clock.Timestamp = .{ .clock = .awake, .raw = .zero };
    try std.testing.expectError(error.PeerTimeout, fetch(std.testing.io, .{
        .address = .{ .ip4 = .loopback(1) },
        .info_hash = @splat(0),
        .deadline = expired,
    }, undefined));
    var scratch: TestBuffers = .{};
    var input: [256]u8 = undefined;
    const info = try test_info(&input, false, false);
    var options = test_options(info, false);
    options.deadline = expired;
    try std.testing.expectError(
        error.PeerTimeout,
        hydrate(std.testing.io, info, options, scratch.buffers()),
    );
}

test "v2 resolve: pure v2 has no v1 swarm even when raw SHA1 matches supplied btih" {
    const source = "d4:infod9:file treed1:ad0:d6:lengthi0eeee" ++
        "12:meta versioni2e4:name1:t12:piece lengthi16384ee12:piece layersdee";
    var nodes: [64]bencode.Node = undefined;
    var files: [2]metainfo.File = undefined;
    var paths: [2]bencode.Span = undefined;
    const torrent = try metainfo.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source[torrent.info.start..torrent.info.end], &hash, .{});
    try authenticate(torrent, .{ .info_hash = torrent.info_hash });
    try std.testing.expectError(error.HashMismatch, authenticate(torrent, .{
        .info_hash = torrent.info_hash,
        .info_hash_v1 = hash,
    }));
    var wrong_hash = torrent.info_hash;
    wrong_hash[0] ^= 1;
    try std.testing.expectError(error.HashMismatch, authenticate(torrent, .{
        .info_hash = wrong_hash,
    }));
}

const TestBuffers = struct {
    nodes: [128]bencode.Node = undefined,
    source: [512]u8 = undefined,
    hashes: [64]u8 = undefined,
    files: [2]metainfo.File = undefined,
    paths: [2]bencode.Span = undefined,
    layers: [2]bundle.Layer = undefined,

    fn buffers(self: *TestBuffers) Buffers {
        return .{
            .nodes = &self.nodes,
            .source = &self.source,
            .hashes = &self.hashes,
            .files = &self.files,
            .path_components = &self.paths,
            .layers = &self.layers,
            .incoming = &.{},
            .outgoing = &.{},
        };
    }
};

fn test_info(output: []u8, hybrid: bool, private: bool) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d9:file treed1:ad0:d6:lengthi0eeee");
    if (hybrid) try writer.writeAll("5:filesld6:lengthi0e4:pathl1:aeee");
    try writer.writeAll("12:meta versioni2e4:name1:a12:piece lengthi16384e");
    if (hybrid) try writer.writeAll("6:pieces0:");
    if (private) try writer.writeAll("7:privatei1e");
    try writer.writeByte('e');
    return writer.buffered();
}

fn test_options(info: []const u8, hybrid: bool) Options {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
    var legacy: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &legacy, .{});
    return .{
        .address = .{ .ip4 = .loopback(0) },
        .info_hash = hash,
        .info_hash_v1 = if (hybrid) legacy else null,
    };
}

test "v2 resolve: hydrate authenticated raw info without refetching metadata or empty layers" {
    var scratch: TestBuffers = .{};
    var input: [256]u8 = undefined;
    for ([_]bool{ false, true }) |hybrid| {
        const info = try test_info(&input, hybrid, false);
        const options = test_options(info, hybrid);
        const torrent = try hydrate(std.testing.io, info, options, scratch.buffers());
        try std.testing.expectEqual(@as(u32, 0), torrent.piece_count);
        try std.testing.expectEqual(@as(u64, 0), torrent.length_bytes);
        try std.testing.expectEqual(hybrid, torrent.hybrid != null);
        try std.testing.expectEqualSlices(u8, &options.info_hash, &torrent.info_hash);
        try std.testing.expectEqualSlices(
            u8,
            info,
            torrent.source[torrent.info.start..torrent.info.end],
        );
        const parsed = try metainfo.parse(torrent.source, .{
            .nodes = &scratch.nodes,
            .files = &scratch.files,
            .path_components = &scratch.paths,
        });
        try std.testing.expectEqualSlices(u8, &torrent.info_hash, &parsed.info_hash);
        if (hybrid) try std.testing.expectEqualSlices(
            u8,
            &options.info_hash_v1.?,
            &parsed.hybrid.?.info_hash,
        );
    }
}

test "v2 resolve: hydrate wrong identities and private DHT policy fail before layer I O" {
    var scratch: TestBuffers = .{};
    var input: [256]u8 = undefined;
    const info = try test_info(&input, true, true);
    var options = test_options(info, true);
    options.info_hash[31] ^= 1;
    try std.testing.expectError(
        error.HashMismatch,
        hydrate(std.testing.io, info, options, scratch.buffers()),
    );
    options = test_options(info, true);
    options.info_hash_v1.?[19] ^= 1;
    try std.testing.expectError(
        error.HashMismatch,
        hydrate(std.testing.io, info, options, scratch.buffers()),
    );
    options = test_options(info, true);
    options.forbid_private = true;
    try std.testing.expectError(
        error.PrivateTorrentDhtForbidden,
        hydrate(std.testing.io, info, options, scratch.buffers()),
    );
    options.timeout_ms = 0;
    try std.testing.expectError(
        error.InvalidTimeout,
        hydrate(std.testing.io, info, options, undefined),
    );
}

test "v2 resolve: hydrate source nodes and file capacities reject before layer I O" {
    var scratch: TestBuffers = .{};
    var input: [256]u8 = undefined;
    const info = try test_info(&input, true, false);
    const options = test_options(info, true);
    var buffers = scratch.buffers();
    buffers.source = scratch.source[0..8];
    try std.testing.expectError(
        error.MetainfoTooLarge,
        hydrate(std.testing.io, info, options, buffers),
    );
    buffers = scratch.buffers();
    buffers.nodes = scratch.nodes[0..2];
    try std.testing.expectError(
        error.BufferTooSmall,
        hydrate(std.testing.io, info, options, buffers),
    );
    buffers = scratch.buffers();
    buffers.files = &.{};
    try std.testing.expectError(
        error.BufferTooSmall,
        hydrate(std.testing.io, info, options, buffers),
    );
}

test "v2 resolve: bounded hydrate fuzz preserves authenticated raw dictionary identity" {
    try std.testing.fuzz({}, fuzz_hydrate, .{});
}

fn fuzz_hydrate(_: void, smith: *std.testing.Smith) !void {
    var scratch: TestBuffers = .{};
    var input: [256]u8 = undefined;
    const hybrid = smith.value(bool);
    const info = try test_info(&input, hybrid, smith.value(bool));
    if (smith.value(bool)) input[smith.index(info.len)] = smith.value(u8);
    const options = test_options(info, hybrid);
    const torrent = hydrate(std.testing.io, info, options, scratch.buffers()) catch return;
    try std.testing.expectEqualSlices(u8, &options.info_hash, &torrent.info_hash);
    try std.testing.expectEqualSlices(
        u8,
        info,
        torrent.source[torrent.info.start..torrent.info.end],
    );
    if (hybrid) try std.testing.expectEqualSlices(
        u8,
        &options.info_hash_v1.?,
        &torrent.hybrid.?.info_hash,
    );
}

test "v2 resolve: deterministic hydrate corpus covers ten thousand bounded mutations" {
    var generator = std.Random.Xoshiro256.init(0x0052_b71b_2026_0064);
    var input: [1024]u8 = undefined;
    for (0..10000) |_| {
        generator.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_hydrate({}, &smith);
    }
}

test "v2 resolve: selected indices validate after info authentication before missing layer I O" {
    var source: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.writeAll("d9:file treed1:ad0:d6:lengthi32769e11:pieces root32:");
    try writer.writeAll(&@as([32]u8, @splat(1)));
    try writer.writeAll("eee12:meta versioni2e4:name1:a12:piece lengthi32768ee");
    const info = writer.buffered();
    var scratch: TestBuffers = .{};
    var progress: progress_module.Progress = .{};
    var options = test_options(info, false);
    options.selected_files = .{ .explicit = true, .bits = 2 };
    options.progress = &progress;
    try std.testing.expectError(error.InvalidFileIndex, hydrate(
        std.testing.io,
        info,
        options,
        scratch.buffers(),
    ));
    try std.testing.expectEqual(@as(u64, 0), progress.snapshot().total_bytes);
    try std.testing.expectEqual(progress_module.Phase.discovering, progress.snapshot().phase);
    options.info_hash[0] ^= 1;
    try std.testing.expectError(error.HashMismatch, hydrate(
        std.testing.io,
        info,
        options,
        scratch.buffers(),
    ));
}

test "v2 resolve: automatic seeding rejects partial files before layer buffers or network" {
    var source: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.writeAll("d9:file treed1:ad0:d6:lengthi3e11:pieces root32:");
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("eee12:meta versioni2e4:name1:t12:piece lengthi16384ee");
    const info = writer.buffered();
    std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
    var nodes: [64]bencode.Node = undefined;
    var files: [64]metainfo.File = undefined;
    var paths: [64]bencode.Span = undefined;
    try std.testing.expectError(error.AutoSeedingSelectedFilesUnsupported, hydrate(
        std.testing.io,
        info,
        .{
            .address = .{ .ip4 = .loopback(1) },
            .info_hash = hash,
            .selected_files = .{ .explicit = true, .bits = 0 },
            .require_all_files = true,
        },
        .{
            .nodes = &nodes,
            .source = &.{},
            .hashes = &.{},
            .files = &files,
            .path_components = &paths,
            .layers = &.{},
            .incoming = &.{},
            .outgoing = &.{},
        },
    ));
}

const UtpResolvePeer = struct {
    mux: *@import("../net/utp/multiplexer.zig").Multiplexer,
    transport: *utp.Workspace,
    info: []const u8,
    hash: [32]u8,
    hashes: [64]u8,
    exchanges: u8 = 0,

    fn serve(self: *UtpResolvePeer) !void {
        const io = std.testing.io;
        const finish_us = try utp.execution_finish(io, 2000);
        for (0..2) |phase| {
            const handle = try self.mux.accept(io, finish_us);
            var stream = try utp.Stream.from_multiplexer(io, handle, .{
                .timeout_ms = 2000,
                .finish_us = finish_us,
            }, self.transport);
            defer stream.deinit();
            var frame: [hash_wire.frame_bytes_max]u8 = undefined;
            const channel: tcp.Channel = .{
                .utp = &stream,
                .frame = &frame,
                .layout = .{
                    .piece_count = 0,
                    .piece_length_bytes = 1,
                    .last_piece_length_bytes = 0,
                },
            };
            var reserved: [8]u8 = @splat(0);
            reserved[5] = 0x10;
            reserved[7] = 0x10;
            const remote = try channel.exchange_handshake_features(.{
                .reserved = reserved,
                .info_hash = self.hash[0..20].*,
                .peer_id = @splat(0x62),
            });
            try std.testing.expectEqual(phase == 0, remote.reserved[7] & 0x10 != 0);
            if (phase == 0) try self.serve_metadata(channel) else {
                const request = (try hash_wire.decode(try channel.receive_frame())).request;
                try channel.write_all(try hash_wire.encode(.{ .hashes = .{
                    .request = request,
                    .hashes = &self.hashes,
                } }, &frame));
            }
            channel.finish_or_abort(.{ .duration = .{
                .clock = .awake,
                .raw = .fromMilliseconds(25),
            } }) catch {};
            self.exchanges += 1;
        }
    }

    fn serve_metadata(self: *UtpResolvePeer, channel: tcp.Channel) !void {
        const service_module = @import("../peer/metadata_service.zig");
        var nodes: [64]bencode.Node = undefined;
        var output: [1024]u8 = undefined;
        var service = try service_module.Service.init_v2(self.info, self.hash, &nodes);
        try channel.send(.{ .extended = .{
            .id = 0,
            .payload = try service.handshake(&output),
        } });
        for (0..4) |_| {
            const message = try channel.receive();
            if (message != .extended) return error.UnexpectedPeerMessage;
            const response = try service.receive(message.extended, .{
                .nodes = &nodes,
                .output = &output,
            }) orelse continue;
            try channel.send(.{ .extended = response });
            return;
        }
        return error.MetadataFrameLimit;
    }
};

fn test_layer_info(output: []u8, root: [32]u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d9:file treed1:ad0:d6:lengthi32768e11:pieces root32:");
    try writer.writeAll(&root);
    try writer.writeAll("eee12:meta versioni2e4:name1:t12:piece lengthi16384ee");
    return writer.buffered();
}

fn test_utp_resolution(ipv6: bool) !void {
    const io = std.testing.io;
    const transport = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(transport);
    const server = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(server);
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const mux = try std.testing.allocator.create(@import("../net/utp/multiplexer.zig").Multiplexer);
    defer std.testing.allocator.destroy(mux);
    in_place.assign_defaults(@TypeOf(mux.*), mux);
    try mux.start(io, .{
        .address = if (ipv6) .{ .ip6 = .loopback(0) } else .{ .ip4 = .loopback(0) },
        .finish_us = try utp.execution_finish(io, 2000),
    });
    defer mux.stop(io) catch {};
    const merkle = @import("../torrent/merkle.zig");
    const left: [32]u8 = @splat(0x31);
    const right: [32]u8 = @splat(0x32);
    var input: [256]u8 = undefined;
    const info = try test_layer_info(&input, merkle.parent(left, right));
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
    var peer: UtpResolvePeer = .{
        .mux = mux,
        .transport = server,
        .info = info,
        .hash = hash,
        .hashes = left ++ right,
    };
    var future = try io.concurrent(UtpResolvePeer.serve, .{&peer});
    defer _ = future.cancel(io) catch {};
    const torrent = try fetch(io, .{
        .address = try mux.address(io),
        .info_hash = hash,
        .timeout_ms = 1000,
        .transport = .utp,
        .utp_workspace = transport,
    }, scratch);
    try std.testing.expectEqual(@as(u32, 2), torrent.piece_count);
    try std.testing.expectEqual(@as(u64, 32768), torrent.length_bytes);
    try std.testing.expectEqualSlices(u8, &hash, &torrent.info_hash);
    try std.testing.expectEqualSlices(u8, &peer.hashes, scratch.hashes[0..64]);
    try future.await(io);
    try std.testing.expectEqual(@as(u8, 2), peer.exchanges);
}

test "v2 resolve uTP: metadata and hash layers share caller workspace across real UDP phases" {
    try test_utp_resolution(false);
}

test "v2 resolve uTP: IPv6 retains metadata and layer identity across shared UDP phases" {
    try test_utp_resolution(true);
}

test "v2 resolve uTP: missing workspace and aliases fail before metadata or layer network" {
    const transport = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(transport);
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var options: Options = .{
        .address = .{ .ip4 = .loopback(1) },
        .info_hash = @splat(0),
        .transport = .utp,
    };
    try std.testing.expectError(error.InvalidBuffers, fetch(std.testing.io, options, scratch));
    options.utp_workspace = @ptrCast(@alignCast(scratch));
    try std.testing.expectError(error.BufferOverlap, fetch(std.testing.io, options, scratch));
    var input: [256]u8 = undefined;
    const info = try test_info(&input, false, false);
    options = test_options(info, false);
    options.address = .{ .ip4 = .loopback(1) };
    options.transport = .utp;
    var buffers: TestBuffers = .{};
    try std.testing.expectError(
        error.InvalidBuffers,
        hydrate(std.testing.io, info, options, buffers.buffers()),
    );
    options.utp_workspace = transport;
    const bytes = std.mem.asBytes(transport);
    inline for (.{ "source", "hashes", "incoming", "outgoing" }) |field| {
        var aliased = buffers.buffers();
        @field(aliased, field) = bytes;
        try std.testing.expectError(
            error.BufferOverlap,
            hydrate(std.testing.io, info, options, aliased),
        );
    }
    inline for (.{ "nodes", "files", "path_components", "layers" }) |field| {
        var aliased = buffers.buffers();
        const Element = @typeInfo(@TypeOf(@field(aliased, field))).pointer.child;
        @field(aliased, field) = @as([*]Element, @ptrCast(@alignCast(transport)))[0..1];
        try std.testing.expectError(
            error.BufferOverlap,
            hydrate(std.testing.io, info, options, aliased),
        );
    }
    try std.testing.expectError(
        error.BufferOverlap,
        hydrate(std.testing.io, bytes[0..2], options, buffers.buffers()),
    );
}
