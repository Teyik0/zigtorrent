const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const lazy_memory = @import("../io/lazy_memory.zig");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const creator = @import("create.zig");
const creator_v2 = @import("create_v2.zig");
const metainfo = @import("metainfo.zig");
const bencode = @import("../bencode.zig");
const storage_files = @import("../storage/files.zig");
const envelope = @import("../session/torrent_envelope.zig");
const tracker_tiers = @import("../tracker/tiers.zig");

pub const directories_max = 1024;
pub const path_bytes_max = storage_files.path_bytes_max;
pub const paths_bytes_max = 65536;
pub const files_inline_max = storage_files.files_inline_max;
pub const path_components_max = files_inline_max * creator.path_depth_max;
pub const nodes_inline_max = 8192;
pub const output_bytes_max = envelope.inline_bytes_max;
pub const layers_bytes_max = 1 << 20;
pub const Version = enum(u8) { v1, v2, hybrid };

pub const Options = struct {
    path: []const u8,
    piece_length_bytes: ?u32 = null,
    catalog: tracker_tiers.Catalog = .{},
    comment: []const u8 = "",
    created_by: []const u8 = "",
    private_torrent: bool = false,
    align_files: bool = false,
    version: Version = .v1,
};

const Frame = struct { iterator: Io.Dir.Iterator, prefix_length: usize };
pub const Entry = struct { path: bencode.Span, file: metainfo.File, stat: Io.File.Stat };

pub const MemoryOptions = struct {
    files_capacity: u32 = storage_files.files_capacity_default,
    file_pool_size: u32 = storage_files.file_pool_size_default,
    path_components_per_file: u32 = 8,
    path_bytes_per_file: u32 = 128,
    nodes_per_file: u32 = 24,
};

pub const Memory = struct {
    entries: []Entry,
    files: []metainfo.File,
    components: []bencode.Span,
    paths: []u8,
    nodes: []bencode.Node,
    order: []u32,
    digests: []creator_v2.FileDigest,
    storage: storage_files.Memory,
    recheck_storage: storage_files.Memory,

    pub fn init(allocator: std.mem.Allocator, options: MemoryOptions) !Memory {
        const sizes = try Sizes.of(options);
        var storage = try storage_files.Memory.init(allocator, storage_options(options));
        errdefer storage.deinit(allocator);
        var recheck_storage = try storage_files.Memory.init(allocator, storage_options(options));
        errdefer recheck_storage.deinit(allocator);
        const entries = try lazy_memory.alloc(allocator, Entry, sizes.files);
        errdefer lazy_memory.free(allocator, entries);
        const files = try lazy_memory.alloc(allocator, metainfo.File, sizes.files);
        errdefer lazy_memory.free(allocator, files);
        const components = try lazy_memory.alloc(allocator, bencode.Span, sizes.components);
        errdefer lazy_memory.free(allocator, components);
        const paths = try lazy_memory.alloc(allocator, u8, sizes.paths);
        errdefer lazy_memory.free(allocator, paths);
        const nodes = try lazy_memory.alloc(allocator, bencode.Node, sizes.nodes);
        errdefer lazy_memory.free(allocator, nodes);
        const order = try lazy_memory.alloc(allocator, u32, sizes.files);
        errdefer lazy_memory.free(allocator, order);
        const digests = try lazy_memory.alloc(allocator, creator_v2.FileDigest, sizes.files);
        return .{
            .entries = entries,
            .files = files,
            .components = components,
            .paths = paths,
            .nodes = nodes,
            .order = order,
            .digests = digests,
            .storage = storage,
            .recheck_storage = recheck_storage,
        };
    }

    pub fn deinit(self: *Memory, allocator: std.mem.Allocator) void {
        lazy_memory.free(allocator, self.digests);
        lazy_memory.free(allocator, self.order);
        lazy_memory.free(allocator, self.nodes);
        lazy_memory.free(allocator, self.paths);
        lazy_memory.free(allocator, self.components);
        lazy_memory.free(allocator, self.files);
        lazy_memory.free(allocator, self.entries);
        self.recheck_storage.deinit(allocator);
        self.storage.deinit(allocator);
        self.* = undefined;
    }

    pub fn bytes_required(options: MemoryOptions) !usize {
        const sizes = try Sizes.of(options);
        const file_bytes = @sizeOf(Entry) + @sizeOf(metainfo.File) + @sizeOf(u32) +
            @sizeOf(creator_v2.FileDigest);
        return sizes.files * file_bytes +
            sizes.components * @sizeOf(bencode.Span) + sizes.paths +
            sizes.nodes * @sizeOf(bencode.Node) +
            2 * storage_files.Memory.bytes_required(storage_options(options));
    }
};

fn storage_options(options: MemoryOptions) storage_files.MemoryOptions {
    return .{
        .files_capacity = options.files_capacity,
        .file_pool_size = options.file_pool_size,
        .pieces_capacity = 1,
    };
}

const Sizes = struct {
    files: usize,
    components: usize,
    paths: usize,
    nodes: usize,

    fn of(options: MemoryOptions) !Sizes {
        if (options.files_capacity <= files_inline_max or
            options.files_capacity > storage_files.files_capacity_max or
            options.path_components_per_file == 0 or options.path_bytes_per_file == 0 or
            options.nodes_per_file == 0) return error.InvalidCapacity;
        const files: usize = options.files_capacity;
        return .{
            .files = files,
            .components = files * options.path_components_per_file,
            .paths = @max(paths_bytes_max, files * options.path_bytes_per_file),
            .nodes = nodes_inline_max + files * options.nodes_per_file,
        };
    }
};

pub const Workspace = struct {
    frames: [creator.path_depth_max]Frame = undefined,
    depth: usize = 0,
    directories: usize = 0,
    walk_path: [path_bytes_max]u8 = undefined,
    inline_entries: [files_inline_max]Entry = undefined,
    inline_files: [files_inline_max]metainfo.File = undefined,
    count: usize = 0,
    inline_paths: [paths_bytes_max]u8 = undefined,
    paths_length: usize = 0,
    inline_components: [path_components_max]bencode.Span = undefined,
    components_length: usize = 0,
    inline_nodes: [nodes_inline_max]bencode.Node = undefined,
    inline_order: [files_inline_max]u32 = undefined,
    inline_digests: [files_inline_max]creator_v2.FileDigest = undefined,
    storage: storage_files.Workspace = .{},
    recheck_storage: storage_files.Workspace = .{},
    read: [65536]u8 = undefined,
    hashes: [1 << 20]u8 = undefined,
    layers: [layers_bytes_max]u8 = undefined,
    memory: ?Memory = null,

    pub fn attach(self: *Workspace, memory: Memory) void {
        self.memory = memory;
    }

    pub fn entries(self: *Workspace) []Entry {
        return if (self.memory) |memory| memory.entries else &self.inline_entries;
    }

    pub fn files(self: *Workspace) []metainfo.File {
        return if (self.memory) |memory| memory.files else &self.inline_files;
    }

    pub fn components(self: *Workspace) []bencode.Span {
        return if (self.memory) |memory| memory.components else &self.inline_components;
    }

    pub fn paths(self: *Workspace) []u8 {
        return if (self.memory) |memory| memory.paths else &self.inline_paths;
    }

    pub fn paths_const(self: *const Workspace) []const u8 {
        return if (self.memory) |memory| memory.paths else &self.inline_paths;
    }

    pub fn nodes(self: *Workspace) []bencode.Node {
        return if (self.memory) |memory| memory.nodes else &self.inline_nodes;
    }

    fn storage_memory(self: *const Workspace) ?storage_files.Memory {
        return if (self.memory) |memory| memory.storage else null;
    }

    fn recheck_memory(self: *const Workspace) ?storage_files.Memory {
        return if (self.memory) |memory| memory.recheck_storage else null;
    }

    fn order(self: *Workspace) []u32 {
        return if (self.memory) |memory| memory.order else &self.inline_order;
    }

    fn digests(self: *Workspace) []creator_v2.FileDigest {
        return if (self.memory) |memory| memory.digests else &self.inline_digests;
    }

    fn reset(self: *Workspace) void {
        self.depth = 0;
        self.directories = 0;
        self.count = 0;
        self.paths_length = 0;
        self.components_length = 0;
    }

    fn text(self: *const Workspace, span: bencode.Span) []const u8 {
        return self.paths_const()[span.start..span.end];
    }

    fn append_text(self: *Workspace, bytes: []const u8) !bencode.Span {
        const storage = self.paths();
        if (bytes.len > storage.len - self.paths_length) return error.PathTooLong;
        const start = self.paths_length;
        @memcpy(storage[start..][0..bytes.len], bytes);
        self.paths_length += bytes.len;
        return .{ .start = @intCast(start), .end = @intCast(self.paths_length) };
    }

    fn add_file(self: *Workspace, path: []const u8, stat: Io.File.Stat) !void {
        const table = self.entries();
        if (self.count == table.len) return error.TooManyFiles;
        const stored = try self.append_text(path);
        const start = self.components_length;
        const spans = self.components();
        var offset = stored.start;
        var iterator = std.mem.splitScalar(u8, self.text(stored), '/');
        while (iterator.next()) |component| {
            if (self.components_length == spans.len) return error.InvalidPath;
            spans[self.components_length] = .{
                .start = offset,
                .end = offset + @as(u32, @intCast(component.len)),
            };
            self.components_length += 1;
            offset += @as(u32, @intCast(component.len)) + 1;
        }
        const count = self.components_length - start;
        if (count > creator.path_depth_max) return error.NestingTooDeep;
        table[self.count] = .{
            .path = stored,
            .stat = stat,
            .file = .{
                .length_bytes = stat.size,
                .path_components_start = @intCast(start),
                .path_components_count = @intCast(count),
                .attributes = .{ .executable = executable_stat(stat) },
            },
        };
        self.count += 1;
    }

    fn order_files(self: *Workspace, version: Version) void {
        const table = self.entries()[0..self.count];
        if (version == .v1) {
            std.mem.sort(Entry, table, self, entry_less_than);
        } else {
            std.mem.sort(Entry, table, self, entry_less_than_components);
        }
        const output = self.files();
        for (table, 0..) |entry, index| output[index] = entry.file;
    }

    fn entry_less_than(self: *Workspace, left: Entry, right: Entry) bool {
        return std.mem.order(u8, self.text(left.path), self.text(right.path)) == .lt;
    }

    fn entry_less_than_components(self: *Workspace, left: Entry, right: Entry) bool {
        const first = self.text(left.path);
        const second = self.text(right.path);
        for (first[0..@min(first.len, second.len)], 0..) |byte, index| {
            const a = component_byte(byte);
            const b = component_byte(second[index]);
            if (a != b) return a < b;
        }
        return first.len < second.len;
    }
};

pub const Buffers = struct { workspace: *Workspace, output: []u8 };

const Prepared = struct {
    path: []const u8,
    source: creator.Options,
    torrent: metainfo.Torrent,
};

fn component_byte(byte: u8) u16 {
    return if (byte == '/') 0 else @as(u16, byte) + 1;
}

pub fn executable_stat(stat: Io.File.Stat) bool {
    const Permissions = Io.File.Permissions;
    if (comptime !@hasDecl(Permissions, "has_executable_bit") or
        !Permissions.has_executable_bit) return false;
    return stat.kind == .file and stat.permissions.toMode() & 0o111 != 0;
}

pub fn create(io: Io, options: Options, buffers: Buffers) !creator.Result {
    if (options.version != .v1) return error.UnsupportedFormat;
    const prepared = try prepare(io, options, buffers);
    try validate_encoding(prepared.source, buffers);
    const workspace = buffers.workspace;
    const storage = try open_sources(io, prepared, workspace);
    defer storage.close(io);
    var reader: Source = .{ .io = io, .storage = storage };
    const result = try creator.create(prepared.source, &reader, .{
        .read = &workspace.read,
        .hashes = &workspace.hashes,
        .output = buffers.output,
    });
    try finish_sources(io, storage, prepared, workspace, result.bytes);
    return result;
}

pub fn create_v2(io: Io, options: Options, buffers: Buffers) !creator_v2.Result {
    if (options.version == .v1) return error.UnsupportedFormat;
    const prepared = try prepare(io, options, buffers);
    const source = v2_options(prepared.source, options.version == .hybrid);
    const workspace = buffers.workspace;
    const v2_buffers = buffers_v2(workspace, buffers.output);
    const preview = try creator_v2.preview(source, v2_buffers);
    _ = try envelope.decode(preview.bytes, workspace.nodes());
    const storage = try open_sources(io, prepared, workspace);
    defer storage.close(io);
    var reader: Source = .{ .io = io, .storage = storage };
    const result = try creator_v2.create_torrent(source, &reader, v2_buffers);
    try finish_sources(io, storage, prepared, workspace, result.bytes);
    return result;
}

pub fn create_bytes(io: Io, options: Options, buffers: Buffers) ![]const u8 {
    return switch (options.version) {
        .v1 => (try create(io, options, buffers)).bytes,
        .v2, .hybrid => (try create_v2(io, options, buffers)).bytes,
    };
}

fn prepare(io: Io, options: Options, buffers: Buffers) !Prepared {
    const path = try validate(options, buffers);
    const workspace = buffers.workspace;
    workspace.reset();
    const root_stat = try Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false });
    const multi_file = root_stat.kind == .directory;
    switch (root_stat.kind) {
        .file => try workspace.add_file(std.fs.path.basename(path), root_stat),
        .directory => try walk(io, path, workspace),
        else => return error.InvalidFileKind,
    }
    if (workspace.count == 0) return error.InvalidFileCount;
    workspace.order_files(options.version);
    var total: u64 = 0;
    for (workspace.files()[0..workspace.count]) |file|
        total = std.math.add(u64, total, file.length_bytes) catch return error.InvalidLength;
    if (total == 0) return error.InvalidLength;
    const source = try prepare_options(options, path, multi_file, total, workspace);
    return .{ .path = path, .source = source, .torrent = try source_layout(source, workspace) };
}

fn v2_options(source: creator.Options, hybrid: bool) creator_v2.Options {
    return .{
        .name = source.name,
        .files = source.files,
        .path_bytes = source.path_bytes,
        .path_components = source.path_components,
        .piece_length_bytes = source.piece_length_bytes,
        .multi_file = source.multi_file,
        .catalog = source.catalog,
        .comment = source.comment,
        .created_by = source.created_by,
        .private_torrent = source.private_torrent,
        .hybrid = hybrid,
        .order_scratch = source.order_scratch,
    };
}

fn buffers_v2(workspace: *Workspace, output: []u8) creator_v2.Buffers {
    return .{
        .read = &workspace.read,
        .layers = &workspace.layers,
        .hashes = &workspace.hashes,
        .output = output,
        .digests = workspace.digests(),
        .order = workspace.order(),
    };
}

fn open_sources(io: Io, prepared: Prepared, workspace: *Workspace) !storage_files.Storage {
    const storage = try storage_files.open(io, prepared.torrent, .{
        .path = prepared.path,
        .read_only = true,
        .memory = workspace.storage_memory(),
    }, &workspace.storage);
    errdefer storage.close(io);
    try check_stats(io, storage, workspace);
    return storage;
}

fn finish_sources(
    io: Io,
    storage: storage_files.Storage,
    prepared: Prepared,
    workspace: *Workspace,
    bytes: []const u8,
) !void {
    try check_stats(io, storage, workspace);
    const current = try storage_files.open(io, prepared.torrent, .{
        .path = prepared.path,
        .read_only = true,
        .memory = workspace.recheck_memory(),
    }, &workspace.recheck_storage);
    defer current.close(io);
    try check_stats(io, current, workspace);
    _ = try envelope.decode(bytes, workspace.nodes());
}

pub fn validate(options: Options, buffers: Buffers) ![]const u8 {
    if (options.path.len == 0 or options.path.len > path_bytes_max or
        !std.fs.path.isAbsolute(options.path) or
        std.mem.indexOfScalar(u8, options.path, 0) != null) return error.InvalidPath;
    if (overlap(std.mem.asBytes(buffers.workspace), buffers.output))
        return error.OverlappingBuffers;
    try options.catalog.validate();
    for ([_][]const u8{ options.path, options.comment, options.created_by }) |bytes|
        try validate_borrow(bytes, buffers);
    for (options.catalog.entries[0..options.catalog.len]) |entry|
        try validate_borrow(entry.url, buffers);
    const path = std.mem.trimEnd(u8, options.path, std.fs.path.sep_str);
    if (path.len == 0) return error.InvalidPath;
    const length = options.piece_length_bytes orelse 262144;
    if (length < 16384 or length > 4194304 or !std.math.isPowerOfTwo(length))
        return error.InvalidPieceLength;
    if (options.private_torrent and options.catalog.len == 0) return error.InvalidTrackerList;
    const file = [_]metainfo.File{.{
        .length_bytes = 0,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    _ = try creator.validate(.{
        .name = std.fs.path.basename(path),
        .files = &file,
        .piece_length_bytes = length,
        .catalog = options.catalog,
        .comment = options.comment,
        .created_by = options.created_by,
    });
    return path;
}

fn validate_encoding(options: creator.Options, buffers: Buffers) !void {
    const total = try creator.content_length(options);
    const count = total / options.piece_length_bytes +
        @intFromBool(total % options.piece_length_bytes != 0);
    const workspace = buffers.workspace;
    if (count > workspace.hashes.len / 20) return error.BufferTooSmall;
    const hashes = workspace.hashes[0..@as(usize, @intCast(count * 20))];
    @memset(hashes, 0);
    const preview = try creator.encode(options, hashes, buffers.output);
    _ = try envelope.decode(preview.bytes, workspace.nodes());
}

fn validate_borrow(bytes: []const u8, buffers: Buffers) !void {
    if (overlap(bytes, std.mem.asBytes(buffers.workspace)) or overlap(bytes, buffers.output))
        return error.OverlappingBuffers;
}

fn walk(io: Io, path: []const u8, workspace: *Workspace) !void {
    const root = try Io.Dir.cwd().openDir(io, path, .{
        .iterate = true,
        .follow_symlinks = false,
    });
    defer root.close(io);
    workspace.frames[0] = .{ .iterator = root.iterate(), .prefix_length = 0 };
    workspace.depth = 1;
    workspace.directories = 1;
    defer {
        while (workspace.depth > 1) {
            workspace.depth -= 1;
            workspace.frames[workspace.depth].iterator.reader.dir.close(io);
        }
        workspace.depth = 0;
    }
    while (workspace.depth != 0) {
        try io.checkCancel();
        const frame = &workspace.frames[workspace.depth - 1];
        const entry = try frame.iterator.next(io) orelse {
            workspace.depth -= 1;
            if (workspace.depth != 0) frame.iterator.reader.dir.close(io);
            continue;
        };
        const prefix = frame.prefix_length;
        const separator: usize = @intFromBool(prefix != 0);
        if (prefix + separator > workspace.walk_path.len or
            entry.name.len > workspace.walk_path.len - prefix - separator)
            return error.PathTooLong;
        if (separator != 0) workspace.walk_path[prefix] = '/';
        const end = prefix + separator + entry.name.len;
        @memcpy(workspace.walk_path[prefix + separator .. end], entry.name);
        const stat = try frame.iterator.reader.dir.statFile(io, entry.name, .{
            .follow_symlinks = false,
        });
        switch (stat.kind) {
            .file => try workspace.add_file(workspace.walk_path[0..end], stat),
            .directory => try enter_directory(io, workspace, entry.name, end),
            else => return error.InvalidFileKind,
        }
    }
}

fn enter_directory(io: Io, workspace: *Workspace, name: []const u8, prefix: usize) !void {
    if (workspace.depth == workspace.frames.len) return error.NestingTooDeep;
    if (workspace.directories == directories_max) return error.TooManyDirectories;
    const parent = workspace.frames[workspace.depth - 1].iterator.reader.dir;
    const child = try parent.openDir(io, name, .{ .iterate = true, .follow_symlinks = false });
    workspace.frames[workspace.depth] = .{
        .iterator = child.iterate(),
        .prefix_length = prefix,
    };
    workspace.depth += 1;
    workspace.directories += 1;
}

fn prepare_options(
    options: Options,
    path: []const u8,
    multi_file: bool,
    total: u64,
    workspace: *Workspace,
) !creator.Options {
    const name = try workspace.append_text(std.fs.path.basename(path));
    var length: u32 = options.piece_length_bytes orelse 262144;
    if (options.piece_length_bytes == null) {
        while (length < 4194304 and
            total / length + @intFromBool(total % length != 0) > 2048) length *= 2;
    }
    return .{
        .name = workspace.text(name),
        .files = workspace.files()[0..workspace.count],
        .path_bytes = workspace.paths()[0..workspace.paths_length],
        .path_components = workspace.components()[0..workspace.components_length],
        .order_scratch = workspace.order(),
        .piece_length_bytes = length,
        .multi_file = multi_file,
        .catalog = options.catalog,
        .comment = options.comment,
        .created_by = options.created_by,
        .private_torrent = options.private_torrent,
        .align_files = options.align_files and multi_file,
    };
}

fn source_layout(options: creator.Options, workspace: *Workspace) !metainfo.Torrent {
    return .{
        .source = options.path_bytes,
        .files = options.files,
        .path_components = options.path_components,
        .announce = .{},
        .info = .{},
        .name = .{
            .start = @intCast(workspace.paths_length - options.name.len),
            .end = @intCast(workspace.paths_length),
        },
        .pieces = .{},
        .length_bytes = try creator.validate(options),
        .piece_length_bytes = options.piece_length_bytes,
        .info_hash = @splat(0),
        .multi_file = options.multi_file,
        .private_torrent = options.private_torrent,
    };
}

fn check_stats(io: Io, storage: storage_files.Storage, workspace: *Workspace) !void {
    for (workspace.entries()[0..workspace.count], 0..) |entry, index| {
        const actual = switch (storage) {
            .single => |value| try value.stat(io),
            .multi => |value| try storage_files.entry_stat(io, value, index),
        };
        if (actual.kind != .file or actual.inode != entry.stat.inode or
            actual.size != entry.stat.size or
            actual.mtime.nanoseconds != entry.stat.mtime.nanoseconds or
            actual.ctime.nanoseconds != entry.stat.ctime.nanoseconds) return error.SourceChanged;
    }
}

const Source = struct {
    io: Io,
    storage: storage_files.Storage,
    offset: u64 = 0,

    pub fn read(self: *Source, output: []u8) !usize {
        try self.io.checkCancel();
        const count = try self.storage.read(self.io, output, self.offset);
        self.offset += count;
        return count;
    }
};

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left = @intFromPtr(first.ptr);
    const right = @intFromPtr(second.ptr);
    return if (left >= right) left - right < second.len else right - left < first.len;
}

const TestFixture = struct {
    temporary: std.testing.TmpDir,
    workspace: *Workspace,
    output: [8192]u8 = undefined,
    parent: [path_bytes_max]u8 = undefined,
    parent_length: usize = 0,

    fn init() !TestFixture {
        var self: TestFixture = .{
            .temporary = std.testing.tmpDir(.{}),
            .workspace = undefined,
        };
        errdefer self.temporary.cleanup();
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        in_place.assign_defaults(@TypeOf(self.workspace.*), self.workspace);
        self.parent_length = try self.temporary.dir.realPath(testing_io, &self.parent);
        return self;
    }

    fn deinit(self: *TestFixture) void {
        self.temporary.cleanup();
        std.testing.allocator.destroy(self.workspace);
    }

    fn path(self: *const TestFixture, name: []const u8, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{
            self.parent[0..self.parent_length], name,
        });
    }

    fn run(self: *TestFixture, options: Options) !creator.Result {
        return create(testing_io, options, .{
            .workspace = self.workspace,
            .output = &self.output,
        });
    }

    fn parse(self: *TestFixture, bytes: []const u8) !metainfo.Torrent {
        return metainfo.parse(bytes, .{
            .nodes = self.workspace.nodes(),
            .files = self.workspace.files(),
            .path_components = self.workspace.components(),
        });
    }
};

test "creation files: single source hashes exact partial final piece without source writes" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    var data: [32769]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @truncate(index);
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "sample", .data = &data });
    var path_buffer: [path_bytes_max]u8 = undefined;
    const result = try fixture.run(.{
        .path = try fixture.path("sample", &path_buffer),
        .piece_length_bytes = 16384,
    });
    const torrent = try fixture.parse(result.bytes);
    try std.testing.expect(!torrent.multi_file);
    try std.testing.expectEqual(@as(u32, 3), torrent.piece_count());
    var hashes: [60]u8 = undefined;
    std.crypto.hash.Sha1.hash(data[0..16384], hashes[0..20], .{});
    std.crypto.hash.Sha1.hash(data[16384..32768], hashes[20..40], .{});
    std.crypto.hash.Sha1.hash(data[32768..], hashes[40..60], .{});
    try std.testing.expectEqualSlices(
        u8,
        &hashes,
        torrent.source[torrent.pieces.start..torrent.pieces.end],
    );
    try std.testing.expectEqualSlices(u8, &result.info_hash, &torrent.info_hash);
    try std.testing.expectEqual(@as(usize, 0), fixture.workspace.depth);
    try std.testing.expectEqual(@as(usize, 0), fixture.workspace.storage.count);
    try std.testing.expectEqual(@as(usize, 0), fixture.workspace.recheck_storage.count);
}

test "creation files: sorted directory includes empty files and hashes across file boundaries" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDirPath(io, "tree/dir");
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "tree/z", .data = "cde" });
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "tree/dir/empty", .data = "" });
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "tree/a", .data = "ab" });
    var path_buffer: [path_bytes_max]u8 = undefined;
    var options: Options = .{
        .path = try fixture.path("tree/", &path_buffer),
        .piece_length_bytes = 16384,
        .private_torrent = true,
        .comment = "commentaire",
        .created_by = "Tofu/test",
    };
    try options.catalog.append("https://tracker.example/announce", 0);
    const result = try fixture.run(options);
    var saved: [8192]u8 = undefined;
    @memcpy(saved[0..result.bytes.len], result.bytes);
    const torrent = try fixture.parse(result.bytes);
    try std.testing.expect(torrent.multi_file and torrent.private_torrent);
    try std.testing.expectEqual(@as(usize, 3), torrent.files.len);
    try std.testing.expectEqual(@as(u64, 2), torrent.files[0].length_bytes);
    try std.testing.expectEqual(@as(u64, 0), torrent.files[1].length_bytes);
    try std.testing.expectEqual(@as(u64, 3), torrent.files[2].length_bytes);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abcde", &hash, .{});
    try std.testing.expectEqualSlices(
        u8,
        &hash,
        torrent.source[torrent.pieces.start..torrent.pieces.end],
    );
    const repeated = try fixture.run(options);
    try std.testing.expectEqualSlices(u8, saved[0..result.bytes.len], repeated.bytes);
    try std.testing.expect(fixture.workspace.storage.root == null);
    try std.testing.expect(fixture.workspace.recheck_storage.root == null);
}

test "creation files: rejects symlinks private discovery and invalid options before hashing" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "tree", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "outside", .data = "secret" });
    try fixture.temporary.dir.symLink(io, "../outside", "tree/link", .{});
    var path_buffer: [path_bytes_max]u8 = undefined;
    var options: Options = .{ .path = try fixture.path("tree", &path_buffer) };
    try std.testing.expectError(error.InvalidFileKind, fixture.run(options));
    try std.testing.expectEqual(@as(usize, 0), fixture.workspace.depth);
    options.private_torrent = true;
    try std.testing.expectError(error.InvalidTrackerList, fixture.run(options));
    options.private_torrent = false;
    options.piece_length_bytes = 16385;
    try std.testing.expectError(error.InvalidPieceLength, fixture.run(options));
    options.piece_length_bytes = null;
    options.comment = "bad\x00text";
    try std.testing.expectError(error.InvalidText, fixture.run(options));
    options.comment = "";
    options.path = "relative";
    try std.testing.expectError(error.InvalidPath, fixture.run(options));
    try fixture.temporary.dir.symLink(io, "outside", "link", .{});
    options.path = try fixture.path("link", &path_buffer);
    try std.testing.expectError(error.InvalidFileKind, fixture.run(options));
}

test "creation files: empty sources file saturation and buffer aliases preserve cleanup" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "tree", .default_dir);
    var path_buffer: [path_bytes_max]u8 = undefined;
    const path = try fixture.path("tree", &path_buffer);
    try std.testing.expectError(error.InvalidFileCount, fixture.run(.{ .path = path }));
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "zero", .data = "" });
    var zero_path: [path_bytes_max]u8 = undefined;
    try std.testing.expectError(error.InvalidLength, fixture.run(.{
        .path = try fixture.path("zero", &zero_path),
    }));
    for (0..files_inline_max + 1) |index| {
        var name_buffer: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buffer, "tree/{d}", .{index});
        try fixture.temporary.dir.writeFile(io, .{ .sub_path = name, .data = "x" });
    }
    try std.testing.expectError(error.TooManyFiles, fixture.run(.{ .path = path }));
    try std.testing.expectEqual(@as(usize, 0), fixture.workspace.depth);
    try std.testing.expect(fixture.workspace.storage.root == null);
    @memcpy(fixture.workspace.paths()[0..path.len], path);
    try std.testing.expectError(error.OverlappingBuffers, fixture.run(.{
        .path = fixture.workspace.paths()[0..path.len],
    }));
    try std.testing.expectError(error.OverlappingBuffers, create(io, .{ .path = path }, .{
        .workspace = fixture.workspace,
        .output = fixture.workspace.hashes[0..128],
    }));
}

test "creation files: opened source rejects a same-length mutation" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "sample", .data = "abc" });
    var path_buffer: [path_bytes_max]u8 = undefined;
    const path = try fixture.path("sample", &path_buffer);
    _ = try fixture.run(.{ .path = path });
    const options = try prepare_options(.{ .path = path }, path, false, 3, fixture.workspace);
    const torrent = try source_layout(options, fixture.workspace);
    const storage = try storage_files.open(io, torrent, .{
        .path = path,
        .read_only = true,
    }, &fixture.workspace.storage);
    defer storage.close(io);
    try check_stats(io, storage, fixture.workspace);
    try io.sleep(.fromMilliseconds(2), .awake);
    const file = try fixture.temporary.dir.openFile(io, "sample", .{ .mode = .read_write });
    defer file.close(io);
    try file.writePositionalAll(io, "xyz", 0);
    try file.sync(io);
    try std.testing.expectError(error.SourceChanged, check_stats(io, storage, fixture.workspace));
}

test "creation files: deep and directory-exhausted trees unwind every iterator" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "deep", .default_dir);
    var nested: [256]u8 = undefined;
    @memcpy(nested[0..4], "deep");
    var length: usize = 4;
    for (0..creator.path_depth_max) |_| {
        @memcpy(nested[length..][0..2], "/d");
        length += 2;
        try fixture.temporary.dir.createDir(io, nested[0..length], .default_dir);
    }
    var path_buffer: [path_bytes_max]u8 = undefined;
    try std.testing.expectError(error.NestingTooDeep, fixture.run(.{
        .path = try fixture.path("deep", &path_buffer),
    }));
    try std.testing.expectEqual(@as(usize, 0), fixture.workspace.depth);
    try fixture.temporary.dir.createDir(io, "wide", .default_dir);
    for (0..directories_max) |index| {
        var name_buffer: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buffer, "wide/{d}", .{index});
        try fixture.temporary.dir.createDir(io, name, .default_dir);
    }
    try std.testing.expectError(error.TooManyDirectories, fixture.run(.{
        .path = try fixture.path("wide", &path_buffer),
    }));
    try std.testing.expectEqual(@as(usize, 0), fixture.workspace.depth);
    try std.testing.expect(fixture.workspace.storage.root == null);
}

test "creation files: reopened path rejects a replacement with identical bytes" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "sample", .data = "abc" });
    var path_buffer: [path_bytes_max]u8 = undefined;
    const path = try fixture.path("sample", &path_buffer);
    _ = try fixture.run(.{ .path = path });
    const options = try prepare_options(.{ .path = path }, path, false, 3, fixture.workspace);
    const torrent = try source_layout(options, fixture.workspace);
    const original = try storage_files.open(io, torrent, .{
        .path = path,
        .read_only = true,
    }, &fixture.workspace.storage);
    defer original.close(io);
    try fixture.temporary.dir.deleteFile(io, "sample");
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "sample", .data = "abc" });
    const replacement = try storage_files.open(io, torrent, .{
        .path = path,
        .read_only = true,
    }, &fixture.workspace.recheck_storage);
    defer replacement.close(io);
    try std.testing.expectError(
        error.SourceChanged,
        check_stats(io, replacement, fixture.workspace),
    );
}

test "creation files: executable sources emit BEP 47 attributes and aligned padding" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDirPath(io, "tree");
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "tree/a", .data = "ab" });
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "tree/b", .data = "cde" });
    if (Io.File.Permissions.has_executable_bit)
        try fixture.temporary.dir.setFilePermissions(io, "tree/a", .executable_file, .{});
    var path_buffer: [path_bytes_max]u8 = undefined;
    const result = try fixture.run(.{
        .path = try fixture.path("tree", &path_buffer),
        .piece_length_bytes = 16384,
        .align_files = true,
    });
    const torrent = try fixture.parse(result.bytes);
    try std.testing.expectEqual(@as(usize, 3), torrent.files.len);
    try std.testing.expectEqual(
        Io.File.Permissions.has_executable_bit,
        torrent.files[0].attributes.executable,
    );
    try std.testing.expect(torrent.files[1].attributes.padding);
    try std.testing.expectEqual(@as(u64, 16382), torrent.files[1].length_bytes);
    try std.testing.expect(!torrent.files[2].attributes.executable);
    try std.testing.expectEqual(@as(u32, 2), torrent.piece_count());
    var piece: [16384]u8 = @splat(0);
    piece[0] = 'a';
    piece[1] = 'b';
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(&piece, &hash, .{});
    try std.testing.expectEqualSlices(u8, &hash, torrent.source[torrent.pieces.start..][0..20]);
}

test "creation files: thousands of files create parse and download into storage" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const file_count = 2500;
    var memory = try Memory.init(allocator, .{ .files_capacity = 4096, .file_pool_size = 16 });
    defer memory.deinit(allocator);
    const before = @sizeOf(Workspace);
    fixture.workspace.attach(memory);
    try fixture.temporary.dir.createDir(io, "bulk", .default_dir);
    for (0..file_count) |index| {
        var name_buffer: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buffer, "bulk/d{d}/f{d}", .{ index / 50, index });
        var data_buffer: [8]u8 = undefined;
        const data = try std.fmt.bufPrint(&data_buffer, "{d}", .{index % 997});
        if (index % 50 == 0) {
            const directory = std.fs.path.dirname(name).?;
            try fixture.temporary.dir.createDir(io, directory, .default_dir);
        }
        try fixture.temporary.dir.writeFile(io, .{ .sub_path = name, .data = data });
    }
    var path_buffer: [path_bytes_max]u8 = undefined;
    const output = try allocator.alloc(u8, output_bytes_max);
    defer allocator.free(output);
    const result = try create(io, .{
        .path = try fixture.path("bulk", &path_buffer),
        .piece_length_bytes = 16384,
    }, .{ .workspace = fixture.workspace, .output = output });
    const torrent = try fixture.parse(result.bytes);
    try std.testing.expectEqual(@as(usize, file_count), torrent.files.len);
    try std.testing.expectEqual(before, @sizeOf(Workspace));
    try std.testing.expect(try Memory.bytes_required(.{ .files_capacity = 4096 }) > 0);
    const storage_workspace = try allocator.create(storage_files.Workspace);
    defer allocator.destroy(storage_workspace);
    var download_path: [path_bytes_max]u8 = undefined;
    const target = try fixture.path("download", &download_path);
    var download_memory = try storage_files.Memory.init(allocator, .{ .files_capacity = 4096 });
    defer download_memory.deinit(allocator);
    const storage = try storage_files.open(io, torrent, .{
        .path = target,
        .memory = download_memory,
    }, storage_workspace);
    defer storage.close(io);
    var source_path: [path_bytes_max]u8 = undefined;
    const source = try storage_files.open(io, torrent, .{
        .path = try fixture.path("bulk", &source_path),
        .read_only = true,
        .memory = memory.storage,
    }, &fixture.workspace.storage);
    defer source.close(io);
    try copy_and_verify(io, torrent, source, storage, &fixture.workspace.hashes);
    var tail: [8]u8 = undefined;
    try std.testing.expectEqualStrings(
        "505",
        try fixture.temporary.dir.readFile(io, "download/d49/f2499", &tail),
    );
}

fn copy_and_verify(
    io: Io,
    torrent: metainfo.Torrent,
    source: storage_files.Storage,
    target: storage_files.Storage,
    hashes: []u8,
) !void {
    var block: [4096]u8 = undefined;
    var offset: u64 = 0;
    while (offset < torrent.length_bytes) {
        const count = try source.read(io, &block, offset);
        try std.testing.expect(count != 0);
        try target.write(io, block[0..count], offset);
        offset += count;
    }
    var hasher = try creator.PieceHasher.init(
        torrent.length_bytes,
        @intCast(torrent.piece_length_bytes),
        hashes,
    );
    offset = 0;
    while (offset < torrent.length_bytes) {
        const count = try target.read(io, &block, offset);
        try hasher.update(block[0..count]);
        offset += count;
    }
    const pieces = torrent.source[torrent.pieces.start..torrent.pieces.end];
    try std.testing.expectEqualSlices(u8, pieces, try hasher.finish());
}
