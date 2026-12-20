const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const urls = @import("../tracker/http_url.zig");

pub const search_targets = [_][]const u8{
    "urn:schemas-upnp-org:device:InternetGatewayDevice:1",
    "urn:schemas-upnp-org:device:InternetGatewayDevice:2",
    "urn:schemas-upnp-org:service:WANIPConnection:1",
    "urn:schemas-upnp-org:service:WANIPConnection:2",
    "urn:schemas-upnp-org:service:WANPPPConnection:1",
};
pub const search_bytes_max = 256;
pub const packets_max = 64;
pub const location_bytes_max = 1024;
pub const Advertisement = struct { location: []const u8, identity: []const u8 };
pub const Found = struct { location: []const u8, responder: std.Io.net.Ip4Address };

pub fn encode_search(target: []const u8, output: []u8) ![]const u8 {
    return std.fmt.bufPrint(output, "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\n" ++
        "MAN: \"ssdp:discover\"\r\nMX: 2\r\nST: {s}\r\n\r\n", .{target});
}

fn known_target(target: []const u8) bool {
    for (search_targets) |candidate| {
        if (std.mem.eql(u8, candidate, target)) return true;
    }
    return false;
}

pub fn decode(bytes: []const u8) !Advertisement {
    if (bytes.len > 8192 or !std.mem.endsWith(u8, bytes, "\r\n\r\n"))
        return error.InvalidSsdp;
    var lines = std.mem.splitSequence(u8, bytes, "\r\n");
    const status = lines.next() orelse return error.InvalidSsdp;
    if (!std.ascii.eqlIgnoreCase(status, "HTTP/1.1 200 OK")) return error.InvalidSsdp;
    var fields: [3]?[]const u8 = @splat(null);
    const names = [_][]const u8{ "location", "usn", "st" };
    var count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) break;
        count += 1;
        if (count > 64) return error.TooManyHeaders;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidSsdp;
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        for (value) |byte| if (byte < 32 or byte == 127) return error.InvalidSsdp;
        for (names, &fields) |name, *slot| {
            if (!std.ascii.eqlIgnoreCase(line[0..colon], name)) continue;
            if (slot.* != null) return error.DuplicateHeader;
            slot.* = value;
        }
    }
    const st = fields[2] orelse return error.MissingTarget;
    if (!known_target(st)) return error.UnexpectedTarget;
    const url = fields[0] orelse return error.MissingLocation;
    const usn = fields[1] orelse return error.MissingIdentity;
    if (url.len == 0 or url.len > location_bytes_max or usn.len == 0 or usn.len > 256)
        return error.InvalidSsdp;
    return .{ .location = url, .identity = usn };
}

pub const DiscoveryOptions = struct {
    gateway: ?std.Io.net.IpAddress = null,
    local_address: std.Io.net.IpAddress,
    destination: std.Io.net.IpAddress = .{
        .ip4 = .{ .bytes = .{ 239, 255, 255, 250 }, .port = 1900 },
    },
    timeout_ms: u32 = 3000,
};

pub fn location_matches(location: []const u8, responder: std.Io.net.Ip4Address) bool {
    const url = urls.parse(location) catch return false;
    if (url.secure) return false;
    const literal = url.literal orelse return false;
    if (literal != .ip4) return false;
    return std.mem.eql(u8, &literal.ip4.bytes, &responder.bytes);
}

fn trusted_responder(bytes: [4]u8) bool {
    return bytes[0] == 10 or bytes[0] == 127 or
        (bytes[0] == 172 and bytes[1] & 0xf0 == 16) or
        (bytes[0] == 192 and bytes[1] == 168) or
        (bytes[0] == 169 and bytes[1] == 254) or
        (bytes[0] == 100 and bytes[1] & 0xc0 == 64);
}

pub fn discover(io: std.Io, options: DiscoveryOptions, output: []u8) !Found {
    if (options.local_address != .ip4 or options.destination != .ip4)
        return error.DiscoveryAddressFamilyUnsupported;
    if (options.gateway) |gateway| if (gateway != .ip4)
        return error.DiscoveryAddressFamilyUnsupported;
    if (options.timeout_ms == 0 or options.timeout_ms > 10000) return error.InvalidTimeout;
    if (output.len < location_bytes_max) return error.BufferTooSmall;
    var local = options.local_address;
    local.setPort(0);
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const finish = std.Io.Clock.boot.now(io).nanoseconds +
        @as(i96, options.timeout_ms) * std.time.ns_per_ms;
    const timeout: std.Io.Timeout = .{ .deadline = .{
        .clock = .boot,
        .raw = .{ .nanoseconds = finish },
    } };
    var search: [search_bytes_max]u8 = undefined;
    for (search_targets) |target| {
        const request = try encode_search(target, &search);
        try socket.sendTimeout(io, &options.destination, request, timeout);
    }
    return collect(io, socket, options, timeout, output);
}

fn collect(
    io: std.Io,
    socket: std.Io.net.Socket,
    options: DiscoveryOptions,
    timeout: std.Io.Timeout,
    output: []u8,
) !Found {
    var fallback: ?Found = null;
    var bytes: [8193]u8 = undefined;
    for (0..packets_max) |_| {
        const packet = socket.receiveTimeout(io, &bytes, timeout) catch |err| switch (err) {
            error.Timeout => break,
            else => return err,
        };
        if (packet.flags.trunc or packet.from != .ip4) continue;
        const responder = packet.from.ip4;
        const advertisement = decode(packet.data) catch continue;
        if (!location_matches(advertisement.location, responder)) continue;
        const preferred = if (options.gateway) |gateway|
            std.mem.eql(u8, &gateway.ip4.bytes, &responder.bytes)
        else
            false;
        if (!preferred and (fallback != null or !trusted_responder(responder.bytes))) continue;
        const half = output.len / 2;
        const region = if (preferred) output[0..half] else output[half..];
        if (advertisement.location.len > region.len) continue;
        @memcpy(region[0..advertisement.location.len], advertisement.location);
        const found: Found = .{
            .location = region[0..advertisement.location.len],
            .responder = responder,
        };
        if (preferred or options.gateway == null) return found;
        fallback = found;
    }
    return fallback orelse error.UpnpGatewayNotFound;
}

const FakeDiscovery = struct {
    socket: std.Io.net.Socket,
    searches: usize = 0,

    fn run(self: *FakeDiscovery, io: std.Io) !void {
        const timeout: std.Io.Timeout = .{ .duration = .{
            .clock = .boot,
            .raw = .fromSeconds(2),
        } };
        var bytes: [1024]u8 = undefined;
        for (0..search_targets.len) |index| {
            const request = try self.socket.receiveTimeout(io, &bytes, timeout);
            try std.testing.expect(std.mem.startsWith(u8, request.data, "M-SEARCH * HTTP/1.1\r\n"));
            try std.testing.expect(std.mem.indexOf(u8, request.data, "ssdp:discover") != null);
            self.searches += 1;
            if (index != 2) continue;
            const forged = "HTTP/1.1 200 OK\r\n" ++
                "ST: urn:schemas-upnp-org:service:WANIPConnection:1\r\n" ++
                "USN: uuid:forged\r\nLOCATION: http://127.0.0.9:8080/d.xml\r\n\r\n";
            try self.socket.sendTimeout(io, &request.from, forged, timeout);
            const response = "HTTP/1.1 200 OK\r\n" ++
                "ST: urn:schemas-upnp-org:service:WANIPConnection:1\r\n" ++
                "USN: uuid:independent-fake::urn:schemas-upnp-org:service:WANIPConnection:1\r\n" ++
                "LOCATION: http://127.0.0.1:8080/description.xml\r\n\r\n";
            try self.socket.sendTimeout(io, &request.from, response, timeout);
        }
    }
};

test "loopback SSDP gateway answers multi-target search with a source-bound location" {
    const io = testing_io;
    const local: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var gateway: FakeDiscovery = .{
        .socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp }),
    };
    defer gateway.socket.close(io);
    var future = try io.concurrent(FakeDiscovery.run, .{ &gateway, io });
    defer future.cancel(io) catch {};
    var output: [2 * location_bytes_max]u8 = undefined;
    const found = try discover(io, .{
        .gateway = gateway.socket.address,
        .local_address = local,
        .destination = gateway.socket.address,
    }, &output);
    try future.await(io);
    try std.testing.expectEqual(search_targets.len, gateway.searches);
    try std.testing.expectEqualStrings("http://127.0.0.1:8080/description.xml", found.location);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &found.responder.bytes);
}

test "SSDP decode accepts service targets and rejects unknown or duplicate headers" {
    const valid = "HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:service:WANPPPConnection:1\r\n" ++
        "USN: uuid:x\r\nLocation: http://10.0.0.1:1900/d.xml\r\n\r\n";
    const advertisement = try decode(valid);
    try std.testing.expectEqualStrings("http://10.0.0.1:1900/d.xml", advertisement.location);
    try std.testing.expect(location_matches(advertisement.location, .{
        .bytes = .{ 10, 0, 0, 1 },
        .port = 0,
    }));
    try std.testing.expect(!location_matches(advertisement.location, .{
        .bytes = .{ 10, 0, 0, 2 },
        .port = 0,
    }));
    try std.testing.expectError(error.UnexpectedTarget, decode("HTTP/1.1 200 OK\r\n" ++
        "ST: upnp:rootdevice\r\nUSN: x\r\nLOCATION: http://10.0.0.1/\r\n\r\n"));
    try std.testing.expectError(error.DuplicateHeader, decode("HTTP/1.1 200 OK\r\n" ++
        "ST: a\r\nST: b\r\n\r\n"));
    try std.testing.expectError(error.InvalidSsdp, decode("HTTP/1.1 200 OK\r\n"));
}
