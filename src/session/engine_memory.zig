const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const bencode = @import("../bencode.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const v2_metainfo = @import("../torrent/metainfo_v2.zig");
const peer_metadata = @import("../peer/metadata.zig");
const file_policy = @import("file_policy.zig");
const seed_peers = @import("seed_peers.zig");
const seed_monitor = @import("seed_monitor.zig");
const piece_controls = @import("piece_controls.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const tracker_url = @import("../tracker/url.zig");
const peer_stats = @import("peer_stats.zig");
const download_peers = @import("download_peers.zig");
const SeenBits = @import("alerts.zig").SeenBits;
pub const path_bytes_max = 4096;
const record_head_bytes = @sizeOf(SeenBits) + path_bytes_max;

pub const metadata_bytes_default = peer_metadata.metadata_bytes_default;
pub const metadata_bytes_limit = peer_metadata.metadata_bytes_limit;
pub const path_components_per_file = 4;
pub const inline_files_max = 4096;
pub const resume_bytes_base = 512 * 1024;
pub const resume_bytes_per_file = 128;
pub const hybrid_paths_max = @import("hybrid_magnet.zig").catalogue_paths_max;
pub const catalog_bytes_max = tracker_tiers.trackers_max * tracker_url.url_bytes_max;

pub fn torrent_capacity(options: Options) usize {
    return @import("torrent_envelope.zig").bytes_for(options.metadata_bytes_max);
}

pub fn record_capacity(options: Options) usize {
    return record_head_bytes + torrent_capacity(options);
}

pub fn record_stride(options: Options) usize {
    return std.mem.alignForward(usize, record_capacity(options), std.heap.page_size_max);
}

pub fn peer_records_capacity(options: Options) usize {
    const download: usize = options.download_peers_max;
    const wanted = @as(usize, options.seed_peers_max) + 2 * download;
    return @min(peer_stats.peers_capacity_max, @max(peer_stats.peers_max, wanted));
}

fn peer_records_external(options: Options) usize {
    const count = peer_records_capacity(options);
    return if (count > peer_stats.peers_max) count else 0;
}

pub fn resume_capacity(options: Options) usize {
    return resume_bytes_base + @as(usize, options.files_capacity) * resume_bytes_per_file +
        options.metadata_bytes_max;
}

pub const Options = struct {
    files_capacity: u32,
    metadata_bytes_max: u32 = metadata_bytes_default,
    deadlines_capacity: u32 = piece_controls.deadlines_default,
    seed_peers_max: u8 = seed_monitor.active_connections_max,
    download_peers_max: u8 = download_peers.peers_default_max,

    pub fn validate(self: Options) !void {
        if (self.files_capacity == 0 or self.files_capacity > file_policy.files_capacity_max)
            return error.InvalidCapacity;
        if (self.metadata_bytes_max < peer_metadata.block_bytes or
            self.metadata_bytes_max > metadata_bytes_limit)
            return error.InvalidCapacity;
        if (self.seed_peers_max == 0 or self.seed_peers_max > seed_peers.peers_capacity_max)
            return error.InvalidPeerLimit;
        try piece_controls.validate_deadlines_capacity(self.deadlines_capacity);
    }

    fn parse_files(self: Options) usize {
        return @max(self.files_capacity, inline_files_max);
    }

    fn path_components(self: Options) usize {
        return self.parse_files() * path_components_per_file;
    }
};

fn priority_words(files_capacity: u32) usize {
    return (2 * @as(usize, files_capacity) + @sizeOf(u64) - 1) / @sizeOf(u64);
}

pub const SlotMemory = struct {
    policy: file_policy.FilePolicyMemory = .{},
    metadata: peer_metadata.Memory = .{},
    resume_priorities: []u8 = &.{},
    start_priorities: []u8 = &.{},
    start_words: []u64 = &.{},
    files: []torrent_module.File = &.{},
    v2_files: []v2_metainfo.File = &.{},
    paths: []bencode.Span = &.{},
    hybrid_paths: []bencode.Span = &.{},
    root_order: []u16 = &.{},
    resume_bytes: []u8 = &.{},
    record: []u8 = &.{},
    torrent_bytes: []u8 = &.{},
    catalog_bytes: []u8 = &.{},
    peer_entries: []peer_stats.Entry = &.{},
    pieces: piece_controls.Memory = .{},
    record_owned: bool = false,

    pub fn init(allocator: std.mem.Allocator, options: Options) !SlotMemory {
        try options.validate();
        const record = try lazy_memory.alloc(allocator, u8, record_capacity(options));
        errdefer free_slice(allocator, record);
        var result = try init_borrowing(allocator, options, record);
        result.record_owned = true;
        return result;
    }

    pub fn init_borrowing(
        allocator: std.mem.Allocator,
        options: Options,
        record: []u8,
    ) !SlotMemory {
        try options.validate();
        std.debug.assert(record.len == record_capacity(options));
        var result: SlotMemory = .{
            .record = record,
            .torrent_bytes = record[record_head_bytes..],
        };
        errdefer result.deinit(allocator);
        const words = file_policy.word_count(options.files_capacity);
        const files_capacity = options.files_capacity;
        result.policy = try file_policy.FilePolicyMemory.init_spare(
            allocator,
            files_capacity,
            words + priority_words(files_capacity),
        );
        result.start_words = result.policy.spare[0..words];
        const priorities = std.mem.sliceAsBytes(result.policy.spare[words..]);
        result.start_priorities = priorities[0..files_capacity];
        result.resume_priorities = priorities[files_capacity..][0..files_capacity];
        result.metadata = try peer_metadata.Memory.init(allocator, .{
            .bytes_max = options.metadata_bytes_max,
        });
        result.files = try lazy_memory.alloc(allocator, torrent_module.File, options.parse_files());
        result.v2_files = try lazy_memory.alloc(allocator, v2_metainfo.File, options.parse_files());
        result.paths = try lazy_memory.alloc(allocator, bencode.Span, options.path_components());
        result.hybrid_paths = try lazy_memory.alloc(allocator, bencode.Span, hybrid_paths_max);
        result.root_order = try lazy_memory.alloc(allocator, u16, options.parse_files());
        result.resume_bytes = try lazy_memory.alloc(allocator, u8, resume_capacity(options));
        result.catalog_bytes = try lazy_memory.alloc(allocator, u8, catalog_bytes_max);
        result.peer_entries = try lazy_memory.alloc(
            allocator,
            peer_stats.Entry,
            peer_records_external(options),
        );
        result.pieces = try piece_controls.Memory.init(allocator, options.deadlines_capacity);
        return result;
    }

    pub fn deinit(self: *SlotMemory, allocator: std.mem.Allocator) void {
        if (self.policy.capacity() != 0) self.policy.deinit(allocator);
        if (self.metadata.bytes.len != 0) self.metadata.deinit(allocator);
        free_slice(allocator, self.files);
        free_slice(allocator, self.v2_files);
        free_slice(allocator, self.paths);
        free_slice(allocator, self.hybrid_paths);
        free_slice(allocator, self.root_order);
        free_slice(allocator, self.resume_bytes);
        if (self.record_owned) {
            free_slice(allocator, self.record);
        } else {
            lazy_memory.discard(self.record);
        }
        free_slice(allocator, self.catalog_bytes);
        free_slice(allocator, self.peer_entries);
        self.pieces.deinit(allocator);
        self.* = .{};
    }

    pub fn discard(self: *const SlotMemory) void {
        self.policy.discard();
        self.metadata.discard();
        lazy_memory.discard(self.files);
        lazy_memory.discard(self.v2_files);
        lazy_memory.discard(self.paths);
        lazy_memory.discard(self.hybrid_paths);
        lazy_memory.discard(self.root_order);
        lazy_memory.discard(self.resume_bytes);
        lazy_memory.discard(self.record);
        lazy_memory.discard(self.catalog_bytes);
        lazy_memory.discard(self.peer_entries);
        self.pieces.discard();
    }

    pub fn bytes_required(options: Options) usize {
        const files = options.parse_files();
        return file_policy.FilePolicyMemory.bytes_required(options.files_capacity) +
            peer_metadata.Memory.bytes_required(.{ .bytes_max = options.metadata_bytes_max }) +
            2 * @as(usize, options.files_capacity) +
            file_policy.word_count(options.files_capacity) * @sizeOf(u64) +
            files * (@sizeOf(torrent_module.File) + @sizeOf(v2_metainfo.File) + @sizeOf(u16)) +
            (options.path_components() + hybrid_paths_max) * @sizeOf(bencode.Span) +
            resume_capacity(options) +
            record_capacity(options) + catalog_bytes_max +
            piece_controls.Memory.bytes_required(options.deadlines_capacity) +
            peer_records_external(options) * @sizeOf(peer_stats.Entry);
    }

    pub fn seen_bits(self: *const SlotMemory) *SeenBits {
        return self.record[0..@sizeOf(SeenBits)];
    }

    pub fn path_bytes(self: *const SlotMemory) *[path_bytes_max]u8 {
        return self.record[@sizeOf(SeenBits)..][0..path_bytes_max];
    }

    pub fn nodes(self: *const SlotMemory) []bencode.Node {
        return self.metadata.nodes;
    }

    pub fn v1_buffers(self: *const SlotMemory) torrent_module.Buffers {
        return .{
            .nodes = self.metadata.nodes,
            .files = self.files,
            .path_components = self.paths,
        };
    }

    pub fn compact_v1(
        self: *const SlotMemory,
        torrent: torrent_module.Torrent,
    ) torrent_module.Torrent {
        if (torrent.source.ptr != self.torrent_bytes.ptr) return torrent;
        if (torrent.files.ptr != self.files.ptr) return torrent;
        if (torrent.path_components.ptr != self.paths.ptr) return torrent;
        const File = torrent_module.File;
        const files_start = std.mem.alignForward(usize, torrent.source.len, @alignOf(File));
        const files_bytes = torrent.files.len * @sizeOf(File);
        const paths_start = std.mem.alignForward(
            usize,
            files_start + files_bytes,
            @alignOf(bencode.Span),
        );
        const paths_bytes = torrent.path_components.len * @sizeOf(bencode.Span);
        if (paths_start + paths_bytes > self.torrent_bytes.len) return torrent;
        const files: []File = @alignCast(std.mem.bytesAsSlice(
            File,
            self.torrent_bytes[files_start..][0..files_bytes],
        ));
        const paths: []bencode.Span = @alignCast(std.mem.bytesAsSlice(
            bencode.Span,
            self.torrent_bytes[paths_start..][0..paths_bytes],
        ));
        @memcpy(files, torrent.files);
        @memcpy(paths, torrent.path_components);
        lazy_memory.discard(self.files);
        lazy_memory.discard(self.paths);
        var compacted = torrent;
        compacted.files = files;
        compacted.path_components = paths;
        return compacted;
    }

    pub fn v2_buffers(self: *const SlotMemory) v2_metainfo.Buffers {
        return .{
            .nodes = self.metadata.nodes,
            .files = self.v2_files,
            .path_components = self.paths,
            .root_order = self.root_order,
        };
    }
};

fn free_slice(allocator: std.mem.Allocator, slice: anytype) void {
    lazy_memory.free(allocator, slice);
}

test "engine memory: startup regions scale with capacity and release without leaks" {
    const allocator = std.testing.allocator;
    var memory = try SlotMemory.init(allocator, .{
        .files_capacity = 5000,
        .metadata_bytes_max = 2 * 1024 * 1024,
        .seed_peers_max = 8,
    });
    defer memory.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 5000), memory.policy.capacity());
    try std.testing.expectEqual(@as(usize, 5000), memory.resume_priorities.len);
    try std.testing.expectEqual(@as(usize, 79), memory.start_words.len);
    try std.testing.expectEqual(@as(usize, 5000), memory.files.len);
    try std.testing.expectEqual(@as(usize, 20000), memory.paths.len);
    try std.testing.expectEqual(@as(usize, 2 * 1024 * 1024), memory.metadata.bytes.len);
    try std.testing.expectEqual(@as(usize, catalog_bytes_max), memory.catalog_bytes.len);
    try std.testing.expectEqual(@as(usize, 8 + 64), memory.peer_entries.len);
    var wide = try SlotMemory.init(allocator, .{ .files_capacity = 16, .seed_peers_max = 255 });
    defer wide.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 255 + 64), wide.peer_entries.len);
    var small = try SlotMemory.init(allocator, .{ .files_capacity = 16 });
    defer small.deinit(allocator);
    try std.testing.expectEqual(@as(usize, inline_files_max), small.files.len);
    try std.testing.expect(SlotMemory.bytes_required(.{ .files_capacity = 16 }) >
        metadata_bytes_default);
}

test "engine memory: a parsed v1 torrent compacts its files and paths behind its bytes" {
    const allocator = std.testing.allocator;
    var memory = try SlotMemory.init(allocator, .{ .files_capacity = 16 });
    defer memory.deinit(allocator);
    const source = "d4:infod5:filesld6:lengthi3e4:pathl1:a1:beed6:lengthi4e4:pathl1:ceee" ++
        "4:name1:n12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee";
    const input = memory.torrent_bytes[0..source.len];
    @memcpy(input, source);
    const parsed = try torrent_module.parse(input, memory.v1_buffers());
    const compacted = memory.compact_v1(parsed);
    const region = @intFromPtr(memory.torrent_bytes.ptr);
    try std.testing.expect(@intFromPtr(compacted.files.ptr) >= region + source.len);
    try std.testing.expect(@intFromPtr(compacted.path_components.ptr) <
        region + std.heap.pageSize());
    try std.testing.expectEqual(@as(usize, 2), compacted.files.len);
    try std.testing.expectEqual(@as(u64, 4), compacted.files[1].length_bytes);
    try std.testing.expectEqual(@as(usize, 3), compacted.path_components.len);
    const last = compacted.path_components[compacted.files[1].path_components_start];
    try std.testing.expectEqualStrings("c", input[last.start..last.end]);
    try std.testing.expectEqual(@as(u64, 0), memory.files[0].length_bytes);
    const foreign = memory.compact_v1(.{
        .source = source,
        .files = compacted.files,
        .path_components = compacted.path_components,
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{},
        .length_bytes = 0,
        .piece_length_bytes = 0,
        .info_hash = @splat(0),
    });
    try std.testing.expectEqual(compacted.files.ptr, foreign.files.ptr);
}

test "engine memory: hostile capacities are rejected before any allocation" {
    const allocator = std.testing.allocator;
    try std.testing.expectError(error.InvalidCapacity, SlotMemory.init(allocator, .{
        .files_capacity = 0,
    }));
    try std.testing.expectError(error.InvalidCapacity, SlotMemory.init(allocator, .{
        .files_capacity = 4,
        .metadata_bytes_max = metadata_bytes_limit + 1,
    }));
    try std.testing.expectError(error.InvalidPeerLimit, SlotMemory.init(allocator, .{
        .files_capacity = 4,
        .seed_peers_max = 0,
    }));
}

test "engine memory: borrowed records keep seen bits and path ahead of the torrent bytes" {
    const allocator = std.testing.allocator;
    const options: Options = .{ .files_capacity = 16 };
    const record = try lazy_memory.alloc(allocator, u8, record_capacity(options));
    defer free_slice(allocator, record);
    var memory = try SlotMemory.init_borrowing(allocator, options, record);
    try std.testing.expectEqual(record.ptr, memory.seen_bits().ptr);
    try std.testing.expectEqual(record.ptr + @sizeOf(SeenBits), memory.path_bytes().ptr);
    try std.testing.expectEqual(record.ptr + record_head_bytes, memory.torrent_bytes.ptr);
    try std.testing.expectEqual(torrent_capacity(options), memory.torrent_bytes.len);
    try std.testing.expect(!memory.record_owned);
    memory.seen_bits()[0] = 0x80;
    memory.torrent_bytes[0] = 'd';
    memory.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 0), memory.torrent_bytes.len);
    try std.testing.expectEqual(@as(u8, 0), record[0]);
    try std.testing.expectEqual(@as(u8, 0), record[record_head_bytes]);
}
