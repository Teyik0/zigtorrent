const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const Io = std.Io;
const table = @import("../torrent/file_policy.zig");
const selection = @import("../torrent/selection.zig");
const metainfo = @import("../torrent/metainfo.zig");
const stream_control = @import("stream_control.zig");
const stream_reservations = @import("stream_reservations.zig");
const stream_fences = @import("stream_fences.zig");

pub const files_max = 64;
pub const files_inline_max = files_max;
pub const files_capacity_max = table.files_scaled_max;
const none_verified: [table.bitmap_bytes_max]u8 = @splat(0);
pub const Counters = table.Counters;
pub const StorageReport = struct {
    created_files: u64 = 0,
    created_count: u32 = 0,
    invalidated_pieces: u32 = 0,
    recovered_pieces: u32 = 0,
};
pub const Signal = struct { context: *anyopaque, notify: *const fn (*anyopaque, Io) void };

pub const StreamStorage = stream_control.Control;

pub const FilePolicyMemory = struct {
    region: []u64 = &.{},
    spare: []u64 = &.{},
    priorities: []u8 = &.{},
    applied_priorities: []u8 = &.{},
    worker_priorities: []u8 = &.{},
    requested_words: []u64 = &.{},
    selected_words: []u64 = &.{},
    scratch_words: []u64 = &.{},
    live_words: []std.atomic.Value(u64) = &.{},

    pub fn init(allocator: std.mem.Allocator, files_capacity: u32) !FilePolicyMemory {
        return init_spare(allocator, files_capacity, 0);
    }

    pub fn init_spare(
        allocator: std.mem.Allocator,
        files_capacity: u32,
        spare_words: usize,
    ) !FilePolicyMemory {
        if (files_capacity == 0 or files_capacity > files_capacity_max)
            return error.InvalidCapacity;
        const words = word_count(files_capacity);
        const priorities_words = (3 * @as(usize, files_capacity) + 7) / 8;
        const region = try lazy_memory.alloc_zeroed(
            allocator,
            u64,
            4 * words + spare_words + priorities_words,
        );
        const bytes = std.mem.sliceAsBytes(region[4 * words + spare_words ..]);
        const live: [*]std.atomic.Value(u64) = @ptrCast(region.ptr + 3 * words);
        return .{
            .region = region,
            .spare = region[4 * words ..][0..spare_words],
            .priorities = bytes[0..files_capacity],
            .applied_priorities = bytes[files_capacity..][0..files_capacity],
            .worker_priorities = bytes[2 * @as(usize, files_capacity) ..][0..files_capacity],
            .requested_words = region[0..words],
            .selected_words = region[words..][0..words],
            .scratch_words = region[2 * words ..][0..words],
            .live_words = live[0..words],
        };
    }

    pub fn deinit(self: *FilePolicyMemory, allocator: std.mem.Allocator) void {
        lazy_memory.free(allocator, self.region);
        self.* = .{};
    }

    pub fn discard(self: FilePolicyMemory) void {
        lazy_memory.discard(self.region);
    }

    pub fn bytes_required(files_capacity: u32) usize {
        const words = word_count(files_capacity);
        return 3 * @as(usize, files_capacity) + 4 * words * @sizeOf(u64);
    }

    pub fn capacity(self: FilePolicyMemory) usize {
        return self.priorities.len;
    }

    fn valid(self: FilePolicyMemory) bool {
        const words = word_count(self.priorities.len);
        return self.applied_priorities.len == self.priorities.len and
            self.worker_priorities.len == self.priorities.len and
            self.requested_words.len >= words and self.selected_words.len >= words and
            self.scratch_words.len >= words and self.live_words.len >= words;
    }
};
pub const Memory = FilePolicyMemory;

pub const Update = struct {
    generation: u64,
    file_count: u32,
    priorities: []const u8,
    selected: []const u64,
    first_last: bool,
    selected_files: u64,
};
pub const Snapshot = struct {
    file_count: u8,
    files_count: u32,
    requested_generation: u64,
    applied_generation: u64,
    completed_generation: u64,
    priorities: [files_max]u8,
    applied_priorities: [files_max]u8,
    selected_files: u64,
    requested_files: u64,
    selected_count: u32,
    requested_count: u32,
    pending: bool,
    applying: bool,
    first_last: bool,
    requested_first_last: bool,
    counters: Counters,
    counters_ready: bool = false,
    failure: ?anyerror,
    created_files: u64,
    created_count: u32,
    invalidated_pieces: u32,
    recovered_pieces: u32,
};
pub const WorkUpdate = struct { policy: ?Update, stream: stream_control.Work };
pub const Retarget = union(enum) { restart, idle, work: WorkUpdate };
pub const StreamState = struct {
    enabled: bool = false,
    requested_revision: u64 = 0,
    processed_revision: u64 = 0,
    remaining_pieces: u32 = 0,
    needs_flush: bool = false,
    incomplete: bool = false,
    next_expiry_ms: ?i64 = null,
};
pub const Whole = struct {
    torrent: @import("../torrent/metainfo.zig").Torrent,
    verified: []const u8,
    now_ms: i64,
};
pub const Selection = struct { files: u64, set: []const u64 };
pub const Initial = union(enum) {
    mask: u64,
    words: []const u64,
    priorities: []const u8,
};

pub const Files = struct { count: usize, list: []const metainfo.File = &.{} };
pub const Request = struct {
    files: []const metainfo.File = &.{},
    priorities: []const u8,
    first_last: bool = false,
};

pub fn is_complete(value: Snapshot) bool {
    return value.requested_generation != 0 and
        value.requested_generation == value.applied_generation and
        value.applied_generation == value.completed_generation and
        !value.pending and !value.applying and value.failure == null and
        value.counters.target_bytes == value.counters.verified_bytes and
        value.counters.target_pieces == value.counters.verified_pieces;
}

pub fn word_count(file_count: usize) usize {
    return (file_count + 63) / 64;
}

pub const Controller = struct {
    mutex: Io.Mutex = .init,
    changed: Io.Event = .unset,
    deadline_ms: std.atomic.Value(i64) = .init(0),
    memory: FilePolicyMemory = .{},
    configured: bool = false,
    file_count: u32 = 0,
    requested_generation: u64 = 0,
    applied_generation: u64 = 0,
    completed_generation: u64 = 0,
    priorities: [files_max]u8 = @splat(0),
    applied_priorities: [files_max]u8 = @splat(0),
    worker_priorities: [files_max]u8 = @splat(0),
    selected_files: u64 = 0,
    requested_files: u64 = 0,
    scratch_files: u64 = 0,
    pending: bool = false,
    applying: bool = false,
    first_last: bool = false,
    requested_first_last: bool = false,
    counters: Counters = .{},
    counters_ready: bool = false,
    failure: ?anyerror = null,
    storage_report: StorageReport = .{},
    signal: ?Signal = null,
    wake_queued: bool = false,
    waiting: bool = false,
    streams_storage: ?*stream_control.Control = null,
    streams: ?*stream_control.Control = null,
    external_failure: ?anyerror = null,
    deferred: ?Deferred = null,

    pub const Deferred = struct { initial: Initial, v1_indices: bool = false };

    pub fn defer_initial(self: *Controller, deferred: Deferred) void {
        std.debug.assert(!self.configured);
        self.deferred = deferred;
    }

    pub fn take_deferred(self: *Controller) ?Deferred {
        const result = self.deferred;
        self.deferred = null;
        return result;
    }

    pub fn is_configured(self: *Controller, io: Io) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.configured;
    }

    pub fn init_with_memory(memory: FilePolicyMemory) !Controller {
        if (memory.capacity() != 0 and !memory.valid()) return error.InvalidCapacity;
        return .{ .memory = memory };
    }

    pub fn attach_memory(self: *Controller, memory: FilePolicyMemory) !void {
        if (memory.capacity() != 0 and !memory.valid()) return error.InvalidCapacity;
        self.memory = memory;
    }

    pub fn reset(self: *Controller) void {
        const memory = self.memory;
        const streams_storage = self.streams_storage;
        in_place.assign_defaults(Controller, self);
        self.memory = memory;
        self.streams_storage = streams_storage;
    }

    pub fn attach_streams(self: *Controller, storage: *StreamStorage) void {
        std.debug.assert(self.streams == null or self.streams_storage == storage);
        self.streams_storage = storage;
    }

    pub fn capacity(self: *const Controller) usize {
        return @max(files_max, self.memory.capacity());
    }

    pub fn report_external_failure(self: *Controller, io: Io, failure: anyerror) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.external_failure == null) self.external_failure = failure;
        self.notify(io);
    }

    pub fn clear_failures_if(
        self: *Controller,
        io: Io,
        clearable: *const fn (anyerror) bool,
    ) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.external_failure) |failure| {
            if (clearable(failure)) self.external_failure = null;
        }
        if (self.failure) |failure| {
            if (clearable(failure)) self.failure = null;
        }
        self.notify(io);
    }

    pub fn external_error(self: *Controller, io: Io) ?anyerror {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.external_failure;
    }

    pub fn configure(self: *Controller, io: Io, file_count: usize, mask: u64) !void {
        return self.configure_initial(io, file_count, .{ .mask = mask });
    }

    pub fn configure_set(self: *Controller, io: Io, file_count: usize, words: []const u64) !void {
        return self.configure_initial(io, file_count, .{ .words = words });
    }

    pub fn configure_initial(
        self: *Controller,
        io: Io,
        file_count: usize,
        initial: Initial,
    ) !void {
        return self.configure_files(io, .{ .count = file_count }, initial);
    }

    pub fn configure_files(self: *Controller, io: Io, files: Files, initial: Initial) !void {
        const file_count = files.count;
        if (file_count == 0) return error.FilePriorityCountMismatch;
        if (file_count > self.capacity()) return error.TooManyFiles;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.configured) {
            if (self.file_count != file_count) return error.FilePriorityCountMismatch;
            return;
        }
        try validate_initial(file_count, initial);
        self.file_count = @intCast(file_count);
        const requested = self.requested_table();
        for (requested, 0..) |*priority, index| priority.* = initial_priority(initial, index);
        selection.follow_padding(files.list, requested);
        @memcpy(self.applied_table(), requested);
        derive_words(requested, self.requested_set());
        @memcpy(self.selected_set(), self.requested_set());
        self.requested_generation = 1;
        self.applied_generation = 1;
        self.configured = true;
    }

    pub fn count_target(
        self: *Controller,
        io: Io,
        torrent: @import("../torrent/metainfo.zig").Torrent,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured) return error.FilePolicyNotReady;
        if (self.counters_ready) return;
        self.counters = try table.counters(torrent, self.applied_table(), &none_verified);
    }

    pub fn snapshot(self: *Controller, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.snapshot_locked();
    }

    pub fn snapshot_tables(
        self: *Controller,
        io: Io,
        requested: []u8,
        applied: []u8,
    ) !Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        _ = try copy_into(u8, requested, self.requested_table());
        _ = try copy_into(u8, applied, self.applied_table());
        return self.snapshot_locked();
    }

    fn snapshot_locked(self: *Controller) Snapshot {
        const inline_count = @min(self.file_count, files_max);
        var result: Snapshot = .{
            .file_count = @intCast(inline_count),
            .files_count = self.file_count,
            .requested_generation = self.requested_generation,
            .applied_generation = self.applied_generation,
            .completed_generation = self.completed_generation,
            .priorities = @splat(0),
            .applied_priorities = @splat(0),
            .selected_files = self.first_word(self.selected_set()),
            .requested_files = self.first_word(self.requested_set()),
            .selected_count = population(self.selected_set()),
            .requested_count = population(self.requested_set()),
            .pending = self.pending or self.applying,
            .applying = self.applying,
            .first_last = self.first_last,
            .requested_first_last = self.requested_first_last,
            .counters = self.counters,
            .counters_ready = self.counters_ready,
            .failure = self.failure,
            .created_files = self.storage_report.created_files,
            .created_count = self.storage_report.created_count,
            .invalidated_pieces = self.storage_report.invalidated_pieces,
            .recovered_pieces = self.storage_report.recovered_pieces,
        };
        @memcpy(result.priorities[0..inline_count], self.requested_table()[0..inline_count]);
        @memcpy(
            result.applied_priorities[0..inline_count],
            self.applied_table()[0..inline_count],
        );
        return result;
    }

    pub fn copy_priorities(self: *Controller, io: Io, output: []u8) ![]const u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return copy_into(u8, output, self.requested_table());
    }

    pub fn copy_applied_priorities(self: *Controller, io: Io, output: []u8) ![]const u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return copy_into(u8, output, self.applied_table());
    }

    pub fn copy_selected(self: *Controller, io: Io, output: []u64) ![]const u64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return copy_into(u64, output, self.selected_set());
    }

    pub fn copy_requested(self: *Controller, io: Io, output: []u64) ![]const u64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return copy_into(u64, output, self.requested_set());
    }

    pub fn worker_table(self: *Controller) []u8 {
        const count = self.file_count;
        if (self.memory.capacity() != 0) return self.memory.worker_priorities[0..count];
        return self.worker_priorities[0..count];
    }

    pub fn scratch_capacity(self: *Controller) []u64 {
        if (self.memory.capacity() != 0) return self.memory.scratch_words;
        return @as(*[1]u64, &self.scratch_files)[0..1];
    }

    pub fn scratch_set(self: *Controller) []u64 {
        const count = word_count(self.file_count);
        if (self.memory.capacity() != 0) return self.memory.scratch_words[0..count];
        return @as(*[1]u64, &self.scratch_files)[0..count];
    }

    pub fn live_set(self: *Controller) []std.atomic.Value(u64) {
        if (self.memory.capacity() == 0) return &.{};
        return self.memory.live_words[0..word_count(self.file_count)];
    }

    pub fn request(self: *Controller, io: Io, priorities: []const u8, first_last: bool) !u64 {
        return self.request_files(io, .{ .priorities = priorities, .first_last = first_last });
    }

    pub fn holds(self: *Controller, io: Io, wanted: Request) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured or self.pending or self.applying) return false;
        if (self.failure != null or wanted.first_last != self.requested_first_last) return false;
        return std.mem.eql(u8, wanted.priorities, self.requested_table());
    }

    pub fn request_files(self: *Controller, io: Io, wanted: Request) !u64 {
        const priorities = wanted.priorities;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (priorities.len > self.capacity()) return error.FilePriorityCountMismatch;
        for (priorities) |priority| if (priority > 7) return error.InvalidFilePriority;
        if (!self.configured) return error.FilePolicyNotReady;
        if (priorities.len != self.file_count) return error.FilePriorityCountMismatch;
        if (self.pending or self.applying) return error.FilePolicyBusy;
        if (self.requested_generation == std.math.maxInt(u64))
            return error.FilePolicyGenerationExhausted;
        if (self.streams) |control| try control.touch();
        self.requested_generation += 1;
        const requested = self.requested_table();
        @memcpy(requested, priorities);
        selection.follow_padding(wanted.files, requested);
        derive_words(requested, self.requested_set());
        self.requested_first_last = wanted.first_last;
        self.pending = true;
        self.failure = null;
        self.storage_report = .{};
        self.notify(io);
        return self.requested_generation;
    }

    pub fn take_update(self: *Controller, io: Io) !?Update {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured) return error.FilePolicyNotReady;
        if (self.applying) return error.FilePolicyBusy;
        return self.take_update_locked();
    }

    fn take_update_locked(self: *Controller) ?Update {
        if (!self.pending) return null;
        self.pending = false;
        self.applying = true;
        return .{
            .generation = self.requested_generation,
            .file_count = self.file_count,
            .priorities = self.requested_table(),
            .selected = self.requested_set(),
            .first_last = self.requested_first_last,
            .selected_files = self.first_word(self.requested_set()),
        };
    }

    fn requested_table(self: *Controller) []u8 {
        if (self.memory.capacity() != 0) return self.memory.priorities[0..self.file_count];
        return self.priorities[0..self.file_count];
    }

    fn applied_table(self: *Controller) []u8 {
        const count = self.file_count;
        if (self.memory.capacity() != 0) return self.memory.applied_priorities[0..count];
        return self.applied_priorities[0..count];
    }

    fn requested_set(self: *Controller) []u64 {
        const count = word_count(self.file_count);
        if (self.memory.capacity() != 0) return self.memory.requested_words[0..count];
        return @as(*[1]u64, &self.requested_files)[0..count];
    }

    fn selected_set(self: *Controller) []u64 {
        const count = word_count(self.file_count);
        if (self.memory.capacity() != 0) return self.memory.selected_words[0..count];
        return @as(*[1]u64, &self.selected_files)[0..count];
    }

    fn first_word(self: *const Controller, words: []const u64) u64 {
        if (words.len == 0) return 0;
        if (self.file_count <= files_max) return words[0];
        if (population(words) == self.file_count) return std.math.maxInt(u64);
        if (words[0] == std.math.maxInt(u64)) return words[0] >> 1;
        return words[0];
    }

    pub fn enable_streams(self: *Controller, io: Io, piece_count: u32) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured) return error.FilePolicyNotReady;
        if (self.streams) |control| {
            if (control.piece_count != piece_count) return error.InvalidPieceCount;
            return;
        }
        const storage = self.streams_storage orelse return error.StreamStorageUnavailable;
        storage.* = try stream_control.Control.init(.{
            .file_count = self.file_count,
            .piece_count = piece_count,
        });
        self.streams = storage;
    }

    pub fn reserve_range(
        self: *Controller,
        io: Io,
        admission: stream_control.Admission,
    ) !stream_reservations.Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        const result = try control.reserve(admission);
        self.notify(io);
        return result;
    }

    pub fn reservation_snapshot(
        self: *Controller,
        io: Io,
        token: u64,
        now_ms: i64,
    ) !stream_reservations.Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        if (try control.expire(now_ms) != 0) self.notify(io);
        return control.reservations.snapshot(token, now_ms);
    }

    pub fn take_stream_work(self: *Controller, io: Io, now_ms: i64) !?WorkUpdate {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.take_stream_work_locked(now_ms);
    }

    pub fn take_retargetable_work(self: *Controller, io: Io, now_ms: i64) !Retarget {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured or self.applying or self.streams == null) return .restart;
        if (self.pending and !std.mem.eql(u64, self.requested_set(), self.selected_set()))
            return .restart;
        const work = try self.take_stream_work_locked(now_ms) orelse return .idle;
        return .{ .work = work };
    }

    fn take_stream_work_locked(self: *Controller, now_ms: i64) !?WorkUpdate {
        if (!self.configured) return error.FilePolicyNotReady;
        if (self.applying) return error.FilePolicyBusy;
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        var work = try control.take_work(now_ms);
        if (work == null and self.pending) {
            try control.touch();
            work = try control.take_work(now_ms);
        }
        return .{
            .policy = self.take_update_locked(),
            .stream = work orelse return null,
        };
    }

    pub fn stream_applied(self: *Controller, io: Io, revision: u64) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        try control.applied(revision);
    }

    pub fn stream_failed(self: *Controller, io: Io, revision: u64, failure: anyerror) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        try control.failed(revision, failure);
    }

    pub fn stream_view(self: *Controller, io: Io) !stream_reservations.Pool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        return control.view();
    }

    pub fn stream_progress(
        self: *Controller,
        io: Io,
        revision: u64,
        remaining_pieces: u32,
        verified: []const u8,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        try control.progress(revision, remaining_pieces, verified);
        if (control.needs_barrier()) self.notify(io);
    }

    pub fn release_range(self: *Controller, io: Io, token: u64) !bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        const changed = try control.release(token);
        if (changed) self.notify(io);
        return changed;
    }

    pub fn request_read_fence(
        self: *Controller,
        io: Io,
        token: u64,
        now_ms: i64,
    ) !stream_fences.Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        const result = try control.request_fence(token, now_ms);
        self.notify(io);
        return result;
    }

    pub fn fence_snapshot(
        self: *Controller,
        io: Io,
        ticket: u64,
        now_ms: i64,
    ) !stream_fences.Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        if (try control.expire(now_ms) != 0) self.notify(io);
        return control.fence(ticket);
    }

    pub fn prepare_stream_flush(
        self: *Controller,
        io: Io,
        now_ms: i64,
        verified: []const u8,
    ) !stream_fences.Capture {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        return control.prepare_flush(now_ms, verified);
    }

    pub fn complete_stream_flush(
        self: *Controller,
        io: Io,
        captured: stream_fences.Capture,
        now_ms: i64,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        try control.complete_flush(captured, now_ms);
        if (control.needs_barrier()) self.notify(io);
    }

    pub fn fail_stream_flush(
        self: *Controller,
        io: Io,
        captured: stream_fences.Capture,
        failure: anyerror,
    ) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.streams) |control| control.fail_flush(captured, failure);
    }

    pub fn validate_reserved_read(
        self: *Controller,
        io: Io,
        access: stream_control.ReadAccess,
    ) !u32 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        return control.validate_read(access);
    }

    pub fn invalidate_streams(self: *Controller, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.streams) |control| control.invalidate();
    }

    pub fn revoke_streams(self: *Controller, io: Io) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.streams) |control| if (try control.release_all()) self.notify(io);
    }

    pub fn stream_state(self: *Controller, io: Io) StreamState {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.streams) |control| return .{
            .enabled = true,
            .requested_revision = control.requested_revision,
            .processed_revision = control.processed_revision,
            .remaining_pieces = control.remaining_pieces,
            .needs_flush = control.flush_requested,
            .incomplete = control.data_pending(),
            .next_expiry_ms = control.reservations.next_expiry(),
        };
        return .{};
    }

    pub fn wait_stream_change(self: *Controller, io: Io, revision: u64) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const control = if (self.streams) |value| value else return error.StreamNotReady;
        if (revision > control.requested_revision) return error.InvalidStreamReservationRevision;
        if (self.waiting) return error.FilePolicyBusy;
        self.waiting = true;
        defer self.waiting = false;
        while (control.requested_revision == revision and !control.flush_requested and
            self.external_failure == null)
        {
            const now_ms = Io.Clock.awake.now(io).toMilliseconds();
            if (try control.expire(now_ms) != 0) return;
            self.changed.reset();
            const timeout: Io.Timeout = if (control.reservations.next_expiry()) |expires_ms|
                .{ .deadline = .{
                    .clock = .awake,
                    .raw = .fromNanoseconds(@as(i96, expires_ms) * std.time.ns_per_ms),
                } }
            else
                .none;
            self.mutex.unlock(io);
            self.changed.waitTimeout(io, timeout) catch |err| {
                self.mutex.lockUncancelable(io);
                if (err == error.Timeout) {
                    try io.checkCancel();
                    return;
                }
                return err;
            };
            self.mutex.lockUncancelable(io);
        }
    }

    pub fn finalize_success(self: *Controller, io: Io, generation: u64, counters: Counters) !void {
        try validate_counters(counters);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.check_applying(generation);
        @memcpy(self.applied_table(), self.requested_table());
        @memcpy(self.selected_set(), self.requested_set());
        self.first_last = self.requested_first_last;
        self.applied_generation = generation;
        self.counters = counters;
        self.counters_ready = true;
        self.failure = null;
        self.applying = false;
        self.request_completion_flush(io);
    }

    pub fn finalize_failure(self: *Controller, io: Io, generation: u64, failure: anyerror) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.check_applying(generation);
        self.failure = failure;
        self.applying = false;
    }

    pub fn record_storage_report(
        self: *Controller,
        io: Io,
        generation: u64,
        report: StorageReport,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.check_applying(generation);
        if (report.created_files & ~table.file_mask(self.file_count) != 0 or
            report.invalidated_pieces > table.pieces_max or
            report.recovered_pieces > table.pieces_max)
            return error.InvalidEngineCounters;
        self.storage_report = report;
    }

    pub fn invalidate_completion(self: *Controller, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.completed_generation = 0;
        self.counters_ready = false;
        self.counters.verified_bytes = 0;
        self.counters.verified_pieces = 0;
    }

    pub fn retry_cancelled(self: *Controller, io: Io) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const failure = self.failure orelse return;
        if (failure != error.Canceled or self.requested_generation <= self.applied_generation)
            return;
        try self.retry_locked(io);
    }

    pub fn retry_failed(self: *Controller, io: Io) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.failure == null and self.external_failure == null) return;
        try self.retry_locked(io);
        self.external_failure = null;
    }

    fn retry_locked(self: *Controller, io: Io) !void {
        if (self.requested_generation > self.applied_generation) {
            if (self.streams) |control| try control.touch();
            self.pending = true;
            self.applying = false;
        }
        self.failure = null;
        self.notify(io);
    }

    pub fn update_counts(self: *Controller, io: Io, generation: u64, counters: Counters) !void {
        try validate_counters(counters);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured or generation != self.applied_generation)
            return error.InvalidFilePolicyGeneration;
        self.counters = counters;
        self.counters_ready = true;
        self.request_completion_flush(io);
    }

    pub fn mark_complete(self: *Controller, io: Io, generation: u64) !bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured or generation != self.applied_generation)
            return error.InvalidFilePolicyGeneration;
        if (!self.counters_ready or generation != self.requested_generation or
            self.pending or self.applying or
            self.failure != null or self.counters.target_bytes != self.counters.verified_bytes or
            self.counters.target_pieces != self.counters.verified_pieces) return false;
        self.completed_generation = generation;
        return true;
    }

    pub fn settle_whole(self: *Controller, io: Io, whole: Whole) !?Selection {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured or self.applying) return null;
        if (whole.torrent.files.len != self.file_count) return error.FilePriorityCountMismatch;
        const update = self.take_update_locked();
        if (update) |value| {
            try self.finalize_whole_locked(value, whole);
        } else if (!self.counters_ready or self.completed_generation != self.applied_generation) {
            self.counters = try table.counters(whole.torrent, self.applied_table(), whole.verified);
            self.counters_ready = true;
        }
        if (self.counters.target_bytes == self.counters.verified_bytes and
            self.counters.target_pieces == self.counters.verified_pieces and
            self.requested_generation == self.applied_generation)
            self.completed_generation = self.applied_generation;
        if (self.streams) |control| try settle_streams(control, whole);
        self.notify(io);
        const value = update orelse return null;
        return .{ .files = value.selected_files, .set = self.selected_set() };
    }

    fn finalize_whole_locked(self: *Controller, update: Update, whole: Whole) !void {
        const priorities = update.priorities;
        const counters = table.counters(whole.torrent, priorities, whole.verified) catch |err| {
            self.failure = err;
            self.applying = false;
            return err;
        };
        @memcpy(self.applied_table(), self.requested_table());
        @memcpy(self.selected_set(), self.requested_set());
        self.first_last = self.requested_first_last;
        self.applied_generation = update.generation;
        self.counters = counters;
        self.counters_ready = true;
        self.failure = null;
        self.applying = false;
    }

    fn settle_streams(control: *stream_control.Control, whole: Whole) !void {
        if (try control.take_work(whole.now_ms)) |work| try control.applied(work.revision);
        try control.progress(control.processed_revision, 0, whole.verified);
        const captured = try control.prepare_flush(whole.now_ms, whole.verified);
        try control.complete_flush(captured, whole.now_ms);
    }

    pub fn attach(self: *Controller, io: Io, signal: Signal) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.signal) |existing| {
            if (existing.context != signal.context or existing.notify != signal.notify)
                return error.FilePolicyBusy;
            return;
        }
        self.signal = signal;
        self.wake_queued = false;
        if (self.external_failure != null or self.pending or
            (if (self.streams) |control| control.needs_barrier() else false))
            self.notify_signal(io);
    }

    pub fn detach(self: *Controller, io: Io, context: *anyopaque) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.signal) |signal| if (signal.context == context) {
            self.signal = null;
            self.wake_queued = false;
        };
    }

    pub fn acknowledge(self: *Controller, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.wake_queued = false;
    }

    pub fn wait_change(self: *Controller, io: Io, generation: u64) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.configured) return error.FilePolicyNotReady;
        if (generation > self.requested_generation) return error.InvalidFilePolicyGeneration;
        if (self.waiting) return error.FilePolicyBusy;
        self.waiting = true;
        defer self.waiting = false;
        while (self.requested_generation == generation and self.external_failure == null) {
            self.changed.reset();
            self.mutex.unlock(io);
            self.changed.wait(io) catch |err| {
                self.mutex.lockUncancelable(io);
                return err;
            };
            self.mutex.lockUncancelable(io);
        }
    }

    fn check_applying(self: *const Controller, generation: u64) !void {
        if (!self.configured or !self.applying or generation != self.requested_generation)
            return error.InvalidFilePolicyGeneration;
    }

    fn notify(self: *Controller, io: Io) void {
        self.changed.set(io);
        self.notify_signal(io);
    }

    fn request_completion_flush(self: *Controller, io: Io) void {
        if (self.streams) |control| {
            if (!self.counters_ready or self.pending or self.applying or self.failure != null or
                self.requested_generation != self.applied_generation or
                self.completed_generation == self.applied_generation or
                self.counters.target_bytes != self.counters.verified_bytes or
                self.counters.target_pieces != self.counters.verified_pieces) return;
            control.flush_requested = true;
            self.notify(io);
        }
    }

    fn notify_signal(self: *Controller, io: Io) void {
        if (self.wake_queued) return;
        if (self.signal) |signal| {
            self.wake_queued = true;
            signal.notify(signal.context, io);
        }
    }
};

fn validate_counters(counters: Counters) !void {
    if (counters.target_pieces > table.pieces_max or
        counters.verified_bytes > counters.target_bytes or
        counters.verified_pieces > counters.target_pieces) return error.InvalidEngineCounters;
}

fn validate_initial(file_count: usize, initial: Initial) !void {
    switch (initial) {
        .mask => |mask| {
            if (file_count > files_max) {
                if (mask != std.math.maxInt(u64)) return error.TooManyFiles;
                return;
            }
            if (mask & ~table.file_mask(file_count) != 0) return error.InvalidFileIndex;
        },
        .words => |words| {
            if (words.len < word_count(file_count)) return error.InvalidFileIndex;
            for (words, 0..) |word, index| {
                if (word & ~valid_word(file_count, index) != 0) return error.InvalidFileIndex;
            }
        },
        .priorities => |priorities| {
            if (priorities.len != file_count) return error.FilePriorityCountMismatch;
            for (priorities) |priority| if (priority > 7) return error.InvalidFilePriority;
        },
    }
}

fn valid_word(file_count: usize, word_index: usize) u64 {
    const base = word_index * 64;
    if (base >= file_count) return 0;
    if (file_count - base >= 64) return std.math.maxInt(u64);
    return (@as(u64, 1) << @as(u6, @intCast(file_count - base))) - 1;
}

pub fn initial_priority(initial: Initial, index: usize) u8 {
    return switch (initial) {
        .mask => |mask| if (index >= files_max or mask & bit(index) != 0) 4 else 0,
        .words => |words| if (has_word_bit(words, index)) 4 else 0,
        .priorities => |priorities| priorities[index],
    };
}

fn has_word_bit(words: []const u64, index: usize) bool {
    return words[index / 64] & bit(index % 64) != 0;
}

fn derive_words(priorities: []const u8, output: []u64) void {
    std.debug.assert(output.len == word_count(priorities.len));
    @memset(output, 0);
    for (priorities, 0..) |priority, index| {
        if (priority != 0) output[index / 64] |= bit(index % 64);
    }
}

fn population(words: []const u64) u32 {
    var count: u32 = 0;
    for (words) |word| count += @popCount(word);
    return count;
}

fn copy_into(comptime T: type, output: []T, source: []const T) ![]const T {
    if (output.len < source.len) return error.BufferTooSmall;
    @memcpy(output[0..source.len], source);
    return output[0..source.len];
}

fn bit(index: usize) u64 {
    return @as(u64, 1) << @as(u6, @intCast(index));
}

const StreamSignalCounter = struct {
    notifications: usize = 0,

    fn notify(context: *anyopaque, _: Io) void {
        const self: *StreamSignalCounter = @ptrCast(@alignCast(context));
        self.notifications += 1;
    }
};

const InterruptedWait = struct {
    checks: u32 = 0,

    fn now(_: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        return .fromNanoseconds(0);
    }

    fn wait(_: ?*anyopaque, _: *const u32, _: u32, _: Io.Timeout) Io.Cancelable!void {}

    fn check(context: ?*anyopaque) Io.Cancelable!void {
        const self: *InterruptedWait = @ptrCast(@alignCast(context.?));
        self.checks += 1;
        return error.Canceled;
    }
};

test "file policy streams: spurious interrupted waits retain pending cancellation" {
    var interrupted: InterruptedWait = .{};
    var vtable = testing_io.vtable.*;
    vtable.now = InterruptedWait.now;
    vtable.futexWait = InterruptedWait.wait;
    vtable.checkCancel = InterruptedWait.check;
    const io: Io = .{ .userdata = &interrupted, .vtable = &vtable };
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 1, 0);
    try controller.enable_streams(io, 1);
    try std.testing.expectError(error.Canceled, controller.wait_stream_change(io, 1));
    try std.testing.expectEqual(@as(u32, 1), interrupted.checks);
}

test "file policy: external failures wake idle streams and survive policy requests" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 1, 0);
    try controller.enable_streams(io, 1);
    controller.report_external_failure(io, error.NoSpaceLeft);
    controller.report_external_failure(io, error.ConnectionResetByPeer);
    var counter: StreamSignalCounter = .{};
    try controller.attach(io, .{ .context = &counter, .notify = StreamSignalCounter.notify });
    try std.testing.expectEqual(@as(usize, 1), counter.notifications);
    try controller.wait_stream_change(io, 1);
    try controller.wait_change(io, 1);
    _ = try controller.request(io, &.{4}, false);
    try std.testing.expectEqual(error.NoSpaceLeft, controller.external_error(io).?);
    try std.testing.expectEqual(@as(usize, 1), counter.notifications);
    controller.detach(io, &counter);
    try controller.attach(io, .{ .context = &counter, .notify = StreamSignalCounter.notify });
    try std.testing.expectEqual(@as(usize, 2), counter.notifications);
    controller.detach(io, &counter);
}

test "file policy: an acknowledged wake lets a later change wake the same epoch" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 1, 0);
    try controller.enable_streams(io, 1);
    var counter: StreamSignalCounter = .{};
    try controller.attach(io, .{ .context = &counter, .notify = StreamSignalCounter.notify });
    _ = try controller.request(io, &.{4}, false);
    controller.report_external_failure(io, error.NoSpaceLeft);
    try std.testing.expectEqual(@as(usize, 1), counter.notifications);
    controller.acknowledge(io);
    controller.report_external_failure(io, error.NoSpaceLeft);
    try std.testing.expectEqual(@as(usize, 2), counter.notifications);
    controller.detach(io, &counter);
}

fn test_stream_admission() stream_control.Admission {
    return .{
        .geometry = .{
            .file_index = 1,
            .piece_count = 4,
            .offset_bytes = 0,
            .length_bytes = 1,
            .required_first_piece = 2,
            .required_end_piece = 3,
            .urgent_first_piece = 2,
            .urgent_end_piece = 4,
        },
        .now_ms = 0,
    };
}

test "file policy streams: reservations preserve file intent and coalesce epoch notifications" {
    const io = testing_io;
    var policy_streams: StreamStorage = undefined;
    var policy: Controller = .{ .streams_storage = &policy_streams };
    try policy.configure(io, 2, 0);
    try policy.enable_streams(io, 4);
    var counter: StreamSignalCounter = .{};
    const signal: Signal = .{ .context = &counter, .notify = StreamSignalCounter.notify };
    try policy.attach(io, signal);
    var token: u64 = 0;
    for (0..stream_reservations.entries_max) |_|
        token = (try policy.reserve_range(io, test_stream_admission())).token;
    try std.testing.expectEqual(@as(usize, 1), counter.notifications);
    try std.testing.expectError(
        error.StreamReservationLimit,
        policy.reserve_range(io, test_stream_admission()),
    );
    const snapshot = policy.snapshot(io);
    try std.testing.expectEqual(@as(u64, 1), snapshot.requested_generation);
    try std.testing.expectEqual(@as(u64, 0), snapshot.selected_files);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0 }, snapshot.priorities[0..2]);
    policy.detach(io, &counter);
    try policy.attach(io, signal);
    try std.testing.expectEqual(@as(usize, 2), counter.notifications);
    policy.detach(io, &counter);
    const work = (try policy.take_stream_work(io, 0)) orelse return error.TestMissingWork;
    try std.testing.expect(work.policy == null);
    try std.testing.expectEqual(@as(u64, 2), work.stream.reservations.active_mask());
    try policy.stream_applied(io, work.stream.revision);
    const range = try policy.reservation_snapshot(io, token, 1);
    try std.testing.expectEqual(@as(u64, stream_reservations.entries_max + 1), range.applied_revision);
}

const StreamExpiryClock = struct {
    now_ms: i64 = 0,
    sleeps: u32 = 0,
    deadline_ms: i64 = 0,

    fn now(context: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        const self: *StreamExpiryClock = @ptrCast(@alignCast(context.?));
        return .fromNanoseconds(@as(i96, self.now_ms) * std.time.ns_per_ms);
    }

    fn wait(
        context: ?*anyopaque,
        _: *const u32,
        _: u32,
        timeout: Io.Timeout,
    ) Io.Cancelable!void {
        const self: *StreamExpiryClock = @ptrCast(@alignCast(context.?));
        const timestamp = switch (timeout) {
            .deadline => |deadline| deadline,
            else => return error.Canceled,
        };
        self.deadline_ms = timestamp.raw.toMilliseconds();
        self.now_ms = self.deadline_ms;
        self.sleeps += 1;
    }

    fn wake(_: ?*anyopaque, _: *const u32, _: u32) void {}
};

test "file policy streams: idle reservation expiry wakes without another SDK command" {
    var clock: StreamExpiryClock = .{};
    var vtable = testing_io.vtable.*;
    vtable.now = StreamExpiryClock.now;
    vtable.futexWait = StreamExpiryClock.wait;
    vtable.futexWake = StreamExpiryClock.wake;
    const io: Io = .{ .userdata = &clock, .vtable = &vtable };
    var policy_streams: StreamStorage = undefined;
    var policy: Controller = .{ .streams_storage = &policy_streams };
    try policy.configure(io, 2, 0);
    try policy.enable_streams(io, 4);
    var admission = test_stream_admission();
    admission.ttl_ms = 10;
    const reservation = try policy.reserve_range(io, admission);
    const first = (try policy.take_stream_work(io, 0)) orelse return error.TestMissingWork;
    try policy.stream_applied(io, first.stream.revision);
    try policy.wait_stream_change(io, first.stream.revision);
    try std.testing.expectEqual(@as(u32, 1), clock.sleeps);
    try std.testing.expectEqual(@as(i64, 10), clock.deadline_ms);
    const expired = (try policy.take_stream_work(io, 10)) orelse return error.TestMissingWork;
    try std.testing.expectEqual(@as(u64, 0), expired.stream.reservations.active_mask());
    try std.testing.expectEqual(
        @import("stream_reservations.zig").Status.expired,
        (try policy.reservation_snapshot(io, reservation.token, 10)).status,
    );
}

test "file policy controller: transactions and failures cannot complete obsolete generations" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 2, 1);
    try std.testing.expect(!try controller.mark_complete(io, 1));
    const complete: Counters = .{
        .target_bytes = 3,
        .verified_bytes = 3,
        .target_pieces = 1,
        .verified_pieces = 1,
    };
    try controller.update_counts(io, 1, complete);
    try std.testing.expect(try controller.mark_complete(io, 1));
    try std.testing.expect(is_complete(controller.snapshot(io)));
    const generation = try controller.request(io, &.{ 0, 7 }, true);
    try std.testing.expectEqual(@as(u64, 2), generation);
    try std.testing.expect(!try controller.mark_complete(io, 1));
    const update = (try controller.take_update(io)) orelse return error.TestUpdateMissing;
    try std.testing.expectEqual(generation, update.generation);
    try std.testing.expectError(error.FilePolicyBusy, controller.request(io, &.{ 4, 4 }, false));
    const applying = controller.snapshot(io);
    try std.testing.expect(applying.pending and applying.applying);
    try std.testing.expectError(
        error.InvalidFilePolicyGeneration,
        controller.finalize_success(io, 1, .{}),
    );
    try std.testing.expectEqualDeep(applying, controller.snapshot(io));
    try controller.record_storage_report(io, generation, .{
        .created_files = 2,
        .invalidated_pieces = 1,
        .recovered_pieces = 1,
    });
    try controller.finalize_failure(io, generation, error.AccessDenied);
    const failed = controller.snapshot(io);
    try std.testing.expectEqual(complete, failed.counters);
    try std.testing.expectEqual(@as(u64, 1), failed.selected_files);
    try std.testing.expectEqual(@as(u64, 2), failed.created_files);
    try std.testing.expect(failed.failure != null);
    try std.testing.expect(failed.failure.? == error.AccessDenied);
    try std.testing.expect(!is_complete(failed));
    try std.testing.expect(!try controller.mark_complete(io, 1));
    const next = try controller.request(io, &.{ 0, 7 }, true);
    try std.testing.expectEqual(@as(u64, 0), controller.snapshot(io).created_files);
    _ = try controller.take_update(io);
    try controller.finalize_success(io, next, .{ .target_bytes = 2, .target_pieces = 1 });
    try std.testing.expect(!try controller.mark_complete(io, next));
    try controller.update_counts(io, next, .{
        .target_bytes = 2,
        .verified_bytes = 2,
        .target_pieces = 1,
        .verified_pieces = 1,
    });
    try std.testing.expect(try controller.mark_complete(io, next));
    try std.testing.expect(is_complete(controller.snapshot(io)));
}

test "file policy controller: validation exhaustion and resume preserve intents" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try std.testing.expectError(error.FilePolicyNotReady, controller.request(io, &.{4}, false));
    try std.testing.expectError(error.FilePriorityCountMismatch, controller.configure(io, 0, 0));
    try std.testing.expectError(error.TooManyFiles, controller.configure(io, 65, 0));
    try controller.configure(io, 64, @as(u64, 1) << 63);
    const initial = controller.snapshot(io);
    try std.testing.expectEqual(@as(u8, 4), initial.priorities[63]);
    var priorities: [64]u8 = @splat(0);
    priorities[0] = 8;
    try std.testing.expectError(
        error.InvalidFilePriority,
        controller.request(io, &priorities, false),
    );
    try std.testing.expectError(
        error.FilePriorityCountMismatch,
        controller.request(io, &.{4}, false),
    );
    try std.testing.expectError(error.FilePriorityCountMismatch, controller.configure(io, 63, 0));
    try std.testing.expectEqualDeep(initial, controller.snapshot(io));
    priorities[0] = 7;
    _ = try controller.request(io, &priorities, true);
    const pending = controller.snapshot(io);
    try controller.configure(io, 64, std.math.maxInt(u64));
    try std.testing.expectEqualDeep(pending, controller.snapshot(io));
    try std.testing.expectError(error.FilePolicyBusy, controller.request(io, &priorities, true));
    _ = try controller.take_update(io);
    try std.testing.expectError(error.InvalidEngineCounters, controller.finalize_success(io, 2, .{
        .target_bytes = 1,
        .verified_bytes = 2,
    }));
    try controller.finalize_success(io, 2, .{});
    controller.requested_generation = std.math.maxInt(u64);
    const exhausted = controller.snapshot(io);
    try std.testing.expectError(
        error.FilePolicyGenerationExhausted,
        controller.request(io, &priorities, false),
    );
    try std.testing.expectEqualDeep(exhausted, controller.snapshot(io));
    try std.testing.expectEqual(@as(i64, 0), controller.deadline_ms.load(.acquire));
}

test "file policy controller: canceled transaction retains its generation and storage report" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 2, 1);
    const generation = try controller.request(io, &.{ 0, 7 }, false);
    _ = try controller.take_update(io);
    try controller.record_storage_report(io, generation, .{ .created_files = 2 });
    const applying = controller.snapshot(io);
    try std.testing.expectError(
        error.InvalidFilePolicyGeneration,
        controller.record_storage_report(io, generation + 1, .{}),
    );
    try std.testing.expectEqualDeep(applying, controller.snapshot(io));
    try controller.finalize_failure(io, generation, error.Canceled);
    try controller.retry_cancelled(io);
    const retry = controller.snapshot(io);
    try std.testing.expect(retry.pending and !retry.applying and retry.failure == null);
    try std.testing.expectEqual(generation, retry.requested_generation);
    try std.testing.expectEqual(@as(u64, 1), retry.applied_generation);
    try std.testing.expectEqual(@as(u64, 2), retry.created_files);
    try controller.retry_cancelled(io);
    try std.testing.expectEqualDeep(retry, controller.snapshot(io));
    _ = try controller.take_update(io);
    try controller.finalize_failure(io, generation, error.NoSpaceLeft);
    const failed = controller.snapshot(io);
    try controller.retry_cancelled(io);
    try std.testing.expectEqualDeep(failed, controller.snapshot(io));
    controller.report_external_failure(io, error.AccessDenied);
    try controller.retry_failed(io);
    const retried = controller.snapshot(io);
    try std.testing.expect(retried.pending and !retried.applying and retried.failure == null);
    try std.testing.expectEqual(generation, retried.requested_generation);
    try std.testing.expectEqual(@as(?anyerror, null), controller.external_error(io));
    try controller.retry_failed(io);
    try std.testing.expectEqualDeep(retried, controller.snapshot(io));
}

const WaitProbe = struct {
    controller: *Controller,
    generation: u64,

    fn run(self: WaitProbe, io: Io) !void {
        try self.controller.wait_change(io, self.generation);
    }
};

fn wait_for_waiter(controller: *Controller, io: Io) !void {
    for (0..500) |_| {
        controller.mutex.lockUncancelable(io);
        const waiting = controller.waiting;
        controller.mutex.unlock(io);
        if (waiting) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestWaiterMissing;
}

test "file policy controller: idle waiter wakes and cancellation joins safely" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 1, 1);
    var future = try io.concurrent(WaitProbe.run, .{ WaitProbe{
        .controller = &controller,
        .generation = 1,
    }, io });
    defer future.cancel(io) catch {};
    try wait_for_waiter(&controller, io);
    try std.testing.expectError(error.FilePolicyBusy, controller.wait_change(io, 1));
    const generation = try controller.request(io, &.{0}, false);
    try future.await(io);
    try std.testing.expect(!controller.waiting);
    _ = try controller.take_update(io);
    try controller.finalize_success(io, generation, .{});
    var canceled = try io.concurrent(WaitProbe.run, .{ WaitProbe{
        .controller = &controller,
        .generation = generation,
    }, io });
    defer canceled.cancel(io) catch {};
    try wait_for_waiter(&controller, io);
    try std.testing.expectError(error.Canceled, canceled.cancel(io));
    try std.testing.expect(!controller.waiting);
    try std.testing.expectError(error.InvalidFilePolicyGeneration, controller.wait_change(io, 3));
    _ = try controller.request(io, &.{4}, false);
    try controller.wait_change(io, generation);
}

const SignalProbe = struct {
    calls: std.atomic.Value(u32) = .init(0),
    entered: Io.Event = .unset,
    release: Io.Event = .unset,
    blocked: bool = false,

    fn notify(context: *anyopaque, io: Io) void {
        const self: *SignalProbe = @ptrCast(@alignCast(context));
        _ = self.calls.fetchAdd(1, .acq_rel);
        self.entered.set(io);
        if (self.blocked) self.release.waitUncancelable(io);
    }
};

const DetachProbe = struct {
    controller: *Controller,
    context: *anyopaque,
    done: std.atomic.Value(bool) = .init(false),

    fn run(self: *DetachProbe, io: Io) void {
        self.controller.detach(io, self.context);
        self.done.store(true, .release);
    }
};

fn request_one(controller: *Controller, io: Io) !u64 {
    return controller.request(io, &.{7}, false);
}

test "file policy controller: detach waits for borrowed signal completion" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 1, 1);
    var probe: SignalProbe = .{ .blocked = true };
    const signal: Signal = .{ .context = &probe, .notify = SignalProbe.notify };
    try controller.attach(io, signal);
    var future = try io.concurrent(request_one, .{ &controller, io });
    defer {
        probe.release.set(io);
        _ = future.cancel(io) catch {};
    }
    try probe.entered.wait(io);
    var detacher: DetachProbe = .{ .controller = &controller, .context = &probe };
    var detached = try io.concurrent(DetachProbe.run, .{ &detacher, io });
    defer {
        probe.release.set(io);
        detached.cancel(io);
    }
    try io.sleep(.fromMilliseconds(5), .awake);
    try std.testing.expect(!detacher.done.load(.acquire));
    probe.release.set(io);
    const generation = try future.await(io);
    detached.await(io);
    try std.testing.expect(detacher.done.load(.acquire));
    probe.blocked = false;
    try controller.attach(io, signal);
    try controller.attach(io, signal);
    try std.testing.expectEqual(@as(u32, 2), probe.calls.load(.acquire));
    controller.detach(io, &probe);
    _ = try controller.take_update(io);
    try controller.finalize_success(io, generation, .{});
    _ = try controller.request(io, &.{4}, false);
    try std.testing.expectEqual(@as(u32, 2), probe.calls.load(.acquire));
}

const Model = struct {
    requested: u64 = 1,
    applied: u64 = 1,
    completed: u64 = 0,
    priorities: [4]u8 = @splat(4),
    applied_priorities: [4]u8 = @splat(4),
    pending: bool = false,
    applying: bool = false,
    failure: bool = false,
};

test "file policy controller: seeded transaction model preserves rejected and obsolete intents" {
    try std.testing.fuzz({}, fuzz_controller, .{});
    var random = std.Random.Xoshiro256.init(0xf11e_5011_cafe_4101);
    var input: [1024]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_controller({}, &smith);
    }
}

fn fuzz_controller(_: void, smith: *std.testing.Smith) !void {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 4, 15);
    try controller.update_counts(io, 1, .{});
    var model: Model = .{};
    for (0..64) |_| {
        switch (smith.index(5)) {
            0 => try model_request(&controller, &model, smith),
            1 => {
                if (model.applying) {
                    try std.testing.expectError(error.FilePolicyBusy, controller.take_update(io));
                } else if (model.pending) {
                    try std.testing.expect((try controller.take_update(io)) != null);
                    model.pending = false;
                    model.applying = true;
                } else try std.testing.expect((try controller.take_update(io)) == null);
            },
            2, 3 => |action| {
                const generation = model.requested + @intFromBool(smith.value(bool));
                if (!model.applying or generation != model.requested) {
                    try std.testing.expectError(
                        error.InvalidFilePolicyGeneration,
                        controller.finalize_success(io, generation, .{}),
                    );
                } else {
                    if (action == 2) {
                        try controller.finalize_success(io, generation, .{});
                        model.applied = generation;
                        model.applied_priorities = model.priorities;
                    } else try controller.finalize_failure(io, generation, error.AccessDenied);
                    model.applying = false;
                    model.failure = action == 3;
                }
            },
            else => {
                const expected = model.applied == model.requested and !model.pending and
                    !model.applying and !model.failure;
                try std.testing.expectEqual(
                    expected,
                    try controller.mark_complete(io, model.applied),
                );
                if (expected) model.completed = model.applied;
            },
        }
        const actual = controller.snapshot(io);
        try std.testing.expectEqual(model.requested, actual.requested_generation);
        try std.testing.expectEqual(model.applied, actual.applied_generation);
        try std.testing.expectEqual(model.completed, actual.completed_generation);
        try std.testing.expectEqual(model.pending or model.applying, actual.pending);
        try std.testing.expectEqual(model.applying, actual.applying);
        try std.testing.expectEqual(model.failure, actual.failure != null);
        try std.testing.expectEqualSlices(u8, &model.priorities, actual.priorities[0..4]);
        try std.testing.expectEqualSlices(
            u8,
            &model.applied_priorities,
            actual.applied_priorities[0..4],
        );
    }
}

fn model_request(controller: *Controller, model: *Model, smith: *std.testing.Smith) !void {
    const io = testing_io;
    var priorities: [4]u8 = undefined;
    var invalid = false;
    for (&priorities) |*priority| {
        priority.* = @intCast(smith.index(9));
        invalid = invalid or priority.* > 7;
    }
    const before = controller.snapshot(io);
    if (invalid) {
        try std.testing.expectError(
            error.InvalidFilePriority,
            controller.request(io, &priorities, false),
        );
    } else if (model.pending or model.applying) {
        try std.testing.expectError(
            error.FilePolicyBusy,
            controller.request(io, &priorities, false),
        );
    } else {
        model.requested += 1;
        model.priorities = priorities;
        model.pending = true;
        model.failure = false;
        try std.testing.expectEqual(
            model.requested,
            try controller.request(io, &priorities, false),
        );
        return;
    }
    try std.testing.expectEqualDeep(before, controller.snapshot(io));
}

test "file policy: a resume scan invalidation withdraws an earlier completion" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 1, 1);
    try controller.update_counts(io, 1, .{
        .target_bytes = 1,
        .verified_bytes = 1,
        .target_pieces = 1,
        .verified_pieces = 1,
    });
    try std.testing.expect(try controller.mark_complete(io, 1));
    try std.testing.expect(is_complete(controller.snapshot(io)));
    try controller.update_counts(io, 1, .{ .target_bytes = 1, .target_pieces = 1 });
    try std.testing.expect(!is_complete(controller.snapshot(io)));
}

test "file policy: resume invalidates empty completion without changing its intent" {
    const io = testing_io;
    var controller_streams: StreamStorage = undefined;
    var controller: Controller = .{ .streams_storage = &controller_streams };
    try controller.configure(io, 1, 0);
    try controller.update_counts(io, 1, .{});
    try std.testing.expect(try controller.mark_complete(io, 1));
    controller.invalidate_completion(io);
    const snapshot = controller.snapshot(io);
    try std.testing.expect(!is_complete(snapshot));
    try std.testing.expectEqual(@as(u64, 0), snapshot.completed_generation);
    try std.testing.expectEqual(@as(u64, 1), snapshot.requested_generation);
    try std.testing.expectEqual(@as(u64, 1), snapshot.applied_generation);
    try std.testing.expect(!try controller.mark_complete(io, 1));
    try controller.update_counts(io, 1, .{});
    try std.testing.expect(try controller.mark_complete(io, 1));
}
