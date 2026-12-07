const std = @import("std");
const Io = std.Io;

pub const announce_path_suffix = "/announce";
const ipv4_mapped_prefix = [12]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff };

pub fn local(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| local_ipv4(value.bytes),
        .ip6 => |value| local_ipv6(value.bytes),
    };
}

fn local_ipv4(bytes: [4]u8) bool {
    return bytes[0] == 10 or bytes[0] == 127 or
        (bytes[0] == 172 and bytes[1] & 0xf0 == 16) or
        (bytes[0] == 192 and bytes[1] == 168) or
        (bytes[0] == 169 and bytes[1] == 254) or
        (bytes[0] == 100 and bytes[1] & 0xc0 == 64);
}

fn local_ipv6(bytes: [16]u8) bool {
    if (std.mem.eql(u8, bytes[0..12], &ipv4_mapped_prefix)) return local_ipv4(bytes[12..16].*);
    const loopback = std.mem.allEqual(u8, bytes[0..15], 0) and bytes[15] == 1;
    const unique_local = bytes[0] & 0xfe == 0xfc;
    const link_local = bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80;
    return loopback or unique_local or link_local;
}

fn unspecified(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
}

pub fn announce_path(target: []const u8) bool {
    const path_end = std.mem.indexOfScalar(u8, target, '?') orelse target.len;
    return std.mem.endsWith(u8, target[0..path_end], announce_path_suffix);
}

pub const Tracker = struct {
    address: Io.net.IpAddress,
    target: []const u8,
    mitigation: bool,
};

pub fn admit_tracker(tracker: Tracker) !void {
    if (!tracker.mitigation or unspecified(tracker.address)) return;
    if (!local(tracker.address)) return;
    if (!announce_path(tracker.target)) return error.SsrfRejected;
}

pub fn admit_webseed(address: Io.net.IpAddress, local_network_allowed: bool) !void {
    if (local_network_allowed or unspecified(address)) return;
    if (local(address)) return error.SsrfRejected;
}

fn parse(text: []const u8) !Io.net.IpAddress {
    return Io.net.IpAddress.parseLiteral(text);
}

test "SSRF admission: loopback private link-local CGNAT and ULA addresses are local" {
    for ([_][]const u8{
        "127.0.0.1:80",   "10.1.2.3:80",    "172.16.0.1:80", "172.31.255.1:80",
        "192.168.1.1:80", "169.254.1.1:80", "100.64.0.1:80", "[::1]:80",
        "[fc00::1]:80",   "[fd12::1]:80",   "[fe80::1]:80",  "[::ffff:192.168.0.1]:80",
    }) |text| try std.testing.expect(local(try parse(text)));
    for ([_][]const u8{
        "8.8.8.8:80",          "172.32.0.1:80", "100.128.0.1:80", "[2001:db8::1]:80",
        "[::ffff:8.8.8.8]:80", "1.1.1.1:443",
    }) |text| try std.testing.expect(!local(try parse(text)));
}

test "SSRF admission: local trackers need the conventional announce path" {
    const loopback = try parse("127.0.0.1:9091");
    try admit_tracker(.{ .address = loopback, .target = "/announce", .mitigation = true });
    try admit_tracker(.{ .address = loopback, .target = "/x/announce?pk=1", .mitigation = true });
    try std.testing.expectError(error.SsrfRejected, admit_tracker(.{
        .address = loopback,
        .target = "/transmission/rpc",
        .mitigation = true,
    }));
    try std.testing.expectError(error.SsrfRejected, admit_tracker(.{
        .address = try parse("192.168.1.1:80"),
        .target = "/cgi-bin/x?announce",
        .mitigation = true,
    }));
    try admit_tracker(.{ .address = loopback, .target = "/transmission/rpc", .mitigation = false });
    try admit_tracker(.{ .address = try parse("8.8.8.8:80"), .target = "/x", .mitigation = true });
    try admit_tracker(.{ .address = try parse("0.0.0.0:80"), .target = "/x", .mitigation = true });
}

test "SSRF admission: local webseeds need an explicit opt in" {
    try std.testing.expectError(error.SsrfRejected, admit_webseed(try parse("10.0.0.1:80"), false));
    try std.testing.expectError(error.SsrfRejected, admit_webseed(try parse("[::1]:80"), false));
    try admit_webseed(try parse("10.0.0.1:80"), true);
    try admit_webseed(try parse("93.184.216.34:80"), false);
    try admit_webseed(try parse("0.0.0.0:80"), false);
}
