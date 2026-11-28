const std = @import("std");
const builtin = @import("builtin");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;
const Scheduler = zigtorrent.piece_scheduler.Scheduler;

const pieces_max = 16384;
const repetitions = 3;
const counts = [_]u32{ 4096, 16384 };
const Pattern = enum { one_peer, two_peers, mixed };
const Backend = enum { sequential, rarest, observed };
const Workspace = struct {
    verified: [pieces_max / 8]u8,
    available: [pieces_max / 8]u8,
    rarity: [pieces_max]u8,
};
const Sample = struct { elapsed_ns: u64, checksum: u64 };
const Report = struct {
    times: [repetitions]u64 = undefined,
    checksum: ?u64 = null,

    fn add(self: *Report, index: usize, sample: Sample) !void {
        if (self.checksum) |checksum| {
            if (checksum != sample.checksum) return error.InconsistentSelectionOrder;
        }
        self.checksum = sample.checksum;
        self.times[index] = sample.elapsed_ns;
    }

    fn median(self: Report) u64 {
        var times = self.times;
        std.mem.sort(u64, &times, {}, std.sort.asc(u64));
        return times[repetitions / 2];
    }

    fn maximum(self: Report) u64 {
        return @max(self.times[0], self.times[1], self.times[2]);
    }
};

pub fn main(init: std.process.Init) !void {
    _ = init;
    var runtime: zigtorrent.io_runtime.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    var workspace: Workspace = undefined;
    for (counts) |count| {
        for ([_]Pattern{ .one_peer, .two_peers, .mixed }) |pattern| {
            try compare(runtime.io(), &workspace, count, pattern);
        }
    }
}

fn prepare(workspace: *Workspace, count: u32, pattern: Pattern) void {
    @memset(&workspace.available, 0xff);
    for (workspace.rarity[0..count], 0..) |*value, index| {
        value.* = switch (pattern) {
            .one_peer => 1,
            .two_peers => 2,
            .mixed => if (index % 3 == 0) 1 else 2,
        };
    }
}

noinline fn measure(
    io: Io,
    workspace: *Workspace,
    count: u32,
    backend: Backend,
    pattern: Pattern,
) !Sample {
    @memset(&workspace.verified, 0);
    var scheduler = try Scheduler.init(count, &workspace.verified);
    const started = Io.Clock.awake.now(io);
    var checksum: u64 = 0xcbf29ce484222325;
    var completed: u32 = 0;
    while (completed < count) : (completed += 1) {
        const selected = switch (backend) {
            .sequential => try scheduler.claim(0, &workspace.available, 0),
            .rarest => try scheduler.claim_rarest(0, &workspace.available, 0, &workspace.rarity),
            .observed => try scheduler.claim_observed(0, &workspace.available, 0, .{
                .counts = &workspace.rarity,
                .generation = 1,
                .uniform = pattern != .mixed,
            }),
        } orelse return error.IncompleteSelection;
        checksum = (checksum ^ (@as(u64, selected) + 1)) *% 0x100000001b3;
        _ = try scheduler.commit(0, selected);
    }
    const elapsed = Io.Clock.awake.now(io).nanoseconds - started.nanoseconds;
    if (!scheduler.complete() or completed != count) return error.IncompleteSelection;
    if (elapsed < 0 or elapsed > std.math.maxInt(u64)) return error.InvalidElapsedTime;
    return .{ .elapsed_ns = @intCast(elapsed), .checksum = checksum };
}

fn compare(io: Io, workspace: *Workspace, count: u32, pattern: Pattern) !void {
    prepare(workspace, count, pattern);
    var sequential: Report = .{};
    var rarest: Report = .{};
    var observed: Report = .{};
    const order = [_]Backend{ .sequential, .rarest, .observed };
    for (0..repetitions) |index| {
        for (0..order.len) |offset| {
            const backend = order[(index + offset) % order.len];
            const sample = try measure(io, workspace, count, backend, pattern);
            switch (backend) {
                .sequential => try sequential.add(index, sample),
                .rarest => try rarest.add(index, sample),
                .observed => try observed.add(index, sample),
            }
        }
    }
    if (rarest.checksum != observed.checksum) return error.SelectionOrderMismatch;
    try write_report(io, count, pattern, sequential, rarest, observed);
}

fn write_report(
    io: Io,
    count: u32,
    pattern: Pattern,
    sequential: Report,
    rarest: Report,
    observed: Report,
) !void {
    var output: [1024]u8 = undefined;
    var writer = Io.File.stdout().writerStreaming(io, &output);
    try writer.interface.print(
        "{{\"scope\":\"scheduler_claim_commit_only\",\"zig\":\"{s}\"," ++
            "\"os\":\"{s}\",\"arch\":\"{s}\",\"target_cpu_model\":\"{s}\"," ++
            "\"optimize\":\"{s}\",\"pattern\":\"{s}\"," ++
            "\"pieces\":{d},\"repetitions\":{d},\"sequential_median_ns\":{d}," ++
            "\"sequential_max_ns\":{d},\"rarest_median_ns\":{d},\"rarest_max_ns\":{d}," ++
            "\"observed_median_ns\":{d},\"observed_max_ns\":{d}," ++
            "\"sequential_checksum\":\"{x}\",\"rarest_checksum\":\"{x}\"," ++
            "\"observed_checksum\":\"{x}\"}}\n",
        .{
            builtin.zig_version_string,
            @tagName(builtin.os.tag),
            @tagName(builtin.cpu.arch),
            builtin.cpu.model.name,
            @tagName(builtin.mode),
            @tagName(pattern),
            count,
            repetitions,
            sequential.median(),
            sequential.maximum(),
            rarest.median(),
            rarest.maximum(),
            observed.median(),
            observed.maximum(),
            sequential.checksum.?,
            rarest.checksum.?,
            observed.checksum.?,
        },
    );
    try writer.interface.flush();
}
