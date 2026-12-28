const std = @import("std");
const zt = @import("zigtorrent");
const Measure = @import("measure.zig").Measure;
const Io = std.Io;

const Job = struct {
    io: Io,
    torrent: zt.torrent.Torrent,
    options: zt.tcp.Fetch,
    workspace: *zt.utp_download.Workspace,
    progress: zt.transfer_progress.Progress = .{},
    done: std.atomic.Value(bool) = .init(false),

    fn run(self: *Job) !void {
        defer self.done.store(true, .release);
        self.options.progress = &self.progress;
        try zt.utp_download.fetch(self.io, self.torrent, self.options, self.workspace);
    }
};

pub fn main(init: std.process.Init) !void {
    var measure = try Measure.init();
    try measure.record("startup", 0);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 6) return error.InvalidArguments;
    const resume_existing = std.mem.eql(u8, args[1], "resume-utp");
    if (!resume_existing and !std.mem.eql(u8, args[1], "fetch-utp")) {
        return error.InvalidArguments;
    }
    var runtime: zt.io_runtime.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const workspace = try init.arena.allocator().create(zt.utp_download.Workspace);
    var job: Job = .{
        .io = io,
        .torrent = try read_torrent(init.arena.allocator(), io, args[2]),
        .options = .{
            .address = try Io.net.IpAddress.parseLiteral(args[3]),
            .output_path = args[4],
            .timeout_ms = try std.fmt.parseInt(u32, args[5], 10),
            .resume_existing = resume_existing,
        },
        .workspace = workspace,
    };
    var future = try io.concurrent(Job.run, .{&job});
    errdefer future.cancel(io) catch {};
    try observe(&job, &measure);
    try future.await(io);
    try measure.record("completed", job.progress.snapshot().verified_bytes);
    var output: [8192]u8 = undefined;
    var writer = Io.File.stdout().writer(init.io, &output);
    try measure.write(&writer.interface);
}

fn observe(job: *Job, measure: *Measure) !void {
    const deadline = Io.Clock.awake.now(job.io).addDuration(.fromSeconds(65));
    while (!job.done.load(.acquire)) {
        const snapshot = job.progress.snapshot();
        if (Io.Clock.awake.now(job.io).nanoseconds > deadline.nanoseconds) return error.Timeout;
        const phase = switch (snapshot.phase) {
            .completed => "closing",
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
