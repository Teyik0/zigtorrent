const std = @import("std");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const urls = @import("../tracker/http_url.zig");
const framing = @import("../tracker/http_framing.zig");
const tcp = @import("../net/tcp_deadline.zig");

pub const timeout_ms_default = 3000;

pub const Workspace = struct {
    decoder: framing.Decoder = .{},
    request: [16384]u8 = undefined,
    incoming: [4096]u8 = undefined,
    status_line: [1024]u8 = undefined,
    status_line_len: usize = 0,
    status_code: ?u16 = null,
};
pub const Options = struct {
    gateway: Io.net.IpAddress,
    url: []const u8,
    action: ?[]const u8 = null,
    body: []const u8 = &.{},
    timeout_ms: u32 = timeout_ms_default,
};

pub fn validate_url(source: []const u8, gateway: Io.net.IpAddress) !urls.Http {
    const url = try urls.parse(source);
    if (url.secure) return error.HttpsGatewayUnsupported;
    var literal = url.literal orelse return error.GatewayHostnameForbidden;
    literal.setPort(gateway.getPort());
    if (!literal.eql(&gateway)) return error.GatewayAddressMismatch;
    if (url.target.len == 0 or url.target[0] != '/') return error.InvalidTarget;
    return url;
}

pub const Response = struct { status_code: u16, body: []const u8 };

pub fn exchange(io: Io, options: Options, workspace: *Workspace) !Response {
    if (options.timeout_ms == 0 or options.timeout_ms > 10000) return error.InvalidTimeout;
    const url = try validate_url(options.url, options.gateway);
    const request = try encode_request(url, options, &workspace.request);
    const finish = Io.Clock.boot.now(io).nanoseconds +
        @as(i96, options.timeout_ms) * std.time.ns_per_ms;
    const timeout: Io.Timeout = .{ .deadline = .{
        .clock = .boot,
        .raw = .{ .nanoseconds = finish },
    } };
    const stream = try tcp.connect(io, url.literal.?, timeout);
    defer stream.close(io);
    try write_all(io, stream, timeout, request);
    in_place.assign_defaults(@TypeOf(workspace.decoder), &workspace.decoder);
    workspace.status_line_len = 0;
    workspace.status_code = null;
    while (!workspace.decoder.finished()) {
        var slices = [_][]u8{&workspace.incoming};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, timeout);
        const received = try result.net_read;
        if (received.data_len == 0) break;
        try feed_response(workspace, workspace.incoming[0..received.data_len]);
    }
    return .{
        .status_code = workspace.status_code orelse return error.HttpTruncatedResponse,
        .body = try workspace.decoder.finish(),
    };
}

fn encode_request(url: urls.Http, options: Options, output: []u8) ![]const u8 {
    if (options.action) |action| {
        for (action) |byte| {
            if (byte <= 32 or byte >= 127 or byte == '"') return error.InvalidSoapAction;
        }
        return std.fmt.bufPrint(
            output,
            "POST {s} HTTP/1.1\r\nHost: {s}\r\nConnection: close\r\n" ++
                "Content-Type: text/xml; charset=\"utf-8\"\r\nSOAPAction: \"{s}\"\r\n" ++
                "Content-Length: {d}\r\n\r\n{s}",
            .{ url.target, url.authority, action, options.body.len, options.body },
        );
    }
    if (options.body.len != 0) return error.UnexpectedBody;
    return std.fmt.bufPrint(
        output,
        "GET {s} HTTP/1.1\r\nHost: {s}\r\nConnection: close\r\n\r\n",
        .{ url.target, url.authority },
    );
}

fn write_all(io: Io, stream: Io.net.Stream, timeout: Io.Timeout, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
        } }, timeout);
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

test "gateway URL rejects hostname credentials and another gateway" {
    const gateway: Io.net.IpAddress = .{ .ip4 = .loopback(1900) };
    _ = try validate_url("http://127.0.0.1:8080/control", gateway);
    const expect_error = std.testing.expectError;
    try expect_error(error.GatewayHostnameForbidden, validate_url("http://localhost/x", gateway));
    try expect_error(error.GatewayAddressMismatch, validate_url("http://127.0.0.2/x", gateway));
    try expect_error(error.HttpsGatewayUnsupported, validate_url("https://127.0.0.1/x", gateway));
}

fn feed_response(workspace: *Workspace, bytes: []const u8) !void {
    var offset: usize = 0;
    while (workspace.status_code == null and offset < bytes.len) : (offset += 1) {
        if (workspace.status_line_len == workspace.status_line.len)
            return error.HttpHeaderTooLarge;
        workspace.status_line[workspace.status_line_len] = bytes[offset];
        workspace.status_line_len += 1;
        if (bytes[offset] != '\n') continue;
        const line = workspace.status_line[0..workspace.status_line_len];
        if (line.len < 14 or !std.mem.endsWith(u8, line, "\r\n") or
            (!std.mem.startsWith(u8, line, "HTTP/1.1 ") and
                !std.mem.startsWith(u8, line, "HTTP/1.0 ")) or line[12] != ' ')
            return error.HttpInvalidResponse;
        const status = std.fmt.parseInt(u16, line[9..12], 10) catch
            return error.HttpInvalidResponse;
        if (status != 200 and status != 500) return error.HttpStatusRejected;
        workspace.status_code = status;
        @memcpy(line[9..12], "200");
        try workspace.decoder.feed(line);
    }
    if (offset < bytes.len) try workspace.decoder.feed(bytes[offset..]);
}

test "SOAP HTTP fault status survives fragmented framing without accepting redirects" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try feed_response(&workspace, "HTTP/1.1 5");
    try feed_response(&workspace, "00 Internal Server Error\r\nContent-Length: 1\r\n\r\nx");
    try std.testing.expectEqual(@as(?u16, 500), workspace.status_code);
    try std.testing.expectEqualStrings("x", try workspace.decoder.finish());
    in_place.assign_defaults(@TypeOf(workspace), &workspace);
    try std.testing.expectError(
        error.HttpStatusRejected,
        feed_response(&workspace, "HTTP/1.1 302 Found\r\n"),
    );
}
