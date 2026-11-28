const std = @import("std");
const Io = std.Io;

pub const Error = error{ InvalidEndpoint, InvalidPort };
pub const Endpoint = struct {
    host: []const u8,
    port: u16,
    literal: ?Io.net.IpAddress,

    pub fn eql(self: Endpoint, other: Endpoint) bool {
        if (self.port != other.port) return false;
        if (self.literal) |address| {
            const second = other.literal orelse return false;
            return address.eql(&second);
        }
        return other.literal == null and std.ascii.eqlIgnoreCase(
            std.mem.trimEnd(u8, self.host, "."),
            std.mem.trimEnd(u8, other.host, "."),
        );
    }
};

pub fn parse(source: []const u8) Error!Endpoint {
    if (source.len == 0 or source.len > 512) return error.InvalidEndpoint;
    for (source) |byte| {
        if (byte <= 0x20 or byte >= 0x7f or byte == '@' or byte == '/' or byte == '?') {
            return error.InvalidEndpoint;
        }
    }
    const host_port = try split_authority(source);
    var literal: ?Io.net.IpAddress = null;
    if (source[0] == '[') {
        literal = Io.net.IpAddress.parseIp6(host_port.host, host_port.port) catch
            return error.InvalidEndpoint;
    } else {
        literal = Io.net.IpAddress.parseIp4(host_port.host, host_port.port) catch null;
        if (literal == null) {
            _ = Io.net.HostName.init(host_port.host) catch return error.InvalidEndpoint;
            if (std.mem.indexOfScalar(u8, host_port.host, '%') != null) {
                return error.InvalidEndpoint;
            }
        }
    }
    return .{ .host = host_port.host, .port = host_port.port, .literal = literal };
}

const HostPort = struct { host: []const u8, port: u16 };

fn split_authority(authority: []const u8) Error!HostPort {
    const separator = if (authority[0] == '[') bracket: {
        const close = std.mem.indexOfScalar(u8, authority, ']') orelse
            return error.InvalidEndpoint;
        if (close + 1 >= authority.len or authority[close + 1] != ':') {
            return error.InvalidPort;
        }
        break :bracket close + 1;
    } else std.mem.indexOfScalar(u8, authority, ':') orelse return error.InvalidPort;
    const first: usize = if (authority[0] == '[') 1 else 0;
    const last = if (first == 1) separator - 1 else separator;
    if (first == last) return error.InvalidEndpoint;
    const port_text = authority[separator + 1 ..];
    if (port_text.len == 0) return error.InvalidPort;
    for (port_text) |byte| if (byte < '0' or byte > '9') return error.InvalidPort;
    const port = std.fmt.parseInt(u16, port_text, 10) catch return error.InvalidPort;
    if (port == 0) return error.InvalidPort;
    return .{ .host = authority[first..last], .port = port };
}
