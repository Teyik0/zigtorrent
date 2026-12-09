const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const lazy_memory = @import("../io/lazy_memory.zig");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const files = @import("../torrent/create_files.zig");
const tiers = @import("../tracker/tiers.zig");
const tracker_url = @import("../tracker/url.zig");
const creator = @import("../torrent/create.zig");

pub const input_bytes_max = files.path_bytes_max + creator.comment_bytes_max +
    creator.created_by_bytes_max +
    tiers.trackers_max * tracker_url.url_bytes_max;

pub const Job = struct {
    generation: u32 = 0,
    active: bool = false,
    future: ?Io.Future(void) = null,
    done: std.atomic.Value(bool) = .init(false),
    failure: ?anyerror = null,
    options: ?files.Options = null,
    input: [input_bytes_max]u8 = undefined,
    workspace: files.Workspace = .{},
    output: [files.output_bytes_max]u8 = undefined,
    output_length: usize = 0,

    pub fn start(self: *Job, io: Io, options: files.Options) !u32 {
        if (self.active) return error.CreationBusy;
        if (self.generation == std.math.maxInt(u32) - 1) return error.GenerationExhausted;
        _ = try files.validate(options, .{ .workspace = &self.workspace, .output = &self.output });
        try self.validate_borrows(options);
        self.options = try self.copy_options(options);
        errdefer self.options = null;
        self.done.store(false, .release);
        self.failure = null;
        self.output_length = 0;
        self.future = try io.concurrent(run, .{ self, io });
        self.generation += 1;
        self.active = true;
        return self.generation;
    }

    pub fn poll(self: *Job, io: Io, id: u32) !?[]const u8 {
        try self.validate_id(id);
        if (!self.done.load(.acquire)) return null;
        if (self.future) |*future| future.await(io);
        self.future = null;
        self.options = null;
        if (self.failure) |failure| {
            self.active = false;
            return failure;
        }
        return self.output[0..self.output_length];
    }

    pub fn release(self: *Job, io: Io, id: u32) !void {
        try self.validate_id(id);
        self.close(io);
    }

    pub fn close(self: *Job, io: Io) void {
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.active = false;
        self.options = null;
        self.output_length = 0;
        self.done.store(false, .release);
    }

    fn validate_id(self: *const Job, id: u32) !void {
        if (!self.active or id == 0 or id != self.generation) return error.InvalidCreationJob;
    }

    fn run(self: *Job, io: Io) void {
        defer self.done.store(true, .release);
        const options = self.options orelse {
            self.failure = error.InvalidCreationJob;
            return;
        };
        const bytes = files.create_bytes(io, options, .{
            .workspace = &self.workspace,
            .output = &self.output,
        }) catch |err| {
            self.failure = err;
            return;
        };
        self.output_length = bytes.len;
    }

    fn copy_options(self: *Job, options: files.Options) !files.Options {
        var offset: usize = 0;
        var result: files.Options = .{
            .path = try self.copy_text(options.path, &offset),
            .piece_length_bytes = options.piece_length_bytes,
            .comment = try self.copy_text(options.comment, &offset),
            .created_by = try self.copy_text(options.created_by, &offset),
            .private_torrent = options.private_torrent,
            .align_files = options.align_files,
            .version = options.version,
        };
        for (options.catalog.entries[0..options.catalog.len]) |entry|
            try result.catalog.append(try self.copy_text(entry.url, &offset), entry.tier);
        return result;
    }

    fn copy_text(self: *Job, bytes: []const u8, offset: *usize) ![]const u8 {
        if (bytes.len > self.input.len - offset.*) return error.InputTooLarge;
        const position = offset.*;
        @memcpy(self.input[position..][0..bytes.len], bytes);
        offset.* += bytes.len;
        return self.input[position..offset.*];
    }

    fn validate_borrows(self: *const Job, options: files.Options) !void {
        const destination = std.mem.asBytes(self);
        for ([_][]const u8{ options.path, options.comment, options.created_by }) |bytes|
            if (overlap(bytes, destination)) return error.OverlappingBuffers;
        for (options.catalog.entries[0..options.catalog.len]) |entry|
            if (overlap(entry.url, destination)) return error.OverlappingBuffers;
    }
};

pub const jobs_default = 4;
pub const jobs_max = 16;

pub const PoolOptions = struct {
    jobs: u32 = jobs_default,
    memory: ?files.MemoryOptions = null,
};

pub const Pool = struct {
    jobs: []Job = &.{},
    memories: []files.Memory = &.{},
    jobs_ready: u32 = 0,
    next_id: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, options: PoolOptions) !Pool {
        if (options.jobs == 0 or options.jobs > jobs_max) return error.InvalidCapacity;
        const jobs = try lazy_memory.alloc(allocator, Job, options.jobs);
        errdefer lazy_memory.free(allocator, jobs);
        const memory_options = options.memory orelse return .{ .jobs = jobs };
        const memories = try lazy_memory.alloc(allocator, files.Memory, options.jobs);
        errdefer lazy_memory.free(allocator, memories);
        var initialized: usize = 0;
        errdefer for (memories[0..initialized]) |*memory| memory.deinit(allocator);
        for (memories) |*memory| {
            memory.* = try files.Memory.init(allocator, memory_options);
            initialized += 1;
        }
        return .{ .jobs = jobs, .memories = memories };
    }

    pub fn deinit(self: *Pool, allocator: std.mem.Allocator, io: Io) void {
        self.close(io);
        for (self.ready_jobs()) |*job| job.workspace.memory = null;
        for (self.memories) |*memory| memory.deinit(allocator);
        if (self.memories.len != 0) lazy_memory.free(allocator, self.memories);
        if (self.jobs.len != 0) lazy_memory.free(allocator, self.jobs);
        self.* = .{};
    }

    pub fn start(self: *Pool, io: Io, options: files.Options) !u32 {
        if (self.next_id >= std.math.maxInt(u32) - 1) return error.GenerationExhausted;
        const job = self.idle() orelse return error.CreationBusy;
        job.generation = self.next_id;
        const id = try job.start(io, options);
        self.next_id = id;
        return id;
    }

    pub fn poll(self: *Pool, io: Io, id: u32) !?[]const u8 {
        return (try self.find(id)).poll(io, id);
    }

    pub fn release(self: *Pool, io: Io, id: u32) !void {
        try (try self.find(id)).release(io, id);
    }

    pub fn close_job(self: *Pool, io: Io, id: u32) void {
        const job = self.find(id) catch return;
        job.close(io);
    }

    pub fn close(self: *Pool, io: Io) void {
        for (self.ready_jobs()) |*job| job.close(io);
    }

    pub fn running(self: *const Pool) u32 {
        var count: u32 = 0;
        for (self.jobs[0..self.jobs_ready]) |job| count += @intFromBool(job.active);
        return count;
    }

    pub fn idle(self: *Pool) ?*Job {
        for (self.ready_jobs()) |*job| if (!job.active) return job;
        if (self.jobs_ready == self.jobs.len) return null;
        const job = &self.jobs[self.jobs_ready];
        in_place.assign_defaults(Job, job);
        if (self.memories.len != 0) job.workspace.attach(self.memories[self.jobs_ready]);
        self.jobs_ready += 1;
        return job;
    }

    fn ready_jobs(self: *Pool) []Job {
        return self.jobs[0..self.jobs_ready];
    }

    fn find(self: *Pool, id: u32) !*Job {
        if (id == 0) return error.InvalidCreationJob;
        for (self.ready_jobs()) |*job| if (job.active and job.generation == id) return job;
        return error.InvalidCreationJob;
    }
};

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left = @intFromPtr(first.ptr);
    const right = @intFromPtr(second.ptr);
    return if (left >= right) left - right < second.len else right - left < first.len;
}

const Runtime = @import("../io/runtime.zig").Runtime;
const bencode = @import("../bencode.zig");

const TestRuntime = struct {
    runtime: Runtime = undefined,
    vtable: Io.VTable = undefined,
    entered: Io.Event = .unset,
    blocked: Io.Event = .unset,
    reject_reads: bool = false,

    fn init(self: *TestRuntime) !void {
        try self.runtime.init();
        self.vtable = self.runtime.io().vtable.*;
        self.vtable.fileReadPositional = blocked_read;
    }

    fn blocked_io(self: *TestRuntime) Io {
        return .{ .userdata = self.runtime.io().userdata, .vtable = &self.vtable };
    }

    fn blocked_read(
        context: ?*anyopaque,
        _: Io.File,
        _: []const []u8,
        _: u64,
    ) Io.File.ReadPositionalError!usize {
        const threaded: *Io.Threaded = @ptrCast(@alignCast(context.?));
        const runtime: *Runtime = @alignCast(@fieldParentPtr("threaded", threaded));
        const self: *TestRuntime = @alignCast(@fieldParentPtr("runtime", runtime));
        const io = runtime.io();
        self.entered.set(io);
        if (self.reject_reads) return error.Unexpected;
        try self.blocked.wait(io);
        return error.Canceled;
    }
};

const TestFixture = struct {
    runtime: *TestRuntime,
    job: *Job,
    temporary: std.testing.TmpDir,
    path: [files.path_bytes_max]u8 = undefined,
    path_length: usize = 0,

    fn init() !TestFixture {
        var self: TestFixture = .{
            .runtime = try std.testing.allocator.create(TestRuntime),
            .job = undefined,
            .temporary = std.testing.tmpDir(.{}),
        };
        errdefer std.testing.allocator.destroy(self.runtime);
        errdefer self.temporary.cleanup();
        in_place.assign_defaults(@TypeOf(self.runtime.*), self.runtime);
        try self.runtime.init();
        errdefer self.runtime.runtime.deinit();
        self.job = try std.testing.allocator.create(Job);
        errdefer std.testing.allocator.destroy(self.job);
        in_place.assign_defaults(@TypeOf(self.job.*), self.job);
        try self.temporary.dir.writeFile(testing_io, .{ .sub_path = "sample", .data = "abc" });
        self.path_length = try self.temporary.dir.realPathFile(
            testing_io,
            "sample",
            &self.path,
        );
        return self;
    }

    fn deinit(self: *TestFixture) void {
        self.job.close(self.runtime.runtime.io());
        self.runtime.runtime.deinit();
        std.testing.allocator.destroy(self.runtime);
        std.testing.allocator.destroy(self.job);
        self.temporary.cleanup();
    }

    fn options(self: *const TestFixture) files.Options {
        return .{ .path = self.path[0..self.path_length] };
    }

    fn wait(self: *TestFixture, id: u32) ![]const u8 {
        const io = self.runtime.runtime.io();
        for (0..2000) |_| {
            if (try self.job.poll(io, id)) |bytes| return bytes;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.Timeout;
    }

    fn balanced(self: *TestFixture) !void {
        try self.runtime.runtime.quiesce();
        const snapshot = self.runtime.runtime.pool.snapshot();
        try std.testing.expectEqual(@as(u32, 0), snapshot.used);
        try std.testing.expectEqual(@as(usize, 0), snapshot.denied);
        try std.testing.expectEqual(snapshot.calls, snapshot.releases);
    }
};

test "creation job: fixed worker owns borrowed input and retains completed output until release" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = fixture.runtime.runtime.io();
    var comment = [_]u8{ 'a', 'b', 'c' };
    var creator_name = [_]u8{ 'T', 'o', 'f', 'u' };
    var url = "https://tracker.example/announce".*;
    var options = fixture.options();
    options.comment = &comment;
    options.created_by = &creator_name;
    try options.catalog.append(&url, 0);
    const id = try fixture.job.start(io, options);
    @memset(fixture.path[0..fixture.path_length], 0);
    @memset(&comment, 0);
    @memset(&creator_name, 0);
    @memset(&url, 0);
    try std.testing.expectError(error.CreationBusy, fixture.job.start(io, options));
    const bytes = try fixture.wait(id);
    var nodes: [128]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(bytes, &nodes, .{});
    const stored_comment = tree.get_node(tree.get(tree.root_index, "comment").?).?.data.string;
    const stored_creator = tree.get_node(tree.get(tree.root_index, "created by").?).?.data.string;
    try std.testing.expectEqualStrings("abc", tree.bytes(stored_comment).?);
    try std.testing.expectEqualStrings("Tofu", tree.bytes(stored_creator).?);
    const catalogue = try tiers.Catalog.init(.{
        .source = bytes,
        .files = &.{},
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{},
        .length_bytes = 0,
        .piece_length_bytes = 0,
        .info_hash = @splat(0),
    }, &nodes);
    try std.testing.expectEqualStrings(
        "https://tracker.example/announce",
        catalogue.entries[0].url,
    );
    try std.testing.expectEqualSlices(u8, bytes, (try fixture.job.poll(io, id)).?);
    try std.testing.expectError(error.CreationBusy, fixture.job.start(io, options));
    try fixture.job.release(io, id);
    try std.testing.expectError(error.InvalidCreationJob, fixture.job.poll(io, id));
    try std.testing.expectEqual(@as(usize, 0), fixture.job.workspace.storage.count);
    try fixture.balanced();
}

test "creation job: close cancels a blocked source read and leaves warmed workers reusable" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = fixture.runtime.runtime.io();
    const id = try fixture.job.start(fixture.runtime.blocked_io(), fixture.options());
    try fixture.runtime.entered.waitTimeout(io, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
    });
    fixture.job.close(io);
    try std.testing.expectError(error.InvalidCreationJob, fixture.job.poll(io, id));
    try std.testing.expectEqual(@as(usize, 0), fixture.job.workspace.depth);
    try std.testing.expectEqual(@as(usize, 0), fixture.job.workspace.storage.count);
    const replacement = try fixture.job.start(io, fixture.options());
    try std.testing.expect(replacement != id);
    _ = try fixture.wait(replacement);
    try fixture.job.release(io, replacement);
    try fixture.balanced();
}

test "creation job: invalid admission and asynchronous failures preserve generation and reuse" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = fixture.runtime.runtime.io();
    try std.testing.expectError(error.InvalidPath, fixture.job.start(io, .{ .path = "relative" }));
    try std.testing.expectEqual(@as(u32, 0), fixture.job.generation);
    var missing_path: [files.path_bytes_max]u8 = undefined;
    const missing = try std.fmt.bufPrint(&missing_path, "{s}.missing", .{fixture.options().path});
    const id = try fixture.job.start(io, .{ .path = missing });
    try std.testing.expectError(error.FileNotFound, fixture.wait(id));
    try std.testing.expect(!fixture.job.active);
    try std.testing.expectError(error.InvalidCreationJob, fixture.job.release(io, id));
    const replacement = try fixture.job.start(io, fixture.options());
    _ = try fixture.wait(replacement);
    try fixture.job.release(io, replacement);
    fixture.job.generation = std.math.maxInt(u32) - 1;
    try std.testing.expectError(
        error.GenerationExhausted,
        fixture.job.start(io, fixture.options()),
    );
    try fixture.balanced();
}

const HoldWorkers = struct {
    count: std.atomic.Value(u32) = .init(0),
    ready: Io.Event = .unset,
    release: Io.Event = .unset,

    fn run(io: Io, self: *HoldWorkers) void {
        const maximum = @import("../io/runtime.zig").tasks_max;
        if (self.count.fetchAdd(1, .acq_rel) + 1 == maximum) self.ready.set(io);
        self.release.wait(io) catch {};
    }
};

test "creation job: worker saturation rejects admission without consuming an id" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = fixture.runtime.runtime.io();
    var hold: HoldWorkers = .{};
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..@import("../io/runtime.zig").tasks_max) |_|
        try group.concurrent(io, HoldWorkers.run, .{ io, &hold });
    try hold.ready.wait(io);
    try std.testing.expectError(
        error.ConcurrencyUnavailable,
        fixture.job.start(io, fixture.options()),
    );
    try std.testing.expect(!fixture.job.active);
    try std.testing.expect(fixture.job.options == null);
    try std.testing.expect(fixture.job.future == null);
    try std.testing.expectEqual(@as(u32, 0), fixture.job.generation);
    hold.release.set(io);
    try group.await(io);
    try fixture.runtime.runtime.quiesce();
    const id = try fixture.job.start(io, fixture.options());
    _ = try fixture.wait(id);
    try fixture.job.release(io, id);
    try fixture.balanced();
}

test "creation files: insufficient metadata capacity rejects before reading source data" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    fixture.runtime.reject_reads = true;
    var output: [1]u8 = undefined;
    try std.testing.expectError(error.WriteFailed, files.create(
        fixture.runtime.blocked_io(),
        fixture.options(),
        .{ .workspace = &fixture.job.workspace, .output = &output },
    ));
    try std.testing.expect(!fixture.runtime.entered.isSet());
    try fixture.balanced();
}

test "creation pool: concurrent jobs beyond one and busy admission without losing ids" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = fixture.runtime.runtime.io();
    var pool = try Pool.init(std.testing.allocator, .{ .jobs = jobs_default });
    defer pool.deinit(std.testing.allocator, io);
    try std.testing.expectEqual(@as(u32, 0), pool.jobs_ready);
    var ids: [jobs_default]u32 = undefined;
    for (&ids) |*id| id.* = try pool.start(io, fixture.options());
    try std.testing.expectEqual(@as(u32, jobs_default), pool.jobs_ready);
    try std.testing.expectEqual(@as(u32, jobs_default), pool.running());
    try std.testing.expectError(error.CreationBusy, pool.start(io, fixture.options()));
    for (ids, 0..) |id, index| {
        try std.testing.expectEqual(@as(u32, @intCast(index + 1)), id);
        var bytes: ?[]const u8 = null;
        for (0..2000) |_| {
            bytes = try pool.poll(io, id);
            if (bytes != null) break;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        try std.testing.expect(bytes != null);
        pool.close_job(io, id);
        try std.testing.expectError(error.InvalidCreationJob, pool.poll(io, id));
    }
    const replacement = try pool.start(io, fixture.options());
    try std.testing.expectEqual(@as(u32, jobs_default + 1), replacement);
    try pool.release(io, replacement);
    try std.testing.expectError(error.InvalidCapacity, Pool.init(std.testing.allocator, .{
        .jobs = jobs_max + 1,
    }));
    try fixture.balanced();
}

test "creation job: v2 and hybrid versions produce v2 metadata from a directory" {
    var fixture = try TestFixture.init();
    defer fixture.deinit();
    const io = fixture.runtime.runtime.io();
    for ([_]files.Version{ .v2, .hybrid }) |version| {
        var options = fixture.options();
        options.version = version;
        const id = try fixture.job.start(io, options);
        const bytes = try fixture.wait(id);
        try std.testing.expect(std.mem.indexOf(u8, bytes, "12:meta versioni2e") != null);
        const has_pieces = std.mem.indexOf(u8, bytes, "6:pieces") != null;
        try std.testing.expectEqual(version == .hybrid, has_pieces);
        try fixture.job.release(io, id);
    }
    try fixture.balanced();
}
