const std = @import("std");
const socks5 = @import("socks5.zig");

pub fn request(buffer: []u8, authority: []const u8, auth: ?socks5.Credentials) ![]const u8 {
    if (authority.len == 0 or authority.len > 300) return error.InvalidAuthority;
    for (authority) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and std.mem.indexOfScalar(u8, ".-:[]", byte) == null)
            return error.InvalidAuthority;
    }
    const colon = std.mem.lastIndexOfScalar(u8, authority, ':') orelse
        return error.InvalidAuthority;
    const port = std.fmt.parseInt(u16, authority[colon + 1 ..], 10) catch
        return error.InvalidAuthority;
    if (port == 0 or colon == 0) return error.InvalidAuthority;
    var raw: [511]u8 = undefined;
    defer @memset(&raw, 0);
    var encoded: [684]u8 = undefined;
    defer @memset(&encoded, 0);
    const token = if (auth) |credentials| blk: {
        if (credentials.username.len == 0 or credentials.username.len > 255 or
            credentials.password.len > 255 or
            std.mem.indexOfScalar(u8, credentials.username, ':') != null)
            return error.InvalidCredentials;
        const input = try std.fmt.bufPrint(&raw, "{s}:{s}", .{ credentials.username, credentials.password });
        break :blk std.base64.standard.Encoder.encode(&encoded, input);
    } else "";
    if (auth != null) return std.fmt.bufPrint(buffer, "CONNECT {s} HTTP/1.1\r\nHost: {s}\r\nProxy-Authorization: Basic {s}\r\n\r\n", .{ authority, authority, token });
    return std.fmt.bufPrint(buffer, "CONNECT {s} HTTP/1.1\r\nHost: {s}\r\n\r\n", .{ authority, authority });
}

pub fn reply(bytes: []const u8) !usize {
    if (bytes.len > 8192) return error.HeaderTooLarge;
    const end = std.mem.indexOf(u8, bytes, "\r\n\r\n") orelse return error.Truncated;
    const line_end = std.mem.indexOf(u8, bytes, "\r\n") orelse return error.InvalidReply;
    const line = bytes[0..line_end];
    if (line.len < 13 or (!std.mem.startsWith(u8, line, "HTTP/1.1 ") and
        !std.mem.startsWith(u8, line, "HTTP/1.0 ")) or line[12] != ' ')
        return error.InvalidReply;
    const status = std.fmt.parseInt(u16, line[9..12], 10) catch return error.InvalidReply;
    if (status < 200 or status > 299) return error.ProxyRefused;
    var index: usize = 0;
    while (index < end + 4) : (index += 1) {
        const byte = bytes[index];
        if (byte == '\r') {
            if (index + 1 >= bytes.len or bytes[index + 1] != '\n')
                return error.InvalidReply;
        } else if (byte == '\n') {
            if (index == 0 or bytes[index - 1] != '\r') return error.InvalidReply;
        } else if (byte < 32 and byte != '\t' or byte == 127) return error.InvalidReply;
    }
    return end + 4;
}

test "CONNECT refusal injection and tunnel boundary" {
    var buffer: [1024]u8 = undefined;
    try std.testing.expectError(error.InvalidAuthority, request(&buffer, "peer:80\r\nX: y", null));
    try std.testing.expectError(error.ProxyRefused, reply("HTTP/1.1 407 Auth\r\n\r\n"));
    try std.testing.expectEqual(@as(usize, 19), try reply("HTTP/1.1 200 OK\r\n\r\npeer"));
}
