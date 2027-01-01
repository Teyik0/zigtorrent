const std = @import("std");
const Io = std.Io;
const client = @import("client.zig");
const dial = @import("dial.zig");
const hoffman_client = @import("hoffman_client.zig");
const tls = @import("../tls/client.zig");
const metainfo = @import("../torrent/metainfo.zig");
const metainfo_v2 = @import("../torrent/metainfo_v2.zig");
const magnet = @import("../torrent/magnet.zig");
const proxy_route = @import("../net/proxy/route.zig");

pub const timeout_ms_max = 15000;
pub const keys = [_][]const u8{ "xs", "as" };

pub const Workspace = struct {
    http: hoffman_client.Workspace = .{},
    tls: tls.Workspace = undefined,
};

pub const Options = struct {
    url: []const u8,
    proxy: ?proxy_route.Config = null,
    tls_root_der: []const u8 = &.{},
    deadline: Io.Clock.Timestamp,
    local_network_allowed: bool = false,
};

pub const Expected = struct {
    info_hash: [20]u8,
    buffers: metainfo.Buffers,
};

pub const ExpectedV2 = struct {
    info_hash: [32]u8,
    info_hash_v1: ?[20]u8 = null,
    buffers: metainfo_v2.Buffers,
};

fn Adopted(comptime Expectation: type) type {
    return if (Expectation == ExpectedV2) metainfo_v2.Torrent else metainfo.Torrent;
}

pub fn fetch(io: Io, options: Options, workspace: *Workspace, output: []u8) ![]const u8 {
    try io.checkCancel();
    if (options.deadline.clock != .awake) return error.InvalidDeadline;
    if (options.deadline.raw.nanoseconds <= Io.Clock.awake.now(io).nanoseconds)
        return error.Timeout;
    if (output.len == 0) return error.BufferTooSmall;
    const url = try client.url.parse(options.url);
    var connection = try hoffman_client.open(io, .{
        .address = url.literal orelse dial.deferred(url.port),
        .proxy = options.proxy,
        .deadline = options.deadline,
        .tls_root_der = options.tls_root_der,
        .local_network_allowed = options.local_network_allowed,
    }, url, &workspace.tls);
    defer connection.close();
    const request = std.fmt.bufPrint(&workspace.http.request, "GET {s} HTTP/1.1\r\n" ++
        "Host: {s}\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n", .{
        url.target, url.authority,
    }) catch return error.BufferTooSmall;
    try connection.write_all(request);
    const head = try hoffman_client.read_head(&connection, &workspace.http);
    if (head.status >= 300 and head.status < 400) return error.RedirectRejected;
    if (head.status != 200) return error.StatusRejected;
    return read_body(&connection, head, &workspace.http, output);
}

fn read_body(
    connection: *hoffman_client.Connection,
    head: hoffman_client.Head,
    workspace: *hoffman_client.Workspace,
    output: []u8,
) ![]const u8 {
    if (head.content_length_bytes) |length| if (length > output.len) return error.MetadataTooLarge;
    const limit: usize = if (head.content_length_bytes) |length| @intCast(length) else output.len;
    const buffered = workspace.header[head.header_bytes..head.filled_bytes];
    if (buffered.len > limit) return error.MetadataTooLarge;
    @memcpy(output[0..buffered.len], buffered);
    var filled = buffered.len;
    while (filled < limit) {
        const count = try connection.read(output[filled..limit]);
        if (count == 0) break;
        filled += count;
    }
    if (head.content_length_bytes != null and filled != limit) return error.TruncatedBody;
    if (head.content_length_bytes == null and filled == output.len) {
        var probe: [1]u8 = undefined;
        if (try connection.read(&probe) != 0) return error.MetadataTooLarge;
    }
    return output[0..filled];
}

pub fn adopt(
    io: Io,
    options: Options,
    expected: Expected,
    workspace: *Workspace,
    output: []u8,
) !metainfo.Torrent {
    const bytes = fetch(io, options, workspace, output) catch |err| {
        @memset(output, 0);
        return err;
    };
    const torrent = metainfo.parse(bytes, expected.buffers) catch |err| {
        @memset(output, 0);
        return err;
    };
    if (!std.mem.eql(u8, &torrent.info_hash, &expected.info_hash)) {
        @memset(output, 0);
        return error.InfoHashMismatch;
    }
    return torrent;
}

pub fn adopt_v2(
    io: Io,
    options: Options,
    expected: ExpectedV2,
    workspace: *Workspace,
    output: []u8,
) !metainfo_v2.Torrent {
    const bytes = fetch(io, options, workspace, output) catch |err| {
        @memset(output, 0);
        return err;
    };
    return verify_v2(bytes, expected) catch |err| {
        @memset(output, 0);
        return err;
    };
}

fn verify_v2(bytes: []const u8, expected: ExpectedV2) !metainfo_v2.Torrent {
    const torrent = try metainfo_v2.parse(bytes, expected.buffers);
    if (!std.mem.eql(u8, &torrent.info_hash, &expected.info_hash)) return error.InfoHashMismatch;
    if (expected.info_hash_v1) |hash| {
        const hybrid = torrent.hybrid orelse return error.InfoHashMismatch;
        if (!std.mem.eql(u8, &hybrid.info_hash, &hash)) return error.InfoHashMismatch;
    }
    return torrent;
}

fn adopt_any(
    io: Io,
    options: Options,
    expected: anytype,
    workspace: *Workspace,
    output: []u8,
) !Adopted(@TypeOf(expected)) {
    if (@TypeOf(expected) == ExpectedV2) return adopt_v2(io, options, expected, workspace, output);
    return adopt(io, options, expected, workspace, output);
}

pub const Lookup = struct {
    proxy: ?proxy_route.Config = null,
    tls_root_der: []const u8 = &.{},
    timeout_ms: u32,
    local_network_allowed: bool = false,
};

pub const Destination = struct { workspace: *Workspace, output: []u8 };

pub fn first(
    io: Io,
    link: magnet.Magnet,
    lookup: Lookup,
    expected: anytype,
    buffers: Destination,
) ?Adopted(@TypeOf(expected)) {
    if (lookup.timeout_ms == 0) return null;
    const timeout_ms = @min(lookup.timeout_ms, timeout_ms_max);
    for (keys) |key| for (link.parameters) |parameter| {
        if (!std.mem.eql(u8, link.text(parameter.key), key)) continue;
        const finish = dial.deadline_after(io, timeout_ms);
        return adopt_any(io, .{
            .url = link.text(parameter.value),
            .proxy = lookup.proxy,
            .tls_root_der = lookup.tls_root_der,
            .deadline = finish,
            .local_network_allowed = lookup.local_network_allowed,
        }, expected, buffers.workspace, buffers.output) catch |err| switch (err) {
            error.Canceled => {
                io.recancel();
                return null;
            },
            else => continue,
        };
    };
    return null;
}

pub fn present(link: magnet.Magnet) bool {
    for (link.parameters) |parameter| for (keys) |key| {
        if (std.mem.eql(u8, link.text(parameter.key), key)) return true;
    };
    return false;
}
