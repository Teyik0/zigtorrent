const std = @import("std");
const dht_node = @import("../dht/node.zig");

pub const bootstrap_nodes_bytes_max = 512;
pub const bootstrap_nodes_default = "dht.libtorrent.org:25401,router.bittorrent.com:6881," ++
    "router.utorrent.com:6881,dht.transmissionbt.com:6881";
pub const announce_interval_s_max = std.math.maxInt(u32) / std.time.ms_per_s;
pub const Routers = [dht_node.routers_max]dht_node.Router;

comptime {
    std.debug.assert(bootstrap_nodes_default.len <= bootstrap_nodes_bytes_max);
}

const bootstrap_nodes_default_bytes = default_bytes: {
    var bytes: [bootstrap_nodes_bytes_max]u8 = @splat(0);
    @memcpy(bytes[0..bootstrap_nodes_default.len], bootstrap_nodes_default);
    break :default_bytes bytes;
};

pub const Dht = struct {
    enabled: bool = true,
    read_only: bool = false,
    node: dht_node.Settings = .{},
    bootstrap_nodes: [bootstrap_nodes_bytes_max]u8 = bootstrap_nodes_default_bytes,
    bootstrap_nodes_len: u16 = bootstrap_nodes_default.len,

    pub fn bootstrap_text(self: *const Dht) []const u8 {
        return self.bootstrap_nodes[0..self.bootstrap_nodes_len];
    }

    pub fn set_bootstrap_text(self: *Dht, text: []const u8) !void {
        if (text.len > bootstrap_nodes_bytes_max) return error.InvalidSessionState;
        var routers: Routers = undefined;
        _ = try parse_routers(text, &routers);
        @memcpy(self.bootstrap_nodes[0..text.len], text);
        self.bootstrap_nodes_len = @intCast(text.len);
    }

    pub fn validate(self: *const Dht) !void {
        try self.node.validate();
        var routers: Routers = undefined;
        _ = try parse_routers(self.bootstrap_text(), &routers);
    }
};

pub fn parse_routers(text: []const u8, output: *Routers) ![]const dht_node.Router {
    var count: usize = 0;
    var entries = std.mem.splitScalar(u8, text, ',');
    while (entries.next()) |raw| {
        const entry = std.mem.trim(u8, raw, " \t");
        if (entry.len == 0) continue;
        if (count == output.len) return error.TooManyDhtRouters;
        output[count] = try parse_router(entry);
        count += 1;
    }
    return output[0..count];
}

fn parse_router(entry: []const u8) !dht_node.Router {
    const colon = std.mem.lastIndexOfScalar(u8, entry, ':') orelse return error.InvalidDhtRouter;
    var host = entry[0..colon];
    if (host.len >= 2 and host[0] == '[' and host[host.len - 1] == ']')
        host = host[1 .. host.len - 1];
    if (host.len == 0 or host.len > dht_node.router_host_bytes_max) return error.InvalidDhtRouter;
    if (std.mem.indexOfAny(u8, host, "\x00[] \t") != null) return error.InvalidDhtRouter;
    const port = std.fmt.parseInt(u16, entry[colon + 1 ..], 10) catch
        return error.InvalidDhtRouter;
    if (port == 0) return error.InvalidPort;
    return .{ .host = host, .port = port };
}

test "DHT session settings: libtorrent bootstrap list parses into bounded routers" {
    var routers: Routers = undefined;
    const defaults = try parse_routers(bootstrap_nodes_default, &routers);
    try std.testing.expectEqual(dht_node.default_routers.len, defaults.len);
    for (defaults, dht_node.default_routers) |parsed, expected| {
        try std.testing.expectEqualStrings(expected.host, parsed.host);
        try std.testing.expectEqual(expected.port, parsed.port);
    }
    const listed = try parse_routers(" 127.0.0.1:7000 ,, [::1]:7001,", &routers);
    try std.testing.expectEqual(@as(usize, 2), listed.len);
    try std.testing.expectEqualStrings("::1", listed[1].host);
    try std.testing.expectEqual(@as(usize, 0), (try parse_routers("", &routers)).len);
    try std.testing.expectError(error.InvalidDhtRouter, parse_routers("host", &routers));
    try std.testing.expectError(error.InvalidDhtRouter, parse_routers(":1", &routers));
    try std.testing.expectError(error.InvalidDhtRouter, parse_routers("a:70000", &routers));
    try std.testing.expectError(error.InvalidPort, parse_routers("a:0", &routers));
    try std.testing.expectError(error.InvalidDhtRouter, parse_routers("a\x00b:1", &routers));
    const many = "a:1,a:1,a:1,a:1,a:1,a:1,a:1,a:1,a:1";
    try std.testing.expectError(error.TooManyDhtRouters, parse_routers(many, &routers));
}

test "DHT session settings: defaults validate and hostile text is rejected" {
    var settings: Dht = .{};
    try settings.validate();
    try std.testing.expectEqualStrings(bootstrap_nodes_default, settings.bootstrap_text());
    try settings.set_bootstrap_text("");
    try std.testing.expectEqual(@as(usize, 0), settings.bootstrap_text().len);
    try std.testing.expectError(error.InvalidDhtRouter, settings.set_bootstrap_text("x"));
    const long: [bootstrap_nodes_bytes_max + 1]u8 = @splat('a');
    try std.testing.expectError(error.InvalidSessionState, settings.set_bootstrap_text(&long));
    settings.node.max_peers_reply = 0;
    try std.testing.expectError(error.InvalidDhtSettings, settings.validate());
}
