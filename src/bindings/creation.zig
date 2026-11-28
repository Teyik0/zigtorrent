const std = @import("std");
const files = @import("../torrent/create_files.zig");
const tiers = @import("../tracker/tiers.zig");
const tracker_url = @import("../tracker/url.zig");
const creator = @import("../torrent/create.zig");

pub const header_bytes = 24;
pub const request_bytes_max = 40 + files.path_bytes_max + creator.comment_bytes_max +
    creator.created_by_bytes_max +
    tiers.trackers_max * (8 + tracker_url.url_bytes_max);
pub const output_bytes_max = header_bytes + files.output_bytes_max;
pub const flags_max = 5;
pub const Phase = enum(u32) { running, complete, released };
pub const Request = struct {
    operation: u32,
    session: u32,
    job: u32,
    options: ?files.Options = null,
};
pub const Header = struct { session: u32, job: u32, phase: Phase };

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < 40 or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read(bytes, 4);
    if (operation == 38) return decode_start(bytes);
    if (operation != 39 and operation != 40) return error.InvalidEngineOperation;
    if (bytes.len != 40) return error.InvalidEngineRequest;
    for ([_]usize{ 12, 16, 20, 24, 28, 32 }) |offset|
        if (read(bytes, offset) != 0) return error.InvalidEngineRequest;
    const job = read(bytes, 8);
    if (job == 0 or job == std.math.maxInt(u32)) return error.InvalidCreationJob;
    return .{ .operation = operation, .session = read(bytes, 36), .job = job };
}

fn decode_start(bytes: []const u8) !Request {
    const path_length: usize = read(bytes, 28);
    const comment_length: usize = read(bytes, 20);
    const creator_length: usize = read(bytes, 24);
    const trackers: usize = read(bytes, 32);
    const flags = read(bytes, 16);
    if (read(bytes, 8) != 0 or flags > flags_max or flags >> 1 > 2 or path_length == 0 or
        path_length > files.path_bytes_max or comment_length > creator.comment_bytes_max or
        creator_length > creator.created_by_bytes_max or
        trackers > tiers.trackers_max) return error.InvalidEngineRequest;
    const comment_start = 40 + path_length;
    const creator_start = comment_start + comment_length;
    var offset = creator_start + creator_length;
    if (bytes.len < offset) return error.InvalidEngineRequest;
    const piece_length = read(bytes, 12);
    var options: files.Options = .{
        .path = bytes[40..comment_start],
        .comment = bytes[comment_start..creator_start],
        .created_by = bytes[creator_start..offset],
        .piece_length_bytes = if (piece_length == 0) null else piece_length,
        .private_torrent = flags & 1 != 0,
        .version = @fromBackingInt(@intCast(flags >> 1)),
    };
    for (0..trackers) |_| {
        if (bytes.len - offset < 8) return error.InvalidEngineRequest;
        const tier = read(bytes, offset);
        const length: usize = read(bytes, offset + 4);
        offset += 8;
        if (tier >= tiers.tiers_max or length > bytes.len - offset or
            length > tracker_url.url_bytes_max) return error.InvalidEngineRequest;
        try options.catalog.append(bytes[offset..][0..length], @intCast(tier));
        offset += length;
    }
    if (offset != bytes.len) return error.InvalidEngineRequest;
    try options.catalog.validate();
    return .{ .operation = 38, .session = read(bytes, 36), .job = 0, .options = options };
}

pub fn encode(output: []u8, header: Header, torrent: []const u8) ![]const u8 {
    if (header.session == 0) return error.InvalidEngineSession;
    if (header.job == 0 or header.job == std.math.maxInt(u32)) return error.InvalidCreationJob;
    if ((header.phase == .complete) != (torrent.len != 0)) return error.InvalidCreationSnapshot;
    if (torrent.len > files.output_bytes_max) return error.InputTooLarge;
    const length = header_bytes + torrent.len;
    if (output.len < length) return error.OutputTooSmall;
    @memmove(output[header_bytes..length], torrent);
    @memset(output[0..header_bytes], 0);
    @memcpy(output[0..4], "ZTC1");
    write(output, 4, header.session);
    write(output, 8, header.job);
    write(output, 12, @backingInt(header.phase));
    write(output, 16, @intCast(torrent.len));
    return output[0..length];
}

fn read(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

test "creation ABI: bounded start decodes tracker tiers and rejects every truncated prefix" {
    var bytes: [56]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 4, 38);
    write(&bytes, 12, 16384);
    write(&bytes, 16, 1);
    write(&bytes, 20, 1);
    write(&bytes, 24, 1);
    write(&bytes, 28, 2);
    write(&bytes, 32, 1);
    write(&bytes, 36, 7);
    @memcpy(bytes[40..44], "/acb");
    write(&bytes, 48, 4);
    @memcpy(bytes[52..56], "http");
    const request = try decode(&bytes);
    const options = request.options.?;
    try std.testing.expectEqualStrings("/a", options.path);
    try std.testing.expectEqualStrings("c", options.comment);
    try std.testing.expectEqualStrings("b", options.created_by);
    try std.testing.expect(options.private_torrent);
    try std.testing.expectEqualStrings("http", options.catalog.entries[0].url);
    for (0..bytes.len) |length|
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..length]));
    for ([_]usize{ 8, 16, 20, 24, 28, 32, 44, 48 }) |offset| {
        const previous = read(&bytes, offset);
        write(&bytes, offset, std.math.maxInt(u32));
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
        write(&bytes, offset, previous);
    }
}

test "creation ABI: poll and release reject reserved payloads and response enforces phases" {
    var bytes: [40]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 8, 3);
    write(&bytes, 36, 7);
    for ([_]u32{ 39, 40 }) |operation| {
        write(&bytes, 4, operation);
        try std.testing.expectEqual(@as(u32, 3), (try decode(&bytes)).job);
        for ([_]usize{ 12, 16, 20, 24, 28, 32 }) |offset| {
            write(&bytes, offset, 1);
            try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
            write(&bytes, offset, 0);
        }
    }
    var output: [28]u8 = undefined;
    const header: Header = .{ .session = 7, .job = 3, .phase = .running };
    try std.testing.expectEqual(@as(usize, 24), (try encode(&output, header, "")).len);
    try std.testing.expectError(error.InvalidCreationSnapshot, encode(&output, header, "data"));
    const complete: Header = .{ .session = 7, .job = 3, .phase = .complete };
    try std.testing.expectError(error.OutputTooSmall, encode(output[0..27], complete, "data"));
    const result = try encode(&output, complete, "data");
    try std.testing.expectEqualStrings("ZTC1", result[0..4]);
    try std.testing.expectEqual(@as(u32, 4), read(result, 16));
    try std.testing.expectEqualStrings("data", result[24..]);
}

test "creation ABI: version flags select v1 v2 or hybrid and reject unknown versions" {
    var bytes: [42]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 4, 38);
    write(&bytes, 28, 2);
    write(&bytes, 36, 7);
    @memcpy(bytes[40..42], "/a");
    const expected = [_]files.Version{ .v1, .v1, .v2, .v2, .hybrid, .hybrid };
    for (expected, 0..) |version, flags| {
        write(&bytes, 16, @intCast(flags));
        const options = (try decode(&bytes)).options.?;
        try std.testing.expectEqual(version, options.version);
        try std.testing.expectEqual(flags & 1 != 0, options.private_torrent);
    }
    for ([_]u32{ 6, 7, 8, std.math.maxInt(u32) }) |flags| {
        write(&bytes, 16, flags);
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
    }
}
