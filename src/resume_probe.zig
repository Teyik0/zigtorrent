const std = @import("std");
const Io = std.Io;
const bencode = @import("bencode.zig");
const resume_data = @import("storage/resume_data.zig");
const v2_metainfo = @import("torrent/metainfo_v2.zig");
const engine_module = @import("session/engine.zig");

const file_bytes_max = 1 << 20;
const pieces_max = 4096;

var input_buffer: [file_bytes_max]u8 = undefined;
var torrent_buffer: [file_bytes_max]u8 = undefined;
var output_buffer: [file_bytes_max]u8 = undefined;
var workspace: resume_data.Workspace = undefined;
var torrent_nodes: [8192]bencode.Node = undefined;
var torrent_files: [64]v2_metainfo.File = undefined;
var torrent_paths: [256]bencode.Span = undefined;
var pieces: [pieces_max]u8 = undefined;
var piece_priority: [pieces_max]u8 = undefined;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buffer: [8192]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &buffer);
    const writer = &stdout.interface;
    if (args.len == 3 and std.mem.eql(u8, args[1], "load")) {
        try load(init.io, args[2], writer);
    } else if (args.len == 5 and std.mem.eql(u8, args[1], "engine")) {
        const options: EngineOptions = .{ .torrent = args[2], .content = args[3], .output = args[4] };
        try engine_write(init.io, std.heap.page_allocator, options);
        try load(init.io, args[4], writer);
    } else if (args.len == 5 and std.mem.eql(u8, args[1], "write")) {
        try write(init.io, .{ .torrent = args[2], .save_path = args[3], .output = args[4] });
        try writer.writeAll("{\"written\":true}\n");
    } else return error.ExpectedLoadPathOrWriteTorrentSavePathOutput;
    try writer.flush();
}

fn read_all(io: Io, path: []const u8, output: []u8) ![]const u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const length = try reader.interface.readSliceShort(output);
    _ = reader.interface.takeByte() catch |err| {
        if (err == error.EndOfStream) return output[0..length];
        return err;
    };
    return error.FileTooLarge;
}

fn load(io: Io, path: []const u8, writer: *Io.Writer) !void {
    const bytes = try read_all(io, path, &input_buffer);
    const data = try resume_data.decode(bytes, &workspace);
    try writer.print("{{\"implementation\":\"zig\",\"file_version\":{d},", .{data.file_version});
    try write_hash(writer, "v1", if (data.info_hash) |hash| &hash else "");
    try write_hash(writer, "v2", if (data.info_hash2) |hash| &hash else "");
    try writer.print("\"name\":\"{s}\",\"has_info\":{},\"trees\":{d},", .{
        data.name, data.info.len != 0, data.trees.len,
    });
    try write_flags(writer, data);
    try write_list(writer, "file_priorities", data.file_priority);
    try write_list(writer, "piece_priorities", data.piece_priority);
    try writer.writeAll("\"trackers\":[");
    for (data.trackers, 0..) |tracker, index| {
        if (index != 0) try writer.writeByte(',');
        try writer.print("[\"{s}\",{d}]", .{ tracker.url, tracker.tier });
    }
    try writer.print("],\"url_seeds\":{d},\"peers\":{d},\"have_pieces\":{d},", .{
        data.url_seeds.len,
        data.peers.len / 6 + data.peers6.len / 18,
        have_count(data),
    });
    try writer.print("\"unfinished\":{d},\"total_uploaded\":{d},\"total_downloaded\":{d},", .{
        data.unfinished.len, data.total_uploaded, data.total_downloaded,
    });
    try writer.print("\"active_time\":{d},\"finished_time\":{d},\"seeding_time\":{d},", .{
        data.active_time_s, data.finished_time_s, data.seeding_time_s,
    });
    try writer.print("\"last_download\":{d},\"last_upload\":{d},", .{
        data.last_download_s, data.last_upload_s,
    });
    try writer.print("\"upload_limit\":{d},\"download_limit\":{d},", .{
        data.upload_rate_limit, data.download_rate_limit,
    });
    try writer.print("\"max_connections\":{d},\"max_uploads\":{d},", .{
        data.max_connections, data.max_uploads,
    });
    try writer.print("\"disable_dht\":{},\"disable_lsd\":{},\"disable_pex\":{},", .{
        data.disable_dht, data.disable_lsd, data.disable_pex,
    });
    try writer.print("\"banned_peers\":{d},\"save_path\":\"{s}\"}}\n", .{
        data.banned_peers.len / 6 + data.banned_peers6.len / 18, data.save_path,
    });
}

fn write_hash(writer: *Io.Writer, name: []const u8, hash: []const u8) !void {
    try writer.print("\"{s}\":\"", .{name});
    for (hash) |byte| try writer.print("{x:0>2}", .{byte});
    try writer.writeAll("\",");
}

fn write_flags(writer: *Io.Writer, data: resume_data.ResumeData) !void {
    try writer.print("\"paused\":{},\"auto_managed\":{},\"upload_mode\":{},", .{
        data.paused, data.auto_managed, data.upload_mode,
    });
    try writer.print("\"share_mode\":{},\"super_seeding\":{},\"seed_mode\":{},", .{
        data.share_mode, data.super_seeding, data.seed_mode,
    });
    try writer.print("\"sequential_download\":{},", .{data.sequential_download});
}

fn write_list(writer: *Io.Writer, name: []const u8, values: []const u8) !void {
    try writer.print("\"{s}\":[", .{name});
    for (values, 0..) |value, index| {
        if (index != 0) try writer.writeByte(',');
        try writer.print("{d}", .{value});
    }
    try writer.writeAll("],");
}

fn have_count(data: resume_data.ResumeData) usize {
    var count: usize = 0;
    if (data.file_version == 1) {
        for (data.pieces) |piece| count += @intFromBool(piece & 1 != 0);
        return count;
    }
    for (data.pieces) |byte| count += @popCount(byte);
    return count;
}

const WriteOptions = struct { torrent: []const u8, save_path: []const u8, output: []const u8 };

fn write(io: Io, options: WriteOptions) !void {
    const source = try read_all(io, options.torrent, &torrent_buffer);
    const torrent = try v2_metainfo.parse(source, .{
        .nodes = &torrent_nodes,
        .files = &torrent_files,
        .path_components = &torrent_paths,
    });
    if (torrent.piece_count < 3 or torrent.piece_count > pieces_max) return error.InvalidFixture;
    const count = torrent.piece_count;
    @memset(pieces[0..count], 0);
    pieces[0] = 1;
    @memset(piece_priority[0..count], 4);
    piece_priority[1] = 7;
    const trackers = [_]resume_data.Tracker{
        .{ .url = "udp://tier0.example:6969/announce", .tier = 0 },
        .{ .url = "http://tier1.example/announce", .tier = 1 },
        .{ .url = "http://tier1b.example/announce", .tier = 1 },
    };
    const seeds = [_][]const u8{"http://seed.example/files/"};
    const unfinished = [_]resume_data.Unfinished{.{ .piece = 2, .bitmask = "\x80" }};
    const data: resume_data.ResumeData = .{
        .info_hash = if (torrent.hybrid) |hybrid| hybrid.info_hash else null,
        .info_hash2 = torrent.info_hash,
        .name = source[torrent.name.start..torrent.name.end],
        .save_path = options.save_path,
        .info = source[torrent.info.start..torrent.info.end],
        .pieces = pieces[0..count],
        .piece_priority = piece_priority[0..count],
        .file_priority = &.{ 4, 1 },
        .trackers = &trackers,
        .url_seeds = &seeds,
        .peers = "\x0a\x00\x00\x01\x1a\xe1",
        .peers6 = "\x20\x01\x0d\xb8" ++ @as([11]u8, @splat(0)) ++ "\x01\x1a\xe2",
        .unfinished = &unfinished,
        .total_uploaded = 1024,
        .total_downloaded = 65536,
        .active_time_s = 3600,
        .finished_time_s = 120,
        .seeding_time_s = 60,
        .added_time_s = 1699000000,
        .completed_time_s = 1699000500,
        .last_download_s = 1699000400,
        .last_upload_s = 1699000450,
        .paused = true,
        .auto_managed = false,
        .super_seeding = true,
        .sequential_download = true,
        .share_mode = true,
        .upload_mode = true,
        .upload_rate_limit = 1000,
        .download_rate_limit = 2000,
        .max_connections = 50,
        .max_uploads = 4,
    };
    const encoded = try resume_data.encode(data, &output_buffer);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = options.output, .data = encoded });
}

const EngineOptions = struct { torrent: []const u8, content: []const u8, output: []const u8 };
const poll_ms = 5;
const polls_max = 6000;

fn engine_write(io: Io, allocator: std.mem.Allocator, options: EngineOptions) !void {
    const source = try read_all(io, options.torrent, &torrent_buffer);
    const input = try engine_input(source, &input_buffer);
    const engine = try allocator.create(engine_module.Engine);
    defer allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{ .network_autostart = false });
    defer engine.deinit();
    const handle = try engine.start_seed(.{
        .torrent = source,
        .source_path = options.content,
        .announce_trackers = false,
        .resume_data = input,
    });
    try wait_seeding(engine, handle);
    const saved = try engine.save_resume_data(handle, &output_buffer);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = options.output, .data = saved });
    try engine.remove(handle);
}

fn wait_seeding(engine: *engine_module.Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.SeedFailed;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn engine_input(source: []const u8, output: []u8) ![]const u8 {
    const torrent = try v2_metainfo.parse(source, .{
        .nodes = &torrent_nodes,
        .files = &torrent_files,
        .path_components = &torrent_paths,
    });
    const trackers = [_]resume_data.Tracker{
        .{ .url = "udp://tier0.example:6969/announce", .tier = 0 },
        .{ .url = "http://tier1.example/announce", .tier = 1 },
    };
    return resume_data.encode(.{
        .info_hash = if (torrent.hybrid) |hybrid| hybrid.info_hash else null,
        .info_hash2 = torrent.info_hash,
        .trackers = &trackers,
        .banned_peers = "\x0a\x00\x00\x09\x1a\xe1",
        .total_uploaded = 1024,
        .total_downloaded = 65536,
        .active_time_s = 3600,
        .added_time_s = 1699000000,
        .auto_managed = false,
        .disable_dht = true,
        .disable_lsd = true,
        .disable_pex = true,
        .upload_rate_limit = 1000,
        .download_rate_limit = 2000,
        .max_connections = 50,
        .max_uploads = 4,
    }, output);
}
