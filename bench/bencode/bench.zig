const std = @import("std");
const zigtorrent = @import("zigtorrent");

const bencode = zigtorrent.bencode;

const prng_seed: u64 = 0x7a6967746f727265;
const corpus_dir: []const u8 = "bench/bencode/corpus";
const iterations: usize = 40;
const repetitions: usize = 9;
const warmup_iterations: usize = 5;
const file_read_limit: usize = 64 * 1024 * 1024;

const Corpus = struct {
    name: []const u8,
    data: []u8,
    nodes_max: usize,
};

fn put_bytes(out: *[]u8, s: []const u8) void {
    @memcpy(out.*[0..s.len], s);
    out.* = out.*[s.len..];
}

fn put_int(out: *[]u8, value: u64) !void {
    var tmp: [24]u8 = undefined;
    const digits = try std.fmt.bufPrint(&tmp, "{d}", .{value});
    put_bytes(out, digits);
}

fn put_str(out: *[]u8, s: []const u8) !void {
    var tmp: [24]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&tmp, "{d}:", .{s.len});
    put_bytes(out, prefix);
    put_bytes(out, s);
}

fn put_random(out: *[]u8, rng: std.Random, len: usize) void {
    var chunk: [4096]u8 = undefined;
    var remaining = len;
    while (remaining > 0) {
        const take = @min(remaining, chunk.len);
        rng.bytes(chunk[0..take]);
        put_bytes(out, chunk[0..take]);
        remaining -= take;
    }
}

fn build_strings_corpus(allocator: std.mem.Allocator, rng: std.Random) !Corpus {
    const strings_count: usize = 50_000;
    const string_len: usize = 100;
    const buf = try allocator.alloc(u8, strings_count * (string_len + 8) + 8);
    var rest: []u8 = buf;

    put_bytes(&rest, "l");
    for (0..strings_count) |_| {
        try put_int(&rest, string_len);
        put_bytes(&rest, ":");
        put_random(&rest, rng, string_len);
    }
    put_bytes(&rest, "e");

    return .{
        .name = "strings_50k",
        .data = buf[0 .. buf.len - rest.len],
        .nodes_max = strings_count + 16,
    };
}

fn build_nodes_corpus(allocator: std.mem.Allocator, rng: std.Random) !Corpus {
    const files_count: usize = 20000;
    const buf = try allocator.alloc(u8, 2 * 1024 * 1024);
    var rest: []u8 = buf;
    var total_size: u64 = 0;

    put_bytes(&rest, "d");
    try put_str(&rest, "announce");
    try put_str(&rest, "http://tracker.example.com/announce");
    try put_str(&rest, "creation date");
    put_bytes(&rest, "i1735689600e");
    try put_str(&rest, "info");
    put_bytes(&rest, "d");
    try put_str(&rest, "files");
    put_bytes(&rest, "l");
    for (0..files_count) |i| {
        put_bytes(&rest, "d");
        try put_str(&rest, "length");
        put_bytes(&rest, "i");
        try put_int(&rest, 1024 + (i % 997));
        put_bytes(&rest, "e");
        try put_str(&rest, "path");
        put_bytes(&rest, "l");
        var fname: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&fname, "file_{d:0>6}.bin", .{i});
        try put_str(&rest, name);
        put_bytes(&rest, "e");
        put_bytes(&rest, "e");
        total_size += 1024 + (i % 997);
    }
    put_bytes(&rest, "e");
    try put_str(&rest, "length");
    put_bytes(&rest, "i");
    try put_int(&rest, total_size);
    put_bytes(&rest, "e");
    try put_str(&rest, "name");
    try put_str(&rest, "bench-nodes-torrent");
    try put_str(&rest, "piece length");
    put_bytes(&rest, "i262144e");
    try put_str(&rest, "pieces");
    put_bytes(&rest, "40:");
    put_random(&rest, rng, 40);
    put_bytes(&rest, "ee");

    return .{
        .name = "nodes_20k_files",
        .data = buf[0 .. buf.len - rest.len],
        .nodes_max = 300_000,
    };
}

fn bench_written(allocator: std.mem.Allocator, io: std.Io, corpus: Corpus) !u64 {
    const dir = std.Io.Dir.cwd();
    try dir.createDirPath(io, corpus_dir);
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.bencode", .{ corpus_dir, corpus.name });
    defer allocator.free(path);
    try dir.writeFile(io, .{ .sub_path = path, .data = corpus.data });
    return bench_corpus(allocator, io, .{
        .name = path,
        .data = corpus.data,
        .nodes_max = corpus.nodes_max,
    });
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.arena.allocator();

    var prng_state = std.Random.DefaultPrng.init(prng_seed);
    const rng = prng_state.random();

    var checksum: u64 = 0;
    checksum +%= try bench_written(allocator, io, try build_strings_corpus(allocator, rng));
    checksum +%= try bench_written(allocator, io, try build_nodes_corpus(allocator, rng));

    const args = try init.minimal.args.toSlice(allocator);
    const dir = std.Io.Dir.cwd();
    for (args[1..]) |path| {
        const data = try dir.readFileAlloc(io, path, allocator, .limited(file_read_limit));
        checksum +%= try bench_corpus(allocator, io, .{
            .name = path,
            .data = data,
            .nodes_max = data.len / 2 + 4096,
        });
    }
    std.debug.print("zig checksum={d}\n", .{checksum});
}

fn bench_corpus(allocator: std.mem.Allocator, io: std.Io, corpus: Corpus) !u64 {
    const buffer = try allocator.alloc(bencode.Node, corpus.nodes_max);
    var checksum: u64 = 0;
    var nodes_last: usize = 0;
    var diagnostic: ?bencode.Diagnostic = null;

    for (0..warmup_iterations) |_| {
        const tree = try bencode.parse_with_buffer(corpus.data, buffer, .{});
        checksum +%= tree.root().?.child_count;
    }

    var rep_ns: [repetitions]i96 = undefined;
    for (0..repetitions) |rep| {
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..iterations) |_| {
            const tree = bencode.parse_with_buffer(corpus.data, buffer, .{ .diagnostic = &diagnostic }) catch |err| {
                std.debug.print("parse error {any} at offset {d} on {s}\n", .{
                    err,
                    if (diagnostic) |d| d.offset else 0,
                    corpus.name,
                });
                return err;
            };
            checksum +%= tree.root().?.child_count;
            checksum +%= tree.nodes.len;
            nodes_last = tree.nodes.len;
            std.mem.doNotOptimizeAway(tree);
        }
        rep_ns[rep] = start.untilNow(io, .awake).nanoseconds;
    }

    std.mem.sort(i96, &rep_ns, {}, std.sort.asc(i96));
    const median_ns: f64 = @floatFromInt(rep_ns[repetitions / 2]);
    const total_bytes: f64 = @floatFromInt(corpus.data.len * iterations);
    const total_nodes: f64 = @floatFromInt(nodes_last * iterations);
    const mb_s = total_bytes / median_ns * 1000.0;
    const nodes_per_s = total_nodes / median_ns * 1e9;

    std.debug.print(
        "zig corpus={s} source_len={d} iterations={d} median_ms={d:.3} MB/s={d:.1} nodes/s={d:.0}\n",
        .{ corpus.name, corpus.data.len, iterations, median_ns / 1e6, mb_s, nodes_per_s },
    );
    return checksum;
}
