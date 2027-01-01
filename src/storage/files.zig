const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const lazy_memory = @import("../io/lazy_memory.zig");
const in_place = @import("../io/in_place.zig");
const file_parts = @import("file_parts.zig");
const piece_view = @import("../torrent/piece_view.zig");
const Io = std.Io;
const file_paths = @import("file_paths.zig");
const file_lock = @import("file_lock.zig");
const file_look = @import("file_look.zig");
const part_file = @import("part_file.zig");
const torrent_module = @import("../torrent/metainfo.zig");

pub const files_inline_max = 64;
pub const files_max = files_inline_max;
pub const files_capacity_default = 4096;
pub const files_capacity_max = file_paths.file_index_bound;
pub const file_pool_size_default = 40;
pub const file_pool_size_max = 4096;
pub const pieces_capacity_default = 65536;
pub const path_bytes_max = 4096;
pub const path_depth_max = 64;
pub const component_bytes_max = 255;
pub const sidecar_name = ".zigtorrent.parts";
pub const sidecar_header_bytes = 32;
const compare_bytes_len = 4096;

pub const Access = enum(u8) { exclusive, shared, waiting, linked };

pub const Entry = struct {
    file: Io.File,
    offset_bytes: u64,
    length_bytes: u64,
    selected: bool = true,
    materialized: bool = true,
    virtual: bool = false,
    handle_open: bool = true,
    access: Access = .exclusive,
    writable: bool = true,
    last_used: u64 = 0,
    linked_number: Io.File.INode = 0,
    look: file_look.Look = .{},
};

pub const AttributeReport = struct {
    executable_files: u32 = 0,
    symlinks_created: u32 = 0,
    symlinks_existing: u32 = 0,
    hidden_files: u32 = 0,
};

pub const Allocation = enum { sparse, allocate };

pub const MemoryOptions = struct {
    files_capacity: u32 = files_capacity_default,
    file_pool_size: u32 = file_pool_size_default,
    pieces_capacity: u32 = pieces_capacity_default,
};

pub const Memory = struct {
    entries: []Entry = &.{},
    order: []u32 = &.{},
    pool_slots: []u32 = &.{},
    part_slots: []u32 = &.{},
    part_used: []u64 = &.{},
    translated: []torrent_module.File = &.{},
    staged_entries: []Entry = &.{},
    staged_pool_slots: []u32 = &.{},

    pub fn init(allocator: std.mem.Allocator, options: MemoryOptions) !Memory {
        try validate_memory_options(options);
        const entries = try lazy_memory.alloc(allocator, Entry, options.files_capacity);
        errdefer lazy_memory.free(allocator, entries);
        const order = try lazy_memory.alloc(allocator, u32, options.files_capacity);
        errdefer lazy_memory.free(allocator, order);
        const pool_slots = try lazy_memory.alloc(allocator, u32, options.file_pool_size);
        errdefer lazy_memory.free(allocator, pool_slots);
        const part_slots = try lazy_memory.alloc(allocator, u32, options.pieces_capacity);
        errdefer lazy_memory.free(allocator, part_slots);
        const part_used = try lazy_memory.alloc(
            allocator,
            u64,
            part_file.used_words(options.pieces_capacity),
        );
        errdefer lazy_memory.free(allocator, part_used);
        const translated = try lazy_memory.alloc(
            allocator,
            torrent_module.File,
            options.files_capacity,
        );
        errdefer lazy_memory.free(allocator, translated);
        const staged_entries = try lazy_memory.alloc(allocator, Entry, options.files_capacity);
        errdefer lazy_memory.free(allocator, staged_entries);
        const staged_pool_slots = try lazy_memory.alloc(allocator, u32, options.file_pool_size);
        return .{
            .entries = entries,
            .order = order,
            .pool_slots = pool_slots,
            .part_slots = part_slots,
            .part_used = part_used,
            .translated = translated,
            .staged_entries = staged_entries,
            .staged_pool_slots = staged_pool_slots,
        };
    }

    pub fn deinit(self: *Memory, allocator: std.mem.Allocator) void {
        if (self.staged_pool_slots.len != 0) lazy_memory.free(allocator, self.staged_pool_slots);
        if (self.staged_entries.len != 0) lazy_memory.free(allocator, self.staged_entries);
        lazy_memory.free(allocator, self.translated);
        lazy_memory.free(allocator, self.part_used);
        lazy_memory.free(allocator, self.part_slots);
        lazy_memory.free(allocator, self.pool_slots);
        lazy_memory.free(allocator, self.order);
        lazy_memory.free(allocator, self.entries);
        self.* = undefined;
    }

    pub fn discard(self: Memory) void {
        lazy_memory.discard(self.staged_pool_slots);
        lazy_memory.discard(self.staged_entries);
        lazy_memory.discard(self.translated);
        lazy_memory.discard(self.part_used);
        lazy_memory.discard(self.part_slots);
        lazy_memory.discard(self.pool_slots);
        lazy_memory.discard(self.order);
        lazy_memory.discard(self.entries);
    }

    pub fn bytes_required(options: MemoryOptions) usize {
        const per_file = 2 * @sizeOf(Entry) + @sizeOf(u32) + @sizeOf(torrent_module.File);
        return @as(usize, options.files_capacity) * per_file +
            2 * @as(usize, options.file_pool_size) * @sizeOf(u32) +
            @as(usize, options.pieces_capacity) * @sizeOf(u32) +
            part_file.used_words(options.pieces_capacity) * @sizeOf(u64);
    }
};

fn validate_memory_options(options: MemoryOptions) !void {
    if (options.files_capacity == 0 or options.files_capacity > files_capacity_max)
        return error.InvalidCapacity;
    if (options.file_pool_size == 0 or options.file_pool_size > file_pool_size_max)
        return error.InvalidCapacity;
    if (options.pieces_capacity == 0 or options.pieces_capacity > part_file.pieces_max)
        return error.InvalidCapacity;
}

pub const Workspace = struct {
    entries: [files_inline_max]Entry = undefined,
    count: usize = 0,
    total_bytes: u64 = 0,
    root: ?Io.Dir = null,
    sidecar: ?Io.File = null,
    dynamic_selection: bool = false,
    single_name: [component_bytes_max]u8 = undefined,
    single_name_length: usize = 0,
    file_paths: ?*const file_paths.Mapping = null,
    external_entries: []Entry = &.{},
    order: []u32 = &.{},
    pool_slots: []u32 = &.{},
    part_slots: []u32 = &.{},
    part_used: []u64 = &.{},
    translated_memory: []torrent_module.File = &.{},
    staged_entries: []Entry = &.{},
    staged_pool_slots: []u32 = &.{},
    large: bool = false,
    pool_limit: u32 = 0,
    pool_count: u32 = 0,
    pool_clock: u64 = 0,
    pool_lock: Io.Mutex = .init,
    pool_owner: ?*Workspace = null,
    pool_torrent: ?torrent_module.Torrent = null,
    read_only: bool = false,
    part: ?part_file.PartFile = null,
    unselected_store: UnselectedStorage = .omit,
    linked_shared: bool = false,
    linked_refused: ?u32 = null,

    pub fn capacity(self: *const Workspace) usize {
        return @max(files_inline_max, self.external_entries.len);
    }

    pub fn active_entries(self: *Workspace) []Entry {
        const table: []Entry = if (self.large) self.external_entries else &self.entries;
        return table[0..self.count];
    }

    pub fn pooled(self: *const Workspace) bool {
        return self.pool_limit != 0;
    }

    pub fn open_handles(self: *const Workspace) u32 {
        return self.pool_count;
    }

    fn slots(self: *Workspace) []Entry {
        return if (self.large) self.external_entries else &self.entries;
    }

    fn reset(self: *Workspace, settings: ResetSettings) void {
        self.count = 0;
        self.total_bytes = settings.total_bytes;
        self.root = null;
        self.sidecar = null;
        self.dynamic_selection = settings.dynamic_selection;
        self.single_name_length = 0;
        self.file_paths = settings.file_paths;
        self.large = false;
        self.pool_limit = 0;
        self.pool_count = 0;
        self.pool_clock = 0;
        self.pool_lock = .init;
        self.pool_owner = null;
        self.pool_torrent = null;
        self.read_only = false;
        self.part = null;
        self.unselected_store = .omit;
        self.linked_shared = false;
        self.linked_refused = null;
        self.external_entries = settings.memory.entries;
        self.order = settings.memory.order;
        self.pool_slots = settings.memory.pool_slots;
        self.part_slots = settings.memory.part_slots;
        self.part_used = settings.memory.part_used;
        self.translated_memory = settings.memory.translated;
        self.staged_entries = settings.memory.staged_entries;
        self.staged_pool_slots = settings.memory.staged_pool_slots;
    }
};

const ResetSettings = struct {
    total_bytes: u64 = 0,
    dynamic_selection: bool = false,
    file_paths: ?*const file_paths.Mapping = null,
    memory: Memory = .{},
};

pub fn capacity_of(options: Options) usize {
    const memory = options.memory orelse return files_inline_max;
    return @max(files_inline_max, memory.entries.len);
}

fn order_of(options: Options) []u32 {
    const memory = options.memory orelse return &.{};
    return memory.order;
}

pub const UnselectedStorage = enum { sidecar, omit, part_file };

pub const Options = struct {
    file_paths: ?*const file_paths.Mapping = null,
    path: []const u8,
    resume_existing: bool = false,
    read_only: bool = false,
    output_opened: ?*std.atomic.Value(bool) = null,
    selected_files: ?u64 = null,
    selected_set: ?[]const u64 = null,
    unselected_storage: UnselectedStorage = .sidecar,
    dynamic_selection: bool = false,
    created: ?*bool = null,
    file_pool_size: u32 = 0,
    allocation: Allocation = .sparse,
    memory: ?Memory = null,
    access: ?*Access = null,
    linked_allowed: bool = false,
    linked_number: ?*Io.File.INode = null,
};

pub const Tuning = struct {
    memory: ?Memory = null,
    file_pool_size: u32 = 0,
    allocation: Allocation = .sparse,
    use_part_file: bool = false,

    pub fn apply(self: Tuning, multi_file: bool, options: Options) Options {
        var result = options;
        result.memory = self.memory;
        result.file_pool_size = self.file_pool_size;
        if (!options.read_only) result.allocation = self.allocation;
        if (self.use_part_file and multi_file and options.unselected_storage == .sidecar)
            result.unselected_storage = .part_file;
        return result;
    }
};

pub const Storage = union(enum) {
    single: Io.File,
    multi: *Workspace,

    pub fn read(self: Storage, io: Io, output: []u8, offset_bytes: u64) !usize {
        return switch (self) {
            .single => |file| file.readPositionalAll(io, output, offset_bytes),
            .multi => |workspace| read_multi(io, workspace, output, offset_bytes),
        };
    }

    pub fn write(self: Storage, io: Io, bytes: []const u8, offset_bytes: u64) !void {
        return self.write_parts(io, &.{bytes}, offset_bytes);
    }

    pub fn write_parts(
        self: Storage,
        io: Io,
        parts: []const []const u8,
        offset_bytes: u64,
    ) !void {
        switch (self) {
            .single => |file| try file_parts.write_all(io, file, parts, offset_bytes),
            .multi => |workspace| try write_multi(io, workspace, parts, offset_bytes),
        }
    }

    pub fn write_view(self: Storage, io: Io, view: piece_view.View, offset_bytes: u64) !void {
        var runs = view.runs();
        while (runs.next()) |first| {
            var parts: [file_parts.parts_max][]const u8 = undefined;
            parts[0] = first.bytes;
            var count: usize = 1;
            while (count < parts.len) : (count += 1) {
                parts[count] = (runs.next() orelse break).bytes;
            }
            try self.write_parts(io, parts[0..count], offset_bytes + first.offset_bytes);
        }
    }

    pub fn holds_piece(self: Storage, range: ByteRange) bool {
        const workspace = switch (self) {
            .single => return false,
            .multi => |value| value,
        };
        if (!workspace.linked_shared) return false;
        const entries = workspace.active_entries();
        const index = first_entry_at(entries, range.offset_bytes);
        if (index == entries.len) return false;
        const entry = entries[index];
        const end = range.offset_bytes + range.length_bytes;
        return end > entry.offset_bytes + entry.length_bytes;
    }

    pub fn compare_linked(self: Storage, io: Io, view: piece_view.View, offset_bytes: u64) !void {
        if (self == .single) return;
        var runs = view.runs();
        while (runs.next()) |run|
            try compare_multi(io, self.multi, run.bytes, offset_bytes + run.offset_bytes);
    }

    pub fn sync(self: Storage, io: Io) !void {
        switch (self) {
            .single => |file| try file.sync(io),
            .multi => |workspace| {
                const guard = lock_pool(io, workspace);
                defer unlock_pool(io, workspace, guard);
                for (workspace.active_entries()) |entry| {
                    if (handle_live(workspace, entry) and syncable(entry)) try entry.file.sync(io);
                }
                if (workspace.sidecar) |sidecar| try sidecar.sync(io);
                if (workspace.part) |part| try part.file.sync(io);
            },
        }
    }

    pub fn validate_lengths(self: Storage, io: Io) !void {
        switch (self) {
            .single => {},
            .multi => |workspace| try validate_multi_lengths(io, workspace),
        }
    }

    pub fn close(self: Storage, io: Io) void {
        switch (self) {
            .single => |file| file.close(io),
            .multi => |workspace| close_multi(io, workspace),
        }
    }
};

fn validate_multi_lengths(io: Io, workspace: *Workspace) !void {
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    for (workspace.active_entries(), 0..) |entry, index| {
        if (!entry.materialized) continue;
        const file = try acquire_file(io, workspace, index);
        if ((try file.stat(io)).size > entry.length_bytes) return error.FileTooLarge;
    }
    if (workspace.sidecar) |sidecar| {
        const limit = workspace.total_bytes + sidecar_header_bytes;
        if ((try sidecar.stat(io)).size > limit) return error.FileTooLarge;
    }
}

fn close_multi(io: Io, workspace: *Workspace) void {
    for (workspace.active_entries()) |entry| {
        if (handle_live(workspace, entry)) entry.file.close(io);
    }
    workspace.count = 0;
    workspace.pool_count = 0;
    workspace.pool_torrent = null;
    if (workspace.sidecar) |sidecar| sidecar.close(io);
    workspace.sidecar = null;
    if (workspace.part) |part| part.file.close(io);
    workspace.part = null;
    if (workspace.root) |root| root.close(io);
    workspace.root = null;
}

fn syncable(entry: Entry) bool {
    return entry.writable or file_lock.convertible;
}

fn handle_live(workspace: *const Workspace, entry: Entry) bool {
    return entry.materialized and (!workspace.pooled() or entry.handle_open);
}

const PoolGuard = union(enum) { unlocked, locked: ?*Workspace };

fn lock_pool(io: Io, workspace: *Workspace) PoolGuard {
    if (!workspace.pooled() and workspace.part == null) return .unlocked;
    workspace.pool_lock.lockUncancelable(io);
    const owner = workspace.pool_owner;
    if (owner) |target| target.pool_lock.lockUncancelable(io);
    return .{ .locked = owner };
}

fn unlock_pool(io: Io, workspace: *Workspace, guard: PoolGuard) void {
    if (guard == .unlocked) return;
    if (guard.locked) |target| target.pool_lock.unlock(io);
    workspace.pool_lock.unlock(io);
}

fn acquire_file(io: Io, requested: *Workspace, index: usize) !Io.File {
    const workspace = requested.pool_owner orelse requested;
    const entries = workspace.active_entries();
    const entry = &entries[index];
    if (!workspace.pooled()) return entry.file;
    workspace.pool_clock += 1;
    if (entry.handle_open) {
        entry.last_used = workspace.pool_clock;
        return entry.file;
    }
    if (!entry.materialized) return error.InvalidStorage;
    const torrent = workspace.pool_torrent orelse return error.InvalidStorage;
    std.debug.assert(workspace.pool_count <= workspace.pool_limit);
    try io.checkCancel();
    if (workspace.pool_count == workspace.pool_limit) evict_one(io, workspace);
    const read_only = workspace.read_only or entry.access == .shared;
    var access: Access = if (read_only) .shared else .exclusive;
    entry.file = try open_entry_mode(io, workspace.root.?, torrent, index, .{
        .path = "",
        .resume_existing = !read_only,
        .read_only = read_only,
        .file_paths = workspace.file_paths,
        .access = &access,
        .linked_allowed = true,
        .linked_number = &entry.linked_number,
    }, false);
    entry.access = access;
    entry.writable = !read_only and access != .linked;
    entry.handle_open = true;
    entry.last_used = workspace.pool_clock;
    workspace.pool_slots[workspace.pool_count] = @intCast(index);
    workspace.pool_count += 1;
    std.debug.assert(workspace.pool_count <= workspace.pool_limit);
    return entry.file;
}

fn writable_file(io: Io, workspace: *Workspace, index: usize) !Io.File {
    const entry = &workspace.active_entries()[index];
    if (entry.access != .exclusive) try claim_entry(io, workspace, index);
    const file = acquire_file(io, workspace, index) catch |err| {
        if (err == error.WouldBlock) entry.access = .waiting;
        return err;
    };
    try expect_claimed(entry.access);
    return file;
}

fn expect_claimed(access: Access) !void {
    return switch (access) {
        .exclusive => {},
        .shared, .waiting => error.WouldBlock,
        .linked => error.HardLinkUnsupported,
    };
}

fn claim_entry(io: Io, workspace: *Workspace, index: usize) !void {
    if (workspace.read_only) return error.InvalidStorage;
    const entry = &workspace.active_entries()[index];
    const previous = entry.access;
    if (workspace.pooled()) {
        release_handle(io, workspace, index);
        entry.access = .exclusive;
        _ = acquire_file(io, workspace, index) catch |err| {
            entry.access = if (err == error.WouldBlock) .waiting else previous;
            return err;
        };
        return expect_claimed(entry.access);
    }
    if (!entry.writable) return error.HardLinkUnsupported;
    file_lock.convert(io, entry.file, .exclusive) catch |err| {
        entry.access = .waiting;
        hold_shared(io, entry.file) catch {};
        return err;
    };
    entry.access = .exclusive;
    errdefer share_entry(io, workspace, index);
    if ((try entry.file.stat(io)).nlink != 1) return error.HardLinkUnsupported;
}

fn share_entry(io: Io, workspace: *Workspace, index: usize) void {
    const entry = &workspace.active_entries()[index];
    if (entry.access == .shared or workspace.read_only) return;
    if (!handle_live(workspace, entry.*)) {
        if (file_lock.convertible or entry.access == .linked) entry.access = .shared;
        return;
    }
    entry.access = .shared;
    hold_shared(io, entry.file) catch {
        entry.access = .waiting;
    };
}

fn hold_shared(io: Io, file: Io.File) !void {
    errdefer file_lock.release(io, file);
    try file_lock.convert(io, file, .shared);
}

fn lockable(workspace: *const Workspace, entry: Entry) bool {
    if (!entry.materialized or entry.virtual) return false;
    return entry.selected or retained_file(workspace, entry);
}

pub fn settle_access(io: Io, workspace: *Workspace, verified: anytype) !bool {
    if (workspace.read_only) return true;
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    var settled = true;
    workspace.linked_shared = false;
    for (workspace.active_entries(), 0..) |*entry, index| {
        if (!lockable(workspace, entry.*)) continue;
        if (verified.finished(index, entry.*)) {
            share_entry(io, workspace, index);
            continue;
        }
        if (entry.access == .exclusive) continue;
        if (entry.selected or entry.access == .waiting) {
            claim_entry(io, workspace, index) catch |err| switch (err) {
                error.WouldBlock => settled = false,
                error.HardLinkUnsupported => {
                    const kept = entry.access == .linked and
                        verified.interior_finished(index, entry.*, interior(workspace, index));
                    if (!kept) return refuse(workspace, index);
                    workspace.linked_shared = true;
                },
                else => return err,
            };
        } else if (entry.access == .linked) workspace.linked_shared = true;
    }
    return settled;
}

fn refuse(workspace: *Workspace, index: usize) error{HardLinkUnsupported} {
    workspace.linked_refused = @intCast(index);
    return error.HardLinkUnsupported;
}

pub const Interior = struct { start_bytes: u64, end_bytes: u64, total_bytes: u64 };

fn interior(workspace: *Workspace, index: usize) Interior {
    const entries = workspace.active_entries();
    var first = index;
    while (first > 0 and empty_entry(entries[first - 1])) first -= 1;
    var last = index;
    while (last + 1 < entries.len and empty_entry(entries[last + 1])) last += 1;
    return .{
        .start_bytes = entries[first].offset_bytes,
        .end_bytes = entries[last].offset_bytes + entries[last].length_bytes,
        .total_bytes = workspace.total_bytes,
    };
}

fn empty_entry(entry: Entry) bool {
    return entry.virtual or entry.length_bytes == 0;
}

fn linked_file(io: Io, workspace: *Workspace, index: usize) !?Io.File {
    const entry = &workspace.active_entries()[index];
    if (entry.access != .linked or !lockable(workspace, entry.*)) return null;
    const file = acquire_file(io, workspace, index) catch |err| {
        if (err == error.WouldBlock) entry.access = .waiting;
        return err;
    };
    return if (entry.access == .linked) file else null;
}

fn compare_multi(io: Io, workspace: *Workspace, bytes: []const u8, offset_bytes: u64) !void {
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    const entries = workspace.active_entries();
    const end = offset_bytes + bytes.len;
    var index = first_entry_at(entries, offset_bytes);
    while (index < entries.len and entries[index].offset_bytes < end) : (index += 1) {
        const entry = entries[index];
        const first = @max(entry.offset_bytes, offset_bytes);
        const last = @min(entry.offset_bytes + entry.length_bytes, end);
        if (first >= last) continue;
        const file = try linked_file(io, workspace, index) orelse continue;
        const part = bytes[@intCast(first - offset_bytes)..@intCast(last - offset_bytes)];
        if (!try same_bytes(io, file, &.{part}, first - entry.offset_bytes))
            return refuse(workspace, index);
    }
}

fn same_bytes(io: Io, file: Io.File, parts: []const []const u8, offset_bytes: u64) !bool {
    var buffer: [compare_bytes_len]u8 = undefined;
    var position = offset_bytes;
    for (parts) |part| {
        var done: usize = 0;
        while (done < part.len) {
            const wanted = part[done..][0..@min(part.len - done, buffer.len)];
            const stored = buffer[0..wanted.len];
            if (try file.readPositionalAll(io, stored, position) != wanted.len) return false;
            if (!std.mem.eql(u8, stored, wanted)) return false;
            done += wanted.len;
            position += wanted.len;
        }
    }
    return true;
}

pub fn access_refused(io: Io, workspace: *Workspace) bool {
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    for (workspace.active_entries()) |entry| {
        if (entry.materialized and entry.access == .waiting) return true;
    }
    return false;
}

pub const ByteRange = struct { offset_bytes: u64, length_bytes: u64 };

pub fn share_finished(
    io: Io,
    workspace: *Workspace,
    range: ByteRange,
    verified: anytype,
) void {
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    const entries = workspace.active_entries();
    const end = range.offset_bytes + range.length_bytes;
    var index = first_entry_at(entries, range.offset_bytes);
    while (index < entries.len and entries[index].offset_bytes < end) : (index += 1) {
        const entry = entries[index];
        if (lockable(workspace, entry) and verified.finished(index, entry))
            share_entry(io, workspace, index);
    }
}

pub fn share_all(io: Io, storage: Storage) void {
    const workspace = switch (storage) {
        .single => |file| return hold_shared(io, file) catch {},
        .multi => |value| value,
    };
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    for (workspace.active_entries(), 0..) |entry, index| {
        if (!lockable(workspace, entry)) continue;
        share_entry(io, workspace, index);
        if (!handle_live(workspace, entry)) workspace.active_entries()[index].access = .shared;
    }
}

fn evict_one(io: Io, workspace: *Workspace) void {
    std.debug.assert(workspace.pool_count != 0);
    const entries = workspace.active_entries();
    var victim: usize = 0;
    for (workspace.pool_slots[0..workspace.pool_count], 0..) |index, position| {
        if (entries[index].last_used < entries[workspace.pool_slots[victim]].last_used)
            victim = position;
    }
    const index = workspace.pool_slots[victim];
    flush_shared(io, &entries[index]);
    entries[index].file.close(io);
    entries[index].handle_open = false;
    workspace.pool_count -= 1;
    workspace.pool_slots[victim] = workspace.pool_slots[workspace.pool_count];
}

fn flush_shared(io: Io, entry: *Entry) void {
    if (file_lock.convertible or !entry.writable or entry.access != .shared) return;
    flush_finished(io, entry);
}

fn flush_finished(io: Io, entry: *Entry) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    entry.file.sync(io) catch {
        entry.access = .exclusive;
    };
}

fn admit_handle(io: Io, workspace: *Workspace, index: usize) void {
    if (!workspace.pooled()) return;
    const entries = workspace.active_entries();
    std.debug.assert(workspace.pool_count <= workspace.pool_limit);
    if (workspace.pool_count == workspace.pool_limit) evict_one(io, workspace);
    workspace.pool_clock += 1;
    entries[index].last_used = workspace.pool_clock;
    workspace.pool_slots[workspace.pool_count] = @intCast(index);
    workspace.pool_count += 1;
    std.debug.assert(workspace.pool_count <= workspace.pool_limit);
}

fn release_handle(io: Io, workspace: *Workspace, index: usize) void {
    const entries = workspace.active_entries();
    if (!handle_live(workspace, entries[index])) return;
    entries[index].file.close(io);
    entries[index].handle_open = false;
    if (!workspace.pooled()) return;
    for (workspace.pool_slots[0..workspace.pool_count], 0..) |slot, position| {
        if (slot != index) continue;
        workspace.pool_count -= 1;
        workspace.pool_slots[position] = workspace.pool_slots[workspace.pool_count];
        return;
    }
}

pub fn file_stat(io: Io, storage: Storage, index: usize) !Io.File.Stat {
    return switch (storage) {
        .single => |file| file.stat(io),
        .multi => |workspace| entry_stat(io, workspace, index),
    };
}

pub fn entry_stat(io: Io, workspace: *Workspace, index: usize) !Io.File.Stat {
    if (index >= workspace.count) return error.InvalidFileIndex;
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    const entry = workspace.active_entries()[index];
    if (!entry.materialized) return error.FileNotSelected;
    if (handle_live(workspace, entry)) return entry.file.stat(io);
    return stat_by_path(io, workspace, index);
}

fn stat_by_path(io: Io, workspace: *Workspace, index: usize) !Io.File.Stat {
    const torrent = workspace.pool_torrent orelse return error.InvalidStorage;
    const root = workspace.root orelse return error.InvalidStorage;
    var bytes: [path_bytes_max]u8 = undefined;
    const path = try file_paths.resolve(torrent, index, workspace.file_paths, &bytes);
    const stat = try root.statFile(io, path, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.InvalidFileKind;
    return stat;
}

pub const MemoryReport = struct {
    workspace_bytes: usize,
    external_bytes: usize,
    files_capacity: usize,
    file_pool_size: usize,
};

pub fn memory_report(workspace: *const Workspace) MemoryReport {
    const external = workspace.external_entries.len * @sizeOf(Entry) +
        workspace.order.len * @sizeOf(u32) + workspace.pool_slots.len * @sizeOf(u32) +
        workspace.part_slots.len * @sizeOf(u32) + workspace.part_used.len * @sizeOf(u64) +
        workspace.translated_memory.len * @sizeOf(torrent_module.File) +
        workspace.staged_entries.len * @sizeOf(Entry) +
        workspace.staged_pool_slots.len * @sizeOf(u32);
    return .{
        .workspace_bytes = @sizeOf(Workspace),
        .external_bytes = external,
        .files_capacity = workspace.capacity(),
        .file_pool_size = workspace.pool_slots.len,
    };
}

pub fn open(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !Storage {
    try validate_scaled(torrent, order_of(options));
    if (torrent.files.len > capacity_of(options)) return error.TooManyFiles;
    try validate_open_options(torrent, options);
    const selection = try selection_of(torrent, options);
    if ((selection.partial() or options.dynamic_selection) and
        options.unselected_storage == .part_file)
    {
        try validate_part_file_path(torrent, options.file_paths);
        _ = try part_layout(torrent, options);
    }
    if ((selection.partial() or options.dynamic_selection) and torrent.multi_file and
        options.unselected_storage == .sidecar)
        try validate_sidecar_path(torrent, options.file_paths);
    try validate_output_path(options.path);
    if (options.dynamic_selection and !torrent.multi_file)
        return open_dynamic_single(io, torrent, options, selection, workspace);
    if (!torrent.multi_file and options.file_paths != null and
        (try options.file_paths.?.get(0)) != null)
        return open_mapped_single(io, torrent, options, workspace);
    if (!torrent.multi_file) return open_single(io, torrent, options, workspace);
    return open_multi(io, torrent, options, selection, workspace);
}

fn validate_open_options(torrent: torrent_module.Torrent, options: Options) !void {
    if (options.file_paths) |mapping| try mapping.validate_layout(torrent);
    if (options.dynamic_selection and options.read_only) return error.InvalidStorage;
    if (options.selected_files != null and options.selected_set != null)
        return error.InvalidStorage;
    if (options.unselected_storage == .part_file and !torrent.multi_file)
        return error.InvalidStorage;
    if (options.file_pool_size > file_pool_size_max) return error.InvalidCapacity;
    if (options.allocation == .allocate and options.read_only) return error.InvalidStorage;
    if (options.dynamic_selection and options.unselected_storage == .sidecar)
        _ = try std.math.add(u64, torrent.length_bytes, sidecar_header_bytes);
}

fn validate_output_path(path: []const u8) !void {
    if (path.len == 0 or path.len > path_bytes_max or
        std.mem.indexOfScalar(u8, path, 0) != null or
        !std.unicode.utf8ValidateSlice(path)) return error.InvalidOutputPath;
}

fn open_single(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !Storage {
    var access: Access = .exclusive;
    const effective = tracked(options, &access);
    const file = if (options.resume_existing or options.read_only)
        try open_existing(io, .cwd(), options.path, effective)
    else
        try create_file(io, .cwd(), options.path, options.output_opened);
    errdefer file.close(io);
    if (access == .waiting) return error.WouldBlock;
    if (options.output_opened) |opened| opened.store(true, .release);
    try check_file(io, file, torrent.length_bytes, effective);
    if (access == .linked) return linked_single(torrent, file, workspace);
    if (options.allocation == .allocate) try allocate_file(io, file, torrent.length_bytes);
    return .{ .single = file };
}

fn linked_single(
    torrent: torrent_module.Torrent,
    file: Io.File,
    workspace: *Workspace,
) Storage {
    workspace.reset(.{ .total_bytes = torrent.length_bytes });
    workspace.entries[0] = .{
        .file = file,
        .offset_bytes = 0,
        .length_bytes = torrent.length_bytes,
        .access = .linked,
        .writable = false,
    };
    workspace.count = 1;
    return .{ .multi = workspace };
}

fn open_multi(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    selection: Selection,
    workspace: *Workspace,
) !Storage {
    workspace.reset(.{
        .dynamic_selection = options.dynamic_selection,
        .file_paths = options.file_paths,
        .memory = options.memory orelse .{},
    });
    workspace.large = torrent.files.len > files_inline_max;
    try configure_pool(torrent, options, workspace);
    const storage = Storage{ .multi = workspace };
    errdefer storage.close(io);
    if (!options.read_only) try create_root(io, options);
    workspace.root = try Io.Dir.cwd().openDir(io, options.path, .{ .follow_symlinks = false });
    workspace.total_bytes = torrent.length_bytes;
    try open_unselected_store(io, torrent, options, selection, workspace);
    try open_entries(io, torrent, options, selection, workspace);
    if (options.allocation == .allocate) try allocate_entries(io, workspace);
    return storage;
}

fn open_unselected_store(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    selection: Selection,
    workspace: *Workspace,
) !void {
    if (!selection.partial() and !options.dynamic_selection) return;
    workspace.unselected_store = options.unselected_storage;
    if (options.unselected_storage == .omit) return;
    if (!store_wanted(torrent, selection) and !try store_present(io, torrent, workspace)) return;
    switch (options.unselected_storage) {
        .sidecar => workspace.sidecar = try open_sidecar(io, workspace.root.?, torrent, options),
        .part_file => try open_part_file(io, torrent, options, workspace),
        .omit => {},
    }
}

fn store_wanted(torrent: torrent_module.Torrent, selection: Selection) bool {
    for (torrent.files, 0..) |file, index| {
        if (!file.attributes.padding and !selection.wanted(index)) return true;
    }
    return false;
}

fn store_present(io: Io, torrent: torrent_module.Torrent, workspace: *Workspace) !bool {
    var bytes: [store_name_bytes_max]u8 = undefined;
    const name = try store_name(torrent, workspace, &bytes);
    _ = workspace.root.?.statFile(io, name, .{ .follow_symlinks = false }) catch |err| {
        if (err == error.FileNotFound) return false;
        return err;
    };
    return true;
}

const store_name_bytes_max = 96;

fn store_name(
    torrent: torrent_module.Torrent,
    workspace: *const Workspace,
    output: []u8,
) ![]const u8 {
    switch (workspace.unselected_store) {
        .omit => return error.InvalidStorage,
        .sidecar => return mapped_sidecar_name(torrent, workspace.file_paths, output),
        .part_file => {
            const name = part_file.name(torrent.info_hash);
            @memcpy(output[0..name.len], &name);
            return output[0..name.len];
        },
    }
}

pub fn holds_unselected_store(workspace: *const Workspace) bool {
    return workspace.unselected_store != .omit;
}

pub fn ensure_unselected_store(
    io: Io,
    torrent: torrent_module.Torrent,
    workspace: *Workspace,
) !void {
    const options: Options = .{
        .path = "",
        .resume_existing = true,
        .file_paths = workspace.file_paths,
        .memory = .{ .part_slots = workspace.part_slots, .part_used = workspace.part_used },
    };
    switch (workspace.unselected_store) {
        .omit => {},
        .sidecar => if (workspace.sidecar == null) {
            if (!torrent.multi_file) return error.InvalidStorage;
            workspace.sidecar = try open_sidecar(io, workspace.root.?, torrent, options);
        },
        .part_file => if (workspace.part == null) {
            try open_part_file(io, torrent, options, workspace);
        },
    }
}

pub fn unselected_store_bytes(io: Io, workspace: *const Workspace) !u64 {
    const sidecar = workspace.sidecar orelse return 0;
    return sidecar.length(io);
}

pub fn trim_unselected_store(io: Io, workspace: *const Workspace, length_bytes: u64) !void {
    const sidecar = workspace.sidecar orelse return;
    if (length_bytes < sidecar_header_bytes) return;
    if (try sidecar.length(io) > length_bytes) try sidecar.setLength(io, length_bytes);
}

pub fn release_unselected_store(
    io: Io,
    torrent: torrent_module.Torrent,
    workspace: *Workspace,
) !void {
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    const entries = workspace.active_entries();
    if (!holds_unselected_bytes(entries)) return remove_unselected_store(io, torrent, workspace);
    const part = if (workspace.part) |*part| part else return;
    if (part.allocated_count == 0) return;
    try sync_evicted_entries(io, workspace);
    var remaining = part.allocated_count;
    var freed = false;
    var piece: u32 = 0;
    while (remaining != 0 and piece < part.layout.pieces_count) : (piece += 1) {
        if (!part.contains(piece)) continue;
        remaining -= 1;
        const start = @as(u64, piece) * part.layout.piece_length_bytes;
        if (range_holds_unselected(entries, start, start + part.layout.piece_length_bytes))
            continue;
        try part.free(io, piece);
        freed = true;
    }
    if (freed) try part.sync_frees(io);
}

fn remove_unselected_store(
    io: Io,
    torrent: torrent_module.Torrent,
    workspace: *Workspace,
) !void {
    if (!torrent.multi_file) return trim_unselected_store(io, workspace, sidecar_header_bytes);
    if (workspace.sidecar == null and workspace.part == null) return;
    var bytes: [store_name_bytes_max]u8 = undefined;
    const name = try store_name(torrent, workspace, &bytes);
    try sync_evicted_entries(io, workspace);
    if (workspace.sidecar) |sidecar| sidecar.close(io);
    if (workspace.part) |part| part.file.close(io);
    workspace.sidecar = null;
    workspace.part = null;
    workspace.root.?.deleteFile(io, name) catch |err| {
        if (err != error.FileNotFound) return err;
    };
}

fn sync_evicted_entries(io: Io, workspace: *Workspace) !void {
    if (!workspace.pooled()) return;
    for (workspace.active_entries(), 0..) |entry, index| {
        if (!entry.materialized or entry.virtual or entry.handle_open) continue;
        const file = try acquire_file(io, workspace, index);
        if (syncable(workspace.active_entries()[index])) try file.sync(io);
    }
}

fn holds_unselected_bytes(entries: []const Entry) bool {
    for (entries) |entry| {
        if (unselected_bytes(entry)) return true;
    }
    return false;
}

fn range_holds_unselected(entries: []const Entry, start: u64, end: u64) bool {
    var index = first_entry_at(entries, start);
    while (index < entries.len and entries[index].offset_bytes < end) : (index += 1) {
        if (unselected_bytes(entries[index])) return true;
    }
    return false;
}

fn unselected_bytes(entry: Entry) bool {
    return !entry.selected and !entry.virtual and entry.length_bytes != 0;
}

fn create_root(io: Io, options: Options) !void {
    Io.Dir.cwd().createDir(io, options.path, .default_dir) catch |err| {
        if (!options.resume_existing or err != error.PathAlreadyExists) return err;
        return;
    };
    if (options.output_opened) |opened| opened.store(true, .release);
}

fn configure_pool(torrent: torrent_module.Torrent, options: Options, workspace: *Workspace) !void {
    workspace.read_only = options.read_only;
    const fallback: u32 = @intCast(@min(file_pool_size_default, workspace.pool_slots.len));
    const requested: u32 = if (options.file_pool_size != 0)
        options.file_pool_size
    else if (torrent.files.len > files_inline_max)
        @max(fallback, 1)
    else
        0;
    if (requested == 0 or torrent.files.len <= requested) return;
    if (options.dynamic_selection and torrent.files.len <= files_inline_max) return;
    if (workspace.pool_slots.len < requested) return error.BufferTooSmall;
    workspace.pool_limit = requested;
    workspace.pool_torrent = torrent;
}

fn open_mapped_single(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !Storage {
    const parent = std.fs.path.dirname(options.path) orelse ".";
    workspace.reset(.{
        .total_bytes = torrent.length_bytes,
        .file_paths = options.file_paths,
    });
    const storage: Storage = .{ .multi = workspace };
    errdefer storage.close(io);
    workspace.root = try Io.Dir.cwd().openDir(io, parent, .{ .follow_symlinks = false });
    workspace.read_only = options.read_only;
    var access: Access = if (options.read_only) .shared else .exclusive;
    const entry_options = tracked(options, &access);
    const file = try open_entry(io, workspace.root.?, torrent, 0, entry_options);
    workspace.entries[0] = .{
        .file = file,
        .offset_bytes = 0,
        .length_bytes = torrent.length_bytes,
        .access = access,
        .writable = access != .linked,
    };
    workspace.count = 1;
    if (options.output_opened) |opened| opened.store(true, .release);
    if (options.allocation == .allocate) try allocate_entries(io, workspace);
    return storage;
}

fn open_dynamic_single(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    selection: Selection,
    workspace: *Workspace,
) !Storage {
    if (options.unselected_storage != .sidecar) return error.InvalidStorage;
    const name = std.fs.path.basename(options.path);
    if (name.len == 0 or name.len > component_bytes_max) return error.InvalidOutputPath;
    const parent = std.fs.path.dirname(options.path) orelse ".";
    workspace.reset(.{
        .dynamic_selection = true,
        .total_bytes = torrent.length_bytes,
        .file_paths = options.file_paths,
    });
    const storage = Storage{ .multi = workspace };
    errdefer storage.close(io);
    workspace.root = try Io.Dir.cwd().openDir(io, parent, .{ .follow_symlinks = false });
    @memcpy(workspace.single_name[0..name.len], name);
    const mapped = if (options.file_paths) |mapping| try mapping.get(0) else null;
    workspace.single_name_length = if (mapped == null) name.len else 0;
    var sidecar_buffer: [96]u8 = undefined;
    const sidecar = try single_sidecar_name(torrent, name, &sidecar_buffer);
    if (mapped) |path| {
        const end = std.mem.indexOfScalar(u8, path, '/') orelse path.len;
        if (std.ascii.eqlIgnoreCase(path[0..end], sidecar)) return error.ConflictingPaths;
    }
    workspace.sidecar = try open_named_sidecar(io, workspace.root.?, torrent, options, sidecar);
    workspace.unselected_store = .sidecar;
    if (options.output_opened) |opened| opened.store(true, .release);
    const wanted = selection.wanted(0);
    var access: Access = .exclusive;
    const entry_options = tracked(options, &access);
    const file: Io.File = if (wanted and mapped != null)
        try open_entry(io, workspace.root.?, torrent, 0, entry_options)
    else if (wanted)
        try open_file(io, workspace.root.?, name, entry_options)
    else
        undefined;
    if (wanted) {
        errdefer file.close(io);
        try check_file(io, file, torrent.length_bytes, entry_options);
    }
    workspace.entries[0] = .{
        .file = file,
        .offset_bytes = 0,
        .length_bytes = torrent.length_bytes,
        .selected = wanted,
        .materialized = wanted,
        .access = access,
        .writable = access != .linked,
    };
    workspace.count = 1;
    return storage;
}

pub fn single_sidecar_name(torrent: torrent_module.Torrent, name: []const u8, output: []u8) ![]u8 {
    var hash: [32]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(&torrent.info_hash);
    hasher.update(name);
    hasher.final(&hash);
    const encoded = std.fmt.bytesToHex(hash, .lower);
    return std.fmt.bufPrint(output, ".zigtorrent-{s}.parts", .{encoded});
}

fn tracked(options: Options, access: *Access) Options {
    var result = options;
    result.access = access;
    result.linked_allowed = true;
    return result;
}

pub const Materialized = struct { created: *bool, access: ?*Access = null };

pub fn materialize(
    io: Io,
    torrent: torrent_module.Torrent,
    workspace: *Workspace,
    index: usize,
    outcome: Materialized,
) !Io.File {
    if (!workspace.dynamic_selection or index >= workspace.count) return error.InvalidStorage;
    if (workspace.active_entries()[index].virtual) return error.VirtualFile;
    const options: Options = .{
        .path = "",
        .resume_existing = true,
        .created = outcome.created,
        .access = outcome.access,
        .file_paths = workspace.file_paths,
    };
    if (workspace.single_name_length != 0) {
        const file = try open_file(
            io,
            workspace.root.?,
            workspace.single_name[0..workspace.single_name_length],
            options,
        );
        errdefer file.close(io);
        try check_file(io, file, workspace.total_bytes, options);
        return file;
    }
    return open_entry(io, workspace.root.?, torrent, index, options);
}

const Selection = struct {
    mask: ?u64 = null,
    words: ?[]const u64 = null,

    fn partial(self: Selection) bool {
        return self.mask != null or self.words != null;
    }

    fn wanted(self: Selection, index: usize) bool {
        if (self.mask) |bits| return bits & (@as(u64, 1) << @intCast(index)) != 0;
        const words = self.words orelse return true;
        return words[index / 64] & (@as(u64, 1) << @intCast(index % 64)) != 0;
    }
};

fn selection_of(torrent: torrent_module.Torrent, options: Options) !Selection {
    if (options.selected_set) |words| return selection_of_words(torrent, options, words);
    const bits = options.selected_files orelse return .{};
    if (torrent.files.len > files_inline_max) {
        if (bits == std.math.maxInt(u64)) return .{};
        return error.InvalidFileIndex;
    }
    const all: u64 = if (torrent.files.len == files_inline_max)
        std.math.maxInt(u64)
    else
        (@as(u64, 1) << @intCast(torrent.files.len)) - 1;
    if (bits & ~all != 0 or
        (!torrent.multi_file and bits == 0 and !options.dynamic_selection))
        return error.InvalidFileIndex;
    if (bits == all) return .{};
    try check_unselected_overflow(torrent, options);
    return .{ .mask = bits };
}

fn selection_of_words(
    torrent: torrent_module.Torrent,
    options: Options,
    words: []const u64,
) !Selection {
    const count = torrent.files.len;
    if (words.len < (count + 63) / 64) return error.InvalidFileIndex;
    var selected_count: usize = 0;
    for (words, 0..) |word, word_index| {
        const base = word_index * 64;
        const valid: u64 = if (base >= count)
            0
        else if (count - base >= 64)
            std.math.maxInt(u64)
        else
            (@as(u64, 1) << @intCast(count - base)) - 1;
        if (word & ~valid != 0) return error.InvalidFileIndex;
        selected_count += @popCount(word);
    }
    if (!torrent.multi_file and selected_count == 0 and !options.dynamic_selection)
        return error.InvalidFileIndex;
    if (selected_count == count) return .{};
    try check_unselected_overflow(torrent, options);
    return .{ .words = words };
}

fn check_unselected_overflow(torrent: torrent_module.Torrent, options: Options) !void {
    if (options.unselected_storage == .sidecar)
        _ = try std.math.add(u64, torrent.length_bytes, sidecar_header_bytes);
}

fn validate_sidecar_path(
    torrent: torrent_module.Torrent,
    mapping: ?*const file_paths.Mapping,
) !void {
    var bytes: [path_bytes_max]u8 = undefined;
    var reserved_bytes: [96]u8 = undefined;
    const reserved = try mapped_sidecar_name(torrent, mapping, &reserved_bytes);
    for (0..torrent.files.len) |index| {
        const path = try file_paths.resolve(torrent, index, mapping, &bytes);
        const end = std.mem.indexOfScalar(u8, path, '/') orelse path.len;
        if (std.ascii.eqlIgnoreCase(path[0..end], sidecar_name) or
            std.ascii.eqlIgnoreCase(path[0..end], reserved)) return error.ConflictingPaths;
    }
}

fn open_entries(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    selection: Selection,
    workspace: *Workspace,
) !void {
    var offset_bytes: u64 = 0;
    const table = workspace.slots();
    for (torrent.files, 0..) |file, index| {
        const wanted = selection.wanted(index);
        const virtual = try virtual_entry(io, workspace.root.?, torrent, index, options);
        std.debug.assert(workspace.count < table.len);
        var access: Access = if (options.read_only) .shared else .exclusive;
        var linked_number: Io.File.INode = 0;
        var entry_options = tracked(options, &access);
        entry_options.linked_number = &linked_number;
        const opened: Io.File = if (virtual)
            undefined
        else if (wanted)
            try open_entry(io, workspace.root.?, torrent, index, entry_options)
        else if (options.unselected_storage == .sidecar)
            workspace.sidecar orelse return error.InvalidStorage
        else
            undefined;
        table[workspace.count] = .{
            .file = opened,
            .offset_bytes = offset_bytes,
            .length_bytes = file.length_bytes,
            .selected = wanted or virtual,
            .materialized = wanted and !virtual,
            .virtual = virtual,
            .handle_open = wanted and !virtual,
            .access = access,
            .writable = access != .linked,
            .linked_number = linked_number,
        };
        workspace.count += 1;
        if (wanted and !virtual) admit_handle(io, workspace, index);
        offset_bytes += file.length_bytes;
    }
}

fn allocate_entries(io: Io, workspace: *Workspace) !void {
    for (workspace.active_entries(), 0..) |entry, index| {
        if (!entry.materialized or entry.length_bytes == 0) continue;
        if (entry.access != .exclusive) continue;
        const file = try acquire_file(io, workspace, index);
        try allocate_file(io, file, entry.length_bytes);
    }
}

const zero_chunk: [16384]u8 = @splat(0);

pub fn allocate_file(io: Io, file: Io.File, length_bytes: u64) !void {
    var offset = try file.length(io);
    if (offset >= length_bytes) return;
    try io.checkCancel();
    if (try reserve_blocks(file, offset, length_bytes)) {
        try file.setLength(io, length_bytes);
        return;
    }
    while (offset < length_bytes) {
        try io.checkCancel();
        const count: usize = @intCast(@min(zero_chunk.len, length_bytes - offset));
        try file.writePositionalAll(io, zero_chunk[0..count], offset);
        offset += count;
    }
}

fn reserve_blocks(file: Io.File, current_bytes: u64, length_bytes: u64) !bool {
    std.debug.assert(current_bytes < length_bytes);
    const offset = std.math.cast(i64, current_bytes) orelse return false;
    const length = std.math.cast(i64, length_bytes - current_bytes) orelse return false;
    if (comptime builtin.os.tag == .linux) return reserve_blocks_linux(file, offset, length);
    if (comptime builtin.os.tag.isDarwin()) return reserve_blocks_darwin(file, length);
    return false;
}

fn reserve_blocks_linux(file: Io.File, offset: i64, length: i64) !bool {
    const linux = std.os.linux;
    while (true) {
        switch (linux.errno(linux.fallocate(file.handle, 0, offset, length))) {
            .SUCCESS => return true,
            .INTR => continue,
            .NOSPC => return error.NoSpaceLeft,
            .FBIG => return error.FileTooBig,
            else => return false,
        }
    }
}

const DarwinStore = extern struct {
    flags: c_uint,
    position_mode: c_int,
    offset: i64,
    length: i64,
    allocated_bytes: i64,
};

const darwin_allocate_contiguous: c_uint = 0x2;
const darwin_allocate_all: c_uint = 0x4;
const darwin_physical_end_mode: c_int = 3;

fn reserve_blocks_darwin(file: Io.File, length: i64) !bool {
    var store: DarwinStore = .{
        .flags = darwin_allocate_contiguous | darwin_allocate_all,
        .position_mode = darwin_physical_end_mode,
        .offset = 0,
        .length = length,
        .allocated_bytes = 0,
    };
    var failure = darwin_preallocate(file, &store);
    if (failure == .SUCCESS) return true;
    store.flags = darwin_allocate_all;
    failure = darwin_preallocate(file, &store);
    return switch (failure) {
        .SUCCESS => true,
        .NOSPC => error.NoSpaceLeft,
        .FBIG => error.FileTooBig,
        else => false,
    };
}

fn darwin_preallocate(file: Io.File, store: *DarwinStore) std.c.E {
    while (true) {
        const result = std.c.fcntl(file.handle, std.c.F.PREALLOCATE, @intFromPtr(store));
        const failure = std.c.errno(result);
        if (failure != .INTR) return failure;
    }
}

fn validate_part_file_path(
    torrent: torrent_module.Torrent,
    mapping: ?*const file_paths.Mapping,
) !void {
    const reserved = part_file.name(torrent.info_hash);
    var bytes: [path_bytes_max]u8 = undefined;
    for (0..torrent.files.len) |index| {
        const path = try file_paths.resolve(torrent, index, mapping, &bytes);
        const end = std.mem.indexOfScalar(u8, path, '/') orelse path.len;
        if (std.ascii.eqlIgnoreCase(path[0..end], &reserved)) return error.ConflictingPaths;
    }
}

fn open_part_file(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !void {
    const layout = try part_layout(torrent, options);
    const name = part_file.name(torrent.info_hash);
    const file = if (options.read_only)
        try open_existing(io, workspace.root.?, &name, options)
    else
        try open_file(io, workspace.root.?, &name, .{
            .path = "",
            .resume_existing = true,
        });
    errdefer file.close(io);
    workspace.part = try part_file.PartFile.open(io, file, layout, .{
        .slots = workspace.part_slots,
        .used = workspace.part_used,
    });
}

fn part_layout(torrent: torrent_module.Torrent, options: Options) !part_file.Layout {
    if (torrent.piece_length_bytes == 0 or torrent.piece_length_bytes > std.math.maxInt(u32))
        return error.InvalidMetadata;
    const pieces = std.math.divCeil(u64, torrent.length_bytes, torrent.piece_length_bytes) catch
        return error.InvalidMetadata;
    if (pieces == 0 or pieces > part_file.pieces_max) return error.InvalidMetadata;
    const memory = options.memory orelse return error.BufferTooSmall;
    if (memory.part_slots.len < pieces or
        memory.part_used.len < part_file.used_words(@intCast(pieces))) return error.BufferTooSmall;
    return .{
        .pieces_count = @intCast(pieces),
        .piece_length_bytes = @intCast(torrent.piece_length_bytes),
    };
}

fn sidecar_header(torrent: torrent_module.Torrent) [sidecar_header_bytes]u8 {
    var header: [sidecar_header_bytes]u8 = undefined;
    @memcpy(header[0..4], "ZTP1");
    @memcpy(header[4..24], &torrent.info_hash);
    std.mem.writeInt(u64, header[24..32], torrent.length_bytes, .big);
    return header;
}

fn open_sidecar(
    io: Io,
    root: Io.Dir,
    torrent: torrent_module.Torrent,
    options: Options,
) !Io.File {
    var bytes: [96]u8 = undefined;
    const name = try mapped_sidecar_name(torrent, options.file_paths, &bytes);
    return open_named_sidecar(io, root, torrent, options, name);
}

pub fn mapped_sidecar_name(
    torrent: torrent_module.Torrent,
    mapping: ?*const file_paths.Mapping,
    output: []u8,
) ![]const u8 {
    if (mapping == null or mapping.?.mask == 0) return sidecar_name;
    const hash = std.fmt.bytesToHex(torrent.info_hash, .lower);
    return std.fmt.bufPrint(output, ".zigtorrent-{s}.parts", .{hash});
}

fn open_named_sidecar(
    io: Io,
    root: Io.Dir,
    torrent: torrent_module.Torrent,
    options: Options,
    name: []const u8,
) !Io.File {
    const header = sidecar_header(torrent);
    var created = false;
    const file = if (options.resume_existing or options.read_only)
        open_existing(io, root, name, options) catch |err| recover: {
            if (err != error.FileNotFound or options.read_only) return err;
            created = true;
            break :recover try create_file(io, root, name, options.output_opened);
        }
    else create: {
        created = true;
        break :create try create_file(io, root, name, options.output_opened);
    };
    errdefer file.close(io);
    try check_file(io, file, torrent.length_bytes + sidecar_header_bytes, .{ .path = "" });
    if (created) {
        try file.writePositionalAll(io, &header, 0);
    } else {
        var existing: [sidecar_header_bytes]u8 = undefined;
        const count = try file.readPositionalAll(io, &existing, 0);
        if (count == 0) {
            try file.writePositionalAll(io, &header, 0);
        } else if (count != existing.len) {
            return error.FileLengthMismatch;
        } else if (!std.mem.eql(u8, &header, &existing)) return error.InvalidMetadata;
    }
    return file;
}

fn open_file(io: Io, dir: Io.Dir, name: []const u8, options: Options) !Io.File {
    if (options.read_only) return open_existing(io, dir, name, options);
    if (options.resume_existing) {
        return open_existing(io, dir, name, options) catch |err| {
            if (err != error.FileNotFound) return err;
            const file = try create_file(io, dir, name, options.output_opened);
            if (options.created) |created| created.* = true;
            return file;
        };
    }
    const file = try create_file(io, dir, name, options.output_opened);
    if (options.created) |created| created.* = true;
    return file;
}

fn open_existing(io: Io, dir: Io.Dir, name: []const u8, options: Options) !Io.File {
    const stat = try dir.statFile(io, name, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.InvalidFileKind;
    const linked = !options.read_only and stat.nlink != 1;
    if (linked and !options.linked_allowed) return error.HardLinkUnsupported;
    const read_only = options.read_only or linked;
    const flags: Io.Dir.OpenFileOptions = .{
        .mode = if (read_only) .read_only else .read_write,
        .allow_directory = false,
        .follow_symlinks = false,
    };
    if (read_only) {
        const file = try file_lock.open(io, dir, name, flags, .shared);
        if (linked) options.access.?.* = .linked;
        return file;
    }
    return file_lock.open(io, dir, name, flags, .exclusive) catch |err| {
        const access = options.access orelse return err;
        if (err != error.WouldBlock or !file_lock.convertible) return err;
        const file = try file_lock.open(io, dir, name, flags, .shared);
        access.* = .waiting;
        return file;
    };
}

fn create_file(
    io: Io,
    dir: Io.Dir,
    name: []const u8,
    opened: ?*std.atomic.Value(bool),
) !Io.File {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    const file = try file_lock.create(io, dir, name, .{
        .read = true,
        .exclusive = true,
    });
    if (opened) |flag| flag.store(true, .release);
    return file;
}

fn check_file(io: Io, file: Io.File, expected_bytes: u64, options: Options) !void {
    const stat = try file.stat(io);
    if (stat.kind != .file) return error.InvalidFileKind;
    const linked = if (options.access) |access| access.* == .linked else false;
    if (options.linked_number) |number| {
        if (number.* != 0 and number.* != stat.inode) return error.SourceChanged;
        if (linked) number.* = stat.inode;
    }
    if (!options.read_only and stat.nlink != 1 and
        (!linked or stat.size < expected_bytes)) return error.HardLinkUnsupported;
    if (options.read_only and stat.size != expected_bytes) return error.FileLengthMismatch;
    if (stat.size > expected_bytes) return error.FileTooLarge;
}

fn open_entry(
    io: Io,
    root: Io.Dir,
    torrent: torrent_module.Torrent,
    index: usize,
    options: Options,
) !Io.File {
    return open_entry_mode(io, root, torrent, index, options, true);
}

fn open_entry_mode(
    io: Io,
    root: Io.Dir,
    torrent: torrent_module.Torrent,
    index: usize,
    options: Options,
    create_missing: bool,
) !Io.File {
    var bytes: [path_bytes_max]u8 = undefined;
    const path = try file_paths.resolve(torrent, index, options.file_paths, &bytes);
    var current = root;
    var current_owned = false;
    defer if (current_owned) current.close(io);
    var components = std.mem.splitScalar(u8, path, '/');
    var name = components.next() orelse return error.InvalidPath;
    while (components.next()) |next_name| {
        if (!options.read_only and create_missing) {
            current.createDir(io, name, .default_dir) catch |err| {
                if (err != error.PathAlreadyExists) return err;
            };
        }
        const next = try current.openDir(io, name, .{ .follow_symlinks = false });
        if (current_owned) current.close(io);
        current = next;
        current_owned = true;
        name = next_name;
    }
    const opened = if (create_missing)
        try open_file(io, current, name, options)
    else
        try open_existing(io, current, name, options);
    errdefer opened.close(io);
    try check_file(io, opened, torrent.files[index].length_bytes, options);
    return opened;
}

fn read_multi(io: Io, workspace: *Workspace, output: []u8, offset_bytes: u64) !usize {
    if (offset_bytes > workspace.total_bytes) return error.InvalidStorageRange;
    const wanted: usize = @intCast(@min(output.len, workspace.total_bytes - offset_bytes));
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    try validate_selected_range(workspace, offset_bytes, wanted);
    const entries = workspace.active_entries();
    var copied: usize = 0;
    var index = first_entry_at(entries, offset_bytes);
    while (index < entries.len and copied < wanted) : (index += 1) {
        const entry = entries[index];
        const position = offset_bytes + copied;
        const end = entry.offset_bytes + entry.length_bytes;
        if (position >= end) continue;
        const count: usize = @intCast(@min(wanted - copied, end - position));
        const chunk = output[copied..][0..count];
        const received = try read_segment(io, workspace, index, chunk, position);
        std.debug.assert(received <= count);
        copied += received;
        if (received != count) return copied;
    }
    std.debug.assert(copied <= wanted);
    return copied;
}

fn read_segment(io: Io, workspace: *Workspace, index: usize, chunk: []u8, position: u64) !usize {
    const entry = workspace.active_entries()[index];
    if (entry.virtual) {
        @memset(chunk, 0);
        return chunk.len;
    }
    if (entry.selected or retained_file(workspace, entry)) {
        const file = try acquire_file(io, workspace, index);
        return file.readPositionalAll(io, chunk, position - entry.offset_bytes);
    }
    if (workspace.sidecar) |sidecar|
        return sidecar.readPositionalAll(io, chunk, position + sidecar_header_bytes);
    if (workspace.part) |*part| return read_part(io, part, chunk, position);
    return error.FileNotSelected;
}

fn write_multi(
    io: Io,
    workspace: *Workspace,
    parts: []const []const u8,
    offset_bytes: u64,
) !void {
    const total = file_parts.total_len(parts);
    if (offset_bytes > workspace.total_bytes or
        total > workspace.total_bytes - offset_bytes) return error.InvalidStorageRange;
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    try validate_selected_range(workspace, offset_bytes, total);
    const entries = workspace.active_entries();
    var cursor: file_parts.Cursor = .{ .parts = parts };
    var index = first_entry_at(entries, offset_bytes);
    while (index < entries.len and cursor.taken_bytes < total) {
        const entry = entries[index];
        const position = offset_bytes + cursor.taken_bytes;
        const end = entry.offset_bytes + entry.length_bytes;
        if (position >= end) {
            index += 1;
            continue;
        }
        var segment: [file_parts.parts_max][]const u8 = undefined;
        try write_segment(io, workspace, index, cursor.take(&segment, end - position), position);
    }
    if (cursor.taken_bytes != total) return error.InvalidStorageRange;
}

fn write_segment(
    io: Io,
    workspace: *Workspace,
    index: usize,
    parts: []const []const u8,
    position: u64,
) !void {
    const entry = workspace.active_entries()[index];
    if (entry.virtual) return;
    if (entry.selected or retained_file(workspace, entry)) {
        if (workspace.linked_shared) if (try linked_file(io, workspace, index)) |file| {
            const same = try same_bytes(io, file, parts, position - entry.offset_bytes);
            return if (same) {} else refuse(workspace, index);
        };
        const file = try writable_file(io, workspace, index);
        return file_parts.write_all(io, file, parts, position - entry.offset_bytes);
    }
    if (workspace.sidecar) |sidecar|
        return file_parts.write_all(io, sidecar, parts, position + sidecar_header_bytes);
    const part = if (workspace.part) |*value| value else return error.FileNotSelected;
    var written_bytes: u64 = 0;
    for (parts) |chunk| {
        try write_part(io, part, chunk, position + written_bytes);
        written_bytes += chunk.len;
    }
}

pub fn write_unselected(io: Io, workspace: *Workspace, bytes: []const u8, position: u64) !void {
    if (workspace.sidecar) |sidecar|
        return sidecar.writePositionalAll(io, bytes, position + sidecar_header_bytes);
    if (workspace.part) |*part| return write_part(io, part, bytes, position);
    return error.InvalidStorage;
}

fn read_part(io: Io, part: *part_file.PartFile, chunk: []u8, position: u64) !usize {
    const piece_bytes = part.layout.piece_length_bytes;
    var done: usize = 0;
    while (done < chunk.len) {
        const at = position + done;
        const offset: u32 = @intCast(at % piece_bytes);
        const count: usize = @min(chunk.len - done, piece_bytes - offset);
        const piece: u32 = @intCast(at / piece_bytes);
        const received = try part.read(io, piece, offset, chunk[done..][0..count]);
        done += received;
        if (received != count) return done;
    }
    return done;
}

fn write_part(io: Io, part: *part_file.PartFile, chunk: []const u8, position: u64) !void {
    const piece_bytes = part.layout.piece_length_bytes;
    var done: usize = 0;
    while (done < chunk.len) {
        const at = position + done;
        const offset: u32 = @intCast(at % piece_bytes);
        const count: usize = @min(chunk.len - done, piece_bytes - offset);
        try part.write(io, @intCast(at / piece_bytes), offset, chunk[done..][0..count]);
        done += count;
    }
}

pub fn begin_transaction(io: Io, source: *Workspace, target: *Workspace) !void {
    std.debug.assert(source != target);
    target.pool_lock = .init;
    const guard = lock_pool(io, source);
    defer unlock_pool(io, source, guard);
    copy_unlocked_fields(target, source);
    if (!source.large) return;
    if (source.staged_entries.len < source.count) return error.BufferTooSmall;
    if (source.pooled() and source.staged_pool_slots.len < source.pool_limit)
        return error.BufferTooSmall;
    if (source.pooled()) close_pool_locked(io, source);
    @memcpy(source.staged_entries[0..source.count], source.external_entries[0..source.count]);
    copy_unlocked_fields(target, source);
    target.external_entries = source.staged_entries;
    if (!source.pooled()) return;
    target.pool_slots = source.staged_pool_slots;
    source.pool_owner = target;
}

fn close_pool_locked(io: Io, workspace: *Workspace) void {
    const entries = workspace.active_entries();
    for (workspace.pool_slots[0..workspace.pool_count]) |index| {
        entries[index].file.close(io);
        entries[index].handle_open = false;
    }
    workspace.pool_count = 0;
}

fn copy_unlocked_fields(target: *Workspace, source: *const Workspace) void {
    inline for (@typeInfo(Workspace).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "pool_lock")) continue;
        @field(target, name) = @field(source, name);
    }
}

pub fn commit_transaction(io: Io, source: *Workspace, target: *const Workspace) void {
    std.debug.assert(source != target);
    const guard = lock_pool(io, source);
    defer unlock_pool(io, source, guard);
    if (!source.large) {
        copy_unlocked_fields(source, target);
        return;
    }
    const entries = source.external_entries;
    const slots = source.pool_slots;
    @memcpy(entries[0..target.count], target.external_entries[0..target.count]);
    const pooled_count = target.pool_count;
    if (target.pooled()) @memcpy(slots[0..pooled_count], target.pool_slots[0..pooled_count]);
    const staged_entries = source.staged_entries;
    const staged_slots = source.staged_pool_slots;
    copy_unlocked_fields(source, target);
    source.external_entries = entries;
    source.pool_slots = slots;
    source.staged_entries = staged_entries;
    source.staged_pool_slots = staged_slots;
}

pub fn abort_transaction(io: Io, source: *Workspace, target: *Workspace) void {
    const guard = lock_pool(io, source);
    defer unlock_pool(io, source, guard);
    if (target.part) |part| source.part = part;
    const staged = target.active_entries();
    if (target.pooled()) {
        for (target.pool_slots[0..target.pool_count]) |index| staged[index].file.close(io);
        target.pool_count = 0;
        source.pool_owner = null;
        return;
    }
    const original = source.active_entries();
    for (staged, original) |entry, *previous| {
        if (entry.materialized and !previous.materialized) entry.file.close(io);
        if (entry.materialized and previous.materialized) previous.access = entry.access;
    }
}

pub fn materialize_staged(
    io: Io,
    torrent: torrent_module.Torrent,
    source: *Workspace,
    target: *Workspace,
    index: usize,
    created: *bool,
) !void {
    var access: Access = .exclusive;
    const outcome: Materialized = .{ .created = created, .access = &access };
    const file = try materialize(io, torrent, source, index, outcome);
    const entry = &target.active_entries()[index];
    entry.materialized = true;
    entry.access = access;
    if (target.pooled()) {
        file.close(io);
        entry.handle_open = false;
        return;
    }
    entry.file = file;
    entry.handle_open = true;
}

pub fn write_entry(
    io: Io,
    workspace: *Workspace,
    index: usize,
    bytes: []const u8,
    local_offset_bytes: u64,
) !void {
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    const file = try writable_file(io, workspace, index);
    if (try holds_bytes(io, file, bytes, local_offset_bytes)) return;
    try file.writePositionalAll(io, bytes, local_offset_bytes);
}

fn holds_bytes(io: Io, file: Io.File, bytes: []const u8, offset_bytes: u64) !bool {
    return same_bytes(io, file, &.{bytes}, offset_bytes) catch |err| {
        if (err == error.Canceled) return err;
        return false;
    };
}

pub fn first_entry_at(entries: []const Entry, offset_bytes: u64) usize {
    var low: usize = 0;
    var high: usize = entries.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const entry = entries[middle];
        if (entry.offset_bytes + entry.length_bytes <= offset_bytes)
            low = middle + 1
        else
            high = middle;
    }
    std.debug.assert(low == 0 or low == entries.len or
        entries[low - 1].offset_bytes <= entries[low].offset_bytes);
    std.debug.assert(low == entries.len or
        entries[low].offset_bytes + entries[low].length_bytes > offset_bytes);
    return low;
}

fn retained_file(workspace: *const Workspace, entry: Entry) bool {
    return workspace.dynamic_selection and workspace.unselected_store == .omit and
        entry.materialized;
}

pub fn reopen_materialized(io: Io, torrent: torrent_module.Torrent, workspace: *Workspace) !void {
    if (!workspace.dynamic_selection or workspace.unselected_store == .sidecar or
        workspace.root == null or workspace.count != torrent.files.len) return error.InvalidStorage;
    try validate_scaled(torrent, workspace.order);
    for (workspace.active_entries(), 0..) |*entry, index| {
        if (entry.materialized or entry.virtual) continue;
        var access: Access = .exclusive;
        entry.file = open_entry_mode(io, workspace.root.?, torrent, index, .{
            .path = "",
            .resume_existing = true,
            .file_paths = workspace.file_paths,
            .access = &access,
        }, false) catch |err| {
            if (err == error.FileNotFound or foreign_entry(err)) continue;
            return err;
        };
        entry.materialized = true;
        entry.handle_open = true;
        entry.access = access;
        admit_handle(io, workspace, index);
    }
}

fn foreign_entry(err: anyerror) bool {
    return switch (err) {
        error.FileTooLarge,
        error.HardLinkUnsupported,
        error.InvalidFileKind,
        error.IsDir,
        error.NotDir,
        error.SymLinkLoop,
        => true,
        else => false,
    };
}

fn validate_selected_range(workspace: *Workspace, offset_bytes: u64, length: usize) !void {
    if (length == 0 or workspace.unselected_store != .omit) return;
    const end = offset_bytes + length;
    const entries = workspace.active_entries();
    var index = first_entry_at(entries, offset_bytes);
    while (index < entries.len) : (index += 1) {
        const entry = entries[index];
        if (entry.offset_bytes >= end and entry.length_bytes != 0) break;
        if (entry.selected or retained_file(workspace, entry) or entry.length_bytes == 0) continue;
        if (offset_bytes < entry.offset_bytes + entry.length_bytes and end > entry.offset_bytes)
            return error.FileNotSelected;
    }
}

pub fn validate(torrent: torrent_module.Torrent) !void {
    return validate_scaled(torrent, &.{});
}

pub fn validate_scaled(torrent: torrent_module.Torrent, order: []u32) !void {
    if (torrent.files.len == 0 or torrent.files.len > files_capacity_max) return error.TooManyFiles;
    if (!torrent.multi_file and torrent.files.len != 1) return error.InvalidMetadata;
    var total_bytes: u64 = 0;
    for (torrent.files) |file| {
        const sum = @addWithOverflow(total_bytes, file.length_bytes);
        if (sum[1] != 0) return error.Overflow;
        total_bytes = sum[0];
        try validate_attributes(torrent, file);
        if (torrent.multi_file) try validate_file_path(torrent, file);
    }
    if (total_bytes != torrent.length_bytes) return error.InvalidMetadata;
    if (!torrent.multi_file) return;
    if (torrent.files.len <= files_inline_max) {
        var inline_order: [files_inline_max]u32 = undefined;
        return check_conflicts_sorted(torrent, inline_order[0..torrent.files.len]);
    }
    if (order.len < torrent.files.len) return check_conflicts_pairwise(torrent);
    return check_conflicts_sorted(torrent, order[0..torrent.files.len]);
}

fn check_conflicts_pairwise(torrent: torrent_module.Torrent) !void {
    for (torrent.files, 0..) |file, index| {
        for (torrent.files[0..index]) |previous| {
            if (previous.attributes.padding and file.attributes.padding) continue;
            if (conflicting_paths(torrent, previous, file)) return error.ConflictingPaths;
        }
    }
}

fn check_conflicts_sorted(torrent: torrent_module.Torrent, order: []u32) !void {
    for (order, 0..) |*slot, index| slot.* = @intCast(index);
    std.mem.sort(u32, order, torrent, path_less_than);
    for (order, 0..) |index, position| {
        const file = torrent.files[index];
        const following = order[position + 1 ..];
        if (!file.attributes.padding) {
            if (following.len != 0 and
                conflicting_paths(torrent, file, torrent.files[following[0]]))
                return error.ConflictingPaths;
            continue;
        }
        if (following.len != 0 and torrent.files[following[0]].attributes.padding and
            path_order(torrent, file, torrent.files[following[0]]) == .eq) continue;
        for (following) |next| {
            const other = torrent.files[next];
            if (!conflicting_paths(torrent, file, other)) break;
            if (!other.attributes.padding) return error.ConflictingPaths;
        }
    }
}

fn path_less_than(torrent: torrent_module.Torrent, left: u32, right: u32) bool {
    return path_order(torrent, torrent.files[left], torrent.files[right]) == .lt;
}

fn path_order(
    torrent: torrent_module.Torrent,
    first: torrent_module.File,
    second: torrent_module.File,
) std.math.Order {
    const count = @min(first.path_components_count, second.path_components_count);
    for (0..count) |index| {
        const a = torrent.path_components[first.path_components_start + index];
        const b = torrent.path_components[second.path_components_start + index];
        const order = ascii_order_ignore_case(
            torrent.source[a.start..a.end],
            torrent.source[b.start..b.end],
        );
        if (order != .eq) return order;
    }
    return std.math.order(first.path_components_count, second.path_components_count);
}

fn ascii_order_ignore_case(left: []const u8, right: []const u8) std.math.Order {
    for (left[0..@min(left.len, right.len)], right[0..@min(left.len, right.len)]) |a, b| {
        const order = std.math.order(std.ascii.toLower(a), std.ascii.toLower(b));
        if (order != .eq) return order;
    }
    return std.math.order(left.len, right.len);
}

fn validate_file_path(torrent: torrent_module.Torrent, file: torrent_module.File) !void {
    if (file.path_components_count == 0 or file.path_components_count > path_depth_max or
        file.path_components_start > torrent.path_components.len or
        file.path_components_count > torrent.path_components.len - file.path_components_start)
    {
        return error.InvalidPath;
    }
    const first: usize = file.path_components_start;
    const components = torrent.path_components[first .. first + file.path_components_count];
    var total_bytes: usize = 0;
    for (components) |component| {
        if (component.start > component.end or component.end > torrent.source.len) {
            return error.InvalidPath;
        }
        const name = torrent.source[component.start..component.end];
        try validate_component(name);
        total_bytes += name.len + 1;
        if (total_bytes > path_bytes_max) return error.PathTooLong;
    }
}

fn validate_component(name: []const u8) !void {
    return file_paths.validate_component(name);
}

fn validate_attributes(torrent: torrent_module.Torrent, file: torrent_module.File) !void {
    const attributes = file.attributes;
    if (attributes.padding and attributes.symlink) return error.InvalidMetadata;
    if (!torrent.multi_file and (attributes.padding or attributes.symlink))
        return error.InvalidMetadata;
    if (!attributes.symlink) {
        if (file.symlink_path.end != 0) return error.InvalidSymlink;
        return;
    }
    if (file.length_bytes != 0) return error.InvalidSymlink;
    var bytes: [path_bytes_max]u8 = undefined;
    _ = try symlink_text(torrent, file, &bytes);
}

fn symlink_text(
    torrent: torrent_module.Torrent,
    file: torrent_module.File,
    output: []u8,
) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    if (file.path_components_count == 0) return error.InvalidPath;
    for (1..file.path_components_count) |_|
        writer.writeAll("../") catch return error.PathTooLong;
    var target = torrent.symlink_target(file) catch return error.InvalidSymlink;
    var depth: usize = 0;
    while (target.next() catch return error.InvalidSymlink) |component| {
        validate_component(component) catch return error.SymlinkEscapesRoot;
        if (depth == path_depth_max) return error.NestingTooDeep;
        if (depth != 0) writer.writeByte('/') catch return error.PathTooLong;
        writer.writeAll(component) catch return error.PathTooLong;
        depth += 1;
    }
    if (depth == 0) return error.InvalidSymlink;
    return writer.buffered();
}

fn symlink_relative_target(file: torrent_module.File, text: []const u8) []const u8 {
    return text[3 * (file.path_components_count - 1) ..];
}

pub const Parent = struct {
    dir: Io.Dir,
    owned: bool,
    name: []const u8,

    pub fn close(self: Parent, io: Io) void {
        if (self.owned) self.dir.close(io);
    }
};

fn open_parent(io: Io, root: Io.Dir, path: []const u8) !Parent {
    return open_parent_mode(io, root, path, false);
}

pub fn open_parent_mode(io: Io, root: Io.Dir, path: []const u8, create_missing: bool) !Parent {
    var parent: Parent = .{ .dir = root, .owned = false, .name = path };
    errdefer parent.close(io);
    var components = std.mem.splitScalar(u8, path, '/');
    var name = components.next() orelse return error.InvalidPath;
    while (components.next()) |next_name| {
        if (create_missing) parent.dir.createDir(io, name, .default_dir) catch |err| {
            if (err != error.PathAlreadyExists) return err;
        };
        const next = try parent.dir.openDir(io, name, .{ .follow_symlinks = false });
        parent.close(io);
        parent = .{ .dir = next, .owned = true, .name = next_name };
        name = next_name;
    }
    parent.name = name;
    return parent;
}

pub const RenameOptions = struct {
    torrent: torrent_module.Torrent,
    mapping: *file_paths.Mapping,
    index: usize,
    new_path: []const u8,
};

pub const SingleRenameOptions = struct {
    mapping: *file_paths.Mapping,
    path: []const u8,
    new_path: []const u8,
};

pub fn rename_single(io: Io, options: SingleRenameOptions) !void {
    try file_paths.validate_path(options.new_path);
    try validate_output_path(options.path);
    const default_name = std.fs.path.basename(options.path);
    if (default_name.len == 0) return error.InvalidOutputPath;
    const parent_path = std.fs.path.dirname(options.path) orelse ".";
    var old_bytes: [path_bytes_max]u8 = undefined;
    const mapped = (try options.mapping.get(0)) orelse default_name;
    if (mapped.len > old_bytes.len) return error.PathTooLong;
    @memcpy(old_bytes[0..mapped.len], mapped);
    const old_path = old_bytes[0..mapped.len];
    const root = try Io.Dir.cwd().openDir(io, parent_path, .{ .follow_symlinks = false });
    defer root.close(io);
    rename_on_disk(io, root, old_path, options.new_path) catch |err| {
        if (err != error.FileNotFound) return err;
    };
    try options.mapping.set(0, options.new_path);
}

pub fn rename_file(io: Io, workspace: *Workspace, options: RenameOptions) !void {
    const torrent = options.torrent;
    try validate_rename(workspace, options);
    var old_sidecar_bytes: [96]u8 = undefined;
    const old_sidecar = try mapped_sidecar_name(torrent, workspace.file_paths, &old_sidecar_bytes);
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    const entry = &workspace.active_entries()[options.index];
    if (entry.materialized) {
        var old_bytes: [path_bytes_max]u8 = undefined;
        const old_path =
            try file_paths.resolve(torrent, options.index, options.mapping, &old_bytes);
        if (workspace.pooled()) release_handle(io, workspace, options.index);
        try rename_on_disk(io, workspace.root.?, old_path, options.new_path);
    }
    try options.mapping.set(options.index, options.new_path);
    workspace.file_paths = options.mapping;
    if (workspace.sidecar == null) return;
    var new_sidecar_bytes: [96]u8 = undefined;
    const new_sidecar = try mapped_sidecar_name(torrent, options.mapping, &new_sidecar_bytes);
    if (std.mem.eql(u8, old_sidecar, new_sidecar)) return;
    try Io.Dir.rename(workspace.root.?, old_sidecar, workspace.root.?, new_sidecar, io);
}

fn validate_rename(workspace: *Workspace, options: RenameOptions) !void {
    const torrent = options.torrent;
    if (!torrent.multi_file or workspace.root == null or workspace.count != torrent.files.len or
        workspace.single_name_length != 0) return error.RenameUnsupported;
    if (options.index >= workspace.count) return error.InvalidFileIndex;
    if (workspace.file_paths) |current| {
        if (current != options.mapping) return error.InvalidStorage;
    } else if (options.mapping.mapped_count() != 0) return error.InvalidStorage;
    try file_paths.validate_path(options.new_path);
    const file = torrent.files[options.index];
    if (file.attributes.padding or file.attributes.symlink or
        workspace.active_entries()[options.index].virtual) return error.RenameUnsupported;
    const end = std.mem.indexOfScalar(u8, options.new_path, '/') orelse options.new_path.len;
    const first = options.new_path[0..end];
    var reserved_bytes: [96]u8 = undefined;
    const hashed = try std.fmt.bufPrint(&reserved_bytes, ".zigtorrent-{s}.parts", .{
        std.fmt.bytesToHex(torrent.info_hash, .lower),
    });
    const part_name = part_file.name(torrent.info_hash);
    if (std.ascii.eqlIgnoreCase(first, sidecar_name) or std.ascii.eqlIgnoreCase(first, hashed) or
        std.ascii.eqlIgnoreCase(first, &part_name)) return error.ConflictingPaths;
    try options.mapping.validate_candidate(torrent, options.index, options.new_path);
}

fn rename_on_disk(io: Io, root: Io.Dir, old_path: []const u8, new_path: []const u8) !void {
    if (std.mem.eql(u8, old_path, new_path)) return;
    const source = try open_parent(io, root, old_path);
    defer source.close(io);
    const source_stat = try source.dir.statFile(io, source.name, .{ .follow_symlinks = false });
    if (source_stat.kind != .file) return error.InvalidFileKind;
    const target = try open_parent_mode(io, root, new_path, true);
    defer target.close(io);
    if (target.dir.statFile(io, target.name, .{ .follow_symlinks = false })) |_| {
        if (!std.ascii.eqlIgnoreCase(old_path, new_path)) return error.PathAlreadyExists;
    } else |err| if (err != error.FileNotFound) return err;
    try Io.Dir.rename(source.dir, source.name, target.dir, target.name, io);
}

fn virtual_entry(
    io: Io,
    root: Io.Dir,
    torrent: torrent_module.Torrent,
    index: usize,
    options: Options,
) !bool {
    const file = torrent.files[index];
    if (file.attributes.padding) return true;
    if (!file.attributes.symlink) return false;
    return existing_symlink(io, root, torrent, index, options.file_paths);
}

fn existing_symlink(
    io: Io,
    root: Io.Dir,
    torrent: torrent_module.Torrent,
    index: usize,
    mapping: ?*const file_paths.Mapping,
) !bool {
    var path_bytes: [path_bytes_max]u8 = undefined;
    const path = try file_paths.resolve(torrent, index, mapping, &path_bytes);
    var text_bytes: [path_bytes_max]u8 = undefined;
    const text = try symlink_text(torrent, torrent.files[index], &text_bytes);
    const parent = open_parent(io, root, path) catch |err| {
        if (err == error.FileNotFound) return false;
        return err;
    };
    defer parent.close(io);
    const stat = parent.dir.statFile(io, parent.name, .{ .follow_symlinks = false }) catch |err| {
        if (err == error.FileNotFound) return false;
        return err;
    };
    if (stat.kind != .sym_link) return false;
    var link_bytes: [path_bytes_max]u8 = undefined;
    const length = try parent.dir.readLink(io, parent.name, &link_bytes);
    if (!same_link_text(link_bytes[0..length], text)) return error.SymlinkMismatch;
    return true;
}

fn same_link_text(link: []const u8, text: []const u8) bool {
    if (builtin.os.tag != .windows) return std.mem.eql(u8, link, text);
    if (link.len != text.len) return false;
    for (link, text) |link_byte, text_byte| {
        if (link_byte == text_byte) continue;
        if (link_byte != '\\' or text_byte != '/') return false;
    }
    return true;
}

pub fn apply_attributes(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: Storage,
) !AttributeReport {
    switch (storage) {
        .single => try validate(torrent),
        .multi => |workspace| try validate_scaled(torrent, workspace.order),
    }
    var report: AttributeReport = .{};
    for (torrent.files) |file| report.hidden_files += @intFromBool(file.attributes.hidden);
    switch (storage) {
        .single => |file| {
            if (torrent.files[0].attributes.executable) {
                try set_executable(io, file);
                report.executable_files += 1;
            }
        },
        .multi => |workspace| try apply_multi(io, torrent, workspace, &report),
    }
    return report;
}

fn apply_multi(
    io: Io,
    torrent: torrent_module.Torrent,
    workspace: *Workspace,
    report: *AttributeReport,
) !void {
    if (workspace.count != torrent.files.len) return error.InvalidStorage;
    const guard = lock_pool(io, workspace);
    defer unlock_pool(io, workspace, guard);
    for (torrent.files, workspace.active_entries(), 0..) |file, *entry, index| {
        if (file.attributes.executable and entry.materialized) {
            try set_executable(io, try acquire_file(io, workspace, index));
            report.executable_files += 1;
        }
        if (!file.attributes.symlink) continue;
        if (entry.virtual) {
            report.symlinks_existing += 1;
        } else if (entry.materialized) {
            try create_symlink(io, torrent, workspace, index);
            report.symlinks_created += 1;
        }
    }
}

fn set_executable(io: Io, file: Io.File) !void {
    const Permissions = Io.File.Permissions;
    if (comptime !@hasDecl(Permissions, "has_executable_bit") or
        !Permissions.has_executable_bit) return;
    const mode = (try file.stat(io)).permissions.toMode();
    const executable = mode | ((mode & 0o444) >> 2);
    if (executable == mode) return;
    try file.setPermissions(io, Permissions.fromMode(executable));
}

fn create_symlink(
    io: Io,
    torrent: torrent_module.Torrent,
    workspace: *Workspace,
    index: usize,
) !void {
    if (workspace.file_paths) |mapping| if (mapping.mask != 0)
        return error.SymlinkMappingUnsupported;
    const root = workspace.root orelse return error.InvalidStorage;
    const file = torrent.files[index];
    var text_bytes: [path_bytes_max]u8 = undefined;
    const text = try symlink_text(torrent, file, &text_bytes);
    try check_target_inside(io, root, torrent, symlink_relative_target(file, text));
    var path_bytes: [path_bytes_max]u8 = undefined;
    const path = try file_paths.resolve(torrent, index, null, &path_bytes);
    const entry = &workspace.active_entries()[index];
    const stat = try (try acquire_file(io, workspace, index)).stat(io);
    if (stat.kind != .file or stat.size != 0 or stat.nlink != 1)
        return error.SymlinkPlaceholderModified;
    const parent = try open_parent(io, root, path);
    defer parent.close(io);
    release_handle(io, workspace, index);
    entry.materialized = false;
    entry.selected = true;
    entry.virtual = true;
    try parent.dir.deleteFile(io, parent.name);
    try parent.dir.symLink(io, text, parent.name, .{});
}

fn check_target_inside(
    io: Io,
    root: Io.Dir,
    torrent: torrent_module.Torrent,
    relative: []const u8,
) !void {
    var current = root;
    var owned = false;
    defer if (owned) current.close(io);
    var components = std.mem.splitScalar(u8, relative, '/');
    var name = components.next() orelse return error.InvalidSymlink;
    while (true) {
        if (std.mem.eql(u8, name, "..") or std.mem.eql(u8, name, "."))
            return error.SymlinkEscapesRoot;
        const stat = current.statFile(io, name, .{ .follow_symlinks = false }) catch |err| {
            if (err == error.FileNotFound) return;
            return err;
        };
        const next_name = components.next() orelse {
            if (stat.kind == .sym_link and !torrent_symlink(torrent, relative))
                return error.SymlinkTargetUnsafe;
            return;
        };
        if (stat.kind != .directory) return error.SymlinkTargetUnsafe;
        const next = try current.openDir(io, name, .{ .follow_symlinks = false });
        if (owned) current.close(io);
        current = next;
        owned = true;
        name = next_name;
    }
}

fn torrent_symlink(torrent: torrent_module.Torrent, relative: []const u8) bool {
    var bytes: [path_bytes_max]u8 = undefined;
    for (torrent.files, 0..) |file, index| {
        if (!file.attributes.symlink) continue;
        const path = file_paths.resolve(torrent, index, null, &bytes) catch continue;
        if (std.mem.eql(u8, path, relative)) return true;
    }
    return false;
}

fn conflicting_paths(
    torrent: torrent_module.Torrent,
    first: torrent_module.File,
    second: torrent_module.File,
) bool {
    const count = @min(first.path_components_count, second.path_components_count);
    for (0..count) |index| {
        const a = torrent.path_components[first.path_components_start + index];
        const b = torrent.path_components[second.path_components_start + index];
        if (!std.ascii.eqlIgnoreCase(
            torrent.source[a.start..a.end],
            torrent.source[b.start..b.end],
        )) return false;
    }
    return true;
}

const test_source = "dirleftemptyright";
const test_paths = [_]@import("../bencode.zig").Span{
    .{ .start = 0, .end = 3 },
    .{ .start = 3, .end = 7 },
    .{ .start = 7, .end = 12 },
    .{ .start = 0, .end = 3 },
    .{ .start = 12, .end = 17 },
};
const test_files = [_]torrent_module.File{
    .{ .length_bytes = 2, .path_components_start = 0, .path_components_count = 2 },
    .{ .length_bytes = 0, .path_components_start = 2, .path_components_count = 1 },
    .{ .length_bytes = 3, .path_components_start = 3, .path_components_count = 2 },
};

fn test_torrent() torrent_module.Torrent {
    return .{
        .source = test_source,
        .files = &test_files,
        .path_components = &test_paths,
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{},
        .length_bytes = 5,
        .piece_length_bytes = 4,
        .info_hash = @splat(0),
        .multi_file = true,
    };
}

fn temporary_path(dir: Io.Dir, name: []const u8, output: []u8) ![]const u8 {
    var parent: [path_bytes_max]u8 = undefined;
    const length = try dir.realPath(testing_io, &parent);
    return std.fmt.bufPrint(output, "{s}/{s}", .{ parent[0..length], name });
}

const RootCancellation = struct {
    base_io: Io,

    fn create(
        userdata: ?*anyopaque,
        dir: Io.Dir,
        name: []const u8,
        permissions: Io.Dir.Permissions,
    ) Io.Dir.CreateDirError!void {
        const self: *RootCancellation = @ptrCast(@alignCast(userdata orelse
            return error.Unexpected));
        return dir.createDir(self.base_io, name, permissions);
    }

    fn open_dir(
        _: ?*anyopaque,
        _: Io.Dir,
        _: []const u8,
        _: Io.Dir.OpenOptions,
    ) Io.Dir.OpenError!Io.Dir {
        return error.Canceled;
    }
};

test "storage files: cancellation after root creation preserves resumable ownership" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "interrupted", &path);
    var workspace: Workspace = .{};
    var opened: std.atomic.Value(bool) = .init(false);
    var context = RootCancellation{ .base_io = io };
    var vtable = io.vtable.*;
    vtable.dirCreateDir = RootCancellation.create;
    vtable.dirOpenDir = RootCancellation.open_dir;
    const canceled_io = Io{ .userdata = &context, .vtable = &vtable };
    try std.testing.expectError(error.Canceled, open(canceled_io, test_torrent(), .{
        .path = output,
        .output_opened = &opened,
    }, &workspace));
    try std.testing.expect(opened.load(.acquire));
    try std.testing.expectEqual(@as(usize, 0), workspace.count);
    try std.testing.expect(workspace.root == null);
    const resumed = try open(io, test_torrent(), .{
        .path = output,
        .resume_existing = true,
    }, &workspace);
    defer resumed.close(io);
    try resumed.write(io, "abcde", 0);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try resumed.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
}

test "storage files: crossing ranges preserve empty files and exact nested paths" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    var opened: std.atomic.Value(bool) = .init(false);
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .output_opened = &opened,
    }, &workspace);
    try std.testing.expect(opened.load(.acquire));
    try std.testing.expectEqual(@as(usize, 3), workspace.count);
    try storage.write(io, "abcde", 0);
    try storage.sync(io);
    var bytes: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), try storage.read(io, bytes[0..4], 1));
    try std.testing.expectEqualStrings("bcde", bytes[0..4]);
    try std.testing.expectEqual(@as(usize, 0), try storage.read(io, &bytes, 5));
    try std.testing.expectError(error.InvalidStorageRange, storage.write(io, "x", 5));
    try std.testing.expectError(error.InvalidStorageRange, storage.read(io, &bytes, 6));
    try storage.validate_lengths(io);
    storage.close(io);
    try std.testing.expectEqual(@as(usize, 0), workspace.count);
    const readonly = try open(io, test_torrent(), .{
        .path = output,
        .read_only = true,
    }, &workspace);
    defer readonly.close(io);
    try std.testing.expectEqual(@as(usize, 5), try readonly.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", bytes[0..5]);
    const empty = try temporary.dir.openFile(io, "output/empty", .{});
    defer empty.close(io);
    try std.testing.expectEqual(@as(u64, 0), (try empty.stat(io)).size);
}

test "storage files: resume creates missing files and stops a read at truncation" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "output/dir");
    const initial = try temporary.dir.createFile(io, "output/dir/left", .{});
    try initial.writePositionalAll(io, "a", 0);
    initial.close(io);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .resume_existing = true,
    }, &workspace);
    defer storage.close(io);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 1), try storage.read(io, &bytes, 0));
    try std.testing.expectEqual(@as(usize, 0), try storage.read(io, &bytes, 2));
    try storage.write(io, "bcde", 1);
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    try workspace.entries[0].file.setLength(io, 3);
    try std.testing.expectError(error.FileTooLarge, storage.validate_lengths(io));
}

test "storage files: resume of a missing multi-file root creates it like a fresh download" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    var opened: std.atomic.Value(bool) = .init(false);
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .resume_existing = true,
        .output_opened = &opened,
    }, &workspace);
    defer storage.close(io);
    try std.testing.expect(opened.load(.acquire));
    try storage.write(io, "abcde", 0);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
}

test "storage files: metadata conflicts and capacity fail before filesystem creation" {
    try std.testing.expectError(error.InvalidPath, validate_component(".."));
    try std.testing.expectError(error.InvalidPath, validate_component("a/b"));
    try std.testing.expectError(error.InvalidPath, validate_component("a\\b"));
    try std.testing.expectError(error.InvalidPath, validate_component("x:stream"));
    try std.testing.expectError(error.InvalidPath, validate_component("trailing."));
    var torrent = test_torrent();
    const many = try std.testing.allocator.alloc(torrent_module.File, files_capacity_max + 1);
    defer std.testing.allocator.free(many);
    @memset(many, test_files[0]);
    torrent.files = many;
    try std.testing.expectError(error.TooManyFiles, validate(torrent));
    const conflict = [_]torrent_module.File{ test_files[0], test_files[0] };
    torrent.files = &conflict;
    torrent.length_bytes = 4;
    try std.testing.expectError(error.ConflictingPaths, validate(torrent));
    const prefix = [_]torrent_module.File{
        .{ .length_bytes = 1, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 1, .path_components_start = 0, .path_components_count = 2 },
    };
    torrent.files = &prefix;
    torrent.length_bytes = 2;
    try std.testing.expectError(error.ConflictingPaths, validate(torrent));
    var components = test_paths;
    components[2] = .{ .start = 0, .end = std.math.maxInt(u32) };
    torrent = test_torrent();
    torrent.path_components = &components;
    try std.testing.expectError(error.InvalidPath, validate(torrent));
}

test "storage files: directory and final symlinks cannot escape the output root" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "outside");
    try temporary.dir.createDir(io, "output", .default_dir);
    try temporary.dir.symLink(io, "../outside", "output/dir", .{ .is_directory = true });
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    const options = Options{ .path = output, .resume_existing = true };
    if (open(io, test_torrent(), options, &workspace)) |value| {
        value.close(io);
        return error.TestUnexpectedResult;
    } else |_| {}
    try std.testing.expectEqual(@as(usize, 0), workspace.count);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "outside/left", .{}),
    );
    try @import("../io/testing.zig").delete_directory_link(io, temporary.dir, "output/dir");
    try temporary.dir.createDir(io, "output/dir", .default_dir);
    const sentinel = try temporary.dir.createFile(io, "outside/sentinel", .{ .read = true });
    defer sentinel.close(io);
    try sentinel.writePositionalAll(io, "safe", 0);
    try temporary.dir.symLink(io, "../../outside/sentinel", "output/dir/left", .{});
    if (open(io, test_torrent(), options, &workspace)) |value| {
        value.close(io);
        return error.TestUnexpectedResult;
    } else |_| {}
    var bytes: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), try sentinel.readPositionalAll(io, &bytes, 0));
    try std.testing.expectEqualStrings("safe", &bytes);
}

test "storage files: ASCII case aliases depth and invalid spans fail deterministically" {
    const paths = [_]@import("../bencode.zig").Span{
        .{ .start = 0, .end = 1 },
        .{ .start = 1, .end = 2 },
    };
    var files = [_]torrent_module.File{
        .{ .length_bytes = 1, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 1, .path_components_start = 1, .path_components_count = 1 },
    };
    var torrent = test_torrent();
    torrent.source = "xX";
    torrent.path_components = &paths;
    torrent.files = &files;
    torrent.length_bytes = 2;
    try std.testing.expectError(error.ConflictingPaths, validate(torrent));
    files[0].path_components_count = path_depth_max + 1;
    try std.testing.expectError(error.InvalidPath, validate(torrent));
    files[0].path_components_count = 1;
    files[0].path_components_start = std.math.maxInt(u32);
    try std.testing.expectError(error.InvalidPath, validate(torrent));
    try std.testing.expectError(error.InvalidPath, validate_component("\xff"));
    var oversized: [component_bytes_max + 1]u8 = @splat('a');
    try std.testing.expectError(error.InvalidPath, validate_component(&oversized));
}

test "storage files: failed admission leaves output unopened" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    var opened: std.atomic.Value(bool) = .init(false);
    const duplicate = [_]torrent_module.File{ test_files[0], test_files[0] };
    var torrent = test_torrent();
    torrent.files = &duplicate;
    torrent.length_bytes = 4;
    try std.testing.expectError(error.ConflictingPaths, open(io, torrent, .{
        .path = output,
        .output_opened = &opened,
    }, &workspace));
    try std.testing.expect(!opened.load(.acquire));
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output", .{}));
    try temporary.dir.createDir(io, "output", .default_dir);
    try std.testing.expectError(error.PathAlreadyExists, open(io, test_torrent(), .{
        .path = output,
        .output_opened = &opened,
    }, &workspace));
    try std.testing.expect(!opened.load(.acquire));
}

test "storage files: a single torrent name does not constrain the selected output path" {
    var torrent = test_torrent();
    const files = [_]torrent_module.File{.{
        .length_bytes = 5,
        .path_components_start = std.math.maxInt(u32),
        .path_components_count = std.math.maxInt(u32),
    }};
    torrent.multi_file = false;
    torrent.source = "advisory?name";
    torrent.files = &files;
    try validate(torrent);
}

test "storage files: fuzz bounded metadata spans capacities and overflowing sizes" {
    try std.testing.fuzz({}, fuzz_layout, .{});
}

fn fuzz_layout(_: void, smith: *std.testing.Smith) !void {
    var files: [files_max + 1]torrent_module.File = undefined;
    var paths: [files_max + 1]@import("../bencode.zig").Span = undefined;
    var names: [2 * (files_max + 1)]u8 = undefined;
    const count = smith.index(files.len + 1);
    var total_bytes: u64 = 0;
    for (0..count) |index| {
        names[index * 2] = 'a' + @as(u8, @intCast(index / 26));
        names[index * 2 + 1] = 'a' + @as(u8, @intCast(index % 26));
        paths[index] = .{ .start = @intCast(index * 2), .end = @intCast(index * 2 + 2) };
        const length: u64 = if (smith.value(bool)) smith.index(1025) else smith.value(u64);
        files[index] = .{
            .length_bytes = length,
            .path_components_start = @intCast(index),
            .path_components_count = 1,
        };
        total_bytes +|= length;
        if (smith.value(bool)) {
            files[index].path_components_start = smith.value(u32);
            files[index].path_components_count = smith.value(u32);
            paths[index].start = smith.value(u32);
            paths[index].end = smith.value(u32);
        }
    }
    var torrent = test_torrent();
    torrent.files = files[0..count];
    torrent.path_components = paths[0..count];
    torrent.source = names[0 .. count * 2];
    torrent.length_bytes = total_bytes;
    torrent.multi_file = smith.value(bool);
    validate(torrent) catch return;
    try std.testing.expect(count != 0 and count <= files_capacity_max);
    if (!torrent.multi_file) try std.testing.expectEqual(@as(usize, 1), count);
    var checked_bytes: u64 = 0;
    for (torrent.files) |file| checked_bytes += file.length_bytes;
    try std.testing.expectEqual(torrent.length_bytes, checked_bytes);
}

test "storage files: selected crossing pieces retain excluded bytes only in the sidecar" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .selected_files = 1,
    }, &workspace);
    try storage.write(io, "abcde", 0);
    try storage.sync(io);
    try storage.validate_lengths(io);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    try std.testing.expectEqual(@as(u64, 37), (try workspace.sidecar.?.stat(io)).size);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "output/empty", .{}),
    );
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "output/dir/right", .{}),
    );
    storage.close(io);
    const resumed = try open(io, test_torrent(), .{
        .path = output,
        .selected_files = 1,
        .resume_existing = true,
    }, &workspace);
    defer resumed.close(io);
    try std.testing.expectEqual(@as(usize, 5), try resumed.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    const left = try temporary.dir.openFile(io, "output/dir/left", .{});
    defer left.close(io);
    try std.testing.expectEqual(@as(u64, 2), (try left.stat(io)).size);
}

test "storage files: selected resume leaves an existing excluded file unchanged" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "output/dir");
    const left = try temporary.dir.createFile(io, "output/dir/left", .{ .read = true });
    defer left.close(io);
    try left.writePositionalAll(io, "KEEP", 0);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .selected_files = 4,
        .resume_existing = true,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    try storage.sync(io);
    try storage.validate_lengths(io);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    try std.testing.expectEqual(@as(usize, 4), try left.readPositionalAll(io, bytes[0..4], 0));
    try std.testing.expectEqualStrings("KEEP", bytes[0..4]);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "output/empty", .{}),
    );
}

test "storage files: empty selected files and no selection create no excluded paths" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .selected_files = 2,
    }, &workspace);
    try storage.sync(io);
    try std.testing.expectEqual(@as(u64, 32), (try workspace.sidecar.?.stat(io)).size);
    const empty = try temporary.dir.openFile(io, "output/empty", .{});
    defer empty.close(io);
    try std.testing.expectEqual(@as(u64, 0), (try empty.stat(io)).size);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output/dir", .{}));
    storage.close(io);
    const none = try open(io, test_torrent(), .{
        .path = output,
        .selected_files = 0,
        .resume_existing = true,
    }, &workspace);
    defer none.close(io);
    try none.write(io, "abcde", 0);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try none.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output/dir", .{}));
}

test "storage files: complete selection uses the existing layout without a sidecar" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .selected_files = 7,
    }, &workspace);
    defer storage.close(io);
    try std.testing.expect(workspace.sidecar == null);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "output/.zigtorrent.parts", .{}),
    );
    try storage.write(io, "abcde", 0);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
}

test "storage files: selection admission rejects invalid masks and reserved paths first" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    try std.testing.expectError(error.InvalidFileIndex, open(io, test_torrent(), .{
        .path = output,
        .selected_files = 8,
    }, &workspace));
    var torrent = test_torrent();
    torrent.files = &.{ test_files[0], test_files[2] };
    torrent.source = ".zigtorrent.partsother";
    const paths = [_]@import("../bencode.zig").Span{
        .{ .start = 0, .end = 17 }, .{ .start = 17, .end = 22 },
    };
    var files = [_]torrent_module.File{ test_files[0], test_files[2] };
    files[0].path_components_start = 0;
    files[0].path_components_count = 1;
    files[1].path_components_start = 1;
    files[1].path_components_count = 1;
    torrent.files = &files;
    torrent.path_components = &paths;
    try std.testing.expectError(error.ConflictingPaths, open(io, torrent, .{
        .path = output,
        .selected_files = 1,
    }, &workspace));
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output", .{}));
    torrent = test_torrent();
    torrent.multi_file = false;
    const single = [_]torrent_module.File{.{
        .length_bytes = 5,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    torrent.files = &single;
    try std.testing.expectError(error.InvalidFileIndex, open(io, torrent, .{
        .path = output,
        .selected_files = 0,
    }, &workspace));
}

test "storage files: sidecar identity truncation and length reject resume before child creation" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "output", .default_dir);
    const sidecar = try temporary.dir.createFile(io, "output/.zigtorrent.parts", .{ .read = true });
    var header = sidecar_header(test_torrent());
    try sidecar.writePositionalAll(io, header[0..31], 0);
    sidecar.close(io);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    const options: Options = .{
        .path = output,
        .selected_files = 1,
        .resume_existing = true,
    };
    try std.testing.expectError(
        error.FileLengthMismatch,
        open(io, test_torrent(), options, &workspace),
    );
    const changed = try temporary.dir.openFile(io, "output/.zigtorrent.parts", .{
        .mode = .read_write,
    });
    header[4] = 1;
    try changed.writePositionalAll(io, &header, 0);
    changed.close(io);
    try std.testing.expectError(
        error.InvalidMetadata,
        open(io, test_torrent(), options, &workspace),
    );
    const oversized = try temporary.dir.openFile(io, "output/.zigtorrent.parts", .{
        .mode = .read_write,
    });
    try oversized.setLength(io, 38);
    oversized.close(io);
    try std.testing.expectError(error.FileTooLarge, open(io, test_torrent(), options, &workspace));
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output/dir", .{}));
    try std.testing.expectEqual(@as(usize, 0), workspace.count);
    try std.testing.expect(workspace.sidecar == null and workspace.root == null);
}

test "storage files: creation marks the output opened and an empty sidecar resumes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "output", .default_dir);
    const sidecar = try temporary.dir.createFile(io, "output/.zigtorrent.parts", .{ .read = true });
    sidecar.close(io);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    var opened: std.atomic.Value(bool) = .init(false);
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .selected_files = 1,
        .resume_existing = true,
        .output_opened = &opened,
    }, &workspace);
    storage.close(io);
    try std.testing.expect(opened.load(.acquire));
    const restored = try temporary.dir.openFile(io, "output/.zigtorrent.parts", .{});
    defer restored.close(io);
    var header: [sidecar_header_bytes]u8 = undefined;
    try std.testing.expectEqual(header.len, try restored.readPositionalAll(io, &header, 0));
    try std.testing.expectEqualSlices(u8, &sidecar_header(test_torrent()), &header);
}

test "storage files: a sidecar symlink cannot escape the output root" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const outside = try temporary.dir.createFile(io, "outside", .{ .read = true });
    defer outside.close(io);
    try outside.writePositionalAll(io, "KEEP", 0);
    try temporary.dir.createDir(io, "output", .default_dir);
    try temporary.dir.symLink(io, "../outside", "output/.zigtorrent.parts", .{});
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    try std.testing.expectError(error.InvalidFileKind, open(io, test_torrent(), .{
        .path = output,
        .selected_files = 1,
        .resume_existing = true,
    }, &workspace));
    var bytes: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), try outside.readPositionalAll(io, &bytes, 0));
    try std.testing.expectEqualStrings("KEEP", &bytes);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output/dir", .{}));
}

const SelectedSync = struct {
    base_io: Io,
    sidecar_handle: Io.File.Handle,
    failure: ?Io.File.SyncError,
    calls: u32 = 0,
    sidecar_calls: u32 = 0,

    fn sync(userdata: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        const self: *SelectedSync = @ptrCast(@alignCast(userdata orelse
            return error.Unexpected));
        self.calls += 1;
        if (file.handle == self.sidecar_handle) {
            self.sidecar_calls += 1;
            if (self.failure) |failure| return failure;
        }
        return file.sync(self.base_io);
    }
};

test "storage files: selected flush syncs the shared sidecar once and propagates failures" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var vtable = io.vtable.*;
    vtable.fileSync = SelectedSync.sync;
    for ([_]?Io.File.SyncError{ error.NoSpaceLeft, error.Canceled, null }) |failure| {
        var context: SelectedSync = .{
            .base_io = io,
            .sidecar_handle = workspace.sidecar.?.handle,
            .failure = failure,
        };
        const checked_io: Io = .{ .userdata = &context, .vtable = &vtable };
        if (failure) |expected| {
            try std.testing.expectError(expected, storage.sync(checked_io));
        } else {
            try storage.sync(checked_io);
        }
        try std.testing.expectEqual(@as(u32, 2), context.calls);
        try std.testing.expectEqual(@as(u32, 1), context.sidecar_calls);
    }
}

test "storage files: dynamic sidecar overflow rejects before creating a path" {
    var torrent = test_torrent();
    var entry = test_files[0];
    entry.length_bytes = std.math.maxInt(u64);
    torrent.files = (&entry)[0..1];
    torrent.length_bytes = entry.length_bytes;
    torrent.multi_file = false;
    var workspace: Workspace = .{};
    try std.testing.expectError(error.Overflow, open(testing_io, torrent, .{
        .path = "must-not-be-created",
        .dynamic_selection = true,
    }, &workspace));
    try std.testing.expect(workspace.root == null and workspace.sidecar == null);
}

test "file mapping storage: mapped paths keep byte layout and shared readonly data" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    try mapping.prepare(&.{.{ .file_index = 0, .path = "renamed/left" }});
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .file_paths = &mapping,
    }, &workspace);
    try storage.write(io, "abcde", 0);
    try storage.sync(io);
    storage.close(io);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "output/dir/left", .{}),
    );
    const opened = try temporary.dir.openFile(io, "output/renamed/left", .{});
    defer opened.close(io);
    var first: [2]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), try opened.readPositionalAll(io, &first, 0));
    try std.testing.expectEqualStrings("ab", &first);
    const readonly = try open(io, test_torrent(), .{
        .path = output,
        .file_paths = &mapping,
        .read_only = true,
    }, &workspace);
    defer readonly.close(io);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try readonly.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
}

test "file mapping storage: mixed collisions and sidecar aliases reject before creating root" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    var workspace: Workspace = .{};
    for ([_][]const u8{ "dir/right", "dir", "dir/right/child", ".ZIGTORRENT.PARTS/x" }) |name| {
        try mapping.prepare(&.{.{ .file_index = 0, .path = name }});
        try std.testing.expectError(error.ConflictingPaths, open(io, test_torrent(), .{
            .path = output,
            .file_paths = &mapping,
            .dynamic_selection = true,
        }, &workspace));
        try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output", .{}));
    }
}

test "file mapping storage: ignored materialization uses immutable mapping after raw path reuse" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    var name_bytes = "renamed/left".*;
    try mapping.prepare(&.{.{ .file_index = 0, .path = &name_bytes }});
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .file_paths = &mapping,
        .dynamic_selection = true,
        .selected_files = 0,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    @memset(name_bytes[0..name_bytes.len], 'x');
    var created = false;
    const file = try materialize(io, test_torrent(), &workspace, 0, .{ .created = &created });
    file.close(io);
    try std.testing.expect(created);
    const correct = try temporary.dir.openFile(io, "output/renamed/left", .{});
    correct.close(io);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "output/wrong/place", .{}),
    );
}

fn mapped_single_torrent() torrent_module.Torrent {
    var torrent = test_torrent();
    torrent.multi_file = false;
    torrent.files = test_files[2..3];
    torrent.length_bytes = 3;
    return torrent;
}

test "file mapping storage: single file uses mapped relative path without changing bytes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "original.bin", &path);
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    try mapping.prepare(&.{.{ .file_index = 0, .path = "nested/new.bin" }});
    var workspace: Workspace = .{};
    const storage = try open(io, mapped_single_torrent(), .{
        .path = output,
        .file_paths = &mapping,
    }, &workspace);
    try storage.write(io, "abc", 0);
    storage.close(io);
    const readonly = try open(io, mapped_single_torrent(), .{
        .path = output,
        .file_paths = &mapping,
        .read_only = true,
    }, &workspace);
    defer readonly.close(io);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try readonly.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abc", &bytes);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "original.bin", .{}),
    );
}

test "file mapping storage: ignored single file materializes the original mapped name" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "original.bin", &path);
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    var name_bytes = "nested/new.bin".*;
    try mapping.prepare(&.{.{ .file_index = 0, .path = &name_bytes }});
    var workspace: Workspace = .{};
    const storage = try open(io, mapped_single_torrent(), .{
        .path = output,
        .file_paths = &mapping,
        .dynamic_selection = true,
        .selected_files = 0,
    }, &workspace);
    defer storage.close(io);
    @memset(name_bytes[0..name_bytes.len], 'x');
    var created = false;
    const file = try materialize(io, mapped_single_torrent(), &workspace, 0, .{ .created = &created });
    file.close(io);
    try std.testing.expect(created);
    const correct = try temporary.dir.openFile(io, "nested/new.bin", .{});
    correct.close(io);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(io, "wrong.bin", .{}));
}

test "file mapping storage: symlink directory cannot redirect a mapped file" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "output", .default_dir);
    try temporary.dir.createDir(io, "outside", .default_dir);
    try temporary.dir.symLink(io, "../outside", "output/redirect", .{ .is_directory = true });
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    try mapping.prepare(&.{.{ .file_index = 0, .path = "redirect/new.bin" }});
    var workspace: Workspace = .{};
    if (open(io, test_torrent(), .{
        .path = output,
        .file_paths = &mapping,
        .resume_existing = true,
    }, &workspace)) |storage| {
        storage.close(io);
        return error.TestUnexpectedResult;
    } else |_| {}
    try std.testing.expectEqual(@as(usize, 0), workspace.count);
    try std.testing.expect(workspace.root == null);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "outside/new.bin", .{}),
    );
}

test "file mapping storage: reopen materialized files retains the original mapping" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    var name_bytes = "mapped/left".*;
    try mapping.prepare(&.{.{ .file_index = 0, .path = &name_bytes }});
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .file_paths = &mapping,
        .dynamic_selection = true,
        .selected_files = 0,
        .unselected_storage = .omit,
    }, &workspace);
    defer storage.close(io);
    try temporary.dir.createDir(io, "output/mapped", .default_dir);
    try temporary.dir.writeFile(io, .{ .sub_path = "output/mapped/left", .data = "ab" });
    @memset(name_bytes[0..name_bytes.len], 'x');
    try reopen_materialized(io, test_torrent(), &workspace);
    try std.testing.expect(workspace.entries[0].materialized);
    try std.testing.expect(!workspace.entries[2].materialized);
    var bytes: [2]u8 = undefined;
    try std.testing.expectEqual(
        @as(usize, 2),
        try workspace.entries[0].file.readPositionalAll(io, &bytes, 0),
    );
    try std.testing.expectEqualStrings("ab", &bytes);
}

test "file mapping storage: single dynamic sidecar alias rejects before creation" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "original.bin", &path);
    const reserved = ".zigtorrent-" ++
        "44058084cee1337fd3f8b7a755d187b56d53cc73c1c5d0fd2df3da34dce49593.parts";
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    try mapping.prepare(&.{.{ .file_index = 0, .path = reserved }});
    var workspace: Workspace = .{};
    try std.testing.expectError(error.ConflictingPaths, open(io, mapped_single_torrent(), .{
        .path = output,
        .file_paths = &mapping,
        .dynamic_selection = true,
    }, &workspace));
    try std.testing.expect(workspace.root == null and workspace.sidecar == null);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(io, reserved, .{}));
}

test "file mapping storage: shared parent keeps distinct sidecars across mapping changes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "shared", .default_dir);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "shared", &path);
    var first_map: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &first_map);
    var second_map: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &second_map);
    try first_map.prepare(&.{.{ .file_index = 0, .path = "one/left" }});
    try second_map.prepare(&.{.{ .file_index = 0, .path = "two/left" }});
    var second_torrent = test_torrent();
    second_torrent.info_hash[0] = 1;
    var first_workspace: Workspace = .{};
    var second_workspace: Workspace = .{};
    {
        const first = try open(io, test_torrent(), .{
            .path = output,
            .file_paths = &first_map,
            .resume_existing = true,
            .dynamic_selection = true,
            .selected_files = 0,
        }, &first_workspace);
        defer first.close(io);
        const second = try open(io, second_torrent, .{
            .path = output,
            .file_paths = &second_map,
            .resume_existing = true,
            .dynamic_selection = true,
            .selected_files = 0,
        }, &second_workspace);
        defer second.close(io);
        try first.write(io, "abcde", 0);
        try second.write(io, "vwxyz", 0);
        try first.sync(io);
        try second.sync(io);
        var bytes: [5]u8 = undefined;
        _ = try first.read(io, &bytes, 0);
        try std.testing.expectEqualStrings("abcde", &bytes);
        _ = try second.read(io, &bytes, 0);
        try std.testing.expectEqualStrings("vwxyz", &bytes);
    }
    try first_map.prepare(&.{.{ .file_index = 0, .path = "renamed/left" }});
    const resumed = try open(io, test_torrent(), .{
        .path = output,
        .file_paths = &first_map,
        .resume_existing = true,
        .dynamic_selection = true,
        .selected_files = 0,
    }, &first_workspace);
    defer resumed.close(io);
    var bytes: [5]u8 = undefined;
    _ = try resumed.read(io, &bytes, 0);
    try std.testing.expectEqualStrings("abcde", &bytes);
}

test "file mapping storage: mapped torrent sidecar name rejects before creating a root" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var output_bytes: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &output_bytes);
    var reserved_bytes: [96]u8 = undefined;
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    try mapping.prepare(&.{.{ .file_index = 0, .path = "trigger-mapped-mode" }});
    const reserved = try mapped_sidecar_name(test_torrent(), &mapping, &reserved_bytes);
    try mapping.prepare(&.{.{ .file_index = 0, .path = reserved }});
    var workspace: Workspace = .{};
    try std.testing.expectError(error.ConflictingPaths, open(io, test_torrent(), .{
        .path = output,
        .file_paths = &mapping,
        .dynamic_selection = true,
    }, &workspace));
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output", .{}));
}

const AttributeFixture = struct {
    nodes: [96]@import("../bencode.zig").Node = undefined,
    files: [6]torrent_module.File = undefined,
    paths: [12]@import("../bencode.zig").Span = undefined,

    fn parse(self: *AttributeFixture, source: []const u8) !torrent_module.Torrent {
        return torrent_module.parse(source, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

const attribute_source = "d4:infod5:filesl" ++
    "d4:attr2:xh6:lengthi3e4:pathl3:bin1:aee" ++
    "d4:attr1:p6:lengthi1e4:pathl4:.pad1:1ee" ++
    "d4:attr1:l4:pathl3:doc4:linke12:symlink pathl3:bin1:aee" ++
    "d6:lengthi4e4:pathl1:bee" ++
    "e4:name4:root12:piece lengthi4e6:pieces40:" ++
    "0123456789012345678901234567890123456789ee";

test "storage files: completion applies executable bits and safe relative symlinks" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var fixture: AttributeFixture = .{};
    const torrent = try fixture.parse(attribute_source);
    var workspace: Workspace = .{};
    const storage = try open(io, torrent, .{ .path = output }, &workspace);
    try storage.write(io, "abc\x00defg", 0);
    const report = try apply_attributes(io, torrent, storage);
    try std.testing.expectEqual(@as(u32, 1), report.executable_files);
    try std.testing.expectEqual(@as(u32, 1), report.symlinks_created);
    try std.testing.expectEqual(@as(u32, 1), report.hidden_files);
    storage.close(io);
    var link: [64]u8 = undefined;
    const length = try temporary.dir.readLink(io, "output/doc/link", &link);
    std.mem.replaceScalar(u8, link[0..length], '\\', '/');
    try std.testing.expectEqualStrings("../bin/a", link[0..length]);
    const executable = try temporary.dir.statFile(io, "output/bin/a", .{});
    if (comptime @hasDecl(Io.File.Permissions, "has_executable_bit") and
        Io.File.Permissions.has_executable_bit)
        try std.testing.expect(executable.permissions.toMode() & 0o100 != 0);
    const readonly = try open(io, torrent, .{ .path = output, .read_only = true }, &workspace);
    defer readonly.close(io);
    try std.testing.expect(workspace.entries[2].virtual);
    var bytes: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 8), try readonly.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abc\x00defg", &bytes);
    const again = try apply_attributes(io, torrent, readonly);
    try std.testing.expectEqual(@as(u32, 1), again.symlinks_existing);
}

test "storage files: symlink targets through foreign links and changed links are rejected" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "outside");
    try temporary.dir.createDirPath(io, "output");
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var fixture: AttributeFixture = .{};
    const torrent = try fixture.parse(attribute_source);
    var workspace: Workspace = .{};
    const storage = try open(io, torrent, .{
        .path = output,
        .resume_existing = true,
    }, &workspace);
    storage.close(io);
    try temporary.dir.deleteFile(io, "output/bin/a");
    try temporary.dir.deleteDir(io, "output/bin");
    try temporary.dir.symLink(io, "../outside", "output/bin", .{ .is_directory = true });
    var opened = try open(io, torrent, .{
        .path = output,
        .resume_existing = true,
        .selected_files = 4,
    }, &workspace);
    try std.testing.expectError(error.SymlinkTargetUnsafe, apply_attributes(io, torrent, opened));
    opened.close(io);
    const placeholder = try temporary.dir.statFile(io, "output/doc/link", .{
        .follow_symlinks = false,
    });
    try std.testing.expectEqual(Io.File.Kind.file, placeholder.kind);
    try temporary.dir.deleteFile(io, "output/doc/link");
    try temporary.dir.symLink(io, "../../outside/x", "output/doc/link", .{});
    try std.testing.expectError(error.SymlinkMismatch, open(io, torrent, .{
        .path = output,
        .resume_existing = true,
        .selected_files = 4,
    }, &workspace));
}

test "storage files: virtual padding reads zeros discards writes and allows repeated paths" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    var fixture: AttributeFixture = .{};
    const source = "d4:infod5:filesl" ++
        "d6:lengthi1e4:pathl1:aee" ++
        "d4:attr1:p6:lengthi3e4:pathl4:.pad1:3ee" ++
        "d6:lengthi1e4:pathl1:bee" ++
        "d4:attr1:p6:lengthi3e4:pathl4:.pad1:3ee" ++
        "d6:lengthi1e4:pathl1:cee" ++
        "e4:name4:root12:piece lengthi4e6:pieces60:" ++
        "012345678901234567890123456789012345678901234567890123456789ee";
    const torrent = try fixture.parse(source);
    var workspace: Workspace = .{};
    const storage = try open(io, torrent, .{ .path = output }, &workspace);
    defer storage.close(io);
    try storage.write(io, "AxyzBxyzC", 0);
    var bytes: [9]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 9), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("A\x00\x00\x00B\x00\x00\x00C", &bytes);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output/.pad", .{}));
    try storage.sync(io);
    try storage.validate_lengths(io);
}

test "storage files: sparse offsets beyond four GiB cross file boundaries without truncation" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const large_bytes: u64 = (5 << 30) + 3;
    const source = "largesmall";
    const paths = [_]@import("../bencode.zig").Span{
        .{ .start = 0, .end = 5 },
        .{ .start = 5, .end = 10 },
    };
    const entries = [_]torrent_module.File{
        .{ .length_bytes = large_bytes, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 8, .path_components_start = 1, .path_components_count = 1 },
    };
    const torrent: torrent_module.Torrent = .{
        .source = source,
        .files = &entries,
        .path_components = &paths,
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{},
        .length_bytes = large_bytes + 8,
        .piece_length_bytes = 1 << 20,
        .info_hash = @splat(0),
        .multi_file = true,
    };
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "output", &path);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const storage = try open(io, torrent, .{ .path = output }, workspace);
    defer storage.close(io);
    const far_offset: u64 = (4 << 30) + 17;
    try storage.write(io, "deep", far_offset);
    const boundary = large_bytes - 4;
    try storage.write(io, "ABCDEFGH", boundary);
    try std.testing.expectError(error.InvalidStorageRange, storage.write(io, "x", large_bytes + 8));
    var bytes: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 8), try storage.read(io, &bytes, boundary));
    try std.testing.expectEqualStrings("ABCDEFGH", &bytes);
    try std.testing.expectEqual(@as(usize, 4), try storage.read(io, bytes[0..4], far_offset));
    try std.testing.expectEqualStrings("deep", bytes[0..4]);
    try std.testing.expectEqual(@as(usize, 4), try storage.read(io, bytes[0..4], large_bytes));
    try std.testing.expectEqualStrings("EFGH", bytes[0..4]);
    try std.testing.expectEqual(large_bytes, (try workspace.entries[0].file.stat(io)).size);
    try std.testing.expectEqual(large_bytes, workspace.entries[1].offset_bytes);
    try storage.validate_lengths(io);
    var small: [8]u8 = undefined;
    const tail = try temporary.dir.readFile(io, "output/small", &small);
    try std.testing.expectEqualStrings("EFGH", tail[0..4]);
}

pub const ScaleFixture = struct {
    allocator: std.mem.Allocator,
    source: []u8,
    files: []torrent_module.File,
    components: []@import("../bencode.zig").Span,
    length_bytes: u64,

    pub fn init(allocator: std.mem.Allocator, count: usize) !ScaleFixture {
        const source = try allocator.alloc(u8, count * 16);
        errdefer allocator.free(source);
        const entries = try allocator.alloc(torrent_module.File, count);
        errdefer allocator.free(entries);
        const components = try allocator.alloc(@import("../bencode.zig").Span, count * 2);
        var cursor: u32 = 0;
        var total: u64 = 0;
        for (0..count) |index| {
            const directory = try std.fmt.bufPrint(source[cursor..], "d{d:0>3}", .{index / 100});
            const directory_end = cursor + @as(u32, @intCast(directory.len));
            components[index * 2] = .{ .start = cursor, .end = directory_end };
            cursor += @intCast(directory.len);
            const name = try std.fmt.bufPrint(source[cursor..], "f{d:0>5}", .{index});
            const name_end = cursor + @as(u32, @intCast(name.len));
            components[index * 2 + 1] = .{ .start = cursor, .end = name_end };
            cursor += @intCast(name.len);
            entries[index] = .{
                .length_bytes = index % 4,
                .path_components_start = @intCast(index * 2),
                .path_components_count = 2,
            };
            total += index % 4;
        }
        return .{
            .allocator = allocator,
            .source = source,
            .files = entries,
            .components = components,
            .length_bytes = total,
        };
    }

    pub fn deinit(self: *ScaleFixture) void {
        self.allocator.free(self.components);
        self.allocator.free(self.files);
        self.allocator.free(self.source);
    }

    pub fn torrent(self: *const ScaleFixture) torrent_module.Torrent {
        return .{
            .source = self.source,
            .files = self.files,
            .path_components = self.components,
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{},
            .length_bytes = self.length_bytes,
            .piece_length_bytes = 16,
            .info_hash = @splat(7),
            .multi_file = true,
        };
    }
};

fn expected_byte(offset: u64) u8 {
    return @intCast('a' + offset % 26);
}

fn fill_storage(io: Io, storage: Storage, length_bytes: u64) !void {
    var chunk: [37]u8 = undefined;
    var offset: u64 = 0;
    while (offset < length_bytes) {
        const count: usize = @intCast(@min(chunk.len, length_bytes - offset));
        for (chunk[0..count], 0..) |*byte, position| byte.* = expected_byte(offset + position);
        try storage.write(io, chunk[0..count], offset);
        offset += count;
    }
}

fn expect_storage(io: Io, storage: Storage, length_bytes: u64) !void {
    var chunk: [53]u8 = undefined;
    var offset: u64 = 0;
    while (offset < length_bytes) {
        const count: usize = @intCast(@min(chunk.len, length_bytes - offset));
        try std.testing.expectEqual(count, try storage.read(io, chunk[0..count], offset));
        for (chunk[0..count], 0..) |byte, position|
            try std.testing.expectEqual(expected_byte(offset + position), byte);
        offset += count;
    }
}

test "storage files: thousands of files round trip through a bounded LRU file pool" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture = try ScaleFixture.init(allocator, 3000);
    defer fixture.deinit();
    const torrent = fixture.torrent();
    var memory = try Memory.init(allocator, .{ .files_capacity = 4096, .file_pool_size = 8 });
    defer memory.deinit(allocator);
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "many", &path);
    try std.testing.expectError(
        error.TooManyFiles,
        open(io, torrent, .{ .path = output }, workspace),
    );
    const storage = try open(io, torrent, .{
        .path = output,
        .memory = memory,
        .file_pool_size = 8,
    }, workspace);
    try std.testing.expect(workspace.pooled() and workspace.open_handles() <= 8);
    try fill_storage(io, storage, torrent.length_bytes);
    try std.testing.expect(workspace.open_handles() <= 8);
    try expect_storage(io, storage, torrent.length_bytes);
    try storage.validate_lengths(io);
    try storage.sync(io);
    const report = memory_report(workspace);
    try std.testing.expectEqual(@as(usize, 4096), report.files_capacity);
    try std.testing.expectEqual(Memory.bytes_required(.{
        .files_capacity = 4096,
        .file_pool_size = 8,
    }), report.external_bytes);
    storage.close(io);
    const readonly = try open(io, torrent, .{
        .path = output,
        .read_only = true,
        .memory = memory,
    }, workspace);
    defer readonly.close(io);
    try std.testing.expectEqual(@as(u32, 8), workspace.pool_limit);
    try expect_storage(io, readonly, torrent.length_bytes);
    const stat = try entry_stat(io, workspace, 2999);
    try std.testing.expectEqual(@as(u64, 3), stat.size);
    var last: [3]u8 = undefined;
    const on_disk = try temporary.dir.readFile(io, "many/d029/f02999", &last);
    try std.testing.expectEqual(expected_byte(torrent.length_bytes - 3), on_disk[0]);
}

test "storage files: sorted conflict detection agrees with the pairwise check" {
    const allocator = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const random = prng.random();
    const alphabet = "aAbB";
    var source: [600]u8 = undefined;
    var components: [200]@import("../bencode.zig").Span = undefined;
    var entries: [100]torrent_module.File = undefined;
    const order = try allocator.alloc(u32, entries.len);
    defer allocator.free(order);
    for (0..400) |_| {
        var cursor: u32 = 0;
        var component_count: u32 = 0;
        for (&entries) |*entry| {
            const depth = 1 + random.uintLessThan(u32, 2);
            entry.* = .{
                .length_bytes = 0,
                .path_components_start = component_count,
                .path_components_count = depth,
                .attributes = .{ .padding = random.uintLessThan(u8, 4) == 0 },
            };
            for (0..depth) |_| {
                const length = 1 + random.uintLessThan(u32, 2);
                for (source[cursor..][0..length]) |*byte|
                    byte.* = alphabet[random.uintLessThan(usize, 4)];
                components[component_count] = .{ .start = cursor, .end = cursor + length };
                cursor += length;
                component_count += 1;
            }
        }
        var torrent = test_torrent();
        torrent.source = source[0..cursor];
        torrent.files = &entries;
        torrent.path_components = components[0..component_count];
        torrent.length_bytes = 0;
        const pairwise = check_conflicts_pairwise(torrent);
        const sorted = check_conflicts_sorted(torrent, order);
        if (pairwise) |_| try sorted else |err| try std.testing.expectError(err, sorted);
    }
}

fn part_torrent() torrent_module.Torrent {
    var torrent = test_torrent();
    torrent.piece_length_bytes = 2;
    torrent.info_hash = @splat(0xcd);
    return torrent;
}

test "storage files: libtorrent part file holds unwanted bytes without creating unwanted files" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var memory = try Memory.init(allocator, .{ .files_capacity = 64, .pieces_capacity = 16 });
    defer memory.deinit(allocator);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "parted", &path);
    var workspace: Workspace = .{};
    const options: Options = .{
        .path = output,
        .selected_files = 0b100,
        .unselected_storage = .part_file,
        .memory = memory,
    };
    const storage = try open(io, part_torrent(), options, &workspace);
    try storage.write(io, "abcde", 0);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    storage.close(io);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.statFile(io, "parted/dir/left", .{}),
    );
    const name = part_file.name(@splat(0xcd));
    var part_path: [96]u8 = undefined;
    const relative = try std.fmt.bufPrint(&part_path, "parted/{s}", .{&name});
    const part_stat = try temporary.dir.statFile(io, relative, .{});
    try std.testing.expectEqual(@as(u64, 1024 + 2), part_stat.size);
    var without_memory = options;
    without_memory.memory = null;
    without_memory.resume_existing = true;
    try std.testing.expectError(
        error.BufferTooSmall,
        open(io, part_torrent(), without_memory, &workspace),
    );
    var resumed_options = options;
    resumed_options.resume_existing = true;
    const resumed = try open(io, part_torrent(), resumed_options, &workspace);
    defer resumed.close(io);
    @memset(&bytes, 0);
    try std.testing.expectEqual(@as(usize, 5), try resumed.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
}

test "storage files: full allocation extends files with zeros and keeps existing bytes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "allocated/dir");
    try temporary.dir.writeFile(io, .{ .sub_path = "allocated/dir/left", .data = "z" });
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "allocated", &path);
    var workspace: Workspace = .{};
    try std.testing.expectError(error.InvalidStorage, open(io, test_torrent(), .{
        .path = output,
        .read_only = true,
        .allocation = .allocate,
    }, &workspace));
    const storage = try open(io, test_torrent(), .{
        .path = output,
        .resume_existing = true,
        .allocation = .allocate,
    }, &workspace);
    defer storage.close(io);
    try std.testing.expectEqual(@as(u64, 2), (try entry_stat(io, &workspace, 0)).size);
    try std.testing.expectEqual(@as(u64, 3), (try entry_stat(io, &workspace, 2)).size);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("z\x00\x00\x00\x00", &bytes);
    const sparse_output = try temporary_path(temporary.dir, "sparse", &path);
    var sparse_workspace: Workspace = .{};
    const sparse = try open(io, test_torrent(), .{ .path = sparse_output }, &sparse_workspace);
    defer sparse.close(io);
    try std.testing.expectEqual(@as(u64, 0), (try entry_stat(io, &sparse_workspace, 2)).size);
}

test "storage files: transactions never copy or overwrite the pool lock" {
    var source: Workspace = .{ .count = 3 };
    var target: Workspace = .{};
    try std.testing.expect(source.pool_lock.tryLock());
    try begin_transaction(testing_io, &source, &target);
    try std.testing.expectEqual(@as(usize, 3), target.count);
    try std.testing.expect(target.pool_lock.tryLock());
    target.count = 5;
    commit_transaction(testing_io, &source, &target);
    try std.testing.expectEqual(@as(usize, 5), source.count);
    try std.testing.expect(!source.pool_lock.tryLock());
    source.pool_lock.unlock(testing_io);
    try std.testing.expect(source.pool_lock.tryLock());
}

test "storage files: allocate_file reserves a large length and keeps the existing prefix" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "large", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "prefix", 0);
    const length_bytes: u64 = 3 * 1024 * 1024 + 7;
    try allocate_file(io, file, length_bytes);
    try std.testing.expectEqual(length_bytes, try file.length(io));
    var tail: [16]u8 = undefined;
    try std.testing.expectEqual(tail.len, try file.readPositionalAll(io, &tail, length_bytes - 16));
    try std.testing.expectEqualSlices(u8, &@as([16]u8, @splat(0)), &tail);
    var head: [6]u8 = undefined;
    _ = try file.readPositionalAll(io, &head, 0);
    try std.testing.expectEqualStrings("prefix", &head);
    try allocate_file(io, file, 4);
    try std.testing.expectEqual(length_bytes, try file.length(io));
}

test "storage files: rename_file moves bytes and rejects hostile names" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "renamed", &path);
    const mapping = try std.testing.allocator.create(file_paths.Mapping);
    defer std.testing.allocator.destroy(mapping);
    in_place.assign_defaults(file_paths.Mapping, mapping);
    var workspace: Workspace = .{};
    const storage = try open(io, test_torrent(), .{ .path = output }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    const hostile = [_][]const u8{
        "",          "/etc/passwd",     "../escape", "dir/../../escape", "a\\b",
        "C:evil",    "a/./b",           "a//b",      "trailing/",        ".zigtorrent.parts",
        "DIR/RIGHT", "dir/right/inner", "nul\x00",   "..",               "dir",
    };
    for (hostile) |name| {
        const result = rename_file(io, &workspace, .{
            .torrent = test_torrent(),
            .mapping = mapping,
            .index = 0,
            .new_path = name,
        });
        if (result) |_| return error.TestUnexpectedResult else |_| {}
    }
    try std.testing.expectError(error.InvalidFileIndex, rename_file(io, &workspace, .{
        .torrent = test_torrent(),
        .mapping = mapping,
        .index = 3,
        .new_path = "x",
    }));
    try std.testing.expectEqual(@as(u32, 0), mapping.mapped_count());
    try rename_file(io, &workspace, .{
        .torrent = test_torrent(),
        .mapping = mapping,
        .index = 0,
        .new_path = "moved/deep/left",
    });
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.statFile(io, "renamed/dir/left", .{}),
    );
    var on_disk: [2]u8 = undefined;
    try std.testing.expectEqualStrings(
        "ab",
        try temporary.dir.readFile(io, "renamed/moved/deep/left", &on_disk),
    );
    try storage.write(io, "XY", 0);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("XYcde", &bytes);
    try std.testing.expectEqualStrings("moved/deep/left", (try mapping.get(0)).?);
}

test "storage files: pooled handles serve concurrent readers" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture = try ScaleFixture.init(allocator, 200);
    defer fixture.deinit();
    const torrent = fixture.torrent();
    var memory = try Memory.init(allocator, .{ .files_capacity = 256, .file_pool_size = 2 });
    defer memory.deinit(allocator);
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "pooled", &path);
    const storage = try open(io, torrent, .{
        .path = output,
        .memory = memory,
        .file_pool_size = 2,
    }, workspace);
    defer storage.close(io);
    try fill_storage(io, storage, torrent.length_bytes);
    var failures: std.atomic.Value(u32) = .init(0);
    var threads: [4]std.Thread = undefined;
    for (&threads) |*thread| thread.* = try std.Thread.spawn(.{}, pooled_reader, .{
        io,
        storage,
        torrent.length_bytes,
        &failures,
    });
    for (threads) |thread| thread.join();
    try std.testing.expectEqual(@as(u32, 0), failures.load(.acquire));
    try std.testing.expect(workspace.open_handles() <= 2);
}

test "storage files: pooled entry stat skips relocking a closed handle held elsewhere" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture = try ScaleFixture.init(allocator, 200);
    defer fixture.deinit();
    const torrent = fixture.torrent();
    var memory = try Memory.init(allocator, .{ .files_capacity = 256, .file_pool_size = 2 });
    defer memory.deinit(allocator);
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    var path: [path_bytes_max]u8 = undefined;
    const output = try temporary_path(temporary.dir, "stamped", &path);
    const storage = try open(io, torrent, .{
        .path = output,
        .memory = memory,
        .file_pool_size = 2,
    }, workspace);
    defer storage.close(io);
    try fill_storage(io, storage, torrent.length_bytes);
    try std.testing.expect(!workspace.active_entries()[0].handle_open);
    const holder = try file_lock.open(io, temporary.dir, "stamped/d000/f00000", .{
        .mode = .read_write,
    }, .exclusive);
    defer holder.close(io);
    const handles_before = workspace.open_handles();
    for (0..torrent.files.len) |index| {
        const stat = try entry_stat(io, workspace, index);
        try std.testing.expectEqual(torrent.files[index].length_bytes, stat.size);
    }
    try std.testing.expectEqual(handles_before, workspace.open_handles());
}

fn pooled_reader(
    io: Io,
    storage: Storage,
    length_bytes: u64,
    failures: *std.atomic.Value(u32),
) void {
    for (0..3) |_| expect_storage(io, storage, length_bytes) catch {
        _ = failures.fetchAdd(1, .acq_rel);
    };
}

fn flush_while_stopped(io: Io, entry: *Entry) Io.Cancelable!void {
    io.sleep(.fromSeconds(60), .awake) catch io.recancel();
    flush_finished(io, entry);
    try io.checkCancel();
}

test "storage files: a stop order that arrives during a flush waits for it and stops the task" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "finished", .{ .read = true });
    defer file.close(io);
    var entry: Entry = .{ .file = file, .offset_bytes = 0, .length_bytes = 4, .access = .shared };
    var flushing = try io.concurrent(flush_while_stopped, .{ io, &entry });
    try std.testing.expectError(error.Canceled, flushing.cancel(io));
    try std.testing.expectEqual(Access.shared, entry.access);
}

test {
    _ = part_file;
    _ = @import("move.zig");
}
