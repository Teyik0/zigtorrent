const std = @import("std");
const rtc_peer = @import("rtc_peer.zig");
const wire = @import("../net/turn/wire.zig");
const Io = std.Io;

pub const servers_max = 2;
pub const url_bytes_max = 256;
pub const port_default = 3478;

pub const Server = struct {
    url: []const u8,
    username: []const u8 = "",
    credential: []const u8 = "",
};

pub const Table = struct {
    usernames: [servers_max][wire.username_bytes_max]u8 = undefined,
    credentials: [servers_max][wire.password_bytes_max]u8 = undefined,
    entries: [servers_max]rtc_peer.TurnServer = undefined,
    entries_len: u8 = 0,

    pub fn configure(self: *Table, configured: []const Server) !void {
        var addresses: [servers_max]Io.net.IpAddress = undefined;
        try validate(configured, &addresses);
        self.clear();
        for (configured, 0..) |server, index| {
            const username = self.usernames[index][0..server.username.len];
            const credential = self.credentials[index][0..server.credential.len];
            @memcpy(username, server.username);
            @memcpy(credential, server.credential);
            self.entries[index] = .{
                .address = addresses[index],
                .credentials = .{ .username = username, .password = credential },
            };
        }
        self.entries_len = @intCast(configured.len);
    }

    pub fn servers(self: *const Table) []const rtc_peer.TurnServer {
        return self.entries[0..self.entries_len];
    }

    pub fn clear(self: *Table) void {
        std.crypto.secureZero(u8, std.mem.asBytes(&self.usernames));
        std.crypto.secureZero(u8, std.mem.asBytes(&self.credentials));
        self.entries_len = 0;
    }
};

pub fn validate(servers: []const Server, addresses: *[servers_max]Io.net.IpAddress) !void {
    if (servers.len > servers_max) return error.TurnServersFull;
    for (servers, 0..) |server, index| {
        addresses[index] = try parse_url(server.url);
        const credentials: wire.Credentials = .{
            .username = server.username,
            .password = server.credential,
        };
        try credentials.validate();
    }
}

pub fn parse_url(url: []const u8) !Io.net.IpAddress {
    if (url.len == 0 or url.len > url_bytes_max) return error.InvalidTurnUrl;
    if (std.mem.startsWith(u8, url, "turns:")) return error.TurnTlsUnsupported;
    if (!std.mem.startsWith(u8, url, "turn:")) return error.TurnSchemeUnsupported;
    const rest = url["turn:".len..];
    const query_start = std.mem.indexOfScalar(u8, rest, '?');
    if (query_start) |start| {
        if (!std.mem.eql(u8, rest[start + 1 ..], "transport=udp"))
            return error.TurnTransportUnsupported;
    }
    const authority = rest[0 .. query_start orelse rest.len];
    const address = parse_authority(authority) catch return error.TurnServerAddressRequired;
    if (address.getPort() == 0) return error.InvalidPort;
    if (unspecified(address)) return error.TurnServerAddressRequired;
    return address;
}

fn parse_authority(authority: []const u8) !Io.net.IpAddress {
    if (authority.len == 0) return error.InvalidTurnUrl;
    if (authority[0] == '[') {
        if (std.mem.indexOf(u8, authority, "]:") != null)
            return Io.net.IpAddress.parseLiteral(authority);
        if (authority[authority.len - 1] != ']') return error.InvalidTurnUrl;
        return Io.net.IpAddress.parse(authority[1 .. authority.len - 1], port_default);
    }
    if (std.mem.indexOfScalar(u8, authority, ':') != null)
        return Io.net.IpAddress.parseLiteral(authority);
    return Io.net.IpAddress.parse(authority, port_default);
}

fn unspecified(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
}

test "rtc turn: URLs require literal UDP TURN servers with default port" {
    const plain = try parse_url("turn:127.0.0.1");
    try std.testing.expectEqual(@as(u16, port_default), plain.getPort());
    const ported = try parse_url("turn:127.0.0.1:5349?transport=udp");
    try std.testing.expectEqual(@as(u16, 5349), ported.getPort());
    const ip6 = try parse_url("turn:[::1]:3479");
    try std.testing.expect(ip6 == .ip6 and ip6.getPort() == 3479);
    try std.testing.expectEqual(@as(u16, port_default), (try parse_url("turn:[::1]")).getPort());
    try std.testing.expectError(error.TurnTlsUnsupported, parse_url("turns:127.0.0.1"));
    try std.testing.expectError(error.TurnSchemeUnsupported, parse_url("stun:127.0.0.1"));
    try std.testing.expectError(
        error.TurnTransportUnsupported,
        parse_url("turn:127.0.0.1?transport=tcp"),
    );
    try std.testing.expectError(
        error.TurnServerAddressRequired,
        parse_url("turn:turn.example.com"),
    );
    try std.testing.expectError(error.TurnServerAddressRequired, parse_url("turn:0.0.0.0"));
    try std.testing.expectError(error.InvalidPort, parse_url("turn:127.0.0.1:0"));
    try std.testing.expectError(error.InvalidTurnUrl, parse_url(""));
}

test "rtc turn: table copies bounded credentials and clears them on reconfiguration" {
    var table: Table = .{};
    var username = "user".*;
    var credential = "secret".*;
    try table.configure(&.{.{
        .url = "turn:127.0.0.1:3478",
        .username = &username,
        .credential = &credential,
    }});
    @memset(&username, 'x');
    @memset(&credential, 'y');
    try std.testing.expectEqual(@as(usize, 1), table.servers().len);
    try std.testing.expectEqualStrings("user", table.servers()[0].credentials.username);
    try std.testing.expectEqualStrings("secret", table.servers()[0].credentials.password);
    try std.testing.expectError(error.TurnServersFull, table.configure(&.{
        .{ .url = "turn:127.0.0.1", .username = "a", .credential = "b" },
        .{ .url = "turn:127.0.0.1", .username = "a", .credential = "b" },
        .{ .url = "turn:127.0.0.1", .username = "a", .credential = "b" },
    }));
    try std.testing.expectEqual(@as(usize, 1), table.servers().len);
    try table.configure(&.{});
    try std.testing.expectEqual(@as(usize, 0), table.servers().len);
    try std.testing.expect(std.mem.allEqual(u8, &table.credentials[0], 0));
}
