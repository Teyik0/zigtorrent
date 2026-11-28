const std = @import("std");
const in_place = @import("../io/in_place.zig");
const paths = @import("../storage/file_paths.zig");

pub const header_bytes = 40;
pub const inner_bytes_max = @import("torrent_export.zig").request_bytes_max;
pub const entries_bytes_max = paths.paths_bytes_max + 8 * paths.entries_max;
pub const extension_bytes_max = header_bytes + entries_bytes_max;
pub const Request = struct {
    session: u32,
    count: u32,
    entries: []const u8,
    inner: []const u8,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1") or
        read(bytes, 4) != 42) return error.InvalidEngineRequest;
    for ([_]usize{ 8, 24, 28, 32 }) |offset|
        if (read(bytes, offset) != 0) return error.InvalidEngineRequest;
    const count = read(bytes, 12);
    const length: usize = read(bytes, 16);
    const inner_length: usize = read(bytes, 20);
    if (count == 0 or count > paths.entries_max or length > entries_bytes_max or
        inner_length < header_bytes or inner_length > inner_bytes_max or
        header_bytes + length + inner_length != bytes.len) return error.InvalidEngineRequest;
    const inner = bytes[header_bytes + length ..];
    if (!std.mem.eql(u8, inner[0..4], "ZTE1")) return error.InvalidEngineRequest;
    return .{
        .session = read(bytes, 36),
        .count = count,
        .entries = bytes[header_bytes..][0..length],
        .inner = inner,
    };
}

pub fn prepare(request: Request, mapping: *paths.Mapping, entries: []paths.Entry) !void {
    if (request.count == 0 or request.count > entries.len or request.count > paths.entries_max)
        return error.InvalidEngineRequest;
    var offset: usize = 0;
    for (entries[0..request.count]) |*entry| {
        if (request.entries.len - offset < 8) return error.InvalidEngineRequest;
        const index = read(request.entries, offset);
        const length: usize = read(request.entries, offset + 4);
        offset += 8;
        if (length > paths.path_bytes_max or length > request.entries.len - offset)
            return error.InvalidEngineRequest;
        entry.* = .{ .file_index = index, .path = request.entries[offset..][0..length] };
        offset += length;
    }
    if (offset != request.entries.len) return error.InvalidEngineRequest;
    try mapping.prepare(entries[0..request.count]);
}

fn read(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

test "file mapping ABI: exact lengths reserved fields and copied entries are bounded" {
    var bytes = std.mem.zeroes([89]u8);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 4, 42);
    write(&bytes, 12, 1);
    write(&bytes, 16, 9);
    write(&bytes, 20, 40);
    write(&bytes, 36, 7);
    write(&bytes, 44, 1);
    bytes[48] = 'a';
    @memcpy(bytes[49..53], "ZTE1");
    var mapping: paths.Mapping = undefined;
    in_place.assign_defaults(paths.Mapping, &mapping);
    var entries: [paths.files_max]paths.Entry = undefined;
    const request = try decode(&bytes);
    try prepare(request, &mapping, &entries);
    bytes[48] = 'b';
    try std.testing.expectEqualStrings("a", (try mapping.get(0)).?);
    for ([_]usize{ 8, 24, 28, 32 }) |offset| {
        write(&bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
        write(&bytes, offset, 0);
    }
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..88]));
    write(&bytes, 44, std.math.maxInt(u32));
    try std.testing.expectError(
        error.InvalidEngineRequest,
        prepare(try decode(&bytes), &mapping, &entries),
    );
    try std.testing.expectEqualStrings("a", (try mapping.get(0)).?);
}
