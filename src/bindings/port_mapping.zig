const std = @import("std");
const service = @import("../session/port_mapping.zig");
const addresses = @import("../net/utp/address.zig");
const errors = @import("errors.zig");

pub const operation_start = 58;
pub const operation_snapshot = 59;
pub const operation_stop = 60;
pub const header_bytes = 40;
pub const start_header_bytes = 64;
pub const endpoint_bytes_max = 128;
pub const provider_bytes = 96;
pub const providers_offset = 56;
pub const lanes_count = service.providers_count + 1;
pub const extension_offset = providers_offset + lanes_count * provider_bytes;
pub const endpoint_record_bytes = 24;
pub const endpoints_offset = extension_offset + 32;
pub const endpoints_count = 4;
pub const result_header_bytes = endpoints_offset + endpoints_count * endpoint_record_bytes;
pub const error_name_bytes_max = 128;
pub const failures_max = 1 + 2 * lanes_count;
pub const request_bytes_max = start_header_bytes + 4 * endpoint_bytes_max +
    service.upnp_url_bytes_max;
pub const output_bytes_max = result_header_bytes + failures_max * error_name_bytes_max;
pub const flag_natpmp: u32 = 1;
pub const flag_pcp: u32 = 2;
pub const flag_upnp: u32 = 4;
pub const flag_ipv6: u32 = 8;
const flags_known: u32 = flag_natpmp | flag_pcp | flag_upnp | flag_ipv6;
const flags_providers: u32 = flag_natpmp | flag_pcp | flag_upnp;
const gateway_result_absent: u32 = 65536;
const default_gateway_port: u16 = 5351;

pub const Request = struct {
    operation: u32,
    session: u32,
    config: ?service.Config = null,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < operation_start or operation > operation_stop)
        return error.InvalidEngineOperation;
    var result: Request = .{ .operation = operation, .session = read_u32(bytes, 36) };
    if (operation != operation_start) {
        for ([_]usize{ 8, 12, 16, 20, 24, 28, 32 }) |offset|
            if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
        if (bytes.len != header_bytes) return error.InvalidEngineRequest;
        return result;
    }
    if (bytes.len < start_header_bytes) return error.InvalidEngineRequest;
    result.config = try decode_config(bytes);
    return result;
}

const Lengths = struct {
    gateway: u32,
    local: u32,
    gateway6: u32,
    local6: u32,
    url: u32,

    fn total(self: Lengths) usize {
        return @as(usize, self.gateway) + self.local + self.gateway6 + self.local6 + self.url;
    }
};

fn decode_lengths(bytes: []const u8) !Lengths {
    const lengths: Lengths = .{
        .gateway = read_u32(bytes, 12),
        .local = read_u32(bytes, 16),
        .gateway6 = read_u32(bytes, 44),
        .local6 = read_u32(bytes, 48),
        .url = read_u32(bytes, 32),
    };
    for ([_]u32{ lengths.gateway, lengths.local, lengths.gateway6, lengths.local6 }) |length|
        if (length > endpoint_bytes_max) return error.InvalidPortMappingOptions;
    if (lengths.url > service.upnp_url_bytes_max) return error.InvalidPortMappingOptions;
    if (bytes.len != start_header_bytes + lengths.total()) return error.InvalidEngineRequest;
    return lengths;
}

fn decode_config(bytes: []const u8) !service.Config {
    const flags = read_u32(bytes, 8);
    const tcp_port = read_u32(bytes, 20);
    const udp_port = read_u32(bytes, 24);
    const lifetime_seconds = read_u32(bytes, 28);
    const strategy = read_u32(bytes, 40);
    const probe_timeout_ms = read_u32(bytes, 52);
    const retry_interval_ms = read_u32(bytes, 56);
    const lengths = try decode_lengths(bytes);
    const upnp = flags & flag_upnp != 0;
    const ipv6 = flags & flag_ipv6 != 0;
    if (flags & ~flags_known != 0 or flags & flags_providers == 0 or
        tcp_port > 65535 or udp_port > 65535 or (tcp_port == 0 and udp_port == 0) or
        lifetime_seconds == 0 or strategy > 1 or read_u32(bytes, 60) != 0 or
        probe_timeout_ms == 0 or retry_interval_ms == 0 or
        (lengths.url != 0 and !upnp) or
        (!ipv6 and (lengths.gateway6 != 0 or lengths.local6 != 0)))
        return error.InvalidPortMappingOptions;
    var cursor: usize = start_header_bytes;
    const gateway = try optional_endpoint(bytes, &cursor, lengths.gateway, .gateway);
    const local = try optional_endpoint(bytes, &cursor, lengths.local, .local);
    const gateway6 = try optional_endpoint(bytes, &cursor, lengths.gateway6, .gateway6);
    const local6 = try optional_endpoint(bytes, &cursor, lengths.local6, .local6);
    const port = if (gateway) |address| address.getPort() else default_gateway_port;
    return .{
        .gateway = gateway,
        .local_address = local,
        .gateway6 = gateway6,
        .local_address6 = local6,
        .tcp_port = @intCast(tcp_port),
        .udp_port = @intCast(udp_port),
        .lifetime_seconds = lifetime_seconds,
        .enable_natpmp = flags & flag_natpmp != 0,
        .enable_pcp = flags & flag_pcp != 0,
        .enable_upnp = upnp,
        .enable_ipv6 = ipv6,
        .strategy = if (strategy == 0) .fallback else .parallel,
        .natpmp_port = port,
        .pcp_port = port,
        .upnp_description_url = bytes[cursor..][0..lengths.url],
        .probe_timeout_ms = probe_timeout_ms,
        .retry_interval_ms = retry_interval_ms,
    };
}

const EndpointRole = enum { gateway, local, gateway6, local6 };

fn optional_endpoint(
    bytes: []const u8,
    cursor: *usize,
    length: u32,
    role: EndpointRole,
) !?std.Io.net.IpAddress {
    if (length == 0) return null;
    const text = bytes[cursor.*..][0..length];
    cursor.* += length;
    const address = std.Io.net.IpAddress.parseLiteral(text) catch
        return error.InvalidPortMappingOptions;
    const wants_ip6 = role == .gateway6 or role == .local6;
    if ((address == .ip6) != wants_ip6) return error.AddressFamilyUnsupported;
    switch (role) {
        .gateway, .gateway6 => try addresses.validate_peer(address),
        .local, .local6 => try addresses.validate_listen(address),
    }
    return address;
}

fn validate_provider(status: service.ProviderStatus) !void {
    var mapped = false;
    for (status.mappings, 0..) |optional, index| if (optional) |mapping| {
        if (@backingInt(mapping.protocol) != index or mapping.internal_port == 0 or
            mapping.external_port == 0 or mapping.expires_at_boot_ms < 0)
            return error.InvalidPortMappingSnapshot;
        mapped = true;
    };
    const visible = mapped or status.external_address != null;
    if ((!status.enabled and (status.phase != .stopped or visible or
        status.failure != null or status.cleanup_failure != null)) or
        ((status.phase == .stopped or status.phase == .failed) and visible) or
        (status.phase == .mapped and !mapped) or
        (status.phase == .failed and status.failure == null))
        return error.InvalidPortMappingSnapshot;
}

fn lanes(status: service.Snapshot) [lanes_count]service.ProviderStatus {
    var result: [lanes_count]service.ProviderStatus = undefined;
    @memcpy(result[0..service.providers_count], &status.providers);
    result[service.providers_count] = status.ipv6;
    return result;
}

fn validate_status(status: service.Snapshot) !void {
    for (lanes(status)) |provider| try validate_provider(provider);
    if (status.ipv6.external_address != null) return error.InvalidPortMappingSnapshot;
    if ((status.external_address6 != null) != (status.ipv6.phase == .mapped))
        return error.InvalidPortMappingSnapshot;
    if ((status.phase == .stopped or status.phase == .failed) and
        status.external_address != null) return error.InvalidPortMappingSnapshot;
    var mapped = false;
    for (status.providers) |provider| mapped = mapped or provider.phase == .mapped;
    if (status.phase == .mapped and !mapped) return error.InvalidPortMappingSnapshot;
    if (status.active) |provider| {
        if (!status.providers[@backingInt(provider)].enabled)
            return error.InvalidPortMappingSnapshot;
    }
}

fn failure_list(status: service.Snapshot) [failures_max]?anyerror {
    var result: [failures_max]?anyerror = @splat(null);
    result[0] = status.last_vote_failure;
    for (lanes(status), 0..) |provider, index| {
        result[1 + index * 2] = provider.failure;
        result[2 + index * 2] = provider.cleanup_failure;
    }
    return result;
}

pub fn encode(output: []u8, session: u32, status: service.Snapshot) ![]const u8 {
    if (session == 0) return error.InvalidEngineSession;
    try validate_status(status);
    const failures = failure_list(status);
    var total: usize = result_header_bytes;
    for (failures) |failure| if (failure) |value| {
        if (@errorName(value).len > error_name_bytes_max) return error.InvalidPortMappingSnapshot;
        total += @errorName(value).len;
    };
    if (output.len < total) return error.OutputTooSmall;
    @memset(output[0..result_header_bytes], 0);
    @memcpy(output[0..4], "ZTPM");
    write_u32(output, 4, session);
    write_u32(output, 8, @backingInt(status.phase));
    if (status.external_address) |address| {
        write_u32(output, 12, 1);
        @memcpy(output[16..20], &address);
    }
    std.mem.writeInt(u64, output[24..32], status.votes_published, .little);
    std.mem.writeInt(u64, output[32..40], status.vote_failures, .little);
    std.mem.writeInt(u64, output[40..48], status.renewals, .little);
    for (lanes(status), 0..) |provider, index| {
        const offset = providers_offset + index * provider_bytes;
        encode_provider(output[offset..][0..provider_bytes], provider);
    }
    encode_extension(output[extension_offset..result_header_bytes], status);
    var cursor: usize = result_header_bytes;
    for (failures, 0..) |failure, index| if (failure) |value| {
        const name = @errorName(value);
        const offset = failure_offset(index);
        write_u32(output, offset, @backingInt(errors.from_name(name)) + 1);
        write_u32(output, offset + 4, @intCast(name.len));
        @memcpy(output[cursor..][0..name.len], name);
        cursor += name.len;
    };
    return output[0..cursor];
}

fn encode_extension(bytes: []u8, status: service.Snapshot) void {
    write_u32(bytes, 0, @backingInt(status.strategy));
    write_u32(bytes, 4, if (status.active) |provider| @as(u32, @backingInt(provider)) + 1 else 0);
    if (status.external_address6) |address| {
        write_u32(bytes, 8, 1);
        @memcpy(bytes[16..32], &address);
    }
    const endpoints = [endpoints_count]?std.Io.net.IpAddress{
        status.gateway, status.local_address, status.gateway6, status.upnp_gateway,
    };
    for (endpoints, 0..) |endpoint, index| {
        const offset = endpoints_offset - extension_offset + index * endpoint_record_bytes;
        encode_endpoint(bytes[offset..][0..endpoint_record_bytes], endpoint);
    }
}

fn encode_endpoint(bytes: *[endpoint_record_bytes]u8, endpoint: ?std.Io.net.IpAddress) void {
    const address = endpoint orelse return;
    switch (address) {
        .ip4 => |ip4| {
            write_u32(bytes, 0, 4);
            @memcpy(bytes[8..12], &ip4.bytes);
        },
        .ip6 => |ip6| {
            write_u32(bytes, 0, 6);
            @memcpy(bytes[8..24], &ip6.bytes);
        },
    }
    write_u32(bytes, 4, address.getPort());
}

fn failure_offset(index: usize) usize {
    if (index == 0) return 48;
    const provider = (index - 1) / 2;
    const cleanup = (index - 1) % 2;
    return providers_offset + provider * provider_bytes + 20 + cleanup * 8;
}

fn encode_provider(bytes: *[provider_bytes]u8, status: service.ProviderStatus) void {
    write_u32(bytes, 0, @intFromBool(status.enabled));
    write_u32(bytes, 4, @backingInt(status.phase));
    if (status.external_address) |address| {
        write_u32(bytes, 8, 1);
        @memcpy(bytes[12..16], &address);
    }
    write_u32(bytes, 16, if (status.gateway_result) |code| code else gateway_result_absent);
    for (status.mappings, 0..) |optional, index| if (optional) |mapping| {
        const offset = 40 + index * 24;
        write_u32(bytes, offset, 1);
        write_u32(bytes, offset + 4, mapping.internal_port);
        write_u32(bytes, offset + 8, mapping.external_port);
        std.mem.writeInt(i64, bytes[offset + 16 ..][0..8], mapping.expires_at_boot_ms, .little);
    };
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

const TestRequest = struct {
    gateway: []const u8 = "127.0.0.1:5351",
    local: []const u8 = "127.0.0.2:0",
    gateway6: []const u8 = "",
    local6: []const u8 = "",
    url: []const u8 = "",
    flags: u32 = 1,
    strategy: u32 = 0,
};

fn test_request(bytes: []u8, options: TestRequest) []u8 {
    const parts = [_][]const u8{
        options.gateway, options.local, options.gateway6, options.local6, options.url,
    };
    var end: usize = start_header_bytes;
    for (parts) |part| end += part.len;
    @memset(bytes[0..end], 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, operation_start);
    write_u32(bytes, 8, options.flags);
    write_u32(bytes, 12, @intCast(options.gateway.len));
    write_u32(bytes, 16, @intCast(options.local.len));
    write_u32(bytes, 20, 6882);
    write_u32(bytes, 24, 6881);
    write_u32(bytes, 28, 3600);
    write_u32(bytes, 32, @intCast(options.url.len));
    write_u32(bytes, 36, 7);
    write_u32(bytes, 40, options.strategy);
    write_u32(bytes, 44, @intCast(options.gateway6.len));
    write_u32(bytes, 48, @intCast(options.local6.len));
    write_u32(bytes, 52, 12000);
    write_u32(bytes, 56, 60000);
    var cursor: usize = start_header_bytes;
    for (parts) |part| {
        @memcpy(bytes[cursor..][0..part.len], part);
        cursor += part.len;
    }
    return bytes[0..end];
}

test "native ABI port mapping: start framing borrows url and refuses hidden fields" {
    var storage: [request_bytes_max]u8 = undefined;
    const url = "http://127.0.0.1:49000/description.xml";
    const bytes = test_request(&storage, .{
        .flags = 15,
        .url = url,
        .gateway6 = "[::1]:5351",
        .local6 = "[::1]:0",
        .strategy = 1,
    });
    const parsed = (try decode(bytes)).config.?;
    try std.testing.expect(parsed.enable_natpmp and parsed.enable_pcp and parsed.enable_upnp);
    try std.testing.expect(parsed.enable_ipv6);
    try std.testing.expectEqual(service.Strategy.parallel, parsed.strategy);
    try std.testing.expectEqual(@as(u16, 5351), parsed.natpmp_port);
    try std.testing.expectEqual(@as(u16, 5351), parsed.pcp_port);
    try std.testing.expectEqual(@as(u16, 6882), parsed.tcp_port);
    try std.testing.expectEqual(@as(u16, 6881), parsed.udp_port);
    try std.testing.expectEqual(@as(u32, 12000), parsed.probe_timeout_ms);
    try std.testing.expectEqual(@as(u32, 60000), parsed.retry_interval_ms);
    try std.testing.expect(parsed.gateway6.? == .ip6 and parsed.local_address6.? == .ip6);
    try std.testing.expectEqualStrings(url, parsed.upnp_description_url);
    try std.testing.expect(parsed.upnp_description_url.ptr == bytes[bytes.len - url.len ..].ptr);
    for (0..bytes.len) |length| {
        if (decode(bytes[0..length])) |_| return error.TestUnexpectedResult else |_| {}
    }
    for ([_]u32{ 0, 16, 8, 9, 3 }) |flags| {
        write_u32(bytes, 8, flags);
        try std.testing.expectError(error.InvalidPortMappingOptions, decode(bytes));
    }
    write_u32(bytes, 8, 15);
    for ([_][2]u32{ .{ 40, 2 }, .{ 52, 0 }, .{ 56, 0 }, .{ 60, 1 } }) |field| {
        const saved = read_u32(bytes, field[0]);
        write_u32(bytes, field[0], field[1]);
        try std.testing.expectError(error.InvalidPortMappingOptions, decode(bytes));
        write_u32(bytes, field[0], saved);
    }
    _ = try decode(bytes);
    for ([_]u32{ operation_snapshot, operation_stop }) |operation| {
        var control: [header_bytes]u8 = @splat(0);
        @memcpy(control[0..4], "ZTE1");
        write_u32(&control, 4, operation);
        write_u32(&control, 36, 7);
        try std.testing.expect((try decode(&control)).config == null);
        for ([_]usize{ 8, 12, 16, 20, 24, 28, 32 }) |offset| {
            write_u32(&control, offset, 1);
            try std.testing.expectError(error.InvalidEngineRequest, decode(&control));
            write_u32(&control, offset, 0);
        }
    }
}

test "native ABI port mapping: auto mode leaves gateways null and UPnP needs no url" {
    var storage: [request_bytes_max]u8 = undefined;
    const parsed = (try decode(test_request(&storage, .{
        .gateway = "",
        .local = "",
        .flags = flag_pcp | flag_natpmp | flag_upnp | flag_ipv6,
    }))).config.?;
    try std.testing.expect(parsed.gateway == null and parsed.local_address == null);
    try std.testing.expect(parsed.gateway6 == null and parsed.local_address6 == null);
    try std.testing.expectEqual(@as(usize, 0), parsed.upnp_description_url.len);
    try std.testing.expectEqual(service.Strategy.fallback, parsed.strategy);
    try std.testing.expectEqual(@as(u16, 5351), parsed.natpmp_port);
    const explicit_local = (try decode(test_request(&storage, .{ .gateway = "" }))).config.?;
    try std.testing.expect(explicit_local.gateway == null);
    try std.testing.expect(explicit_local.local_address.? == .ip4);
}

test "native ABI port mapping: unsafe endpoints and families are rejected" {
    var storage: [request_bytes_max]u8 = undefined;
    try std.testing.expectError(error.InvalidPortMappingOptions, decode(
        test_request(&storage, .{ .gateway = "router.invalid:5351" }),
    ));
    try std.testing.expectError(error.AddressFamilyUnsupported, decode(
        test_request(&storage, .{ .gateway = "[::1]:5351" }),
    ));
    try std.testing.expectError(error.InvalidPort, decode(
        test_request(&storage, .{ .gateway = "127.0.0.1:0" }),
    ));
    try std.testing.expectError(error.InvalidPortMappingOptions, decode(
        test_request(&storage, .{ .flags = 1, .url = "http://127.0.0.1/" }),
    ));
    try std.testing.expectError(error.AddressFamilyUnsupported, decode(
        test_request(&storage, .{ .flags = 10, .gateway6 = "127.0.0.1:5351" }),
    ));
    try std.testing.expectError(error.InvalidPort, decode(
        test_request(&storage, .{ .flags = 10, .gateway6 = "[::1]:0" }),
    ));
    try std.testing.expectError(error.ScopedAddressUnsupported, decode(
        test_request(&storage, .{ .flags = 10, .gateway6 = "[fe80::1]:5351" }),
    ));
    try std.testing.expectError(error.InvalidPortMappingOptions, decode(
        test_request(&storage, .{ .flags = 2, .gateway6 = "[::1]:5351" }),
    ));
    const bytes = test_request(&storage, .{});
    write_u32(bytes, 28, 0);
    try std.testing.expectError(error.InvalidPortMappingOptions, decode(bytes));
    write_u32(bytes, 28, 1);
    write_u32(bytes, 20, 0);
    write_u32(bytes, 24, 0);
    try std.testing.expectError(error.InvalidPortMappingOptions, decode(bytes));
    write_u32(bytes, 24, 65536);
    try std.testing.expectError(error.InvalidPortMappingOptions, decode(bytes));
    write_u32(bytes, 24, 6881);
    write_u32(bytes, 12, endpoint_bytes_max + 1);
    try std.testing.expectError(error.InvalidPortMappingOptions, decode(bytes));
}

test "native ABI port mapping: snapshot retains providers counters and failure names" {
    var bytes: [output_bytes_max]u8 = undefined;
    var status: service.Snapshot = .{
        .phase = .mapped,
        .external_address = .{ 203, 0, 113, 9 },
        .votes_published = 9007199254740993,
        .renewals = std.math.maxInt(u64),
        .last_vote_failure = error.PortMappingPrivateAddress,
    };
    status.providers[0] = .{ .enabled = true, .phase = .mapped, .external_address = .{
        203, 0, 113, 9,
    } };
    status.providers[0].mappings[1] = .{
        .protocol = .tcp,
        .internal_port = 6882,
        .external_port = 16882,
        .expires_at_boot_ms = 9007199254740993,
    };
    status.providers[2] = .{
        .enabled = true,
        .phase = .failed,
        .failure = error.GatewayRefused,
        .gateway_result = 718,
    };
    status.strategy = .parallel;
    status.active = .upnp;
    status.gateway = .{ .ip4 = .{ .bytes = .{ 192, 168, 1, 1 }, .port = 5351 } };
    status.gateway6 = .{ .ip6 = .loopback(5351) };
    status.ipv6 = .{ .enabled = true, .phase = .mapped };
    status.ipv6.mappings[0] = .{
        .protocol = .udp,
        .internal_port = 6881,
        .external_port = 26881,
        .expires_at_boot_ms = 5,
    };
    const address6 = [16]u8{ 0x20, 1, 0xd, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7 };
    status.external_address6 = address6;
    const encoded = try encode(&bytes, 7, status);
    try std.testing.expectEqualStrings("ZTPM", encoded[0..4]);
    const lane6 = bytes[providers_offset + 3 * provider_bytes ..][0..provider_bytes];
    try std.testing.expectEqual(@as(u32, 26881), read_u32(lane6, 48));
    try std.testing.expectEqual(@as(u32, 1), read_u32(&bytes, extension_offset));
    try std.testing.expectEqual(@as(u32, 3), read_u32(&bytes, extension_offset + 4));
    try std.testing.expectEqual(@as(u32, 1), read_u32(&bytes, extension_offset + 8));
    try std.testing.expectEqualSlices(u8, &address6, bytes[extension_offset + 16 ..][0..16]);
    try std.testing.expectEqual(@as(u32, 4), read_u32(&bytes, endpoints_offset));
    try std.testing.expectEqual(@as(u32, 5351), read_u32(&bytes, endpoints_offset + 4));
    const gateway_bytes = bytes[endpoints_offset + 8 ..][0..4];
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 1, 1 }, gateway_bytes);
    try std.testing.expectEqual(@as(u32, 0), read_u32(&bytes, endpoints_offset + 24));
    try std.testing.expectEqual(@as(u32, 6), read_u32(&bytes, endpoints_offset + 48));
    try std.testing.expectEqual(@as(u8, 1), bytes[endpoints_offset + 48 + 23]);
    const votes = std.mem.readInt(u64, bytes[24..32], .little);
    try std.testing.expectEqual(status.votes_published, votes);
    try std.testing.expectEqual(status.renewals, std.mem.readInt(u64, bytes[40..48], .little));
    const natpmp = bytes[providers_offset..][0..provider_bytes];
    try std.testing.expectEqual(@as(u32, 6882), read_u32(natpmp, 68));
    try std.testing.expectEqual(
        status.providers[0].mappings[1].?.expires_at_boot_ms,
        std.mem.readInt(i64, natpmp[80..88], .little),
    );
    const upnp = bytes[providers_offset + 2 * provider_bytes ..][0..provider_bytes];
    try std.testing.expectEqual(@as(u32, 718), read_u32(upnp, 16));
    try std.testing.expectEqual(gateway_result_absent, read_u32(natpmp, 16));
    try std.testing.expectEqualStrings(
        "PortMappingPrivateAddressGatewayRefused",
        encoded[result_header_bytes..],
    );
    const short = bytes[0..result_header_bytes];
    try std.testing.expectError(error.OutputTooSmall, encode(short, 7, status));
    try std.testing.expectError(error.InvalidEngineSession, encode(&bytes, 0, status));
    status.providers[0].mappings[1].?.external_port = 0;
    try std.testing.expectError(error.InvalidPortMappingSnapshot, encode(&bytes, 7, status));
    status.providers[0].mappings[1].?.external_port = 16882;
    status.external_address6 = null;
    try std.testing.expectError(error.InvalidPortMappingSnapshot, encode(&bytes, 7, status));
    status.external_address6 = address6;
    status.active = .pcp;
    try std.testing.expectError(error.InvalidPortMappingSnapshot, encode(&bytes, 7, status));
    status.active = null;
    status.providers[1].phase = .mapping;
    try std.testing.expectError(error.InvalidPortMappingSnapshot, encode(&bytes, 7, status));
}
