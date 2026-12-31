const std = @import("std");
const zt = @import("zigtorrent");
const Io = std.Io;
const Stream = zt.utp_stream.Stream;
const Workspace = zt.utp_stream.Workspace;
const Multiplexer = zt.utp_multiplexer.Multiplexer;
const peers_max = 240;
const samples_max = 4096;
const reply_bytes = 64;
const ping_bytes_max = 64 * 1024;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const port = try std.fmt.parseInt(u16, args[2], 10);
    if (std.mem.eql(u8, args[1], "server"))
        return serve(init, port, try std.fmt.parseInt(u32, args[3], 10));
    try Client.run(init, port, .{
        .slow = try std.fmt.parseInt(usize, args[3], 10),
        .period_ms = try std.fmt.parseInt(u32, args[4], 10),
        .ping_bytes = try std.fmt.parseInt(u32, args[5], 10),
        .heavy = try std.fmt.parseInt(usize, args[6], 10),
        .seconds = try std.fmt.parseInt(u32, args[7], 10),
    });
}

fn now_us(io: Io) u64 {
    return @intCast(@divFloor(Io.Clock.awake.now(io).nanoseconds, std.time.ns_per_us));
}

fn serve(init: std.process.Init, port: u16, seconds: u32) !void {
    const allocator = init.arena.allocator();
    var threaded: Io.Threaded = .init(std.heap.smp_allocator, .{});
    const io = threaded.io();
    const storage = try zt.utp_multiplexer.HeapStorage.init(allocator, .{
        .endpoints = 256,
        .pending = 32,
        .tombstones = 32,
        .datagrams = 256 * 32,
    });
    const mux = try allocator.create(Multiplexer);
    mux.* = .{};
    try mux.start(io, .{ .address = .{ .ip4 = .loopback(port) }, .region = storage.region });
    const finish_us = now_us(io) + @as(u64, seconds) * std.time.us_per_s;
    const workspaces = try allocator.alloc(Workspace, peers_max);
    var accepted: usize = 0;
    std.debug.print("ready\n", .{});
    while (now_us(io) < finish_us) {
        const handle = mux.accept(io, finish_us) catch break;
        _ = try io.concurrent(answer, .{ io, handle, &workspaces[accepted], finish_us });
        accepted += 1;
    }
    const usage = std.posix.getrusage(std.posix.rusage.SELF);
    const cpu_ms = usage.utime.sec * 1000 + @divFloor(usage.utime.usec, 1000) +
        usage.stime.sec * 1000 + @divFloor(usage.stime.usec, 1000);
    const counters = mux.snapshot(io);
    std.debug.print("server cpu_ms={d} peak_kib={d} accepted={d} received={d} queue_full={d}\n", .{
        cpu_ms, usage.maxrss, accepted, counters.received, counters.queue_full,
    });
    std.process.exit(0);
}

fn answer(
    io: Io,
    handle: zt.utp_multiplexer.Handle,
    workspace: *Workspace,
    finish_us: u64,
) void {
    answer_all(io, handle, workspace, finish_us) catch {};
}

fn answer_all(
    io: Io,
    handle: zt.utp_multiplexer.Handle,
    workspace: *Workspace,
    finish_us: u64,
) !void {
    var stream = try Stream.from_multiplexer(io, handle, .{ .timeout_ms = 60000 }, workspace);
    var head: [4]u8 = undefined;
    try stream.read_all_until(&head, finish_us);
    const ping_bytes = std.mem.readInt(u32, &head, .little);
    var bytes: [ping_bytes_max]u8 = undefined;
    const reply: [reply_bytes]u8 = @splat(1);
    while (true) {
        if (ping_bytes == 0) {
            if (try stream.read_some(&bytes, finish_us) == 0) return;
            continue;
        }
        try stream.read_all_until(bytes[0..ping_bytes], finish_us);
        try stream.write_all_until(&reply, finish_us);
    }
}

const Client = struct {
    const Options = struct {
        slow: usize,
        period_ms: u32,
        ping_bytes: u32,
        heavy: usize,
        seconds: u32,
    };

    const Peer = struct {
        workspace: Workspace,
        stream: Stream,
        samples: [samples_max]u32,
        samples_len: usize,
        bytes: u64,
        failure: ?anyerror,

        fn ping(self: *Peer, io: Io, options: Options, start_us: u64, finish_us: u64) void {
            self.ping_all(io, options, start_us, finish_us) catch |err| {
                if (now_us(io) < finish_us) self.failure = err;
            };
        }

        fn ping_all(self: *Peer, io: Io, o: Options, start_us: u64, finish_us: u64) !void {
            var next_us = start_us;
            var reply: [reply_bytes]u8 = undefined;
            const request: [ping_bytes_max]u8 = @splat(2);
            while (next_us < finish_us and self.samples_len < samples_max) {
                const current_us = now_us(io);
                if (current_us < next_us)
                    try io.sleep(.fromMicroseconds(@intCast(next_us - current_us)), .awake);
                const sent_us = now_us(io);
                try self.stream.write_all_until(request[0..o.ping_bytes], finish_us);
                try self.stream.read_all_until(&reply, finish_us);
                self.samples[self.samples_len] = @intCast(now_us(io) - sent_us);
                self.samples_len += 1;
                next_us += @as(u64, o.period_ms) * 1000;
            }
        }

        fn flood(self: *Peer, io: Io, finish_us: u64) void {
            const block: [16384]u8 = @splat(3);
            while (now_us(io) < finish_us) {
                self.stream.write_all_until(&block, finish_us) catch |err| {
                    if (now_us(io) < finish_us) self.failure = err;
                    return;
                };
                self.bytes += block.len;
            }
        }
    };

    fn run(init: std.process.Init, port: u16, options: Options) !void {
        const allocator = init.arena.allocator();
        var threaded: Io.Threaded = .init(std.heap.smp_allocator, .{});
        const io = threaded.io();
        const count = options.slow + options.heavy;
        const peers = try allocator.alloc(Peer, count);
        for (peers, 0..) |*peer, index| {
            peer.samples_len = 0;
            peer.bytes = 0;
            peer.failure = null;
            peer.stream = try Stream.connect(io, .{
                .address = .{ .ip4 = .loopback(port) },
                .timeout_ms = 60000,
                .connection_finish_us = now_us(io) + 59 * std.time.us_per_s,
            }, &peer.workspace);
            var head: [4]u8 = undefined;
            const bytes = if (index < options.slow) options.ping_bytes else 0;
            std.mem.writeInt(u32, &head, bytes, .little);
            try peer.stream.write_all(&head);
        }
        const start_us = now_us(io) + 200_000;
        const finish_us = start_us + @as(u64, options.seconds) * std.time.us_per_s;
        const period_us = @as(u64, options.period_ms) * 1000;
        var futures: [peers_max]Io.Future(void) = undefined;
        for (peers, 0..) |*peer, index| futures[index] = if (index < options.slow)
            try io.concurrent(Peer.ping, .{
                peer, io, options, start_us + period_us * index / options.slow, finish_us,
            })
        else
            try io.concurrent(Peer.flood, .{ peer, io, finish_us });
        for (futures[0..count]) |*future| future.await(io);
        try report(allocator, peers, options);
        std.process.exit(0);
    }

    fn report(allocator: std.mem.Allocator, peers: []Peer, options: Options) !void {
        var all: std.ArrayList(u32) = .empty;
        var worst_median_us: u32 = 0;
        var bytes: u64 = 0;
        var failed: usize = 0;
        for (peers) |*peer| {
            bytes += peer.bytes;
            if (peer.failure) |err| {
                failed += 1;
                std.debug.print("peer failed: {t}\n", .{err});
            }
            const samples = peer.samples[0..peer.samples_len];
            if (samples.len == 0) continue;
            try all.appendSlice(allocator, samples);
            std.mem.sort(u32, samples, {}, std.sort.asc(u32));
            worst_median_us = @max(worst_median_us, samples[samples.len / 2]);
        }
        const samples = all.items;
        std.mem.sort(u32, samples, {}, std.sort.asc(u32));
        const last = samples.len -| 1;
        std.debug.print("client pings={d} p50={d} p99={d} max={d} worst_peer_p50={d} " ++
            "heavy_mib_s={d:.1} failed={d}\n", .{
            samples.len,     if (samples.len == 0) 0 else samples[last / 2],
            if (samples.len == 0) 0 else samples[last * 99 / 100],
            if (samples.len == 0) 0 else samples[last], worst_median_us,
            @as(f64, @floatFromInt(bytes)) / 1048576 / @as(f64, @floatFromInt(options.seconds)), failed,
        });
    }
};
