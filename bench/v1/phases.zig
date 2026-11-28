const std = @import("std");
const zt = @import("zigtorrent");
const Measure = @import("measure.zig").Measure;
const Io = std.Io;

const Job = struct {
    io: Io,
    torrent: zt.torrent.Torrent,
    storage: zt.storage_files.Storage,
    workspace: *zt.tcp.Workspace,
    address: Io.net.IpAddress,
    progress: zt.transfer_progress.Progress = .{},
    done: std.atomic.Value(bool) = .init(false),

    fn run(self: *Job) !void {
        defer self.done.store(true, .release);
        try zt.tcp.fetch_with_storage(self.io, self.torrent, self.storage, .{
            .address = self.address,
            .timeout_ms = 120000,
            .progress = &self.progress,
        }, self.workspace);
    }
};

pub fn main(init: std.process.Init) !void {
    var measure = try Measure.init();
    try measure.record("startup", 0);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 6 and args.len != 7) return error.InvalidArguments;
    const resume_existing = std.mem.eql(u8, args[1], "resume");
    if (!resume_existing and !std.mem.eql(u8, args[1], "fetch")) return error.InvalidArguments;
    const length = try run_job(init, args, &measure, resume_existing);
    try measure.record("completed", length);
    var output: [8192]u8 = undefined;
    var writer = Io.File.stdout().writer(init.io, &output);
    try measure.write(&writer.interface);
}

fn run_job(
    init: std.process.Init,
    args: []const []const u8,
    measure: *Measure,
    resume_existing: bool,
) !u64 {
    var runtime: zt.io_runtime.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const torrent = try read_torrent(init.arena.allocator(), io, args[2]);
    var workspace: zt.tcp.Workspace = undefined;
    const storage = try zt.storage_files.open(io, torrent, .{
        .path = args[4],
        .resume_existing = resume_existing,
    }, &workspace.storage);
    defer storage.close(io);
    var job: Job = .{
        .io = io,
        .torrent = torrent,
        .storage = storage,
        .workspace = &workspace,
        .address = try Io.net.IpAddress.parseLiteral(args[3]),
    };
    const repeats = if (args.len == 7) try std.fmt.parseInt(u8, args[6], 10) else 1;
    if (repeats == 0 or repeats > 128 or (repeats > 1 and !resume_existing)) {
        return error.InvalidRepeats;
    }
    for (0..repeats) |_| {
        job.done.store(false, .release);
        job.progress.reset();
        try measure.record("verifying", 0);
        var future = try io.concurrent(Job.run, .{&job});
        errdefer future.cancel(io) catch {};
        try observe(&job, measure);
        try future.await(io);
    }
    try measure.record("shutdown", job.progress.snapshot().verified_bytes);
    return torrent.length_bytes;
}

fn observe(job: *Job, measure: *Measure) !void {
    const deadline = Io.Clock.awake.now(job.io).addDuration(.fromSeconds(120));
    while (!job.done.load(.acquire)) {
        const snapshot = job.progress.snapshot();
        if (Io.Clock.awake.now(job.io).nanoseconds > deadline.nanoseconds) return error.Timeout;
        const phase = switch (snapshot.phase) {
            .discovering => "verifying",
            .completed => "flushing",
            else => @tagName(snapshot.phase),
        };
        try measure.record(phase, snapshot.verified_bytes);
        try job.io.sleep(.fromMilliseconds(10), .awake);
    }
}

fn read_torrent(allocator: std.mem.Allocator, io: Io, path: []const u8) !zt.torrent.Torrent {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const source = try reader.interface.allocRemaining(allocator, .limited(1 << 20));
    const capacity = @min(source.len / 2 + 2, 65536);
    return zt.torrent.parse(source, .{
        .nodes = try allocator.alloc(zt.bencode.Node, capacity),
        .files = try allocator.alloc(zt.torrent.File, capacity),
        .path_components = try allocator.alloc(zt.bencode.Span, capacity),
    });
}
