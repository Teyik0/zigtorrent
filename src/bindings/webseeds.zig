const std = @import("std");
const catalog = @import("../webseed/catalog.zig");
const engine = @import("../session/engine.zig");

pub const header_bytes = 40;
pub const entries_bytes_max = catalog.capacity * (12 + catalog.url_bytes_max + 128);
pub const flag_kinds = 1;
pub const extension_bytes_max = header_bytes + entries_bytes_max;
pub const inner_bytes_max = @import("file_paths.zig").inner_bytes_max +
    @import("file_paths.zig").extension_bytes_max;
pub const Request = struct {
    session: u32,
    kinds: bool = false,
    count: u32,
    entries: []const u8,
    inner: []const u8,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1") or
        read(bytes, 4) != 51) return error.InvalidEngineRequest;
    for ([_]usize{ 24, 28, 32 }) |offset|
        if (read(bytes, offset) != 0) return error.InvalidEngineRequest;
    const flags = read(bytes, 8);
    if (flags & ~@as(u32, flag_kinds) != 0) return error.InvalidEngineRequest;
    const count = read(bytes, 12);
    const length: usize = read(bytes, 16);
    const inner_length: usize = read(bytes, 20);
    if (count == 0 or count > catalog.capacity or length > entries_bytes_max or
        inner_length < header_bytes or inner_length > inner_bytes_max or
        header_bytes + length + inner_length != bytes.len) return error.InvalidEngineRequest;
    const inner = bytes[header_bytes + length ..];
    if (!std.mem.eql(u8, inner[0..4], "ZTE1")) return error.InvalidEngineRequest;
    return .{
        .session = read(bytes, 36),
        .kinds = flags & flag_kinds != 0,
        .count = count,
        .entries = bytes[header_bytes..][0..length],
        .inner = inner,
    };
}

pub fn prepare(request: Request, sources: []engine.WebseedSource) ![]const engine.WebseedSource {
    if (request.count == 0 or request.count > sources.len or request.count > catalog.capacity)
        return error.InvalidEngineRequest;
    const entry_header_bytes: usize = if (request.kinds) 12 else 8;
    var offset: usize = 0;
    for (sources[0..request.count]) |*source| {
        if (request.entries.len - offset < entry_header_bytes) return error.InvalidEngineRequest;
        const url_length: usize = read(request.entries, offset);
        const address_length: usize = read(request.entries, offset + 4);
        const kind: @import("../torrent/webseed.zig").Kind = if (request.kinds)
            std.enums.fromInt(@import("../torrent/webseed.zig").Kind, read(
                request.entries,
                offset + 8,
            )) orelse return error.InvalidWebseedKind
        else
            .url_list;
        offset += entry_header_bytes;
        if (url_length == 0 or url_length > catalog.url_bytes_max or address_length > 128 or
            url_length + address_length > request.entries.len - offset)
            return error.InvalidEngineRequest;
        const url = request.entries[offset..][0..url_length];
        _ = try @import("../webseed/client.zig").url.parse(url);
        offset += url_length;
        source.* = .{
            .url = url,
            .address = try endpoint(request.entries[offset..][0..address_length]),
            .kind = kind,
        };
        offset += address_length;
    }
    if (offset != request.entries.len) return error.InvalidEngineRequest;
    return sources[0..request.count];
}

fn endpoint(text: []const u8) !?std.Io.net.IpAddress {
    if (text.len == 0) return null;
    const address = try std.Io.net.IpAddress.parseLiteral(text);
    try @import("../net/utp/address.zig").validate_peer(address);
    return address;
}

fn read(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

test "webseed ABI: exact framing reserved fields and bounded borrowed sources" {
    var bytes = std.mem.zeroes([117]u8);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 4, 51);
    write(&bytes, 12, 1);
    write(&bytes, 16, 37);
    write(&bytes, 20, 40);
    write(&bytes, 36, 7);
    write(&bytes, 40, 18);
    write(&bytes, 44, 11);
    @memcpy(bytes[48..66], "http://localhost/x");
    @memcpy(bytes[66..77], "127.0.0.1:1");
    @memcpy(bytes[77..81], "ZTE1");
    const request = try decode(&bytes);
    var sources: [catalog.capacity]engine.WebseedSource = undefined;
    const result = try prepare(request, &sources);
    try std.testing.expectEqual(@as(usize, 1), result.len);
    try std.testing.expectEqualStrings("http://localhost/x", result[0].url);
    try std.testing.expectEqual(@as(u16, 1), result[0].address.?.getPort());
    for ([_]usize{ 24, 28, 32 }) |offset| {
        write(&bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
        write(&bytes, offset, 0);
    }
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..116]));
    for ([_]u32{ 0, catalog.capacity + 1 }) |count| {
        write(&bytes, 12, count);
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
    }
    write(&bytes, 12, 1);
    try std.testing.expectError(error.InvalidEngineRequest, prepare(request, sources[0..0]));
    bytes[76] = '0';
    try std.testing.expectError(error.InvalidPort, prepare(request, &sources));
    bytes[76] = '1';
    write(&bytes, 44, 0);
    try std.testing.expectError(error.InvalidEngineRequest, prepare(try decode(&bytes), &sources));
    var unaddressed = std.mem.zeroes([106]u8);
    @memcpy(unaddressed[0..4], "ZTE1");
    write(&unaddressed, 4, 51);
    write(&unaddressed, 12, 1);
    write(&unaddressed, 16, 26);
    write(&unaddressed, 20, 40);
    write(&unaddressed, 40, 18);
    @memcpy(unaddressed[48..66], "http://localhost/x");
    @memcpy(unaddressed[66..70], "ZTE1");
    const deferred = try prepare(try decode(&unaddressed), &sources);
    try std.testing.expect(deferred[0].address == null);
}

test "webseed ABI: BEP 17 kind entries are explicit and bounded" {
    var bytes = std.mem.zeroes([121]u8);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 4, 51);
    write(&bytes, 8, flag_kinds);
    write(&bytes, 12, 1);
    write(&bytes, 16, 41);
    write(&bytes, 20, 40);
    write(&bytes, 40, 18);
    write(&bytes, 44, 11);
    write(&bytes, 48, 1);
    @memcpy(bytes[52..70], "http://localhost/x");
    @memcpy(bytes[70..81], "127.0.0.1:1");
    @memcpy(bytes[81..85], "ZTE1");
    const request = try decode(&bytes);
    try std.testing.expect(request.kinds);
    var sources: [catalog.capacity]engine.WebseedSource = undefined;
    const result = try prepare(request, &sources);
    try std.testing.expectEqual(@import("../torrent/webseed.zig").Kind.http_seed, result[0].kind);
    write(&bytes, 48, 2);
    try std.testing.expectError(error.InvalidWebseedKind, prepare(try decode(&bytes), &sources));
    write(&bytes, 48, 0);
    try std.testing.expectEqual(
        @import("../torrent/webseed.zig").Kind.url_list,
        (try prepare(try decode(&bytes), &sources))[0].kind,
    );
    write(&bytes, 8, 2);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
}
