const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const bencode = @import("../bencode.zig");

pub const trackers_max = 64;
pub const tracker_url_bytes_max = 2048;
pub const url_seeds_max = 32;
pub const files_max = 4096;
pub const files_scaled_max = 65536;
pub const nodes_per_file = 8;
pub const unfinished_max = 256;
pub const peers_max = 200;
pub const nodes_max = 32768;
pub const priority_max = 7;
pub const file_format = "libtorrent resume file";
pub const libtorrent_version = "2.0.0.0";
pub const file_version = 1;
pub const file_version_max = 2;
pub const hash_bytes_v2 = 32;

pub const Tracker = struct { url: []const u8, tier: u8 };
pub const FileStamp = struct { size_bytes: u64, mtime_s: i64 };
pub const Unfinished = struct { piece: u32, bitmask: []const u8 };
pub const MerkleTree = struct {
    hashes: []const u8,
    mask: []const u8 = "",
    verified: []const u8 = "",
};

pub const ResumeData = struct {
    file_version: u8 = file_version,
    info_hash: ?[20]u8 = null,
    info_hash2: ?[32]u8 = null,
    name: []const u8 = "",
    save_path: []const u8 = "",
    info: []const u8 = "",
    piece_layers: []const u8 = "",
    trees: []const MerkleTree = &.{},
    pieces: []const u8 = "",
    piece_priority: []const u8 = "",
    file_priority: []const u8 = "",
    trackers: []const Tracker = &.{},
    url_seeds: []const []const u8 = &.{},
    http_seeds: []const []const u8 = &.{},
    mapped_files: []const []const u8 = &.{},
    peers: []const u8 = "",
    peers6: []const u8 = "",
    banned_peers: []const u8 = "",
    banned_peers6: []const u8 = "",
    file_stamps: []const FileStamp = &.{},
    unfinished: []const Unfinished = &.{},
    total_uploaded: u64 = 0,
    total_downloaded: u64 = 0,
    active_time_s: i64 = 0,
    finished_time_s: i64 = 0,
    seeding_time_s: i64 = 0,
    added_time_s: i64 = 0,
    completed_time_s: i64 = 0,
    last_download_s: i64 = 0,
    last_upload_s: i64 = 0,
    last_seen_complete_s: i64 = 0,
    num_complete: i64 = -1,
    num_incomplete: i64 = -1,
    num_downloaded: i64 = -1,
    paused: bool = false,
    auto_managed: bool = true,
    seed_mode: bool = false,
    super_seeding: bool = false,
    sequential_download: bool = false,
    share_mode: bool = false,
    upload_mode: bool = false,
    apply_ip_filter: bool = true,
    stop_when_ready: bool = false,
    disable_dht: bool = false,
    disable_lsd: bool = false,
    disable_pex: bool = false,
    i2p: bool = false,
    upload_rate_limit: i64 = -1,
    download_rate_limit: i64 = -1,
    max_connections: i64 = -1,
    max_uploads: i64 = -1,
};

pub const Memory = struct {
    nodes: []bencode.Node = &.{},
    mapped_files: [][]const u8 = &.{},
    file_priority: []u8 = &.{},
    file_stamps: []FileStamp = &.{},
    trees: []MerkleTree = &.{},

    pub fn init(allocator: std.mem.Allocator, files_capacity: u32) !Memory {
        if (files_capacity == 0 or files_capacity > files_scaled_max) return error.InvalidCapacity;
        var result: Memory = .{};
        errdefer result.deinit(allocator);
        result.nodes = try lazy_memory.alloc(allocator, bencode.Node, nodes_for(files_capacity));
        result.mapped_files = try lazy_memory.alloc(allocator, []const u8, files_capacity);
        result.file_priority = try lazy_memory.alloc(allocator, u8, files_capacity);
        result.file_stamps = try lazy_memory.alloc(allocator, FileStamp, files_capacity);
        result.trees = try lazy_memory.alloc(allocator, MerkleTree, files_capacity);
        return result;
    }

    pub fn deinit(self: *Memory, allocator: std.mem.Allocator) void {
        if (self.nodes.len != 0) lazy_memory.free(allocator, self.nodes);
        if (self.mapped_files.len != 0) lazy_memory.free(allocator, self.mapped_files);
        if (self.file_priority.len != 0) lazy_memory.free(allocator, self.file_priority);
        if (self.file_stamps.len != 0) lazy_memory.free(allocator, self.file_stamps);
        if (self.trees.len != 0) lazy_memory.free(allocator, self.trees);
        self.* = .{};
    }

    pub fn bytes_required(files_capacity: u32) usize {
        const per_file = @sizeOf([]const u8) + 1 + @sizeOf(FileStamp) + @sizeOf(MerkleTree);
        return nodes_for(files_capacity) * @sizeOf(bencode.Node) + files_capacity * per_file;
    }

    fn nodes_for(files_capacity: u32) usize {
        return nodes_max + @as(usize, files_capacity) * nodes_per_file;
    }
};

pub const Workspace = struct {
    nodes: [nodes_max]bencode.Node = undefined,
    trackers: [trackers_max]Tracker = undefined,
    url_seeds: [url_seeds_max][]const u8 = undefined,
    http_seeds: [url_seeds_max][]const u8 = undefined,
    mapped_files: [files_max][]const u8 = undefined,
    file_priority: [files_max]u8 = undefined,
    file_stamps: [files_max]FileStamp = undefined,
    unfinished: [unfinished_max]Unfinished = undefined,
    trees: [files_max]MerkleTree = undefined,
};

const Kind = enum { unsigned, signed, flag, limit };
const IntegerField = struct { key: []const u8, field: []const u8, kind: Kind };

const integer_fields = [_]IntegerField{
    .{ .key = "active_time", .field = "active_time_s", .kind = .signed },
    .{ .key = "added_time", .field = "added_time_s", .kind = .signed },
    .{ .key = "apply_ip_filter", .field = "apply_ip_filter", .kind = .flag },
    .{ .key = "auto_managed", .field = "auto_managed", .kind = .flag },
    .{ .key = "completed_time", .field = "completed_time_s", .kind = .signed },
    .{ .key = "disable_dht", .field = "disable_dht", .kind = .flag },
    .{ .key = "disable_lsd", .field = "disable_lsd", .kind = .flag },
    .{ .key = "disable_pex", .field = "disable_pex", .kind = .flag },
    .{ .key = "download_rate_limit", .field = "download_rate_limit", .kind = .limit },
    .{ .key = "finished_time", .field = "finished_time_s", .kind = .signed },
    .{ .key = "i2p", .field = "i2p", .kind = .flag },
    .{ .key = "last_download", .field = "last_download_s", .kind = .signed },
    .{ .key = "last_seen_complete", .field = "last_seen_complete_s", .kind = .signed },
    .{ .key = "last_upload", .field = "last_upload_s", .kind = .signed },
    .{ .key = "max_connections", .field = "max_connections", .kind = .limit },
    .{ .key = "max_uploads", .field = "max_uploads", .kind = .limit },
    .{ .key = "num_complete", .field = "num_complete", .kind = .limit },
    .{ .key = "num_downloaded", .field = "num_downloaded", .kind = .limit },
    .{ .key = "num_incomplete", .field = "num_incomplete", .kind = .limit },
    .{ .key = "paused", .field = "paused", .kind = .flag },
    .{ .key = "seed_mode", .field = "seed_mode", .kind = .flag },
    .{ .key = "seeding_time", .field = "seeding_time_s", .kind = .signed },
    .{ .key = "sequential_download", .field = "sequential_download", .kind = .flag },
    .{ .key = "share_mode", .field = "share_mode", .kind = .flag },
    .{ .key = "stop_when_ready", .field = "stop_when_ready", .kind = .flag },
    .{ .key = "super_seeding", .field = "super_seeding", .kind = .flag },
    .{ .key = "total_downloaded", .field = "total_downloaded", .kind = .unsigned },
    .{ .key = "total_uploaded", .field = "total_uploaded", .kind = .unsigned },
    .{ .key = "upload_mode", .field = "upload_mode", .kind = .flag },
    .{ .key = "upload_rate_limit", .field = "upload_rate_limit", .kind = .limit },
};

const StringField = struct { key: []const u8, field: []const u8 };
const string_fields = [_]StringField{
    .{ .key = "banned_peers", .field = "banned_peers" },
    .{ .key = "banned_peers6", .field = "banned_peers6" },
    .{ .key = "name", .field = "name" },
    .{ .key = "peers", .field = "peers" },
    .{ .key = "peers6", .field = "peers6" },
    .{ .key = "piece_priority", .field = "piece_priority" },
    .{ .key = "pieces", .field = "pieces" },
    .{ .key = "save_path", .field = "save_path" },
};

const Children = struct {
    tree: bencode.Tree,
    current: bencode.NodeIndex,
    remaining: u32,

    fn init(tree: bencode.Tree, node: bencode.Node) Children {
        return .{ .tree = tree, .current = node.first_child, .remaining = node.child_count };
    }

    fn next(self: *Children) !?bencode.Node {
        if (self.remaining == 0) return null;
        const node = self.tree.get_node(self.current) orelse return error.InvalidResumeData;
        self.current = node.next_sibling;
        self.remaining -= 1;
        return node;
    }
};

fn string_of(tree: bencode.Tree, node: bencode.Node) ![]const u8 {
    if (node.data != .string) return error.InvalidResumeData;
    return tree.bytes(node.data.string) orelse error.InvalidResumeData;
}

fn integer_of(node: bencode.Node) !i64 {
    if (node.data != .integer) return error.InvalidResumeData;
    return node.data.integer;
}

fn list_of(node: bencode.Node, kind: std.meta.Tag(bencode.Node.Data)) !void {
    if (std.meta.activeTag(node.data) != kind) return error.InvalidResumeData;
}

fn raw_dict(tree: bencode.Tree, node: bencode.Node) ![]const u8 {
    try list_of(node, .dict);
    return tree.bytes(node.raw) orelse error.InvalidResumeData;
}

const Target = struct {
    workspace: *Workspace,
    memory: Memory,

    fn scaled(self: Target) bool {
        return self.memory.file_priority.len > files_max;
    }

    fn nodes(self: Target) []bencode.Node {
        return if (self.scaled()) self.memory.nodes else &self.workspace.nodes;
    }

    fn mapped_files(self: Target) [][]const u8 {
        return if (self.scaled()) self.memory.mapped_files else &self.workspace.mapped_files;
    }

    fn file_priority(self: Target) []u8 {
        return if (self.scaled()) self.memory.file_priority else &self.workspace.file_priority;
    }

    fn file_stamps(self: Target) []FileStamp {
        return if (self.scaled()) self.memory.file_stamps else &self.workspace.file_stamps;
    }

    fn trees(self: Target) []MerkleTree {
        return if (self.scaled()) self.memory.trees else &self.workspace.trees;
    }
};

pub fn decode(bytes: []const u8, workspace: *Workspace) !ResumeData {
    return decode_with(bytes, workspace, .{});
}

pub fn decode_with(bytes: []const u8, workspace: *Workspace, memory: Memory) !ResumeData {
    const target: Target = .{ .workspace = workspace, .memory = memory };
    const tree = try bencode.parse_with_buffer(bytes, target.nodes(), .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const root = tree.root() orelse return error.InvalidResumeData;
    if (root.data != .dict) return error.InvalidResumeData;
    const format_index = tree.get(tree.root_index, "file-format") orelse
        return error.InvalidResumeFormat;
    const format_node = tree.get_node(format_index) orelse return error.InvalidResumeFormat;
    const format = string_of(tree, format_node) catch return error.InvalidResumeFormat;
    if (!std.mem.eql(u8, format, file_format)) return error.InvalidResumeFormat;
    var result: ResumeData = .{};
    var children = Children.init(tree, root);
    while (try children.next()) |child| try decode_field(tree, child, target, &result);
    if (result.info_hash == null and result.info_hash2 == null)
        return error.MissingResumeInfoHash;
    try validate(result);
    try verify_info(result);
    return result;
}

fn decode_field(
    tree: bencode.Tree,
    child: bencode.Node,
    target: Target,
    result: *ResumeData,
) !void {
    const key = tree.bytes(child.key) orelse return error.InvalidResumeData;
    if (try decode_structured(tree, child, key, target, result)) return;
    inline for (string_fields) |field| if (std.mem.eql(u8, key, field.key)) {
        @field(result, field.field) = try string_of(tree, child);
        return;
    };
    inline for (integer_fields) |field| if (std.mem.eql(u8, key, field.key)) {
        @field(result, field.field) = try integer_value(field.kind, try integer_of(child));
        return;
    };
}

fn decode_structured(
    tree: bencode.Tree,
    child: bencode.Node,
    key: []const u8,
    target: Target,
    result: *ResumeData,
) !bool {
    const workspace = target.workspace;
    if (std.mem.eql(u8, key, "info-hash")) {
        result.info_hash = try fixed(20, try string_of(tree, child));
    } else if (std.mem.eql(u8, key, "info-hash2")) {
        result.info_hash2 = try fixed(32, try string_of(tree, child));
    } else if (std.mem.eql(u8, key, "file-version")) {
        result.file_version = try decode_version(try integer_of(child));
    } else if (std.mem.eql(u8, key, "info")) {
        result.info = try raw_dict(tree, child);
    } else if (std.mem.eql(u8, key, "piece layers")) {
        result.piece_layers = try raw_dict(tree, child);
    } else if (std.mem.eql(u8, key, "trees")) {
        result.trees = try decode_trees(tree, child, target.trees());
    } else if (std.mem.eql(u8, key, "file_priority")) {
        result.file_priority = try decode_priorities(tree, child, target.file_priority());
    } else if (std.mem.eql(u8, key, "trackers")) {
        result.trackers = try decode_trackers(tree, child, &workspace.trackers);
    } else if (std.mem.eql(u8, key, "url-list")) {
        result.url_seeds = try decode_url_seeds(tree, child, &workspace.url_seeds);
    } else if (std.mem.eql(u8, key, "httpseeds")) {
        result.http_seeds = try decode_url_seeds(tree, child, &workspace.http_seeds);
    } else if (std.mem.eql(u8, key, "mapped_files")) {
        result.mapped_files = try decode_mapped_files(tree, child, target.mapped_files());
    } else if (std.mem.eql(u8, key, "file sizes")) {
        result.file_stamps = try decode_stamps(tree, child, target.file_stamps());
    } else if (std.mem.eql(u8, key, "unfinished")) {
        result.unfinished = try decode_unfinished(tree, child, &workspace.unfinished);
    } else return false;
    return true;
}

fn decode_version(value: i64) !u8 {
    if (value < file_version or value > file_version_max) return error.InvalidResumeFormat;
    return @intCast(value);
}

fn IntegerType(comptime kind: Kind) type {
    return switch (kind) {
        .unsigned => u64,
        .signed, .limit => i64,
        .flag => bool,
    };
}

fn integer_value(comptime kind: Kind, value: i64) !IntegerType(kind) {
    switch (kind) {
        .unsigned => {
            if (value < 0) return error.InvalidResumeData;
            return @intCast(value);
        },
        .signed => return value,
        .limit => {
            if (value < -1) return error.InvalidResumeData;
            return value;
        },
        .flag => {
            if (value != 0 and value != 1) return error.InvalidResumeData;
            return value == 1;
        },
    }
}

fn fixed(comptime length: usize, bytes: []const u8) ![length]u8 {
    if (bytes.len != length) return error.InvalidResumeData;
    return bytes[0..length].*;
}

fn decode_priorities(tree: bencode.Tree, node: bencode.Node, output: []u8) ![]const u8 {
    try list_of(node, .list);
    if (node.child_count > output.len) return error.TooManyResumeEntries;
    var children = Children.init(tree, node);
    var count: usize = 0;
    while (try children.next()) |child| {
        const value = try integer_of(child);
        if (value < 0 or value > priority_max) return error.InvalidResumeData;
        output[count] = @intCast(value);
        count += 1;
    }
    return output[0..count];
}

fn decode_trackers(tree: bencode.Tree, node: bencode.Node, output: []Tracker) ![]const Tracker {
    try list_of(node, .list);
    var tiers = Children.init(tree, node);
    var count: usize = 0;
    var tier: usize = 0;
    while (try tiers.next()) |tier_node| : (tier += 1) {
        try list_of(tier_node, .list);
        var members = Children.init(tree, tier_node);
        while (try members.next()) |member| {
            const url = try string_of(tree, member);
            if (!tracker_url_valid(url)) return error.InvalidResumeData;
            if (count == output.len) continue;
            output[count] = .{ .url = url, .tier = std.math.lossyCast(u8, tier) };
            count += 1;
        }
    }
    return output[0..count];
}

fn tracker_url_valid(url: []const u8) bool {
    return url.len != 0 and url.len <= tracker_url_bytes_max and
        std.mem.indexOfScalar(u8, url, 0) == null and std.unicode.utf8ValidateSlice(url);
}

fn decode_url_seeds(
    tree: bencode.Tree,
    node: bencode.Node,
    output: [][]const u8,
) ![]const []const u8 {
    try list_of(node, .list);
    if (node.child_count > output.len) return error.TooManyResumeEntries;
    var children = Children.init(tree, node);
    var count: usize = 0;
    while (try children.next()) |child| {
        const url = try string_of(tree, child);
        if (url.len == 0) return error.InvalidResumeData;
        output[count] = url;
        count += 1;
    }
    return output[0..count];
}

fn decode_mapped_files(
    tree: bencode.Tree,
    node: bencode.Node,
    output: [][]const u8,
) ![]const []const u8 {
    try list_of(node, .list);
    if (node.child_count > output.len) return error.TooManyResumeEntries;
    var children = Children.init(tree, node);
    var count: usize = 0;
    while (try children.next()) |child| {
        const path = try string_of(tree, child);
        if (path.len > @import("file_paths.zig").path_bytes_max) return error.InvalidResumeData;
        output[count] = path;
        count += 1;
    }
    return output[0..count];
}

fn decode_stamps(
    tree: bencode.Tree,
    node: bencode.Node,
    output: []FileStamp,
) ![]const FileStamp {
    try list_of(node, .list);
    if (node.child_count > output.len) return error.TooManyResumeEntries;
    var children = Children.init(tree, node);
    var count: usize = 0;
    while (try children.next()) |child| {
        try list_of(child, .list);
        if (child.child_count != 2) return error.InvalidResumeData;
        var pair = Children.init(tree, child);
        const size = try integer_of(try pair.next() orelse return error.InvalidResumeData);
        const mtime = try integer_of(try pair.next() orelse return error.InvalidResumeData);
        if (size < 0) return error.InvalidResumeData;
        output[count] = .{ .size_bytes = @intCast(size), .mtime_s = mtime };
        count += 1;
    }
    return output[0..count];
}

fn decode_unfinished(
    tree: bencode.Tree,
    node: bencode.Node,
    output: []Unfinished,
) ![]const Unfinished {
    try list_of(node, .list);
    if (node.child_count > output.len) return error.TooManyResumeEntries;
    var children = Children.init(tree, node);
    var count: usize = 0;
    while (try children.next()) |child| {
        try list_of(child, .dict);
        var entry: Unfinished = .{ .piece = 0, .bitmask = "" };
        var seen: u2 = 0;
        var fields = Children.init(tree, child);
        while (try fields.next()) |field| {
            const key = tree.bytes(field.key) orelse return error.InvalidResumeData;
            if (std.mem.eql(u8, key, "piece")) {
                const piece = try integer_of(field);
                if (piece < 0 or piece > std.math.maxInt(u32)) return error.InvalidResumeData;
                entry.piece = @intCast(piece);
                seen |= 1;
            } else if (std.mem.eql(u8, key, "bitmask")) {
                entry.bitmask = try string_of(tree, field);
                seen |= 2;
            }
        }
        if (seen != 3) return error.InvalidResumeData;
        output[count] = entry;
        count += 1;
    }
    return output[0..count];
}

fn decode_trees(
    tree: bencode.Tree,
    node: bencode.Node,
    output: []MerkleTree,
) ![]const MerkleTree {
    try list_of(node, .list);
    if (node.child_count > output.len) return error.TooManyResumeEntries;
    var children = Children.init(tree, node);
    var count: usize = 0;
    while (try children.next()) |child| {
        try list_of(child, .dict);
        var entry: MerkleTree = .{ .hashes = "" };
        var fields = Children.init(tree, child);
        while (try fields.next()) |field| {
            const key = tree.bytes(field.key) orelse return error.InvalidResumeData;
            if (std.mem.eql(u8, key, "hashes")) {
                entry.hashes = try string_of(tree, field);
            } else if (std.mem.eql(u8, key, "mask")) {
                entry.mask = try string_of(tree, field);
            } else if (std.mem.eql(u8, key, "verified")) {
                entry.verified = try string_of(tree, field);
            }
        }
        output[count] = entry;
        count += 1;
    }
    return output[0..count];
}

fn piece_capacity(data: ResumeData) usize {
    if (data.file_version == 1) return data.pieces.len;
    return data.pieces.len * 8;
}

fn validate_compact(peers: []const u8, peers6: []const u8) !void {
    if (peers.len % 6 != 0 or peers6.len % 18 != 0) return error.InvalidResumeData;
    if (peers.len / 6 > peers_max or peers6.len / 18 > peers_max)
        return error.TooManyResumeEntries;
}

fn validate_tree(entry: MerkleTree) !void {
    if (entry.hashes.len % hash_bytes_v2 != 0) return error.InvalidResumeData;
    for (entry.mask) |byte| if (byte != '0' and byte != '1') return error.InvalidResumeData;
    for (entry.verified) |byte| if (byte != '0' and byte != '1') return error.InvalidResumeData;
    var masked: usize = 0;
    for (entry.mask) |byte| masked += @intFromBool(byte == '1');
    if (entry.mask.len != 0 and masked * hash_bytes_v2 != entry.hashes.len)
        return error.InvalidResumeData;
}

fn validate(data: ResumeData) !void {
    if (data.file_version < file_version or data.file_version > file_version_max)
        return error.InvalidResumeFormat;
    try validate_compact(data.peers, data.peers6);
    try validate_compact(data.banned_peers, data.banned_peers6);
    if (data.file_version == 1) {
        for (data.pieces) |byte| if (byte & ~@as(u8, 3) != 0) return error.InvalidResumeData;
    }
    for (data.piece_priority) |byte| if (byte > priority_max) return error.InvalidResumeData;
    for (data.file_priority) |byte| if (byte > priority_max) return error.InvalidResumeData;
    const capacity = piece_capacity(data);
    if (data.piece_priority.len != 0 and data.pieces.len != 0) {
        const low = if (data.file_version == 1) capacity else capacity -| 7;
        if (data.piece_priority.len < low or data.piece_priority.len > capacity)
            return error.InvalidResumeData;
    }
    for (data.unfinished) |entry| {
        if (entry.bitmask.len == 0) return error.InvalidResumeData;
        if (data.pieces.len != 0 and entry.piece >= capacity) return error.InvalidResumeData;
    }
    for (data.trees) |entry| try validate_tree(entry);
}

fn verify_info(data: ResumeData) !void {
    if (data.info.len == 0) return;
    if (data.info[0] != 'd' or data.info[data.info.len - 1] != 'e')
        return error.InvalidResumeData;
    if (data.info_hash) |expected| {
        var digest: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(data.info, &digest, .{});
        if (!std.mem.eql(u8, &digest, &expected)) return error.ResumeInfoHashMismatch;
    }
    if (data.info_hash2) |expected| {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(data.info, &digest, .{});
        if (!std.mem.eql(u8, &digest, &expected)) return error.ResumeInfoHashMismatch;
    }
}

fn validate_encode(data: ResumeData) !void {
    if (data.info_hash == null and data.info_hash2 == null) return error.MissingResumeInfoHash;
    if (data.trackers.len > trackers_max or data.url_seeds.len > url_seeds_max or
        data.http_seeds.len > url_seeds_max or data.trees.len > files_scaled_max or
        data.mapped_files.len > files_scaled_max or
        data.file_priority.len > files_scaled_max or data.file_stamps.len > files_scaled_max or
        data.unfinished.len > unfinished_max) return error.TooManyResumeEntries;
    const signed_max: u64 = std.math.maxInt(i64);
    if (data.total_uploaded > signed_max or data.total_downloaded > signed_max)
        return error.InvalidResumeData;
    for (data.file_stamps) |stamp| if (stamp.size_bytes > signed_max)
        return error.InvalidResumeData;
    for (data.url_seeds) |url| if (url.len == 0) return error.InvalidResumeData;
    for (data.http_seeds) |url| if (url.len == 0) return error.InvalidResumeData;
    var tier_previous: u8 = 0;
    for (data.trackers) |tracker| {
        if (tracker.url.len == 0 or tracker.tier < tier_previous) return error.InvalidResumeData;
        tier_previous = tracker.tier;
    }
    inline for (.{ "piece_layers", "info" }) |name| {
        const raw = @field(data, name);
        if (raw.len != 0 and (raw.len < 2 or raw[0] != 'd' or raw[raw.len - 1] != 'e'))
            return error.InvalidResumeData;
    }
    try validate(data);
    try verify_info(data);
}

const Writer = struct {
    output: []u8,
    length: usize = 0,
    counting: bool = false,

    fn raw(self: *Writer, bytes: []const u8) !void {
        if (!self.counting) {
            if (self.output.len - self.length < bytes.len) return error.OutputTooSmall;
            @memcpy(self.output[self.length..][0..bytes.len], bytes);
        }
        self.length += bytes.len;
    }

    fn string(self: *Writer, bytes: []const u8) !void {
        var prefix: [24]u8 = undefined;
        const text = std.fmt.bufPrint(&prefix, "{d}:", .{bytes.len}) catch
            return error.OutputTooSmall;
        try self.raw(text);
        try self.raw(bytes);
    }

    fn integer(self: *Writer, value: i64) !void {
        var text: [24]u8 = undefined;
        try self.raw(std.fmt.bufPrint(&text, "i{d}e", .{value}) catch return error.OutputTooSmall);
    }

    fn key_string(self: *Writer, key: []const u8, value: []const u8) !void {
        try self.string(key);
        try self.string(value);
    }

    fn key_optional(self: *Writer, key: []const u8, value: []const u8) !void {
        if (value.len != 0) try self.key_string(key, value);
    }

    fn key_raw(self: *Writer, key: []const u8, value: []const u8) !void {
        if (value.len == 0) return;
        try self.string(key);
        try self.raw(value);
    }

    fn key_integer(self: *Writer, key: []const u8, value: i64) !void {
        try self.string(key);
        try self.integer(value);
    }

    fn key_flag(self: *Writer, key: []const u8, value: bool) !void {
        try self.key_integer(key, @intFromBool(value));
    }

    fn key_list(self: *Writer, key: []const u8, values: []const []const u8) !void {
        try self.string(key);
        try self.raw("l");
        for (values) |value| try self.string(value);
        try self.raw("e");
    }
};

pub fn encode(data: ResumeData, output: []u8) ![]const u8 {
    try validate_encode(data);
    var writer: Writer = .{ .output = output };
    try write_all(&writer, data);
    return output[0..writer.length];
}

pub fn encoded_length(data: ResumeData) !usize {
    try validate_encode(data);
    var writer: Writer = .{ .output = &.{}, .counting = true };
    try write_all(&writer, data);
    return writer.length;
}

fn write_all(writer: *Writer, data: ResumeData) !void {
    try writer.raw("d");
    try write_session(writer, data);
    try write_files(writer, data);
    try write_identity(writer, data);
    try write_swarm(writer, data);
    try write_state(writer, data);
    try write_tail(writer, data);
    try writer.raw("e");
}

fn write_session(writer: *Writer, data: ResumeData) !void {
    try writer.key_integer("active_time", data.active_time_s);
    try writer.key_integer("added_time", data.added_time_s);
    try writer.key_flag("apply_ip_filter", data.apply_ip_filter);
    try writer.key_flag("auto_managed", data.auto_managed);
    try writer.key_optional("banned_peers", data.banned_peers);
    try writer.key_optional("banned_peers6", data.banned_peers6);
    try writer.key_integer("completed_time", data.completed_time_s);
    try writer.key_flag("disable_dht", data.disable_dht);
    try writer.key_flag("disable_lsd", data.disable_lsd);
    try writer.key_flag("disable_pex", data.disable_pex);
    try writer.key_integer("download_rate_limit", data.download_rate_limit);
}

fn write_files(writer: *Writer, data: ResumeData) !void {
    if (data.file_stamps.len != 0) {
        try writer.string("file sizes");
        try writer.raw("l");
        for (data.file_stamps) |stamp| {
            try writer.raw("l");
            try writer.integer(@intCast(stamp.size_bytes));
            try writer.integer(stamp.mtime_s);
            try writer.raw("e");
        }
        try writer.raw("e");
    }
    try writer.key_string("file-format", file_format);
    try writer.key_integer("file-version", data.file_version);
    try writer.string("file_priority");
    try writer.raw("l");
    for (data.file_priority) |priority| try writer.integer(priority);
    try writer.raw("e");
    try writer.key_integer("finished_time", data.finished_time_s);
    if (data.http_seeds.len != 0) try writer.key_list("httpseeds", data.http_seeds);
}

fn write_identity(writer: *Writer, data: ResumeData) !void {
    try writer.key_flag("i2p", data.i2p);
    try writer.key_raw("info", data.info);
    if (data.info_hash) |hash| try writer.key_string("info-hash", &hash);
    if (data.info_hash2) |hash| try writer.key_string("info-hash2", &hash);
    try writer.key_integer("last_download", data.last_download_s);
    try writer.key_integer("last_seen_complete", data.last_seen_complete_s);
    try writer.key_integer("last_upload", data.last_upload_s);
    try writer.key_string("libtorrent-version", libtorrent_version);
    if (data.mapped_files.len != 0) try writer.key_list("mapped_files", data.mapped_files);
    try writer.key_integer("max_connections", data.max_connections);
    try writer.key_integer("max_uploads", data.max_uploads);
    try writer.key_string("name", data.name);
    try writer.key_integer("num_complete", data.num_complete);
    try writer.key_integer("num_downloaded", data.num_downloaded);
    try writer.key_integer("num_incomplete", data.num_incomplete);
}

fn write_swarm(writer: *Writer, data: ResumeData) !void {
    try writer.key_flag("paused", data.paused);
    try writer.key_optional("peers", data.peers);
    try writer.key_optional("peers6", data.peers6);
    try writer.key_raw("piece layers", data.piece_layers);
    try writer.key_optional("piece_priority", data.piece_priority);
    try writer.key_string("pieces", data.pieces);
    try writer.key_string("save_path", data.save_path);
}

fn write_state(writer: *Writer, data: ResumeData) !void {
    try writer.key_flag("seed_mode", data.seed_mode);
    try writer.key_integer("seeding_time", data.seeding_time_s);
    try writer.key_flag("sequential_download", data.sequential_download);
    try writer.key_flag("share_mode", data.share_mode);
    try writer.key_flag("stop_when_ready", data.stop_when_ready);
    try writer.key_flag("super_seeding", data.super_seeding);
    try writer.key_integer("total_downloaded", @intCast(data.total_downloaded));
    try writer.key_integer("total_uploaded", @intCast(data.total_uploaded));
}

fn write_tail(writer: *Writer, data: ResumeData) !void {
    try writer.string("trackers");
    try writer.raw("l");
    if (data.trackers.len != 0) {
        var tier: u8 = 0;
        try writer.raw("l");
        for (data.trackers) |tracker| {
            while (tier < tracker.tier) : (tier += 1) try writer.raw("el");
            try writer.string(tracker.url);
        }
        try writer.raw("e");
    }
    try writer.raw("e");
    try write_trees(writer, data.trees);
    if (data.unfinished.len != 0) {
        try writer.string("unfinished");
        try writer.raw("l");
        for (data.unfinished) |entry| {
            try writer.raw("d");
            try writer.key_string("bitmask", entry.bitmask);
            try writer.key_integer("piece", entry.piece);
            try writer.raw("e");
        }
        try writer.raw("e");
    }
    try writer.key_flag("upload_mode", data.upload_mode);
    try writer.key_integer("upload_rate_limit", data.upload_rate_limit);
    try writer.key_list("url-list", data.url_seeds);
}

fn write_trees(writer: *Writer, trees: []const MerkleTree) !void {
    if (trees.len == 0) return;
    try writer.string("trees");
    try writer.raw("l");
    for (trees) |entry| {
        try writer.raw("d");
        try writer.key_string("hashes", entry.hashes);
        try writer.key_optional("mask", entry.mask);
        try writer.key_optional("verified", entry.verified);
        try writer.raw("e");
    }
    try writer.raw("e");
}

pub fn have_piece(data: ResumeData, index: u32) bool {
    if (data.file_version == 1) {
        if (index >= data.pieces.len) return false;
        return data.pieces[index] & 1 != 0;
    }
    if (index / 8 >= data.pieces.len) return false;
    return data.pieces[index / 8] & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0;
}

pub fn pieces_match(data: ResumeData, piece_count: u32) bool {
    if (data.file_version == 1) return data.pieces.len == piece_count;
    return data.pieces.len == piece_count / 8 + @intFromBool(piece_count % 8 != 0);
}

pub fn any_piece(data: ResumeData) bool {
    if (data.file_version == 1) {
        for (data.pieces) |piece| if (piece & 1 != 0) return true;
        return false;
    }
    for (data.pieces) |byte| if (byte != 0) return true;
    return false;
}

pub fn all_pieces(data: ResumeData, piece_count: u32) bool {
    if (piece_count == 0 or !pieces_match(data, piece_count)) return false;
    for (0..piece_count) |index| if (!have_piece(data, @intCast(index))) return false;
    return true;
}

pub fn bitfield_of(data: ResumeData, piece_count: u32, output: []u8) ![]const u8 {
    if (data.file_version == 1) {
        if (data.pieces.len != piece_count) return error.InvalidResumeBitfield;
        return bitfield_from_pieces(data.pieces, output);
    }
    const length = piece_count / 8 + @intFromBool(piece_count % 8 != 0);
    if (data.pieces.len != length) return error.InvalidResumeBitfield;
    if (output.len < length) return error.OutputTooSmall;
    if (piece_count % 8 != 0) {
        const trailing = @as(u8, 0xff) >> @as(u3, @intCast(piece_count % 8));
        if (data.pieces[length - 1] & trailing != 0) return error.InvalidResumeBitfield;
    }
    @memcpy(output[0..length], data.pieces);
    return output[0..length];
}

pub fn pieces_from_bitfield(bitfield: []const u8, piece_count: u32, output: []u8) ![]const u8 {
    const bytes_len = piece_count / 8 + @intFromBool(piece_count % 8 != 0);
    if (bitfield.len != bytes_len) return error.InvalidResumeBitfield;
    if (output.len < piece_count) return error.OutputTooSmall;
    if (piece_count % 8 != 0) {
        const used: u3 = @intCast(piece_count % 8);
        const trailing = @as(u8, 0xff) >> used;
        if (bitfield[bytes_len - 1] & trailing != 0) return error.InvalidResumeBitfield;
    }
    for (0..piece_count) |index| {
        const mask = @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
        output[index] = @intFromBool(bitfield[index / 8] & mask != 0);
    }
    return output[0..piece_count];
}

pub fn bitfield_from_pieces(pieces: []const u8, output: []u8) ![]const u8 {
    const bytes_len = pieces.len / 8 + @intFromBool(pieces.len % 8 != 0);
    if (output.len < bytes_len) return error.OutputTooSmall;
    @memset(output[0..bytes_len], 0);
    for (pieces, 0..) |piece, index| {
        if (piece & ~@as(u8, 3) != 0) return error.InvalidResumeData;
        if (piece & 1 == 0) continue;
        output[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
    }
    return output[0..bytes_len];
}

pub fn stamps_match(recorded: []const FileStamp, actual: []const FileStamp) bool {
    if (recorded.len == 0 or recorded.len != actual.len) return false;
    for (recorded, actual) |left, right| {
        if (left.size_bytes != right.size_bytes or left.mtime_s != right.mtime_s) return false;
    }
    return true;
}

const testing = std.testing;

fn repeat(comptime bytes: []const u8, comptime count: usize) [bytes.len * count]u8 {
    var output: [bytes.len * count]u8 = undefined;
    for (0..count) |index| @memcpy(output[index * bytes.len ..][0..bytes.len], bytes);
    return output;
}

const sample_info = "d6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:" ++
    repeat("\x22", 20) ++ "e";
const sample_info_hash: [20]u8 = ("\xfb\x47\x99\xb3\x79\xc8\x35\x95\x09\x6c" ++
    "\xe1\xbe\x5f\xf8\xbd\xc6\x31\x15\x6f\xce").*;

fn full_record() ResumeData {
    const trackers = comptime [_]Tracker{
        .{ .url = "udp://a.example:6969/announce", .tier = 0 },
        .{ .url = "http://b.example/announce", .tier = 0 },
        .{ .url = "http://c.example/announce", .tier = 2 },
    };
    const seeds = comptime [_][]const u8{"http://seed.example/files/"};
    const stamps = comptime [_]FileStamp{
        .{ .size_bytes = 16384, .mtime_s = 1700000000 },
        .{ .size_bytes = 3, .mtime_s = -5 },
    };
    const unfinished = comptime [_]Unfinished{.{ .piece = 2, .bitmask = "\xc0" }};
    const http = comptime [_][]const u8{"http://http.example/seed"};
    const mapped = comptime [_][]const u8{ "", "renamed/b" };
    const trees = comptime [_]MerkleTree{
        .{ .hashes = &repeat("\x5a", 64), .mask = "0110", .verified = "10" },
        .{ .hashes = &repeat("\x6b", 32) },
    };
    return .{
        .info_hash = sample_info_hash,
        .info = sample_info,
        .piece_layers = comptime "d32:" ++ repeat("\x01", 32) ++ "32:" ++
            repeat("\x02", 32) ++ "e",
        .trees = &trees,
        .http_seeds = &http,
        .mapped_files = &mapped,
        .banned_peers = "\x0a\x00\x00\x09\x1a\xe1",
        .last_download_s = 1700000100,
        .last_upload_s = 1700000200,
        .last_seen_complete_s = 1700000300,
        .num_complete = 4,
        .num_incomplete = 9,
        .num_downloaded = -1,
        .apply_ip_filter = false,
        .stop_when_ready = true,
        .disable_dht = true,
        .disable_lsd = true,
        .disable_pex = true,
        .i2p = true,
        .name = "payload",
        .save_path = "/srv/downloads",
        .pieces = "\x01\x00\x00\x03",
        .piece_priority = "\x04\x00\x07\x01",
        .file_priority = "\x04\x00",
        .trackers = &trackers,
        .url_seeds = &seeds,
        .peers = "\x7f\x00\x00\x01\x1a\xe1",
        .peers6 = comptime repeat("\x00", 15) ++ "\x01\x1a\xe1",
        .file_stamps = &stamps,
        .unfinished = &unfinished,
        .total_uploaded = 9007199254740993,
        .total_downloaded = 12345,
        .active_time_s = 77,
        .finished_time_s = 11,
        .seeding_time_s = 5,
        .added_time_s = 1699999999,
        .completed_time_s = 1700000500,
        .paused = true,
        .auto_managed = false,
        .seed_mode = true,
        .super_seeding = true,
        .sequential_download = true,
        .share_mode = true,
        .upload_mode = true,
        .upload_rate_limit = 1000,
        .download_rate_limit = 0,
        .max_connections = 50,
        .max_uploads = -1,
    };
}

fn expect_equal(expected: ResumeData, actual: ResumeData) !void {
    try testing.expectEqual(expected.info_hash, actual.info_hash);
    try testing.expectEqual(expected.info_hash2, actual.info_hash2);
    try testing.expectEqual(expected.file_version, actual.file_version);
    try testing.expectEqualStrings(expected.info, actual.info);
    try testing.expectEqualStrings(expected.piece_layers, actual.piece_layers);
    try testing.expectEqual(expected.trees.len, actual.trees.len);
    for (expected.trees, actual.trees) |left, right| {
        try testing.expectEqualStrings(left.hashes, right.hashes);
        try testing.expectEqualStrings(left.mask, right.mask);
        try testing.expectEqualStrings(left.verified, right.verified);
    }
    try testing.expectEqual(expected.http_seeds.len, actual.http_seeds.len);
    for (expected.http_seeds, actual.http_seeds) |left, right|
        try testing.expectEqualStrings(left, right);
    try testing.expectEqual(expected.mapped_files.len, actual.mapped_files.len);
    for (expected.mapped_files, actual.mapped_files) |left, right|
        try testing.expectEqualStrings(left, right);
    inline for (string_fields) |field| try testing.expectEqualStrings(
        @field(expected, field.field),
        @field(actual, field.field),
    );
    inline for (integer_fields) |field| try testing.expectEqual(
        @field(expected, field.field),
        @field(actual, field.field),
    );
    try testing.expectEqualSlices(u8, expected.file_priority, actual.file_priority);
    try testing.expectEqual(expected.trackers.len, actual.trackers.len);
    for (expected.trackers, actual.trackers) |left, right| {
        try testing.expectEqualStrings(left.url, right.url);
        try testing.expectEqual(left.tier, right.tier);
    }
    try testing.expectEqual(expected.url_seeds.len, actual.url_seeds.len);
    for (expected.url_seeds, actual.url_seeds) |left, right|
        try testing.expectEqualStrings(left, right);
    try testing.expectEqualSlices(FileStamp, expected.file_stamps, actual.file_stamps);
    try testing.expectEqual(expected.unfinished.len, actual.unfinished.len);
    for (expected.unfinished, actual.unfinished) |left, right| {
        try testing.expectEqual(left.piece, right.piece);
        try testing.expectEqualStrings(left.bitmask, right.bitmask);
    }
}

test "resume data: full record round trips through canonical libtorrent bencode" {
    const workspace = try testing.allocator.create(Workspace);
    defer testing.allocator.destroy(workspace);
    const record = full_record();
    var output: [4096]u8 = undefined;
    const encoded = try encode(record, &output);
    try testing.expectEqual(encoded.len, try encoded_length(record));
    try testing.expect(std.mem.indexOf(u8, encoded, "11:file-format22:libtorrent resume file") !=
        null);
    const decoded = try decode(encoded, workspace);
    try expect_equal(record, decoded);
    try testing.expect(@intFromPtr(decoded.name.ptr) >= @intFromPtr(encoded.ptr));
    var again: [4096]u8 = undefined;
    try testing.expectEqualStrings(encoded, try encode(decoded, &again));
    try testing.expectError(error.OutputTooSmall, encode(record, output[0 .. encoded.len - 1]));
}

const libtorrent_fixture = "d" ++
    "11:active_timei3600e" ++
    "10:added_timei1699000000e" ++
    "10:allocation6:sparse" ++
    "12:auto_managedi1e" ++
    "12:banned_peers0:" ++
    "14:completed_timei0e" ++
    "11:disable_dhti0e" ++
    "19:download_rate_limiti-1e" ++
    "10:file sizeslli16384ei1699000100eeli3ei1699000200eee" ++
    "11:file-format22:libtorrent resume file" ++
    "12:file-versioni1e" ++
    "13:file_priorityli4ei0ee" ++
    "13:finished_timei0e" ++
    "9:info-hash20:" ++ repeat("\x11", 20) ++
    "18:last_seen_completei0e" ++
    "18:libtorrent-version8:2.0.10.0" ++
    "12:mapped_filesl1:a1:be" ++
    "15:max_connectionsi200e" ++
    "11:max_uploadsi-1e" ++
    "4:name7:payload" ++
    "12:num_completei16777215e" ++
    "6:pausedi0e" ++
    "5:peers12:" ++ "\x0a\x00\x00\x01\x1a\xe1\x0a\x00\x00\x02\x1a\xe2" ++
    "14:piece_priority3:" ++ "\x04\x04\x01" ++
    "6:pieces3:" ++ "\x01\x00\x00" ++
    "9:save_path5:/data" ++
    "9:seed_modei0e" ++
    "12:seeding_timei0e" ++
    "19:sequential_downloadi0e" ++
    "16:total_downloadedi65536e" ++
    "14:total_uploadedi1024e" ++
    "8:trackersll28:udp://t1.example:80/announcee" ++
    "l26:http://t2.example/announcee" ++
    "e" ++
    "10:unfinishedld7:bitmask2:" ++ "\xf0\x00" ++ "5:piecei1eee" ++
    "17:upload_rate_limiti-1e" ++
    "8:url-listl19:http://w.example/p/e" ++
    "e";

test "resume data: hand built libtorrent file decodes and ignores unknown keys" {
    const workspace = try testing.allocator.create(Workspace);
    defer testing.allocator.destroy(workspace);
    const data = try decode(libtorrent_fixture, workspace);
    try testing.expectEqual(@as([20]u8, @splat(0x11)), data.info_hash.?);
    try testing.expect(data.info_hash2 == null);
    try testing.expectEqualStrings("payload", data.name);
    try testing.expectEqualStrings("/data", data.save_path);
    try testing.expectEqualSlices(u8, &.{ 1, 0, 0 }, data.pieces);
    try testing.expectEqualSlices(u8, &.{ 4, 0 }, data.file_priority);
    try testing.expectEqual(@as(usize, 2), data.trackers.len);
    try testing.expectEqualStrings("http://t2.example/announce", data.trackers[1].url);
    try testing.expectEqual(@as(u8, 1), data.trackers[1].tier);
    try testing.expectEqual(@as(usize, 2), data.peers.len / 6);
    try testing.expectEqual(@as(u64, 1024), data.total_uploaded);
    try testing.expectEqual(@as(u64, 65536), data.total_downloaded);
    try testing.expectEqual(@as(i64, 200), data.max_connections);
    try testing.expect(data.auto_managed and !data.paused);
    try testing.expectEqual(@as(u32, 1), data.unfinished[0].piece);
    try testing.expectEqualStrings("\xf0\x00", data.unfinished[0].bitmask);
    try testing.expectEqualStrings("http://w.example/p/", data.url_seeds[0]);
    try testing.expectEqual(@as(usize, 2), data.mapped_files.len);
    try testing.expectEqualStrings("b", data.mapped_files[1]);
    const stamps = [_]FileStamp{
        .{ .size_bytes = 16384, .mtime_s = 1699000100 },
        .{ .size_bytes = 3, .mtime_s = 1699000200 },
    };
    try testing.expect(stamps_match(data.file_stamps, &stamps));
}

test "resume data: every truncated prefix of a valid record is rejected" {
    const workspace = try testing.allocator.create(Workspace);
    defer testing.allocator.destroy(workspace);
    var output: [4096]u8 = undefined;
    const encoded = try encode(full_record(), &output);
    for (0..encoded.len) |length|
        try testing.expect(std.meta.isError(decode(encoded[0..length], workspace)));
    for (0..libtorrent_fixture.len) |length|
        try testing.expect(std.meta.isError(decode(libtorrent_fixture[0..length], workspace)));
}

fn replaced(comptime from: []const u8, comptime to: []const u8) []const u8 {
    const index = comptime std.mem.indexOf(u8, libtorrent_fixture, from).?;
    return libtorrent_fixture[0..index] ++ to ++ libtorrent_fixture[index + from.len ..];
}

test "resume data: invalid format hash lengths priorities and peers are rejected" {
    const workspace = try testing.allocator.create(Workspace);
    defer testing.allocator.destroy(workspace);
    const peers = "\x0a\x00\x00\x01\x1a\xe1\x0a\x00\x00\x02\x1a\xe2";
    const hash = comptime repeat("\x11", 20);
    const cases = .{
        .{ replaced(file_format, "libtorrent resume fild"), error.InvalidResumeFormat },
        .{ replaced("11:file-format22:", "11:file-formai22:"), error.InvalidResumeFormat },
        .{ replaced("9:info-hash20:", "9:info-hasi20:"), error.MissingResumeInfoHash },
        .{
            replaced("9:info-hash20:" ++ hash, "9:info-hash19:" ++ hash[0..19]),
            error.InvalidResumeData,
        },
        .{ replaced("li4ei0ee", "li8ei0ee"), error.InvalidResumeData },
        .{ replaced("li4ei0ee", "li-1ei0ee"), error.InvalidResumeData },
        .{ replaced("3:\x04\x04\x01", "3:\x04\x09\x01"), error.InvalidResumeData },
        .{ replaced("5:peers12:" ++ peers, "5:peers11:" ++ peers[0..11]), error.InvalidResumeData },
        .{ replaced("6:pieces3:\x01", "6:pieces3:\x05"), error.InvalidResumeData },
        .{ replaced("6:pausedi0e", "6:pausedi2e"), error.InvalidResumeData },
        .{ replaced("uploadedi1024e", "uploadedi-1e"), error.InvalidResumeData },
        .{ replaced("5:piecei1e", "5:piecei9e"), error.InvalidResumeData },
        .{ replaced("l28:udp://t1.example:80/announcee", "li1ee"), error.InvalidResumeData },
    };
    inline for (cases) |case|
        try testing.expectError(case[1], decode(case[0], workspace));
    try testing.expectError(error.InvalidResumeData, decode("le", workspace));
}

test "resume data: trackers past the capacity are validated and dropped" {
    @setEvalBranchQuota(20_000);
    const workspace = try testing.allocator.create(Workspace);
    defer testing.allocator.destroy(workspace);
    const tier = "l28:udp://t1.example:80/announcee";
    const listed = comptime replaced(tier, "" ++ repeat(tier, 100));
    const kept = try decode(listed, workspace);
    try testing.expectEqual(@as(usize, trackers_max), kept.trackers.len);
    try testing.expectEqual(@as(u8, trackers_max - 1), kept.trackers[trackers_max - 1].tier);
    const oversized = std.fmt.comptimePrint("l{d}:", .{tracker_url_bytes_max + 1}) ++
        comptime repeat("u", tracker_url_bytes_max + 1) ++ "e";
    inline for (.{ "li1ee", "l3:a\x00be", "l1:\xffe", oversized }) |malformed| {
        inline for (.{ 1, 100 }) |listed_before| {
            const damaged = comptime replaced(tier, repeat(tier, listed_before) ++ malformed);
            try testing.expectError(error.InvalidResumeData, decode(damaged, workspace));
        }
    }
}

test "resume data: fixed capacities reject excess entries on decode and encode" {
    const workspace = try testing.allocator.create(Workspace);
    defer testing.allocator.destroy(workspace);
    const many_seeds = "8:url-listl" ++ comptime repeat("3:abc", url_seeds_max + 1) ++ "e";
    const bytes = comptime replaced("8:url-listl19:http://w.example/p/e", many_seeds);
    try testing.expectError(error.TooManyResumeEntries, decode(bytes, workspace));
    const peers = "5:peers" ++ std.fmt.comptimePrint("{d}", .{6 * (peers_max + 1)}) ++ ":" ++
        comptime repeat("\x01", 6 * (peers_max + 1));
    const crowded = comptime replaced("5:peers12:" ++
        "\x0a\x00\x00\x01\x1a\xe1\x0a\x00\x00\x02\x1a\xe2", peers);
    try testing.expectError(error.TooManyResumeEntries, decode(crowded, workspace));
    var record = full_record();
    const trackers: [trackers_max + 1]Tracker = @splat(.{ .url = "http://x/", .tier = 0 });
    record.trackers = &trackers;
    var output: [8192]u8 = undefined;
    try testing.expectError(error.TooManyResumeEntries, encode(record, &output));
    record = full_record();
    record.info_hash = null;
    record.info_hash2 = null;
    try testing.expectError(error.MissingResumeInfoHash, encode(record, &output));
    record = full_record();
    record.piece_priority = "\x01\x02\x03\x08";
    try testing.expectError(error.InvalidResumeData, encode(record, &output));
}

test "resume data: pieces and MSB first bitfields convert with strict trailing bits" {
    var pieces: [16]u8 = undefined;
    const converted = try pieces_from_bitfield(&.{ 0b1010_0000, 0b1000_0000 }, 9, &pieces);
    try testing.expectEqualSlices(u8, &.{ 1, 0, 1, 0, 0, 0, 0, 0, 1 }, converted);
    try testing.expectError(
        error.InvalidResumeBitfield,
        pieces_from_bitfield(&.{ 0, 0b0100_0000 }, 9, &pieces),
    );
    try testing.expectError(error.InvalidResumeBitfield, pieces_from_bitfield(&.{0}, 9, &pieces));
    try testing.expectError(
        error.OutputTooSmall,
        pieces_from_bitfield(&.{ 0, 0 }, 9, pieces[0..8]),
    );
    var bits: [2]u8 = undefined;
    const back = try bitfield_from_pieces(converted, &bits);
    try testing.expectEqualSlices(u8, &.{ 0b1010_0000, 0b1000_0000 }, back);
    try testing.expectEqualSlices(u8, &.{0b0100_0000}, try bitfield_from_pieces("\x00\x03", &bits));
    try testing.expectError(error.InvalidResumeData, bitfield_from_pieces("\x04", &bits));
    try testing.expectError(error.OutputTooSmall, bitfield_from_pieces(converted, bits[0..1]));
    try testing.expectEqual(@as(usize, 0), (try bitfield_from_pieces("", &bits)).len);
}

test "resume data: file stamps match only on identical non-empty size and mtime lists" {
    const recorded = [_]FileStamp{
        .{ .size_bytes = 1, .mtime_s = 2 },
        .{ .size_bytes = 3, .mtime_s = 4 },
    };
    try testing.expect(stamps_match(&recorded, &recorded));
    try testing.expect(!stamps_match(&.{}, &.{}));
    try testing.expect(!stamps_match(&recorded, recorded[0..1]));
    var changed = recorded;
    changed[1].mtime_s = 5;
    try testing.expect(!stamps_match(&recorded, &changed));
    changed = recorded;
    changed[0].size_bytes = 2;
    try testing.expect(!stamps_match(&recorded, &changed));
}

const sample_info_hash2 = "\xd2\x56\x24\xdc\xb5\xe0\x00\xd8\x5f\x8e\xc3\x9c\xaa\x7d\xbd\x2f" ++
    "\xfc\x97\x30\xa0\x86\x07\xd9\x6c\x36\x00\x92\xd3\x40\x3f\x64\xf9";

const libtorrent_v21_fixture = "d" ++
    "11:active_timei3600e" ++
    "10:added_timei1699000000e" ++
    "10:allocation6:sparse" ++
    "15:apply_ip_filteri1e" ++
    "12:auto_managedi0e" ++
    "12:banned_peers6:\x0a\x00\x00\x09\x1a\xe1" ++
    "13:banned_peers618:" ++ repeat("\x00", 15) ++ "\x09\x1a\xe1" ++
    "14:completed_timei1699000500e" ++
    "11:disable_dhti1e" ++
    "11:disable_lsdi0e" ++
    "11:disable_pexi1e" ++
    "17:disable_v1_hashesi0e" ++
    "19:download_rate_limiti2000e" ++
    "10:file sizeslli3ei1699000100eee" ++
    "11:file-format22:libtorrent resume file" ++
    "12:file-versioni2e" ++
    "13:file_priorityli4ee" ++
    "13:finished_timei120e" ++
    "9:httpseedsl21:http://h.example/seede" ++
    "3:i2pi0e" ++
    "4:info" ++ sample_info ++
    "9:info-hash20:" ++ sample_info_hash ++
    "10:info-hash232:" ++ sample_info_hash2 ++
    "13:last_downloadi1699000400e" ++
    "18:last_seen_completei1699000300e" ++
    "11:last_uploadi1699000450e" ++
    "18:libtorrent-version7:2.1.2.0" ++
    "12:mapped_filesl1:be" ++
    "15:max_connectionsi50e" ++
    "11:max_uploadsi4e" ++
    "4:name1:a" ++
    "12:num_completei7e" ++
    "14:num_downloadedi-1e" ++
    "14:num_incompletei3e" ++
    "13:part_file_dir0:" ++
    "6:pausedi1e" ++
    "5:peers6:\x0a\x00\x00\x01\x1a\xe1" ++
    "6:peers618: \x01\x0d\xb8" ++ repeat("\x00", 11) ++ "\x01\x1a\xe2" ++
    "12:piece layersd32:" ++ repeat("\x07", 32) ++ "32:" ++ repeat("\x08", 32) ++ "e" ++
    "14:piece_priority1:\x07" ++
    "6:pieces1:\x80" ++
    "16:root_certificate0:" ++
    "9:save_path5:/data" ++
    "9:seed_modei0e" ++
    "12:seeding_timei60e" ++
    "19:sequential_downloadi1e" ++
    "10:share_modei1e" ++
    "15:stop_when_readyi1e" ++
    "13:super_seedingi1e" ++
    "16:total_downloadedi65536e" ++
    "14:total_uploadedi1024e" ++
    "8:trackersll33:udp://tier0.example:6969/announceel29:http://tier1.example/announceee" ++
    "5:treesld6:hashes64:" ++ repeat("\x09", 64) ++ "4:mask3:0118:verified1:1ee" ++
    "10:unfinishedld7:bitmask1:\x805:piecei0eee" ++
    "11:upload_modei1e" ++
    "17:upload_rate_limiti1000e" ++
    "8:url-listl26:http://seed.example/files/e" ++
    "e";

test "resume data: hand built libtorrent 2.1 file with every key decodes" {
    const workspace = try testing.allocator.create(Workspace);
    defer testing.allocator.destroy(workspace);
    const data = try decode(libtorrent_v21_fixture, workspace);
    try testing.expectEqual(@as(u8, 2), data.file_version);
    try testing.expectEqualSlices(u8, &sample_info_hash, &data.info_hash.?);
    try testing.expectEqualStrings(sample_info_hash2, &data.info_hash2.?);
    try testing.expectEqualStrings(sample_info, data.info);
    try testing.expectEqual(@as(usize, 2 * (32 + 3) + 2), data.piece_layers.len);
    try testing.expectEqual(@as(usize, 1), data.trees.len);
    try testing.expectEqualStrings("011", data.trees[0].mask);
    try testing.expect(have_piece(data, 0) and !have_piece(data, 1));
    try testing.expect(pieces_match(data, 1) and all_pieces(data, 1) and any_piece(data));
    try testing.expect(!pieces_match(data, 9));
    var bits: [1]u8 = undefined;
    try testing.expectEqualSlices(u8, &.{0x80}, try bitfield_of(data, 1, &bits));
    try testing.expectError(error.InvalidResumeBitfield, bitfield_of(data, 9, &bits));
    try testing.expect(data.paused and !data.auto_managed and data.upload_mode);
    try testing.expect(data.share_mode and data.super_seeding and data.sequential_download);
    try testing.expect(data.apply_ip_filter and data.stop_when_ready and data.disable_dht);
    try testing.expect(!data.disable_lsd and data.disable_pex and !data.i2p);
    try testing.expectEqual(@as(usize, 2), data.trackers.len);
    try testing.expectEqual(@as(u8, 1), data.trackers[1].tier);
    try testing.expectEqualStrings("http://h.example/seed", data.http_seeds[0]);
    try testing.expectEqual(@as(usize, 18), data.peers6.len);
    try testing.expectEqual(@as(usize, 18), data.banned_peers6.len);
    try testing.expectEqual(@as(i64, 1699000400), data.last_download_s);
    try testing.expectEqual(@as(i64, 1699000450), data.last_upload_s);
    try testing.expectEqual(@as(i64, 120), data.finished_time_s);
    try testing.expectEqual(@as(i64, 7), data.num_complete);
    try testing.expectEqual(@as(i64, 1000), data.upload_rate_limit);
    try testing.expectEqual(@as(i64, 4), data.max_uploads);
    var output: [4096]u8 = undefined;
    const encoded = try encode(data, &output);
    const again = try decode(encoded, workspace);
    try testing.expectEqualStrings(data.info, again.info);
    try testing.expectEqualStrings(data.pieces, again.pieces);
    try testing.expectEqual(@as(u8, 2), again.file_version);
    for (0..libtorrent_v21_fixture.len) |length|
        try testing.expect(std.meta.isError(decode(libtorrent_v21_fixture[0..length], workspace)));
}

fn splice(source: []const u8, from: []const u8, to: []const u8, output: []u8) ![]const u8 {
    const index = std.mem.indexOf(u8, source, from) orelse return error.TestUnexpectedResult;
    const tail = source[index + from.len ..];
    const length = index + to.len + tail.len;
    if (length > output.len) return error.OutputTooSmall;
    @memcpy(output[0..index], source[0..index]);
    @memcpy(output[index..][0..to.len], to);
    @memcpy(output[index + to.len ..][0..tail.len], tail);
    return output[0..length];
}

test "resume data: embedded info and merkle trees are validated against hostile input" {
    const workspace = try testing.allocator.create(Workspace);
    defer testing.allocator.destroy(workspace);
    var bytes: [libtorrent_v21_fixture.len + 8]u8 = undefined;
    const fixture = libtorrent_v21_fixture;
    const tampered = try splice(fixture, "6:lengthi3e", "6:lengthi4e", &bytes);
    try testing.expectError(error.ResumeInfoHashMismatch, decode(tampered, workspace));
    const cases = .{
        .{ "4:mask3:011", "4:mask3:012" },
        .{ "4:mask3:011", "4:mask3:111" },
        .{ "6:hashes64:", "6:hashes63:" },
        .{ "12:file-versioni2e", "12:file-versioni3e" },
        .{ "4:info" ++ sample_info, "4:infoli1ee" },
    };
    inline for (cases) |case| {
        const hostile = try splice(fixture, case[0], case[1], &bytes);
        try testing.expect(std.meta.isError(decode(hostile, workspace)));
    }
}
