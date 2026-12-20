const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const engine_module = @import("../session/engine.zig");
const webseed_table = @import("../webseed/table.zig");

pub const header_bytes = 40;
pub const operation_move_storage = 90;
pub const operation_rename_file = 91;
pub const operation_add_web_seed = 92;
pub const operation_remove_web_seed = 93;
pub const operation_web_seeds = 94;
pub const operation_first = operation_move_storage;
pub const operation_last = operation_web_seeds;
pub const move_output_bytes = 32;
pub const listing_header_bytes = 24;
pub const listing_entry_header_bytes = 16;
pub const address_bytes = 16;
pub const text_bytes_max = webseed_table.url_bytes_max;
pub const request_bytes_max = header_bytes + text_bytes_max + address_bytes;
pub const output_bytes_max = listing_header_bytes +
    webseed_table.capacity * (listing_entry_header_bytes + webseed_table.url_bytes_max);

pub const Move = struct { path: []const u8, flags: engine_module.MoveFlags };
pub const Rename = struct { index: u32, name: []const u8 };
pub const WebSeed = struct {
    url: []const u8,
    kind: engine_module.WebseedKind,
    address: ?std.Io.net.IpAddress = null,
};

pub const Command = union(enum) {
    move_storage: Move,
    rename_file: Rename,
    add_web_seed: WebSeed,
    remove_web_seed: WebSeed,
    web_seeds,
};

pub const Request = struct {
    operation: u32,
    handle: u32,
    session: u32,
    command: Command,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < operation_first or operation > operation_last)
        return error.InvalidEngineOperation;
    const handle = read_u32(bytes, 8);
    if (handle == 0) return error.InvalidTransferHandle;
    if (read_u32(bytes, 32) != 0) return error.InvalidEngineRequest;
    return .{
        .operation = operation,
        .handle = handle,
        .session = read_u32(bytes, 36),
        .command = try decode_command(operation, bytes),
    };
}

fn decode_command(operation: u32, bytes: []const u8) !Command {
    return switch (operation) {
        operation_move_storage => .{ .move_storage = .{
            .flags = try move_flags(read_u32(bytes, 12)),
            .path = try text(bytes, 0),
        } },
        operation_rename_file => .{ .rename_file = .{
            .index = read_u32(bytes, 12),
            .name = try text(bytes, 0),
        } },
        operation_add_web_seed => .{ .add_web_seed = try web_seed(bytes, true) },
        operation_remove_web_seed => .{ .remove_web_seed = try web_seed(bytes, false) },
        operation_web_seeds => {
            if (bytes.len != header_bytes) return error.InvalidEngineRequest;
            for ([_]usize{ 12, 16, 20, 24, 28 }) |offset|
                if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
            return .web_seeds;
        },
        else => error.InvalidEngineOperation,
    };
}

fn move_flags(value: u32) !engine_module.MoveFlags {
    return switch (value) {
        0 => .always_replace_files,
        1 => .fail_if_exist,
        2 => .dont_replace,
        3 => .reset_save_path,
        4 => .reset_save_path_unchecked,
        else => error.InvalidEngineRequest,
    };
}

fn web_seed_kind(value: u32) !engine_module.WebseedKind {
    return switch (value) {
        0 => .url_list,
        1 => .http_seed,
        else => error.InvalidEngineRequest,
    };
}

fn text(bytes: []const u8, trailing_bytes: usize) ![]const u8 {
    const length = read_u32(bytes, 16);
    if (length == 0 or length > text_bytes_max) return error.InvalidEngineText;
    if (bytes.len != header_bytes + length + trailing_bytes) return error.InvalidEngineRequest;
    const value = bytes[header_bytes..][0..length];
    if (!std.unicode.utf8ValidateSlice(value) or std.mem.indexOfScalar(u8, value, 0) != null)
        return error.InvalidEngineText;
    return value;
}

fn web_seed(bytes: []const u8, addressed: bool) !WebSeed {
    const kind = try web_seed_kind(read_u32(bytes, 12));
    const family = read_u32(bytes, 20);
    const port = read_u32(bytes, 24);
    if (read_u32(bytes, 28) != 0 or port > std.math.maxInt(u16))
        return error.InvalidEngineRequest;
    if (!addressed and (family != 0 or port != 0)) return error.InvalidEngineRequest;
    if (family == 0) {
        if (port != 0) return error.InvalidEngineRequest;
        return .{ .url = try text(bytes, 0), .kind = kind };
    }
    const url = try text(bytes, address_bytes);
    const raw = bytes[header_bytes + url.len ..][0..address_bytes];
    return .{ .url = url, .kind = kind, .address = try address(family, raw, @intCast(port)) };
}

fn address(family: u32, raw: *const [address_bytes]u8, port: u16) !std.Io.net.IpAddress {
    if (port == 0) return error.InvalidPort;
    if (family == 4) {
        if (!std.mem.allEqual(u8, raw[4..], 0)) return error.InvalidEngineRequest;
        return .{ .ip4 = .{ .bytes = raw[0..4].*, .port = port } };
    }
    if (family == 6) return .{ .ip6 = .{ .bytes = raw.*, .port = port } };
    return error.AddressFamilyUnsupported;
}

pub fn encode_move(
    output: []u8,
    session: u32,
    handle: u32,
    report: engine_module.MoveReport,
) []const u8 {
    std.debug.assert(output.len >= move_output_bytes);
    @memset(output[0..move_output_bytes], 0);
    @memcpy(output[0..4], "ZTSM");
    write_u32(output, 4, session);
    write_u32(output, 8, handle);
    write_u32(output, 12, report.moved_files);
    write_u32(output, 16, report.copied_files);
    write_u32(output, 20, report.kept_files);
    write_u32(output, 24, report.missing_files);
    return output[0..move_output_bytes];
}

pub const Listing = struct {
    handle: u32,
    added: bool = false,
    snapshot: *const engine_module.WebseedSnapshot,
};

pub fn encode_listing(output: []u8, session: u32, listing: Listing) []const u8 {
    std.debug.assert(output.len >= output_bytes_max);
    @memset(output[0..listing_header_bytes], 0);
    @memcpy(output[0..4], "ZTWL");
    write_u32(output, 4, session);
    write_u32(output, 8, listing.handle);
    write_u32(output, 12, listing.snapshot.count);
    write_u32(output, 16, @intFromBool(listing.added));
    var cursor: usize = listing_header_bytes;
    for (listing.snapshot.slice()) |*entry| {
        const url = entry.url_bytes();
        write_u32(output, cursor, @backingInt(entry.kind));
        write_u32(output, cursor + 4, @backingInt(entry.provenance));
        write_u32(output, cursor + 8, @intFromBool(entry.address != null));
        write_u32(output, cursor + 12, @intCast(url.len));
        @memcpy(output[cursor + listing_entry_header_bytes ..][0..url.len], url);
        cursor += listing_entry_header_bytes + url.len;
    }
    return output[0..cursor];
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn request(operation: u32, fields: [5]u32, payload: []const u8, output: []u8) []const u8 {
    @memset(output[0..header_bytes], 0);
    @memcpy(output[0..4], "ZTE1");
    write_u32(output, 4, operation);
    for (fields, 0..) |value, index| write_u32(output, 8 + index * 4, value);
    write_u32(output, 36, 1);
    @memcpy(output[header_bytes..][0..payload.len], payload);
    return output[0 .. header_bytes + payload.len];
}

test "storage ops ABI: move rename and web seed requests decode with strict bounds" {
    var bytes: [request_bytes_max]u8 = undefined;
    const move = try decode(request(90, .{ 3, 1, 4, 0, 0 }, "/x/y", &bytes));
    try std.testing.expectEqual(@as(u32, 3), move.handle);
    try std.testing.expectEqualStrings("/x/y", move.command.move_storage.path);
    try std.testing.expectEqual(
        engine_module.MoveFlags.fail_if_exist,
        move.command.move_storage.flags,
    );
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(request(90, .{ 3, 5, 4, 0, 0 }, "/x/y", &bytes)),
    );
    const reset = try decode(request(90, .{ 3, 3, 4, 0, 0 }, "/x/y", &bytes));
    try std.testing.expectEqual(
        engine_module.MoveFlags.reset_save_path,
        reset.command.move_storage.flags,
    );
    try std.testing.expectError(
        error.InvalidTransferHandle,
        decode(request(90, .{ 0, 0, 4, 0, 0 }, "/x/y", &bytes)),
    );
    try std.testing.expectError(
        error.InvalidEngineText,
        decode(request(91, .{ 3, 2, 0, 0, 0 }, "", &bytes)),
    );
    const rename = try decode(request(91, .{ 3, 2, 1, 0, 0 }, "b", &bytes));
    try std.testing.expectEqual(@as(u32, 2), rename.command.rename_file.index);
    var payload: [22]u8 = @splat(0);
    @memcpy(payload[0..6], "http:/");
    payload[6..10].* = .{ 127, 0, 0, 1 };
    const added = try decode(request(92, .{ 3, 1, 6, 4, 80 }, &payload, &bytes));
    try std.testing.expectEqual(
        engine_module.WebseedKind.http_seed,
        added.command.add_web_seed.kind,
    );
    try std.testing.expectEqual(@as(u16, 80), added.command.add_web_seed.address.?.getPort());
    try std.testing.expectError(
        error.InvalidPort,
        decode(request(92, .{ 3, 1, 6, 4, 0 }, &payload, &bytes)),
    );
    try std.testing.expectError(
        error.AddressFamilyUnsupported,
        decode(request(92, .{ 3, 1, 6, 5, 80 }, &payload, &bytes)),
    );
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(request(93, .{ 3, 0, 6, 4, 80 }, &payload, &bytes)),
    );
    _ = try decode(request(94, .{ 3, 0, 0, 0, 0 }, "", &bytes));
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(request(94, .{ 3, 1, 0, 0, 0 }, "", &bytes)),
    );
    try std.testing.expectError(
        error.InvalidEngineOperation,
        decode(request(95, .{ 3, 0, 0, 0, 0 }, "", &bytes)),
    );
}

test "storage ops ABI: listings and move reports encode fixed records" {
    var snapshot: engine_module.WebseedSnapshot = .{};
    var table: webseed_table.Table = .{};
    _ = try table.add(testing_io, .{
        .bytes = "http://a/x",
        .address = .{ .ip4 = .loopback(80) },
    });
    table.snapshot(testing_io, &snapshot);
    var output: [output_bytes_max]u8 = undefined;
    const bytes = encode_listing(&output, 7, .{
        .handle = 3,
        .added = true,
        .snapshot = &snapshot,
    });
    try std.testing.expectEqualStrings("ZTWL", bytes[0..4]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(bytes, 12));
    try std.testing.expectEqual(@as(u32, 1), read_u32(bytes, 16));
    try std.testing.expectEqual(@as(u32, 1), read_u32(bytes, 32));
    try std.testing.expectEqualStrings("http://a/x", bytes[40..]);
    const moved = encode_move(&output, 7, 3, .{ .moved_files = 2, .kept_files = 1 });
    try std.testing.expectEqualStrings("ZTSM", moved[0..4]);
    try std.testing.expectEqual(@as(u32, 2), read_u32(moved, 12));
    try std.testing.expectEqual(@as(u32, 1), read_u32(moved, 20));
}
