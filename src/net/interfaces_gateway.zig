const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;
const posix = std.posix;
const iphlpapi = @import("iphlpapi.zig");

pub const bytes_max = 65536;
pub const Family = enum { ip4, ip6 };
pub const Gateway = struct { address: Io.net.IpAddress, interface_index: u32 = 0 };
pub const Routes = struct { ip4: ?Gateway = null, ip6: ?Gateway = null };
pub const LinuxRoute = struct { address: Io.net.IpAddress, device: []const u8, metric: u32 };
pub const windows_routes_max = 4096;
pub const WindowsRouteOptions = struct { family: Family, preferred_interface_index: u32 = 0 };

const darwin_header_bytes = 92;
const darwin_version = 5;
const darwin_family_ip4 = 2;
const darwin_family_ip6 = 30;
const flag_up = 0x1;
const flag_gateway = 0x2;
const darwin_flags_rejected = 0x8 | 0x1000;
const darwin_flag_interface_scope = 0x1000000;
const linux_ipv6_flag_reject = 0x200;

pub fn discover(io: Io, buffer: []u8) !Routes {
    try io.checkCancel();
    if (buffer.len < bytes_max) return error.BufferTooSmall;
    return switch (builtin.os.tag) {
        .macos, .ios, .tvos, .watchos, .visionos => discover_darwin(buffer),
        .linux => discover_linux(io, buffer),
        .windows => discover_windows(io),
        else => error.GatewayDiscoveryUnsupported,
    };
}

fn discover_darwin(buffer: []u8) !Routes {
    var routes: Routes = .{};
    routes.ip4 = try parse_darwin(try darwin_dump(buffer, darwin_family_ip4), .ip4);
    routes.ip6 = try parse_darwin(try darwin_dump(buffer, darwin_family_ip6), .ip6);
    return routes;
}

fn darwin_dump(buffer: []u8, family: c_int) ![]const u8 {
    const mib: [6]c_int = .{ 4, 17, 0, family, 2, flag_gateway };
    var length: usize = bytes_max;
    const rc = std.c.sysctl(&mib, mib.len, buffer.ptr, &length, null, 0);
    switch (posix.errno(rc)) {
        .SUCCESS => {},
        .NOMEM => return error.RouteTableTooLarge,
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.SystemResources,
    }
    if (length > bytes_max) return error.RouteTableTooLarge;
    return buffer[0..length];
}

fn discover_linux(io: Io, buffer: []u8) !Routes {
    var routes: Routes = .{};
    if (try read_proc(io, "/proc/net/route", buffer)) |text| {
        if (try parse_linux_ipv4(text, builtin.cpu.arch.endian())) |route|
            routes.ip4 = resolve_device(io, route);
    }
    if (try read_proc(io, "/proc/net/ipv6_route", buffer)) |text| {
        if (try parse_linux_ipv6(text)) |route| routes.ip6 = resolve_device(io, route);
    }
    return routes;
}

fn read_proc(io: Io, path: []const u8, buffer: []u8) !?[]const u8 {
    const text = Io.Dir.cwd().readFile(io, path, buffer[0..bytes_max]) catch |err|
        switch (err) {
            error.FileNotFound => return null,
            error.Canceled => return error.Canceled,
            else => return error.RouteTableUnavailable,
        };
    if (text.len == bytes_max) return error.RouteTableTooLarge;
    return text;
}

fn resolve_device(io: Io, route: LinuxRoute) Gateway {
    var result: Gateway = .{ .address = route.address };
    const name = Io.net.Interface.Name.fromSlice(route.device) catch return result;
    const interface = name.resolve(io) catch return result;
    result.interface_index = interface.index;
    if (result.address == .ip6 and link_local(result.address.ip6.bytes))
        result.address.ip6.interface = interface;
    return result;
}

pub fn parse_darwin(bytes: []const u8, family: Family) !?Gateway {
    if (bytes.len > bytes_max) return error.RouteTableTooLarge;
    var offset: usize = 0;
    var scoped: ?Gateway = null;
    while (offset < bytes.len) {
        const remaining = bytes[offset..];
        if (remaining.len < 4) return error.InvalidRouteTable;
        const length = read_u16(remaining, 0);
        if (length < 4 or length > remaining.len) return error.InvalidRouteTable;
        offset += length;
        const message = remaining[0..length];
        if (message[2] != darwin_version) continue;
        const flags = try darwin_flags(message);
        const gateway = try darwin_route(message, family) orelse continue;
        if (flags & darwin_flag_interface_scope == 0) return gateway;
        if (scoped == null) scoped = gateway;
    }
    return scoped;
}

fn darwin_flags(message: []const u8) !u32 {
    if (message.len < darwin_header_bytes) return error.InvalidRouteTable;
    return read_u32(message, 8);
}

fn darwin_route(message: []const u8, family: Family) !?Gateway {
    const flags = try darwin_flags(message);
    if (flags & (flag_up | flag_gateway) != flag_up | flag_gateway) return null;
    if (flags & darwin_flags_rejected != 0) return null;
    const present = read_u32(message, 12);
    var slots: [3]?[]const u8 = @splat(null);
    var cursor: usize = darwin_header_bytes;
    for (0..8) |bit| {
        if (present & (@as(u32, 1) << @intCast(bit)) == 0) continue;
        if (cursor >= message.len) return error.InvalidRouteTable;
        const length = message[cursor];
        const span = if (length == 0) 4 else std.mem.alignForward(usize, length, 4);
        if (span > message.len - cursor or length > message.len - cursor)
            return error.InvalidRouteTable;
        if (bit < slots.len) slots[bit] = message[cursor..][0..length];
        cursor += span;
    }
    const destination = slots[0] orelse return null;
    const gateway = slots[1] orelse return null;
    if (!darwin_default(destination, family)) return null;
    if (slots[2]) |mask| if (mask.len > 2 and !std.mem.allEqual(u8, mask[2..], 0)) return null;
    const index = read_u16(message, 4);
    const address = try darwin_address(gateway, family, index) orelse return null;
    return .{ .address = address, .interface_index = index };
}

fn darwin_default(destination: []const u8, family: Family) bool {
    return switch (family) {
        .ip4 => destination.len >= 8 and destination[1] == darwin_family_ip4 and
            std.mem.allEqual(u8, destination[4..8], 0),
        .ip6 => destination.len >= 24 and destination[1] == darwin_family_ip6 and
            std.mem.allEqual(u8, destination[8..24], 0),
    };
}

fn darwin_address(bytes: []const u8, family: Family, index: u16) !?Io.net.IpAddress {
    switch (family) {
        .ip4 => {
            if (bytes.len < 8 or bytes[1] != darwin_family_ip4) return null;
            const address = bytes[4..8].*;
            if (std.mem.allEqual(u8, &address, 0)) return error.InvalidRouteTable;
            return .{ .ip4 = .{ .bytes = address, .port = 0 } };
        },
        .ip6 => {
            if (bytes.len < 24 or bytes[1] != darwin_family_ip6) return null;
            var address = bytes[8..24].*;
            if (std.mem.allEqual(u8, &address, 0)) return error.InvalidRouteTable;
            var scope: u32 = if (bytes.len >= 28) read_u32(bytes, 24) else 0;
            if (link_local(address)) {
                const embedded = std.mem.readInt(u16, address[2..4], .big);
                @memset(address[2..4], 0);
                if (scope == 0) scope = embedded;
                if (scope == 0) scope = index;
            } else scope = 0;
            return .{ .ip6 = .{ .bytes = address, .port = 0, .interface = .{ .index = scope } } };
        },
    }
}

pub fn parse_linux_ipv4(text: []const u8, endian: std.builtin.Endian) !?LinuxRoute {
    if (text.len > bytes_max) return error.RouteTableTooLarge;
    var lines = std.mem.splitScalar(u8, text, '\n');
    const header = lines.next() orelse return error.InvalidRouteTable;
    if (!std.mem.startsWith(u8, header, "Iface")) return error.InvalidRouteTable;
    var best: ?LinuxRoute = null;
    while (lines.next()) |line| {
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        var fields: [8][]const u8 = undefined;
        try split_fields(line, &fields);
        const destination = try parse_hex(u32, fields[1]);
        const gateway = try parse_hex(u32, fields[2]);
        const flags = try parse_hex(u32, fields[3]);
        const metric = std.fmt.parseInt(u32, fields[6], 10) catch return error.InvalidRouteTable;
        const mask = try parse_hex(u32, fields[7]);
        if (destination != 0 or mask != 0 or gateway == 0) continue;
        if (flags & (flag_up | flag_gateway) != flag_up | flag_gateway) continue;
        if (best != null and best.?.metric <= metric) continue;
        var address: [4]u8 = undefined;
        std.mem.writeInt(u32, &address, gateway, endian);
        best = .{
            .address = .{ .ip4 = .{ .bytes = address, .port = 0 } },
            .device = try device_name(fields[0]),
            .metric = metric,
        };
    }
    return best;
}

pub fn parse_linux_ipv6(text: []const u8) !?LinuxRoute {
    if (text.len > bytes_max) return error.RouteTableTooLarge;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var best: ?LinuxRoute = null;
    while (lines.next()) |line| {
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        var fields: [10][]const u8 = undefined;
        try split_fields(line, &fields);
        const destination = try parse_hex_bytes(fields[0]);
        const prefix = try parse_hex(u8, fields[1]);
        const next_hop = try parse_hex_bytes(fields[4]);
        const metric = try parse_hex(u32, fields[5]);
        const flags = try parse_hex(u32, fields[8]);
        if (prefix != 0 or !std.mem.allEqual(u8, &destination, 0)) continue;
        if (std.mem.allEqual(u8, &next_hop, 0) or std.mem.eql(u8, fields[9], "lo")) continue;
        if (flags & (flag_up | flag_gateway) != flag_up | flag_gateway) continue;
        if (flags & linux_ipv6_flag_reject != 0) continue;
        if (best != null and best.?.metric <= metric) continue;
        best = .{
            .address = .{ .ip6 = .{ .bytes = next_hop, .port = 0 } },
            .device = try device_name(fields[9]),
            .metric = metric,
        };
    }
    return best;
}

fn split_fields(line: []const u8, fields: [][]const u8) !void {
    var tokens = std.mem.tokenizeAny(u8, line, " \t\r");
    for (fields) |*field| field.* = tokens.next() orelse return error.InvalidRouteTable;
}

fn device_name(text: []const u8) ![]const u8 {
    if (text.len == 0 or text.len > 15) return error.InvalidRouteTable;
    return text;
}

fn parse_hex(comptime T: type, text: []const u8) !T {
    if (text.len == 0 or text.len > @sizeOf(T) * 2) return error.InvalidRouteTable;
    return std.fmt.parseInt(T, text, 16) catch error.InvalidRouteTable;
}

fn parse_hex_bytes(text: []const u8) ![16]u8 {
    if (text.len != 32) return error.InvalidRouteTable;
    var result: [16]u8 = undefined;
    _ = std.fmt.hexToBytes(&result, text) catch return error.InvalidRouteTable;
    return result;
}

pub fn local_address_toward(destination: Io.net.IpAddress) !Io.net.IpAddress {
    if (builtin.os.tag == .windows) return windows_local_toward(destination);
    if (builtin.os.tag == .wasi) return error.GatewayDiscoveryUnsupported;
    var target = destination;
    if (target.getPort() == 0) target.setPort(9);
    const family = Io.Threaded.posixAddressFamily(&target);
    const rc = posix.system.socket(family, posix.SOCK.DGRAM, posix.IPPROTO.UDP);
    try route_success(posix.errno(rc));
    const fd: posix.fd_t = @intCast(rc);
    defer Io.Threaded.closeFd(fd);
    var native: Io.Threaded.PosixAddress = undefined;
    const length = Io.Threaded.addressToPosix(&target, &native);
    try route_success(posix.errno(posix.system.connect(fd, &native.any, length)));
    var local: Io.Threaded.PosixAddress = undefined;
    var local_length: posix.socklen_t = @sizeOf(Io.Threaded.PosixAddress);
    try route_success(posix.errno(posix.system.getsockname(fd, &local.any, &local_length)));
    if (local.any.family != family) return error.RouteUnavailable;
    var result = Io.Threaded.addressFromPosix(&local);
    result.setPort(0);
    if (result == .ip4 and std.mem.allEqual(u8, &result.ip4.bytes, 0))
        return error.RouteUnavailable;
    if (result == .ip6 and std.mem.allEqual(u8, &result.ip6.bytes, 0))
        return error.RouteUnavailable;
    return result;
}

fn route_success(status: posix.E) !void {
    return switch (status) {
        .SUCCESS => {},
        .NETUNREACH, .HOSTUNREACH, .ADDRNOTAVAIL, .NETDOWN => error.RouteUnavailable,
        .AFNOSUPPORT => error.AddressFamilyUnsupported,
        .ACCES, .PERM => error.AccessDenied,
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        .NOBUFS, .NOMEM => error.SystemResources,
        else => error.Unexpected,
    };
}

fn discover_windows(io: Io) !Routes {
    var routes: Routes = .{};
    routes.ip4 = try windows_default(.ip4);
    try io.checkCancel();
    routes.ip6 = try windows_default(.ip6);
    return routes;
}

fn windows_default(family: Family) !?Gateway {
    const preferred = windows_probe_interface(family);
    var table: ?*iphlpapi.ForwardTable = null;
    const status = iphlpapi.api.GetIpForwardTable2(windows_family(family), &table);
    if (status == iphlpapi.status_not_found or status == iphlpapi.status_not_supported)
        return null;
    try windows_route_status(status);
    const owned = table orelse return error.RouteTableUnavailable;
    defer iphlpapi.api.FreeMibTable(owned);
    if (owned.entries_len > windows_routes_max) return error.RouteTableTooLarge;
    const rows: [*]const iphlpapi.ForwardRow = @ptrCast(&owned.first_row);
    return parse_windows(rows[0..owned.entries_len], .{
        .family = family,
        .preferred_interface_index = preferred,
    });
}

fn windows_probe_interface(family: Family) u32 {
    const probe: Io.net.IpAddress = switch (family) {
        .ip4 => .{ .ip4 = .{ .bytes = .{ 8, 8, 8, 8 }, .port = 0 } },
        .ip6 => Io.net.IpAddress.parseIp6("2001:4860:4860::8888", 0) catch return 0,
    };
    const route = windows_best_route(probe) catch return 0;
    return route.row.interface_index;
}

const WindowsBestRoute = struct { row: iphlpapi.ForwardRow, source: iphlpapi.Sockaddr };

fn windows_best_route(destination: Io.net.IpAddress) !WindowsBestRoute {
    const target = windows_sockaddr(destination);
    var result: WindowsBestRoute = .{ .row = .{}, .source = .{} };
    const row = &result.row;
    const source = &result.source;
    try windows_route_status(iphlpapi.api.GetBestRoute2(null, 0, null, &target, 0, row, source));
    return result;
}

fn windows_local_toward(destination: Io.net.IpAddress) !Io.net.IpAddress {
    const route = try windows_best_route(destination);
    const family: Family = if (destination == .ip4) .ip4 else .ip6;
    return parse_windows_source(route.source, family, route.row.interface_index);
}

fn windows_route_status(status: u32) !void {
    return switch (status) {
        iphlpapi.status_success => {},
        iphlpapi.status_not_found,
        iphlpapi.status_network_unreachable,
        iphlpapi.status_host_unreachable,
        => error.RouteUnavailable,
        iphlpapi.status_not_supported => error.AddressFamilyUnsupported,
        iphlpapi.status_access_denied => error.AccessDenied,
        iphlpapi.status_not_enough_memory => error.SystemResources,
        else => error.Unexpected,
    };
}

fn windows_family(family: Family) u16 {
    return switch (family) {
        .ip4 => iphlpapi.family_ip4,
        .ip6 => iphlpapi.family_ip6,
    };
}

pub fn windows_sockaddr(address: Io.net.IpAddress) iphlpapi.Sockaddr {
    return switch (address) {
        .ip4 => |ip4| .{
            .family = iphlpapi.family_ip4,
            .port = std.mem.nativeToBig(u16, ip4.port),
            .ip4_bytes = ip4.bytes,
        },
        .ip6 => |ip6| .{
            .family = iphlpapi.family_ip6,
            .port = std.mem.nativeToBig(u16, ip6.port),
            .ip6_bytes = ip6.bytes,
            .scope_id = ip6.interface.index,
        },
    };
}

pub fn parse_windows(rows: []const iphlpapi.ForwardRow, options: WindowsRouteOptions) !?Gateway {
    if (rows.len > windows_routes_max) return error.RouteTableTooLarge;
    var best: ?Gateway = null;
    var best_metric: u32 = 0;
    var best_preferred = false;
    for (rows) |row| {
        const gateway = try windows_route(row, options.family) orelse continue;
        const preferred = options.preferred_interface_index != 0 and
            options.preferred_interface_index == row.interface_index;
        if (best != null) {
            if (best_preferred and !preferred) continue;
            if (best_preferred == preferred and best_metric <= row.metric) continue;
        }
        best = gateway;
        best_metric = row.metric;
        best_preferred = preferred;
    }
    return best;
}

fn windows_route(row: iphlpapi.ForwardRow, family: Family) !?Gateway {
    const prefix = row.destination_prefix;
    const length_max: u8 = if (family == .ip4) 32 else 128;
    if (prefix.prefix_length > length_max) return error.InvalidRouteTable;
    if (prefix.prefix_length != 0 or row.loopback != 0) return null;
    if (prefix.prefix.family != windows_family(family)) return null;
    if (row.next_hop.family != windows_family(family)) return null;
    const address: Io.net.IpAddress = switch (family) {
        .ip4 => address: {
            if (!std.mem.allEqual(u8, &prefix.prefix.ip4_bytes, 0)) return null;
            if (std.mem.allEqual(u8, &row.next_hop.ip4_bytes, 0)) return null;
            break :address .{ .ip4 = .{ .bytes = row.next_hop.ip4_bytes, .port = 0 } };
        },
        .ip6 => address: {
            if (!std.mem.allEqual(u8, &prefix.prefix.ip6_bytes, 0)) return null;
            const bytes = row.next_hop.ip6_bytes;
            if (std.mem.allEqual(u8, &bytes, 0)) return null;
            const scope = windows_scope(bytes, row.next_hop, row.interface_index);
            const ip6: Io.net.Ip6Address = .{ .bytes = bytes, .port = 0, .interface = .{
                .index = scope,
            } };
            break :address .{ .ip6 = ip6 };
        },
    };
    return .{ .address = address, .interface_index = row.interface_index };
}

fn windows_scope(bytes: [16]u8, sockaddr: iphlpapi.Sockaddr, interface_index: u32) u32 {
    if (!link_local(bytes)) return 0;
    return if (sockaddr.scope_id != 0) sockaddr.scope_id else interface_index;
}

pub fn parse_windows_source(
    source: iphlpapi.Sockaddr,
    family: Family,
    interface_index: u32,
) !Io.net.IpAddress {
    if (source.family != windows_family(family)) return error.RouteUnavailable;
    switch (family) {
        .ip4 => {
            if (std.mem.allEqual(u8, &source.ip4_bytes, 0)) return error.RouteUnavailable;
            return .{ .ip4 = .{ .bytes = source.ip4_bytes, .port = 0 } };
        },
        .ip6 => {
            const bytes = source.ip6_bytes;
            if (std.mem.allEqual(u8, &bytes, 0)) return error.RouteUnavailable;
            const scope = windows_scope(bytes, source, interface_index);
            return .{ .ip6 = .{ .bytes = bytes, .port = 0, .interface = .{ .index = scope } } };
        },
    }
}

pub fn link_local(bytes: [16]u8) bool {
    return bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80;
}

pub fn global_unicast(bytes: [16]u8) bool {
    return bytes[0] & 0xe0 == 0x20;
}

fn read_u16(bytes: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, bytes[offset..][0..2], .little);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

const DarwinRoute = struct {
    flags: u32 = flag_up | flag_gateway,
    index: u16 = 4,
    destination: []const u8,
    gateway: []const u8,
    mask: ?[]const u8 = null,
};

fn darwin_test_message(output: []u8, route: DarwinRoute) usize {
    @memset(output[0..darwin_header_bytes], 0);
    output[2] = darwin_version;
    output[3] = 4;
    std.mem.writeInt(u16, output[4..6], route.index, .little);
    std.mem.writeInt(u32, output[8..12], route.flags, .little);
    const present: u32 = if (route.mask == null) 3 else 7;
    std.mem.writeInt(u32, output[12..16], present, .little);
    var cursor: usize = darwin_header_bytes;
    const parts = [_]?[]const u8{ route.destination, route.gateway, route.mask };
    for (parts) |optional| {
        const part = optional orelse continue;
        const span = if (part.len == 0) 4 else std.mem.alignForward(usize, part.len, 4);
        @memset(output[cursor..][0..span], 0);
        @memcpy(output[cursor..][0..part.len], part);
        cursor += span;
    }
    std.mem.writeInt(u16, output[0..2], @intCast(cursor), .little);
    return cursor;
}

const sockaddr_ip4_default = [_]u8{ 16, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };

fn sockaddr_ip4(address: [4]u8) [16]u8 {
    var result = sockaddr_ip4_default;
    @memcpy(result[4..8], &address);
    return result;
}

fn sockaddr_ip6(address: [16]u8, scope: u32) [28]u8 {
    var result: [28]u8 = @splat(0);
    result[0] = 28;
    result[1] = darwin_family_ip6;
    @memcpy(result[8..24], &address);
    std.mem.writeInt(u32, result[24..28], scope, .little);
    return result;
}

test "gateway: darwin dump prefers unscoped default route over scoped and specific routes" {
    var bytes: [1024]u8 = undefined;
    var end: usize = 0;
    const subnet = sockaddr_ip4(.{ 10, 0, 0, 0 });
    const scoped = sockaddr_ip4(.{ 10, 9, 9, 1 });
    const router = sockaddr_ip4(.{ 192, 168, 1, 254 });
    const link = [_]u8{ 20, 18, 4, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    end += darwin_test_message(bytes[end..], .{ .destination = &subnet, .gateway = &scoped });
    end += darwin_test_message(bytes[end..], .{
        .destination = &sockaddr_ip4_default,
        .gateway = &link,
    });
    end += darwin_test_message(bytes[end..], .{
        .flags = flag_up | flag_gateway | darwin_flag_interface_scope,
        .destination = &sockaddr_ip4_default,
        .gateway = &scoped,
        .mask = &.{},
    });
    end += darwin_test_message(bytes[end..], .{
        .flags = flag_up | flag_gateway | 0x8,
        .destination = &sockaddr_ip4_default,
        .gateway = &scoped,
    });
    const unscoped_offset = end;
    end += darwin_test_message(bytes[end..], .{
        .index = 7,
        .destination = &sockaddr_ip4_default,
        .gateway = &router,
        .mask = &.{},
    });
    const found = (try parse_darwin(bytes[0..end], .ip4)).?;
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 1, 254 }, &found.address.ip4.bytes);
    try std.testing.expectEqual(@as(u32, 7), found.interface_index);
    const fallback = (try parse_darwin(bytes[0..unscoped_offset], .ip4)).?;
    try std.testing.expectEqualSlices(u8, &.{ 10, 9, 9, 1 }, &fallback.address.ip4.bytes);
    try std.testing.expect(try parse_darwin(bytes[0..end], .ip6) == null);
}

test "gateway: darwin IPv6 link-local gateway recovers embedded scope" {
    var bytes: [256]u8 = undefined;
    var gateway: [16]u8 = @splat(0);
    gateway[0] = 0xfe;
    gateway[1] = 0x80;
    gateway[3] = 6;
    gateway[15] = 1;
    const destination = sockaddr_ip6(@splat(0), 0);
    const hop = sockaddr_ip6(gateway, 0);
    const end = darwin_test_message(&bytes, .{
        .index = 6,
        .destination = &destination,
        .gateway = &hop,
        .mask = &.{},
    });
    const found = (try parse_darwin(bytes[0..end], .ip6)).?;
    try std.testing.expectEqual(@as(u32, 6), found.address.ip6.interface.index);
    try std.testing.expectEqualSlices(u8, &.{ 0xfe, 0x80, 0, 0 }, found.address.ip6.bytes[0..4]);
    try std.testing.expectEqual(@as(u8, 1), found.address.ip6.bytes[15]);
}

test "gateway: darwin malformed route messages are rejected explicitly" {
    var bytes: [256]u8 = undefined;
    const router = sockaddr_ip4(.{ 192, 168, 1, 1 });
    const end = darwin_test_message(&bytes, .{
        .destination = &sockaddr_ip4_default,
        .gateway = &router,
    });
    for (1..end) |length| {
        std.mem.writeInt(u16, bytes[0..2], @intCast(length), .little);
        if (parse_darwin(bytes[0..length], .ip4)) |result| {
            try std.testing.expect(result == null);
        } else |err| try std.testing.expectEqual(error.InvalidRouteTable, err);
    }
    std.mem.writeInt(u16, bytes[0..2], @intCast(end + 4), .little);
    try std.testing.expectError(error.InvalidRouteTable, parse_darwin(bytes[0..end], .ip4));
    var zero = router;
    @memset(zero[4..8], 0);
    const length = darwin_test_message(&bytes, .{
        .destination = &sockaddr_ip4_default,
        .gateway = &zero,
    });
    try std.testing.expectError(error.InvalidRouteTable, parse_darwin(bytes[0..length], .ip4));
}

test "gateway: real routing query on darwin returns a usable gateway when one exists" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    var buffer: [bytes_max]u8 = undefined;
    const routes = try discover(testing_io, &buffer);
    if (routes.ip4) |gateway| {
        try std.testing.expect(gateway.address == .ip4);
        try std.testing.expect(!std.mem.allEqual(u8, &gateway.address.ip4.bytes, 0));
        const local = try local_address_toward(gateway.address);
        try std.testing.expect(local == .ip4);
    }
    if (routes.ip6) |gateway| try std.testing.expect(gateway.address == .ip6);
}

const linux_route_capture =
    "Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n" ++
    "wlan0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\n" ++
    "eth0\t00000000\t0102A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0\n" ++
    "eth0\t0002A8C0\t00000000\t0001\t0\t0\t100\t00FFFFFF\t0\t0\t0\n" ++
    "tun0\t00000000\t00000000\t0001\t0\t0\t50\t00000000\t0\t0\t0\n";

test "gateway: linux proc route capture selects the lowest metric default gateway" {
    const route = (try parse_linux_ipv4(linux_route_capture, .little)).?;
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 2, 1 }, &route.address.ip4.bytes);
    try std.testing.expectEqualStrings("eth0", route.device);
    try std.testing.expectEqual(@as(u32, 100), route.metric);
    const header_only = "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\n";
    try std.testing.expect(try parse_linux_ipv4(header_only, .little) == null);
    try std.testing.expectError(error.InvalidRouteTable, parse_linux_ipv4("eth0 0 0\n", .little));
    try std.testing.expectError(
        error.InvalidRouteTable,
        parse_linux_ipv4(header_only ++ "eth0\t00000000\t0102A8C0\n", .little),
    );
    try std.testing.expectError(
        error.InvalidRouteTable,
        parse_linux_ipv4(header_only ++ "eth0\t0\tZZ\t3\t0\t0\t1\t0\n", .little),
    );
}

const linux_ipv6_capture =
    "fd000000000000000000000000000000 40 00000000000000000000000000000000 00 " ++
    "00000000000000000000000000000000 00000100 00000001 00000000 00000001     eth0\n" ++
    "00000000000000000000000000000000 00 00000000000000000000000000000000 00 " ++
    "fe800000000000000000000000000001 00000400 00000002 00000000 00000003     wlan0\n" ++
    "00000000000000000000000000000000 00 00000000000000000000000000000000 00 " ++
    "fe80000000000000021122fffe334455 00000064 00000002 00000000 00450003     eth0\n" ++
    "00000000000000000000000000000000 00 00000000000000000000000000000000 00 " ++
    "00000000000000000000000000000000 ffffffff 00000001 00000000 00200200       lo\n";

test "gateway: linux proc ipv6_route capture selects the default next hop" {
    const route = (try parse_linux_ipv6(linux_ipv6_capture)).?;
    try std.testing.expectEqualStrings("eth0", route.device);
    try std.testing.expectEqual(@as(u32, 100), route.metric);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0xfe, 0x80, 0, 0, 0, 0, 0, 0, 2, 0x11, 0x22, 0xff, 0xfe, 0x33, 0x44, 0x55 },
        &route.address.ip6.bytes,
    );
    const first_end = std.mem.indexOfScalar(u8, linux_ipv6_capture, '\n').? + 1;
    try std.testing.expect(try parse_linux_ipv6(linux_ipv6_capture[0..first_end]) == null);
    try std.testing.expectError(error.InvalidRouteTable, parse_linux_ipv6("00 00\n"));
    try std.testing.expectError(
        error.InvalidRouteTable,
        parse_linux_ipv6("0000 00 0000 00 0000 0 0 0 3 eth0\n"),
    );
}

test "gateway: route parsing bounds the table size" {
    var text: [bytes_max + 1]u8 = undefined;
    @memset(&text, '\n');
    try std.testing.expectError(error.RouteTableTooLarge, parse_linux_ipv6(&text));
    try std.testing.expectError(error.RouteTableTooLarge, parse_linux_ipv4(&text, .little));
    try std.testing.expectError(error.RouteTableTooLarge, parse_darwin(&text, .ip4));
}

const WindowsTestRoute = struct {
    destination: [4]u8 = @splat(0),
    prefix_length: u8 = 0,
    next_hop: [4]u8,
    interface_index: u32,
    metric: u32,
    loopback: u8 = 0,
};

fn windows_test_row(route: WindowsTestRoute) iphlpapi.ForwardRow {
    return .{
        .interface_index = route.interface_index,
        .destination_prefix = .{
            .prefix = .{ .family = iphlpapi.family_ip4, .ip4_bytes = route.destination },
            .prefix_length = route.prefix_length,
        },
        .next_hop = .{ .family = iphlpapi.family_ip4, .ip4_bytes = route.next_hop },
        .metric = route.metric,
        .loopback = route.loopback,
    };
}

test "gateway: windows forward table selects the default route on the best interface" {
    const rows = [_]iphlpapi.ForwardRow{
        windows_test_row(.{
            .destination = .{ 10, 0, 0, 0 },
            .prefix_length = 8,
            .next_hop = .{ 10, 0, 0, 1 },
            .interface_index = 3,
            .metric = 1,
        }),
        windows_test_row(.{ .next_hop = @splat(0), .interface_index = 4, .metric = 0 }),
        windows_test_row(.{
            .next_hop = .{ 127, 0, 0, 1 },
            .interface_index = 1,
            .metric = 0,
            .loopback = 1,
        }),
        windows_test_row(.{ .next_hop = .{ 192, 168, 1, 1 }, .interface_index = 7, .metric = 50 }),
        windows_test_row(.{ .next_hop = .{ 192, 168, 2, 1 }, .interface_index = 9, .metric = 25 }),
    };
    const lowest = (try parse_windows(&rows, .{ .family = .ip4 })).?;
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 2, 1 }, &lowest.address.ip4.bytes);
    try std.testing.expectEqual(@as(u32, 9), lowest.interface_index);
    const preferred = (try parse_windows(&rows, .{
        .family = .ip4,
        .preferred_interface_index = 7,
    })).?;
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 1, 1 }, &preferred.address.ip4.bytes);
    try std.testing.expect(try parse_windows(&rows, .{ .family = .ip6 }) == null);
    try std.testing.expect(try parse_windows(rows[0..3], .{ .family = .ip4 }) == null);
}

test "gateway: windows IPv6 link-local next hop takes the route interface scope" {
    var next_hop: [16]u8 = @splat(0);
    next_hop[0] = 0xfe;
    next_hop[1] = 0x80;
    next_hop[15] = 1;
    const row: iphlpapi.ForwardRow = .{
        .interface_index = 12,
        .destination_prefix = .{ .prefix = .{ .family = iphlpapi.family_ip6 } },
        .next_hop = .{ .family = iphlpapi.family_ip6, .ip6_bytes = next_hop },
        .metric = 10,
    };
    const found = (try parse_windows(&.{row}, .{ .family = .ip6 })).?;
    try std.testing.expectEqual(@as(u32, 12), found.address.ip6.interface.index);
    try std.testing.expectEqual(@as(u32, 12), found.interface_index);
    var scoped = row;
    scoped.next_hop.scope_id = 5;
    const explicit = (try parse_windows(&.{scoped}, .{ .family = .ip6 })).?;
    try std.testing.expectEqual(@as(u32, 5), explicit.address.ip6.interface.index);
    var global = row;
    global.next_hop.ip6_bytes[0] = 0x20;
    const unscoped = (try parse_windows(&.{global}, .{ .family = .ip6 })).?;
    try std.testing.expectEqual(@as(u32, 0), unscoped.address.ip6.interface.index);
}

test "gateway: windows forward rows are bounded and validated explicitly" {
    const ip4: WindowsRouteOptions = .{ .family = .ip4 };
    var row = windows_test_row(.{
        .next_hop = .{ 192, 168, 1, 1 },
        .interface_index = 2,
        .metric = 1,
    });
    row.destination_prefix.prefix_length = 33;
    try std.testing.expectError(error.InvalidRouteTable, parse_windows(&.{row}, ip4));
    const many = try std.testing.allocator.alloc(iphlpapi.ForwardRow, windows_routes_max + 1);
    defer std.testing.allocator.free(many);
    @memset(many, .{});
    try std.testing.expectError(error.RouteTableTooLarge, parse_windows(many, ip4));
    try std.testing.expect(try parse_windows(many[0..windows_routes_max], ip4) == null);
}

test "gateway: windows best route source address is validated per family" {
    const source: iphlpapi.Sockaddr = .{
        .family = iphlpapi.family_ip4,
        .ip4_bytes = .{ 10, 1, 2, 3 },
    };
    const local = try parse_windows_source(source, .ip4, 4);
    try std.testing.expectEqualSlices(u8, &.{ 10, 1, 2, 3 }, &local.ip4.bytes);
    try std.testing.expectError(error.RouteUnavailable, parse_windows_source(source, .ip6, 4));
    try std.testing.expectError(error.RouteUnavailable, parse_windows_source(.{
        .family = iphlpapi.family_ip4,
    }, .ip4, 4));
    var link: [16]u8 = @splat(0);
    link[0] = 0xfe;
    link[1] = 0x80;
    link[15] = 9;
    const scoped = try parse_windows_source(.{
        .family = iphlpapi.family_ip6,
        .ip6_bytes = link,
    }, .ip6, 6);
    try std.testing.expectEqual(@as(u32, 6), scoped.ip6.interface.index);
    const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 1, 2, 3, 4 }, .port = 0x1234 } };
    const native = windows_sockaddr(address);
    try std.testing.expectEqual(iphlpapi.family_ip4, native.family);
    try std.testing.expectEqualSlices(u8, &.{ 0x12, 0x34 }, std.mem.asBytes(&native.port));
}

test "gateway: real routing query on windows returns a usable gateway when one exists" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var buffer: [bytes_max]u8 = undefined;
    const routes = try discover(testing_io, &buffer);
    if (routes.ip4) |gateway| {
        try std.testing.expect(gateway.address == .ip4);
        const local = try local_address_toward(gateway.address);
        try std.testing.expect(local == .ip4);
    }
    if (routes.ip6) |gateway| try std.testing.expect(gateway.address == .ip6);
}

test {
    _ = iphlpapi;
}
