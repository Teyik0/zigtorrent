const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const lazy_memory = @import("../io/lazy_memory.zig");
const Io = std.Io;
const resume_data = @import("../storage/resume_data.zig");
const files_module = @import("../storage/files.zig");
const reselection = @import("../storage/reselection.zig");
const file_policy = @import("file_policy.zig");
const stream_module = @import("stream.zig");
const local_availability = @import("local_availability.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const piece_controls = @import("piece_controls.zig");
const resume_controls = @import("resume_controls.zig");
const resume_trees = @import("resume_trees.zig");
const queue_bitmask_bytes_max = piece_controls.queue_blocks_max / 8;

pub const bytes_max = 512 * 1024;
pub const peers_restore_max = resume_data.peers_max;

pub const Totals = struct {
    uploaded_bytes: u64 = 0,
    downloaded_bytes: u64 = 0,
    added_time_s: i64 = 0,
    completed_time_s: i64 = 0,
    active_time_s: i64 = 0,
    seeding_time_s: i64 = 0,
    finished_time_s: i64 = 0,
    last_download_s: i64 = 0,
    last_upload_s: i64 = 0,
};

pub const Limits = struct { upload_rate_limit: i64 = -1, download_rate_limit: i64 = -1 };

pub const Capture = struct {
    live: *stream_module.Live,
    catalog: tracker_tiers.Catalog,
    save_path: []const u8,
    totals: Totals,
    uploaded_bytes: u64,
    downloaded_bytes: u64,
    paused: bool,
    seed_mode: bool,
    super_seeding: bool,
    auto_managed: bool = false,
    share_mode: bool = false,
    file_priorities: ?[]const u8 = null,
    files_in_place: bool = false,
    selected_files: u64 = std.math.maxInt(u64),
    url_seeds: []const []const u8 = &.{},
    http_seeds: []const []const u8 = &.{},
    mapped_files: []const []const u8 = &.{},
    peers: []const u8 = "",
    peers6: []const u8 = "",
    limits: Limits = .{},
    previous: ?resume_data.ResumeData = null,
    piece_priorities: ?[]const u8 = null,
    sequential_download: bool = false,
    upload_mode: bool = false,
    controls: ?*const resume_controls.Controls = null,
};

pub const Workspace = struct {
    bits: [stream_module.pieces_max / 8]u8 = undefined,
    pieces: [stream_module.pieces_max]u8 = undefined,
    trackers: [resume_data.trackers_max]resume_data.Tracker = undefined,
    stamps: [resume_data.files_max]resume_data.FileStamp = undefined,
    priorities: [resume_data.files_max]u8 = undefined,
    unfinished: [resume_data.unfinished_max]resume_data.Unfinished = undefined,
    queue: [piece_controls.queue_pieces_max]piece_controls.QueueEntry = undefined,
    queue_unfinished: [piece_controls.queue_pieces_max]resume_data.Unfinished = undefined,
    queue_bitmasks: [piece_controls.queue_pieces_max][queue_bitmask_bytes_max]u8 = undefined,
    peers: [resume_data.peers_max * 6]u8 = undefined,
    peers6: [resume_data.peers_max * 18]u8 = undefined,
    urls: [resume_data.url_seeds_max][]const u8 = undefined,
    http_urls: [resume_data.url_seeds_max][]const u8 = undefined,
    http_snapshot: @import("../webseed/table.zig").Snapshot = .{},
    mapped_files: [resume_data.files_max][]const u8 = undefined,
    decode: resume_data.Workspace = .{},
    trees: resume_trees.Workspace = .{},
    memory: Memory = .{},

    fn scaled(self: *const Workspace) bool {
        return self.memory.priorities.len > resume_data.files_max;
    }

    pub fn stamps_buffer(self: *Workspace) []resume_data.FileStamp {
        return if (self.scaled()) self.memory.stamps else &self.stamps;
    }

    pub fn priorities_buffer(self: *Workspace) []u8 {
        return if (self.scaled()) self.memory.priorities else &self.priorities;
    }

    pub fn mapped_files_buffer(self: *Workspace) [][]const u8 {
        return if (self.scaled()) self.memory.mapped_files else &self.mapped_files;
    }

    pub fn attach(self: *Workspace, memory: Memory) void {
        self.memory = memory;
    }

    pub fn decode_bytes(self: *Workspace, bytes: []const u8) !resume_data.ResumeData {
        return resume_data.decode_with(bytes, &self.decode, self.memory.decode);
    }

    pub fn nodes(self: *Workspace) []@import("../bencode.zig").Node {
        if (self.scaled()) return self.memory.decode.nodes;
        return &self.decode.nodes;
    }
};

pub const Memory = struct {
    stamps: []resume_data.FileStamp = &.{},
    priorities: []u8 = &.{},
    mapped_files: [][]const u8 = &.{},
    decode: resume_data.Memory = .{},

    pub fn init(allocator: std.mem.Allocator, files_capacity: u32) !Memory {
        var result: Memory = .{};
        errdefer result.deinit(allocator);
        result.decode = try resume_data.Memory.init(allocator, files_capacity);
        result.stamps = try lazy_memory.alloc(allocator, resume_data.FileStamp, files_capacity);
        result.priorities = try lazy_memory.alloc(allocator, u8, files_capacity);
        result.mapped_files = try lazy_memory.alloc(allocator, []const u8, files_capacity);
        return result;
    }

    pub fn deinit(self: *Memory, allocator: std.mem.Allocator) void {
        self.decode.deinit(allocator);
        if (self.stamps.len != 0) lazy_memory.free(allocator, self.stamps);
        if (self.priorities.len != 0) lazy_memory.free(allocator, self.priorities);
        if (self.mapped_files.len != 0) lazy_memory.free(allocator, self.mapped_files);
        self.* = .{};
    }

    pub fn bytes_required(files_capacity: u32) usize {
        const per_file = @sizeOf(resume_data.FileStamp) + 1 + @sizeOf([]const u8);
        return resume_data.Memory.bytes_required(files_capacity) + files_capacity * per_file;
    }
};

pub fn build(io: Io, capture: Capture, workspace: *Workspace) !resume_data.ResumeData {
    const availability = try local_availability.capture(capture.live, &workspace.bits);
    var result = retained(capture.previous);
    result.save_path = capture.save_path;
    result.pieces = try resume_data.pieces_from_bitfield(
        availability.piece_bits,
        availability.piece_count,
        &workspace.pieces,
    );
    result.trackers = try copy_trackers(capture.catalog, &workspace.trackers);
    result.total_uploaded = capture.totals.uploaded_bytes +| capture.uploaded_bytes;
    result.total_downloaded = capture.totals.downloaded_bytes +| capture.downloaded_bytes;
    apply_times(&result, capture.totals);
    apply_flags(&result, capture);
    if (capture.url_seeds.len != 0) result.url_seeds = capture.url_seeds;
    if (capture.http_seeds.len != 0) result.http_seeds = capture.http_seeds;
    if (capture.mapped_files.len != 0) result.mapped_files = capture.mapped_files;
    result.peers = capture.peers;
    result.peers6 = capture.peers6;
    if (capture.piece_priorities) |values| result.piece_priority = values;
    result.sequential_download = capture.sequential_download;
    result.upload_mode = capture.upload_mode;
    if (result.piece_priority.len != result.pieces.len) result.piece_priority = "";
    if (try live_unfinished(io, capture.live, workspace)) |entries| result.unfinished = entries;
    result.unfinished = filter_unfinished(result, &workspace.unfinished);
    try identify(capture.live, &result, &workspace.trees);
    result.save_path = libtorrent_save_path(capture.save_path, result.name);
    if (capture.controls) |controls| apply_controls(&result, controls);
    result.file_priority = try priorities(capture, result_files(capture.live), workspace);
    if (capture.live.storage_ready.load(.acquire)) {
        try capture.live.storage_mutex.lock(io);
        defer capture.live.storage_mutex.unlock(io);
        result.file_stamps = try capture_stamps(
            io,
            capture.live.storage,
            workspace.stamps_buffer(),
        );
        drop_in_place(capture.live, result.file_priority, workspace.pieces[0..result.pieces.len]);
    } else if (capture.files_in_place) result.file_stamps = &.{};
    return result;
}

fn drop_in_place(live: *stream_module.Live, file_priority: []const u8, pieces: []u8) void {
    const torrent = live.metadata() catch return;
    switch (live.storage) {
        .single => {},
        .multi => |files| reselection.drop_in_place(files, torrent, file_priority, pieces),
    }
}

pub fn selection_kept(data: resume_data.ResumeData, initial: file_policy.Initial) bool {
    for (data.file_priority, 0..) |priority, index| {
        const wanted = switch (initial) {
            .mask => |bits| index >= 64 or bits >> @intCast(index) & 1 != 0,
            .words => |words| index / 64 < words.len and
                words[index / 64] >> @intCast(index % 64) & 1 != 0,
            .priorities => |values| index >= values.len or values[index] != 0,
        };
        if (wanted != (priority != 0)) return false;
    }
    return true;
}

fn retained(previous: ?resume_data.ResumeData) resume_data.ResumeData {
    const value = previous orelse return .{};
    return .{
        .piece_priority = value.piece_priority,
        .url_seeds = value.url_seeds,
        .trees = value.trees,
        .http_seeds = value.http_seeds,
        .banned_peers = value.banned_peers,
        .banned_peers6 = value.banned_peers6,
        .unfinished = value.unfinished,
        .last_seen_complete_s = value.last_seen_complete_s,
        .num_complete = value.num_complete,
        .num_incomplete = value.num_incomplete,
        .num_downloaded = value.num_downloaded,
        .upload_mode = value.upload_mode,
        .sequential_download = value.sequential_download,
        .apply_ip_filter = value.apply_ip_filter,
        .stop_when_ready = value.stop_when_ready,
        .disable_dht = value.disable_dht,
        .disable_lsd = value.disable_lsd,
        .disable_pex = value.disable_pex,
        .i2p = value.i2p,
        .max_connections = value.max_connections,
        .max_uploads = value.max_uploads,
    };
}

fn apply_times(result: *resume_data.ResumeData, totals: Totals) void {
    result.added_time_s = totals.added_time_s;
    result.completed_time_s = totals.completed_time_s;
    result.active_time_s = totals.active_time_s;
    result.seeding_time_s = totals.seeding_time_s;
    result.finished_time_s = totals.finished_time_s;
    result.last_download_s = totals.last_download_s;
    result.last_upload_s = totals.last_upload_s;
}

fn apply_flags(result: *resume_data.ResumeData, capture: Capture) void {
    result.paused = capture.paused;
    result.seed_mode = capture.seed_mode;
    result.super_seeding = capture.super_seeding;
    result.auto_managed = capture.auto_managed;
    result.share_mode = capture.share_mode;
    result.upload_rate_limit = capture.limits.upload_rate_limit;
    result.download_rate_limit = capture.limits.download_rate_limit;
}

fn live_unfinished(
    io: Io,
    live: *stream_module.Live,
    workspace: *Workspace,
) !?[]const resume_data.Unfinished {
    const queue = try live.pieces.copy_queue(io, &workspace.queue) orelse return null;
    var length: usize = 0;
    for (queue) |*entry| {
        const output = &workspace.queue_bitmasks[length];
        const bitmask = try piece_controls.unfinished_bitmask(entry, output);
        if (bitmask.len == 0) continue;
        workspace.queue_unfinished[length] = .{ .piece = entry.piece_index, .bitmask = bitmask };
        length += 1;
    }
    return workspace.queue_unfinished[0..length];
}

fn filter_unfinished(
    result: resume_data.ResumeData,
    output: []resume_data.Unfinished,
) []const resume_data.Unfinished {
    var length: usize = 0;
    for (result.unfinished) |entry| {
        if (entry.piece >= result.pieces.len or result.pieces[entry.piece] & 1 != 0) continue;
        if (length == output.len) break;
        output[length] = entry;
        length += 1;
    }
    return output[0..length];
}

fn apply_controls(result: *resume_data.ResumeData, controls: *const resume_controls.Controls) void {
    result.max_connections = controls.max_connections;
    result.max_uploads = controls.max_uploads;
    result.disable_dht = controls.disable_dht;
    result.disable_lsd = controls.disable_lsd;
    result.disable_pex = controls.disable_pex;
    result.banned_peers = controls.banned_peers();
    result.banned_peers6 = controls.banned_peers6();
}

pub fn libtorrent_save_path(path: []const u8, name: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    if (name.len == 0 or !std.mem.eql(u8, std.fs.path.basename(trimmed), name)) return path;
    const parent = std.fs.path.dirname(trimmed) orelse return path;
    return if (parent.len == 0) "/" else parent;
}

fn identify(
    live: *stream_module.Live,
    result: *resume_data.ResumeData,
    trees: *resume_trees.Workspace,
) !void {
    switch (try live.metadata_format()) {
        .v1 => {
            const torrent = try live.metadata();
            result.info_hash = torrent.info_hash;
            result.name = span_bytes(torrent.source, torrent.name);
            result.info = torrent.info_bytes() catch "";
        },
        .v2 => {
            const torrent = try live.metadata_v2();
            result.info_hash2 = torrent.info_hash;
            if (torrent.hybrid) |hybrid| result.info_hash = hybrid.info_hash;
            result.name = span_bytes(torrent.source, torrent.name);
            result.info = span_bytes(torrent.source, torrent.info);
            result.piece_layers = torrent.piece_layers_bytes() catch "";
            if (resume_trees.generate(torrent, trees)) |generated| result.trees = generated;
        },
    }
}

fn result_files(live: *stream_module.Live) usize {
    const format = live.metadata_format() catch return 0;
    return switch (format) {
        .v1 => (live.metadata() catch return 0).files.len,
        .v2 => (live.metadata_v2() catch return 0).files.len,
    };
}

fn span_bytes(source: []const u8, span: @import("../bencode.zig").Span) []const u8 {
    if (span.start > span.end or span.end > source.len) return "";
    return source[span.start..span.end];
}

fn priorities(capture: Capture, count: usize, workspace: *Workspace) ![]const u8 {
    const output = workspace.priorities_buffer();
    if (count > output.len) return error.TooManyResumeEntries;
    if (capture.file_priorities) |values| if (values.len == count) {
        @memcpy(output[0..count], values);
        return output[0..count];
    };
    for (0..count) |index| {
        const selected = index >= 64 or capture.selected_files >> @intCast(index) & 1 != 0;
        output[index] = if (selected) 4 else 0;
    }
    return output[0..count];
}

fn copy_trackers(
    catalog: tracker_tiers.Catalog,
    output: []resume_data.Tracker,
) ![]const resume_data.Tracker {
    if (catalog.len > output.len) return error.TooManyResumeEntries;
    var tier_previous: u8 = 0;
    for (catalog.entries[0..catalog.len], 0..) |entry, index| {
        const tier = @max(entry.tier, tier_previous);
        output[index] = .{ .url = entry.url, .tier = tier };
        tier_previous = tier;
    }
    return output[0..catalog.len];
}

pub fn capture_stamps(
    io: Io,
    storage: files_module.Storage,
    output: []resume_data.FileStamp,
) ![]const resume_data.FileStamp {
    switch (storage) {
        .single => |file| {
            if (output.len == 0) return error.TooManyResumeEntries;
            output[0] = try stamp(io, file);
            return output[0..1];
        },
        .multi => |workspace| {
            if (workspace.count > output.len) return error.TooManyResumeEntries;
            for (workspace.active_entries(), 0..) |entry, index| {
                output[index] = if (entry.materialized)
                    stamp_of(try files_module.entry_stat(io, workspace, index))
                else
                    .{ .size_bytes = 0, .mtime_s = 0 };
            }
            return output[0..workspace.count];
        },
    }
}

fn stamp(io: Io, file: Io.File) !resume_data.FileStamp {
    return stamp_of(try file.stat(io));
}

fn stamp_of(stat: Io.File.Stat) resume_data.FileStamp {
    return .{ .size_bytes = stat.size, .mtime_s = stat.mtime.toSeconds() };
}

pub fn wall_seconds(io: Io) i64 {
    return Io.Clock.real.now(io).toSeconds();
}

pub fn complete(data: resume_data.ResumeData, piece_count: u32) bool {
    return resume_data.all_pieces(data, piece_count);
}

pub fn trusted_pieces(
    data: resume_data.ResumeData,
    piece_count: u32,
    actual: []const resume_data.FileStamp,
    output: []u8,
) !?[]const u8 {
    if (!resume_data.any_piece(data)) return null;
    if (!resume_data.pieces_match(data, piece_count)) return null;
    if (!resume_data.stamps_match(data.file_stamps, actual)) return null;
    if (data.file_version == 1)
        for (data.pieces) |byte| if (byte & ~@as(u8, 3) != 0) return error.InvalidResumeData;
    return try resume_data.bitfield_of(data, piece_count, output);
}

pub fn selected_mask(file_priority: []const u8) ?u64 {
    if (file_priority.len == 0 or file_priority.len > 64) return null;
    var mask: u64 = 0;
    for (file_priority, 0..) |priority, index| {
        if (priority != 0) mask |= @as(u64, 1) << @intCast(index);
    }
    return mask;
}

pub fn verify_identity(data: resume_data.ResumeData, v1: ?[20]u8, v2: ?[32]u8) !void {
    if (v2) |hash| {
        const recorded = data.info_hash2 orelse return error.ResumeInfoHashMismatch;
        if (!std.mem.eql(u8, &recorded, &hash)) return error.ResumeInfoHashMismatch;
    }
    if (v1) |hash| {
        const recorded = data.info_hash orelse return error.ResumeInfoHashMismatch;
        if (!std.mem.eql(u8, &recorded, &hash)) return error.ResumeInfoHashMismatch;
    }
    if (v1 == null and v2 == null) return error.ResumeInfoHashMismatch;
}

pub fn peer_addresses(
    data: resume_data.ResumeData,
    output: []Io.net.IpAddress,
) []const Io.net.IpAddress {
    var length: usize = 0;
    var cursor: usize = 0;
    while (cursor + 6 <= data.peers.len and length < output.len) : (cursor += 6) {
        const record = data.peers[cursor..][0..6];
        output[length] = .{ .ip4 = .{
            .bytes = record[0..4].*,
            .port = std.mem.readInt(u16, record[4..6], .big),
        } };
        length += @intFromBool(output[length].getPort() != 0);
    }
    cursor = 0;
    while (cursor + 18 <= data.peers6.len and length < output.len) : (cursor += 18) {
        const record = data.peers6[cursor..][0..18];
        output[length] = .{ .ip6 = .{
            .bytes = record[0..16].*,
            .port = std.mem.readInt(u16, record[16..18], .big),
        } };
        length += @intFromBool(output[length].getPort() != 0);
    }
    return output[0..length];
}

pub const Stamps = struct {
    recorded: []const resume_data.FileStamp,
    output: []resume_data.FileStamp,
};

pub fn file_stamps_for(
    io: Io,
    torrent: torrent_module.Torrent,
    options: files_module.Options,
    workspace: *files_module.Workspace,
    stamps: Stamps,
) ![]const resume_data.FileStamp {
    var read_only = options;
    read_only.read_only = true;
    read_only.resume_existing = true;
    const storage = try files_module.open(io, torrent, read_only, workspace);
    defer storage.close(io);
    const captured = try capture_stamps(io, storage, stamps.output);
    if (stamps.recorded.len != torrent.files.len) return captured;
    for (torrent.files, stamps.recorded, stamps.output[0..captured.len]) |file, recorded, *output| {
        if (file.attributes.padding) output.* = recorded;
    }
    return captured;
}

test "resume session: identity, completion and compact peer restoration are explicit" {
    const hash: [20]u8 = @splat(7);
    const other: [20]u8 = @splat(8);
    const data: resume_data.ResumeData = .{
        .info_hash = hash,
        .peers = &.{ 203, 0, 113, 9, 0x1a, 0xe1, 1, 2, 3, 4, 0, 0 },
    };
    try verify_identity(data, hash, null);
    try std.testing.expectError(error.ResumeInfoHashMismatch, verify_identity(data, other, null));
    try std.testing.expectError(
        error.ResumeInfoHashMismatch,
        verify_identity(data, null, @as([32]u8, @splat(1))),
    );
    var addresses: [4]Io.net.IpAddress = undefined;
    const peers = peer_addresses(data, &addresses);
    try std.testing.expectEqual(@as(usize, 1), peers.len);
    try std.testing.expectEqual(@as(u16, 6881), peers[0].getPort());
    try std.testing.expect(complete(.{ .pieces = &.{ 1, 3, 1 } }, 3));
    try std.testing.expect(!complete(.{ .pieces = &.{ 1, 2 } }, 2));
    try std.testing.expect(!complete(.{ .pieces = &.{ 1, 1 } }, 3));
    try std.testing.expect(!complete(.{}, 0));
    try std.testing.expect(complete(.{ .file_version = 2, .pieces = &.{0xe0} }, 3));
    try std.testing.expect(!complete(.{ .file_version = 2, .pieces = &.{0xc0} }, 3));
    try std.testing.expectEqual(@as(?u64, 0b101), selected_mask(&.{ 4, 0, 1 }));
    try std.testing.expect(selected_mask(&.{}) == null);
}

test "resume session: tracker tiers stay ascending for libtorrent tier lists" {
    var catalog: tracker_tiers.Catalog = .{};
    try catalog.append("udp://a.example:1/announce", 1);
    try catalog.append("udp://b.example:1/announce", 0);
    var output: [4]resume_data.Tracker = undefined;
    const copied = try copy_trackers(catalog, &output);
    try std.testing.expectEqual(@as(u8, 1), copied[0].tier);
    try std.testing.expectEqual(@as(u8, 1), copied[1].tier);
}

test "resume session: partial pieces become a trusted bitfield only when stamps match" {
    const stamps = [_]resume_data.FileStamp{.{ .size_bytes = 9, .mtime_s = 4 }};
    const data: resume_data.ResumeData = .{ .pieces = &.{ 1, 0, 1 }, .file_stamps = &stamps };
    var output: [1]u8 = undefined;
    const bits = (try trusted_pieces(data, 3, &stamps, &output)).?;
    try std.testing.expectEqualSlices(u8, &.{0xa0}, bits);
    try std.testing.expect((try trusted_pieces(data, 4, &stamps, &output)) == null);
    const moved = [_]resume_data.FileStamp{.{ .size_bytes = 9, .mtime_s = 5 }};
    try std.testing.expect((try trusted_pieces(data, 3, &moved, &output)) == null);
    const unstamped: resume_data.ResumeData = .{ .pieces = &.{ 1, 0, 1 } };
    try std.testing.expect((try trusted_pieces(unstamped, 3, &.{}, &output)) == null);
    const packed_bits: resume_data.ResumeData = .{
        .file_version = 2,
        .pieces = &.{0xa0},
        .file_stamps = &stamps,
    };
    const packed_trusted = (try trusted_pieces(packed_bits, 3, &stamps, &output)).?;
    try std.testing.expectEqualSlices(u8, &.{0xa0}, packed_trusted);
    try std.testing.expect((try trusted_pieces(packed_bits, 9, &stamps, &output)) == null);
    const hostile: resume_data.ResumeData = .{ .pieces = &.{ 1, 9, 1 }, .file_stamps = &stamps };
    const rejected = trusted_pieces(hostile, 3, &stamps, &output);
    try std.testing.expectError(error.InvalidResumeData, rejected);
}

test "resume session: recorded padding stamps stay trusted without the padding files" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "output/.pad");
    try temporary.dir.writeFile(io, .{ .sub_path = "output/a", .data = "a" });
    try temporary.dir.writeFile(io, .{ .sub_path = "output/.pad/3", .data = "xxx" });
    var nodes: [32]@import("../bencode.zig").Node = undefined;
    var files: [2]torrent_module.File = undefined;
    var components: [3]@import("../bencode.zig").Span = undefined;
    const torrent = try torrent_module.parse("d4:infod5:filesl" ++
        "d6:lengthi1e4:pathl1:aeed4:attr1:p6:lengthi3e4:pathl4:.pad1:3ee" ++
        "e4:name4:root12:piece lengthi4e6:pieces20:01234567890123456789ee", .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &components,
    });
    var parent: [files_module.path_bytes_max]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const output = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..parent_len]});
    var workspace: files_module.Workspace = .{};
    var stamps: [2]resume_data.FileStamp = undefined;
    const recorded = [_]resume_data.FileStamp{
        .{ .size_bytes = 9, .mtime_s = 1 },
        .{ .size_bytes = 3, .mtime_s = 77 },
    };
    const actual = try file_stamps_for(io, torrent, .{ .path = output }, &workspace, .{
        .recorded = &recorded,
        .output = &stamps,
    });
    try std.testing.expectEqual(recorded[1], actual[1]);
    try std.testing.expectEqual(@as(u64, 1), actual[0].size_bytes);
    const unknown = try file_stamps_for(io, torrent, .{ .path = output }, &workspace, .{
        .recorded = &.{},
        .output = &stamps,
    });
    try std.testing.expectEqual(@as(u64, 0), unknown[1].size_bytes);
}

test "resume session: published download queue becomes libtorrent unfinished bitmasks" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const live = try allocator.create(stream_module.Live);
    defer allocator.destroy(live);
    @import("../io/in_place.zig").assign_defaults(stream_module.Live, live);
    var memory = try piece_controls.Memory.init(allocator, piece_controls.deadlines_default);
    defer memory.deinit(allocator);
    live.pieces.attach(memory);
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    @import("../io/in_place.zig").assign_defaults(Workspace, workspace);
    try std.testing.expect(try live_unfinished(io, live, workspace) == null);
    var entries: [2]piece_controls.QueueEntry = undefined;
    entries[0] = .{ .piece_index = 3, .blocks_count = 9 };
    @memset(entries[0].states[0..9], .requested);
    entries[0].states[0] = .finished;
    entries[0].states[8] = .finished;
    entries[1] = .{ .piece_index = 5, .blocks_count = 2 };
    @memset(entries[1].states[0..2], .requested);
    try live.pieces.publish_queue(io, &entries);
    const unfinished = (try live_unfinished(io, live, workspace)).?;
    try std.testing.expectEqual(@as(usize, 1), unfinished.len);
    try std.testing.expectEqual(@as(u32, 3), unfinished[0].piece);
    try std.testing.expectEqualSlices(u8, &.{ 0x80, 0x80 }, unfinished[0].bitmask);
}
