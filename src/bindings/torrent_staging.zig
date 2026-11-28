const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");

pub const operation_stage = 120;
pub const operation_export_chunk = 121;
pub const request_header_bytes = 40;
pub const export_header_bytes = 32;

pub const Command = union(enum) {
    stage: Stage,
    export_chunk: ExportChunk,
};

pub const Stage = struct { session: u32, offset: u32, total: u32, bytes: []const u8 };
pub const ExportChunk = struct { session: u32, handle: u32, offset: u32 };

pub const Region = struct {
    bytes: []u8 = &.{},
    length: usize = 0,
    total: usize = 0,
    export_handle: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, capacity: usize) !Region {
        return .{ .bytes = try lazy_memory.alloc(allocator, u8, capacity) };
    }

    pub fn deinit(self: *Region, allocator: std.mem.Allocator) void {
        if (self.bytes.len != 0) lazy_memory.free(allocator, self.bytes);
        self.* = .{};
    }

    pub fn stage(self: *Region, command: Stage) !void {
        if (command.total == 0 or command.total > self.bytes.len) return error.InputTooLarge;
        if (command.offset == 0) {
            self.length = 0;
            self.total = command.total;
            self.export_handle = 0;
        }
        if (command.total != self.total or command.offset != self.length)
            return error.InvalidEngineRequest;
        if (command.bytes.len > self.total - self.length) return error.InvalidEngineRequest;
        @memcpy(self.bytes[self.length..][0..command.bytes.len], command.bytes);
        self.length += command.bytes.len;
    }

    pub fn staged(self: *Region) ![]const u8 {
        if (self.total == 0 or self.length != self.total or self.export_handle != 0)
            return error.InvalidEngineRequest;
        const result = self.bytes[0..self.length];
        self.length = 0;
        self.total = 0;
        return result;
    }

    pub fn store_export(self: *Region, handle: u32, length: usize) void {
        std.debug.assert(length <= self.bytes.len);
        self.length = length;
        self.total = length;
        self.export_handle = handle;
    }
};

pub fn decode(bytes: []const u8) !Command {
    if (bytes.len < request_header_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    const operation = read(bytes, 4);
    for ([_]usize{ 20, 24, 28, 32 }) |offset|
        if (read(bytes, offset) != 0) return error.InvalidEngineRequest;
    const session = read(bytes, 36);
    if (operation == operation_stage) {
        if (read(bytes, 16) != 0 or bytes.len == request_header_bytes)
            return error.InvalidEngineRequest;
        return .{ .stage = .{
            .session = session,
            .offset = read(bytes, 8),
            .total = read(bytes, 12),
            .bytes = bytes[request_header_bytes..],
        } };
    }
    if (operation != operation_export_chunk or bytes.len != request_header_bytes or
        read(bytes, 16) != 0) return error.InvalidEngineRequest;
    const handle = read(bytes, 8);
    if (handle == 0) return error.InvalidTransferHandle;
    return .{ .export_chunk = .{ .session = session, .handle = handle, .offset = read(bytes, 12) } };
}

pub const ChunkHeader = struct { session: u32, handle: u32, format: u32 };

pub fn encode_chunk(
    output: []u8,
    header: ChunkHeader,
    region: *const Region,
    offset: u32,
) ![]const u8 {
    if (header.session == 0) return error.InvalidEngineSession;
    if (region.export_handle != header.handle or offset > region.length)
        return error.InvalidEngineRequest;
    if (output.len <= export_header_bytes) return error.OutputTooSmall;
    const chunk = @min(region.length - offset, output.len - export_header_bytes);
    @memset(output[0..export_header_bytes], 0);
    @memcpy(output[0..4], "ZTT2");
    write(output, 4, header.session);
    write(output, 8, header.handle);
    write(output, 12, header.format);
    write(output, 16, @intCast(region.length));
    write(output, 20, offset);
    write(output, 24, @intCast(chunk));
    @memcpy(output[export_header_bytes..][0..chunk], region.bytes[offset..][0..chunk]);
    return output[0 .. export_header_bytes + chunk];
}

fn read(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn stage_request(output: []u8, offset: u32, total: u32, bytes: []const u8) []const u8 {
    @memset(output[0..request_header_bytes], 0);
    @memcpy(output[0..4], "ZTE1");
    write(output, 4, operation_stage);
    write(output, 8, offset);
    write(output, 12, total);
    write(output, 36, 1);
    @memcpy(output[request_header_bytes..][0..bytes.len], bytes);
    return output[0 .. request_header_bytes + bytes.len];
}

test "torrent staging: sequential chunks assemble once and reject gaps and overflow" {
    var storage: [16]u8 = undefined;
    var region: Region = .{ .bytes = &storage };
    var request: [64]u8 = undefined;
    const first = try decode(stage_request(&request, 0, 6, "abc"));
    try region.stage(first.stage);
    try std.testing.expectError(error.InvalidEngineRequest, region.staged());
    var gap = (try decode(stage_request(&request, 4, 6, "de"))).stage;
    try std.testing.expectError(error.InvalidEngineRequest, region.stage(gap));
    gap.offset = 3;
    try region.stage(gap);
    try std.testing.expectError(error.InvalidEngineRequest, region.staged());
    const last = (try decode(stage_request(&request, 5, 6, "fg"))).stage;
    try std.testing.expectError(error.InvalidEngineRequest, region.stage(last));
    try region.stage((try decode(stage_request(&request, 5, 6, "f"))).stage);
    try std.testing.expectEqualStrings("abcdef", try region.staged());
    try std.testing.expectError(error.InvalidEngineRequest, region.staged());
    const oversized = (try decode(stage_request(&request, 0, 17, "a"))).stage;
    try std.testing.expectError(error.InputTooLarge, region.stage(oversized));
}

test "torrent staging: exported bytes stream in bounded chunks with totals" {
    var storage: [10]u8 = "0123456789".*;
    var region: Region = .{ .bytes = &storage };
    region.store_export(7, 10);
    var output: [export_header_bytes + 4]u8 = undefined;
    const header: ChunkHeader = .{ .session = 1, .handle = 7, .format = 1 };
    const first = try encode_chunk(&output, header, &region, 0);
    try std.testing.expectEqualStrings("ZTT2", first[0..4]);
    try std.testing.expectEqual(@as(u32, 10), read(first, 16));
    try std.testing.expectEqualStrings("0123", first[export_header_bytes..]);
    const tail = try encode_chunk(&output, header, &region, 8);
    try std.testing.expectEqualStrings("89", tail[export_header_bytes..]);
    try std.testing.expectError(
        error.InvalidEngineRequest,
        encode_chunk(&output, .{ .session = 1, .handle = 8, .format = 1 }, &region, 0),
    );
    try std.testing.expectError(error.InvalidEngineRequest, region.staged());
}
