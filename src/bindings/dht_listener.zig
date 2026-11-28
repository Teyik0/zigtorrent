const std = @import("std");
const dht_node = @import("../dht/node.zig");
const listener = @import("../dht/listener.zig");
const message = @import("../dht/message.zig");
const errors = @import("errors.zig");
const association_state = @import("../net/proxy/association_state.zig");
const operations = @import("../session/dht_operations.zig");
const DhtListen = @import("../session/engine.zig").DhtListen;

pub const request_header_bytes = 40;
pub const result_header_bytes = 288;
pub const proxy_offset = 272;
pub const result_bytes_max = result_header_bytes + 128;
pub const address_bytes_max = 128;
pub const Request = struct {
    operation: u32,
    session: u32,
    config: ?DhtListen,
};

const Fields = struct {
    listen: []const u8,
    bootstrap: []const u8,
    listen_ip6: []const u8,
    resolver: []const u8,
    public: []const u8,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < request_header_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < 18 or operation > 20) return error.InvalidEngineOperation;
    const flags = read_u32(bytes, 8);
    if (flags & ~@as(u32, 1) != 0) return error.InvalidEngineRequest;
    const fields = try split_fields(bytes);
    if (operation != 18) {
        if (bytes.len != request_header_bytes or flags != 0 or read_u32(bytes, 32) != 0)
            return error.InvalidEngineRequest;
        return .{ .operation = operation, .session = read_u32(bytes, 36), .config = null };
    }
    if (fields.listen.len == 0) return error.InvalidEngineRequest;
    var config: DhtListen = .{ .read_only = flags & 1 != 0 };
    try decode_addresses(fields, &config);
    try decode_public_options(bytes, fields, &config);
    return .{ .operation = operation, .session = read_u32(bytes, 36), .config = config };
}

fn split_fields(bytes: []const u8) !Fields {
    var lengths: [5]usize = undefined;
    var total: usize = request_header_bytes;
    for (&lengths, 0..) |*length, index| {
        length.* = read_u32(bytes, 12 + index * 4);
        if (length.* > address_bytes_max) return error.InvalidEngineRequest;
        total += length.*;
    }
    if (bytes.len != total) return error.InvalidEngineRequest;
    var parts: [5][]const u8 = undefined;
    var offset: usize = request_header_bytes;
    for (&parts, lengths) |*part, length| {
        part.* = bytes[offset..][0..length];
        offset += length;
    }
    return .{
        .listen = parts[0],
        .bootstrap = parts[1],
        .listen_ip6 = parts[2],
        .resolver = parts[3],
        .public = parts[4],
    };
}

fn decode_addresses(fields: Fields, config: *DhtListen) !void {
    const primary = try parse_address(fields.listen, false);
    if (primary == .ip6) {
        if (fields.listen_ip6.len != 0) return error.AddressFamilyUnsupported;
        config.address_ip6 = primary;
    } else config.address_ip4 = primary;
    if (fields.listen_ip6.len != 0) {
        const secondary = try parse_address(fields.listen_ip6, false);
        if (secondary != .ip6) return error.AddressFamilyUnsupported;
        config.address_ip6 = secondary;
    }
    if (fields.bootstrap.len == 0) return;
    if (std.Io.net.IpAddress.parseLiteral(fields.bootstrap)) |_| {} else |_| {
        return config.set_bootstrap_host(fields.bootstrap);
    }
    const bootstrap = try parse_address(fields.bootstrap, true);
    if (!family_enabled(config.*, bootstrap)) return error.AddressFamilyUnsupported;
    config.bootstrap = bootstrap;
}

fn family_enabled(config: DhtListen, address: std.Io.net.IpAddress) bool {
    return if (address == .ip6) config.address_ip6 != null else config.address_ip4 != null;
}

fn decode_public_options(bytes: []const u8, fields: Fields, config: *DhtListen) !void {
    const timeout_ms = read_u32(bytes, 32);
    if (fields.resolver.len == 0) {
        if (timeout_ms != 0) return error.InvalidEngineRequest;
    } else {
        if (timeout_ms == 0 or timeout_ms > 1000) return error.InvalidEngineRequest;
        config.resolver = try parse_address(fields.resolver, true);
        config.router_timeout_ms = timeout_ms;
    }
    if (fields.public.len == 0) return;
    const address = try parse_address(fields.public, true);
    @import("../dht/bootstrap.zig").validate_public(address) catch
        return error.InvalidDhtBootstrap;
    if (!family_enabled(config.*, address)) return error.AddressFamilyUnsupported;
    if (address == .ip6) {
        config.public_address_ip6 = address;
    } else config.public_address_ip4 = address;
}

fn parse_address(source: []const u8, bootstrap: bool) !std.Io.net.IpAddress {
    const invalid = if (bootstrap) error.InvalidDhtBootstrap else error.InvalidListenAddress;
    const address = std.Io.net.IpAddress.parseLiteral(source) catch return invalid;
    if (!bootstrap and wildcard(address)) return address;
    var checked = address;
    if (!bootstrap) checked.setPort(1);
    message.validate_address(checked) catch return invalid;
    return address;
}

fn wildcard(address: std.Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0) and value.interface.index == 0,
    };
}

fn primary_status(status: *const dht_node.Status) *const listener.Status {
    if (!status.ip4_enabled and status.ip6_enabled) return &status.ip6;
    return &status.ip4;
}

pub fn encode(output: []u8, session: u32, node_status: dht_node.Status) ![]const u8 {
    return encode_with_proxy(output, session, node_status, .{});
}

pub fn encode_with_proxy(
    output: []u8,
    session: u32,
    node_status: dht_node.Status,
    association: association_state.Status,
) ![]const u8 {
    const status = primary_status(&node_status);
    const error_length: usize = @min(status.error_name.len, 128);
    const end = result_header_bytes + error_length;
    if (output.len < end) return error.OutputTooSmall;
    if (overlap(output[0..end], status.error_name)) return error.BufferOverlap;
    const secondary: ?std.Io.net.IpAddress = if (node_status.ip4_enabled and
        node_status.ip6_enabled) node_status.ip6.bound_address else null;
    @memset(output[0..result_header_bytes], 0);
    @memcpy(output[0..4], "ZTD1");
    write_u32(output, 4, session);
    write_u32(output, 8, @backingInt(status.phase));
    write_u32(output, 12, @as(u32, @intFromBool(status.bound_address != null)) |
        (@as(u32, @intFromBool(secondary != null)) << 1));
    encode_address(output, 16, status.bound_address);
    encode_address(output, 248, secondary);
    @memcpy(output[40..60], &status.node_id);
    if (error_length != 0) {
        write_u32(output, 60, @backingInt(errors.from_name(status.error_name)) + 1);
        @memcpy(output[result_header_bytes..end], status.error_name[0..error_length]);
    }
    write_u32(output, 64, @intCast(error_length));
    write_u32(output, 68, node_status.routing_nodes());
    write_u32(output, 72, status.traffic.routing.queued);
    write_u32(output, 76, status.traffic.routing.active);
    write_u32(output, 80, node_status.torrents);
    encode_counters(output, status);
    encode_association(output[proxy_offset..][0..12], association);
    return output[0..end];
}

pub fn encode_association(output: *[12]u8, association: association_state.Status) void {
    write_u32(output, 0, @backingInt(association.state));
    if (association.last_error) |failure|
        write_u32(output, 4, @backingInt(errors.from_name(@errorName(failure))) + 1);
    write_u32(output, 8, association_state.retries_u32(association));
}

fn encode_address(output: []u8, offset: usize, address: ?std.Io.net.IpAddress) void {
    const value = address orelse return;
    write_u32(output, offset, value.getPort());
    switch (value) {
        .ip4 => |ip| {
            write_u32(output, offset + 4, 4);
            @memcpy(output[offset + 8 ..][0..4], &ip.bytes);
        },
        .ip6 => |ip| {
            write_u32(output, offset + 4, 6);
            @memcpy(output[offset + 8 ..][0..16], &ip.bytes);
        },
    }
}

fn encode_counters(output: []u8, status: *const listener.Status) void {
    const traffic = status.traffic;
    const counters = [_]u64{
        traffic.received,              traffic.sent,
        traffic.received_bytes,        traffic.sent_bytes,
        traffic.truncated,             traffic.protocol_dropped,
        traffic.amplification_dropped, traffic.network_errors,
        traffic.quota.admitted,        traffic.quota.global_denied,
        traffic.quota.source_denied,   traffic.quota.sources_full,
        traffic.routing_sent,          traffic.routing_sent_bytes,
        traffic.routing_responses,     traffic.routing_ignored,
        traffic.routing.verified,      traffic.routing.failed,
        traffic.routing.requests,      traffic.routing.capacity_denied,
    };
    for (counters, 0..) |counter, index| {
        std.mem.writeInt(u64, output[88 + index * 8 ..][0..8], counter, .little);
    }
}

pub const operation_start = 55;
pub const operation_poll = 56;
pub const operation_release = 57;
pub const operation_fixed_bytes = 184;
pub const operation_result_bytes = 136;
pub const operation_request_bytes_max = operation_fixed_bytes + address_bytes_max +
    operations.salt_bytes_max + operations.value_bytes_max;
pub const operation_output_bytes_max = operation_result_bytes +
    @max(operations.value_bytes_max, operations.infohashes_max * 20);
pub const OperationPhase = enum(u32) { running, complete, released };
pub const OperationCommand = struct {
    operation: u32,
    session: u32,
    job: u32,
    request: ?operations.Request = null,
};
pub const OperationHeader = struct { session: u32, job: u32, phase: OperationPhase };

const flag_mutable = 1;
const flag_seq = 2;
const flag_signed = 4;
const flag_cas = 8;
const flag_reset = 16;
const flags_known = flag_mutable | flag_seq | flag_signed | flag_cas | flag_reset;

pub fn decode_operation(bytes: []const u8) !OperationCommand {
    if (bytes.len < request_header_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < operation_start or operation > operation_release)
        return error.InvalidEngineOperation;
    if (operation == operation_start) return decode_operation_start(bytes);
    if (bytes.len != request_header_bytes) return error.InvalidEngineRequest;
    for ([_]usize{ 12, 16, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const job = read_u32(bytes, 8);
    if (job == 0 or job == std.math.maxInt(u32)) return error.InvalidDhtOperation;
    return .{ .operation = operation, .session = read_u32(bytes, 36), .job = job };
}

const OperationLayout = struct {
    kind: operations.Kind,
    flags: u32,
    bootstrap: []const u8,
    salt: []const u8,
    value: []const u8,
};

fn decode_operation_start(bytes: []const u8) !OperationCommand {
    if (bytes.len < operation_fixed_bytes or read_u32(bytes, 8) != 0)
        return error.InvalidEngineRequest;
    const layout = try operation_layout(bytes);
    const bootstrap = if (layout.bootstrap.len == 0)
        null
    else
        try parse_address(layout.bootstrap, true);
    return .{
        .operation = operation_start,
        .session = read_u32(bytes, 36),
        .job = 0,
        .request = .{
            .timing = .{
                .timeout_ms = read_u32(bytes, 16),
                .query_timeout_ms = read_u32(bytes, 20),
                .bootstrap = bootstrap,
            },
            .operation = try decode_operation_kind(bytes, layout),
        },
    };
}

fn operation_layout(bytes: []const u8) !OperationLayout {
    const kind = std.enums.fromInt(operations.Kind, read_u32(bytes, 12)) orelse
        return error.InvalidDhtOperation;
    const flags = read_u32(bytes, 24);
    const bootstrap_length: usize = read_u32(bytes, 28);
    const value_length: usize = read_u32(bytes, 32);
    const salt_length: usize = read_u32(bytes, 176);
    if (flags & ~@as(u32, flags_known) != 0 or read_u32(bytes, 180) != 0 or
        bootstrap_length > address_bytes_max or salt_length > operations.salt_bytes_max or
        value_length > operations.value_bytes_max) return error.InvalidEngineRequest;
    if (bytes.len != operation_fixed_bytes + bootstrap_length + salt_length + value_length)
        return error.InvalidEngineRequest;
    const salt_start = operation_fixed_bytes + bootstrap_length;
    const value_start = salt_start + salt_length;
    return .{
        .kind = kind,
        .flags = flags,
        .bootstrap = bytes[operation_fixed_bytes..salt_start],
        .salt = bytes[salt_start..value_start],
        .value = bytes[value_start..],
    };
}

fn decode_operation_kind(bytes: []const u8, layout: OperationLayout) !operations.Operation {
    const allowed: u32 = switch (layout.kind) {
        .get_item => flag_mutable | flag_seq,
        .put_item => flag_signed | flag_cas,
        .scrape => 0,
        .sample_infohashes => flag_reset,
        .resolve_mutable_torrent => flag_seq,
        .publish_mutable_torrent => flag_seq | flag_cas,
    };
    if (layout.flags & ~allowed != 0) return error.InvalidEngineRequest;
    const carries_value = layout.kind == .put_item or layout.kind == .resolve_mutable_torrent;
    if (!carries_value and layout.value.len != 0) return error.InvalidEngineRequest;
    const carries_salt = layout.kind == .get_item or layout.kind == .put_item or
        layout.kind == .publish_mutable_torrent;
    if (!carries_salt and layout.salt.len != 0) return error.InvalidEngineRequest;
    const target = bytes[40..60].*;
    const queries = read_u32(bytes, 172);
    if (layout.kind != .sample_infohashes and queries != 0) return error.InvalidEngineRequest;
    return switch (layout.kind) {
        .get_item => .{ .get_item = .{
            .target = target,
            .kind = if (layout.flags & flag_mutable != 0) .mutable else .immutable,
            .salt = layout.salt,
            .seq_min = if (layout.flags & flag_seq != 0) read_i64(bytes, 60) else null,
        } },
        .put_item => .{ .put_item = try decode_put(bytes, layout) },
        .scrape => .{ .scrape = target },
        .sample_infohashes => .{ .sample_infohashes = .{
            .target = target,
            .queries_max = std.math.cast(u8, queries) orelse return error.InvalidDhtCrawl,
            .reset = layout.flags & flag_reset != 0,
        } },
        .resolve_mutable_torrent => .{
            .resolve_mutable_torrent = try decode_mutable(bytes, layout),
        },
        .publish_mutable_torrent => .{ .publish_mutable_torrent = try decode_publish(bytes, layout) },
    };
}

fn decode_publish(bytes: []const u8, layout: OperationLayout) !operations.MutablePublish {
    if (!std.mem.allEqual(u8, bytes[108..172], 0)) return error.InvalidEngineRequest;
    const has_seq = layout.flags & flag_seq != 0;
    const has_cas = layout.flags & flag_cas != 0;
    if (!has_seq and !std.mem.allEqual(u8, bytes[60..68], 0)) return error.InvalidEngineRequest;
    if (!has_cas and !std.mem.allEqual(u8, bytes[68..76], 0)) return error.InvalidEngineRequest;
    return .{
        .seed = bytes[76..108].*,
        .salt = layout.salt,
        .info_hash = bytes[40..60].*,
        .seq = if (has_seq) read_i64(bytes, 60) else null,
        .cas = if (has_cas) read_i64(bytes, 68) else null,
    };
}

fn decode_mutable(bytes: []const u8, layout: OperationLayout) !operations.MutableQuery {
    if (!std.mem.allEqual(u8, bytes[68..172], 0)) return error.InvalidEngineRequest;
    if (layout.flags & flag_seq == 0) {
        if (!std.mem.allEqual(u8, bytes[40..68], 0)) return error.InvalidEngineRequest;
        return operations.mutable_query(layout.value, null);
    }
    return operations.mutable_query(layout.value, .{
        .info_hash = bytes[40..60].*,
        .seq = read_i64(bytes, 60),
    });
}

fn decode_put(bytes: []const u8, layout: OperationLayout) !operations.ItemPut {
    if (!std.mem.allEqual(u8, bytes[40..60], 0)) return error.InvalidEngineRequest;
    if (layout.flags & flag_signed == 0) {
        if (layout.flags != 0 or layout.salt.len != 0 or
            !std.mem.allEqual(u8, bytes[60..172], 0)) return error.InvalidEngineRequest;
        return .{ .value = layout.value };
    }
    return .{ .value = layout.value, .signing = .{
        .key = bytes[76..108].*,
        .signature = bytes[108..172].*,
        .seq = read_i64(bytes, 60),
        .salt = layout.salt,
        .cas = if (layout.flags & flag_cas != 0) read_i64(bytes, 68) else null,
    } };
}

pub fn encode_operation(
    output: []u8,
    header: OperationHeader,
    outcome: ?operations.Outcome,
) ![]const u8 {
    if (header.session == 0) return error.InvalidEngineSession;
    if (header.job == 0 or header.job == std.math.maxInt(u32)) return error.InvalidDhtOperation;
    if ((header.phase == .complete) != (outcome != null)) return error.InvalidDhtOperation;
    const payload = if (outcome) |value| operation_payload(value) else &.{};
    const length = operation_result_bytes + payload.len;
    if (output.len < length) return error.OutputTooSmall;
    if (overlap(output[0..length], payload)) return error.BufferOverlap;
    @memset(output[0..operation_result_bytes], 0);
    @memcpy(output[0..4], "ZTQ1");
    write_u32(output, 4, header.session);
    write_u32(output, 8, header.job);
    write_u32(output, 12, @backingInt(header.phase));
    write_u32(output, 128, @intCast(payload.len));
    @memcpy(output[operation_result_bytes..length], payload);
    if (outcome) |value| encode_outcome(output, value);
    return output[0..length];
}

fn operation_payload(outcome: operations.Outcome) []const u8 {
    return switch (outcome) {
        .get_item => |item| item.value,
        .sample_infohashes => |samples| std.mem.sliceAsBytes(samples.infohashes),
        .put_item, .scrape, .resolve_mutable_torrent, .publish_mutable_torrent => &.{},
    };
}

fn encode_outcome(output: []u8, outcome: operations.Outcome) void {
    write_u32(output, 16, @backingInt(std.meta.activeTag(outcome)));
    switch (outcome) {
        .get_item => |item| {
            var flags: u32 = 0;
            if (item.seq) |seq| {
                flags |= 1;
                std.mem.writeInt(i64, output[24..32], seq, .little);
            }
            if (item.key) |key| {
                flags |= 2;
                @memcpy(output[32..64], &key);
            }
            if (item.signature) |signature| {
                flags |= 4;
                @memcpy(output[64..128], &signature);
            }
            write_u32(output, 20, flags);
        },
        .put_item => |put| encode_put(output, put),
        .publish_mutable_torrent => |published| {
            encode_put(output, published.put);
            std.mem.writeInt(i64, output[40..48], published.seq, .little);
            @memcpy(output[48..68], &published.info_hash);
            @memcpy(output[68..100], &published.key);
        },
        .scrape => |estimate| {
            std.mem.writeInt(u64, output[24..32], @bitCast(estimate.seeds), .little);
            std.mem.writeInt(u64, output[32..40], @bitCast(estimate.peers), .little);
            write_u32(output, 40, estimate.responders);
        },
        .sample_infohashes => |samples| {
            write_u32(output, 20, if (samples.full) 8 else 0);
            write_u32(output, 24, @intCast(samples.infohashes.len));
            write_u32(output, 28, samples.queried);
            write_u32(output, 32, samples.responded);
            write_u32(output, 36, samples.skipped);
        },
        .resolve_mutable_torrent => |resolved| {
            write_u32(output, 20, @backingInt(resolved.update));
            std.mem.writeInt(i64, output[24..32], resolved.seq, .little);
            @memcpy(output[32..52], &resolved.info_hash);
        },
    }
}

fn encode_put(output: []u8, put: operations.PutResult) void {
    write_u32(output, 24, put.attempted);
    write_u32(output, 28, put.acknowledged);
    write_u32(output, 32, put.rejected);
    if (put.failure_code) |code| {
        write_u32(output, 20, 16);
        write_u32(output, 36, code);
    }
}

fn read_i64(bytes: []const u8, offset: usize) i64 {
    return std.mem.readInt(i64, bytes[offset..][0..8], .little);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const first_start = @intFromPtr(first.ptr);
    const second_start = @intFromPtr(second.ptr);
    return if (first_start <= second_start)
        second_start - first_start < first.len
    else
        first_start - second_start < second.len;
}

const TestFields = struct {
    listen: []const u8 = "",
    bootstrap: []const u8 = "",
    listen_ip6: []const u8 = "",
    resolver: []const u8 = "",
    public: []const u8 = "",
};

fn test_request(output: []u8, operation: u32, fields: TestFields) []u8 {
    const parts = [_][]const u8{
        fields.listen,   fields.bootstrap, fields.listen_ip6,
        fields.resolver, fields.public,
    };
    var end: usize = request_header_bytes;
    for (parts) |part| end += part.len;
    const bytes = output[0..end];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, operation);
    write_u32(bytes, 36, 27);
    var offset: usize = request_header_bytes;
    for (parts, 0..) |part, index| {
        write_u32(bytes, 12 + index * 4, @intCast(part.len));
        @memcpy(bytes[offset..][0..part.len], part);
        offset += part.len;
    }
    return bytes;
}

test "native ABI DHT listener: dual stack config and payload bounds are exact" {
    var storage: [512]u8 = undefined;
    const bytes = test_request(&storage, 18, .{
        .listen = "127.0.0.1:0",
        .bootstrap = "127.0.0.1:42000",
        .listen_ip6 = "[::1]:0",
    });
    const decoded = try decode(bytes);
    try std.testing.expectEqual(@as(u32, 18), decoded.operation);
    try std.testing.expectEqual(@as(u32, 27), decoded.session);
    const config = decoded.config orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 0), config.address_ip4.?.getPort());
    try std.testing.expect(config.address_ip6.? == .ip6);
    try std.testing.expectEqual(@as(u16, 42000), config.bootstrap.?.getPort());
    try std.testing.expect(!config.read_only);
    for (0..bytes.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..length]));
    }
    try std.testing.expectError(error.InvalidEngineRequest, decode(storage[0 .. bytes.len + 1]));
    write_u32(bytes, 32, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes));
    write_u32(bytes, 32, 0);
    write_u32(bytes, 8, 2);
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes));
    write_u32(bytes, 8, 0);
    write_u32(bytes, 12, 129);
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes));
    write_u32(bytes, 12, 11);
    write_u32(bytes, 16, std.math.maxInt(u32));
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes));
}

test "native ABI DHT listener: commands reject hidden payload and empty bind" {
    var storage: [64]u8 = undefined;
    for ([_]u32{ 19, 20 }) |operation| {
        const bytes = test_request(&storage, operation, .{});
        const decoded = try decode(bytes);
        try std.testing.expectEqual(operation, decoded.operation);
        try std.testing.expectEqual(@as(?DhtListen, null), decoded.config);
        write_u32(bytes, 20, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(storage[0..41]));
    }
    const empty = test_request(&storage, 18, .{});
    try std.testing.expectError(error.InvalidEngineRequest, decode(empty));
    write_u32(empty, 4, 21);
    try std.testing.expectError(error.InvalidEngineOperation, decode(empty));
}

test "native ABI DHT listener: unsafe endpoints and family mismatches fail before lifecycle" {
    var storage: [512]u8 = undefined;
    for ([_][]const u8{ "224.0.0.1:0", "127.0.0.1:99999", "255.255.255.255:0" }) |address| {
        const invalid = test_request(&storage, 18, .{ .listen = address });
        try std.testing.expectError(error.InvalidListenAddress, decode(invalid));
    }
    for ([_][]const u8{ "0.0.0.0:0", "0.0.0.0:6881" }) |address| {
        const wildcard_bind = test_request(&storage, 18, .{ .listen = address });
        const decoded = (try decode(wildcard_bind)).config.?;
        try std.testing.expect(wildcard(decoded.address_ip4.?));
    }
    const dual = test_request(&storage, 18, .{ .listen = "0.0.0.0:0", .listen_ip6 = "[::]:0" });
    try std.testing.expect(wildcard((try decode(dual)).config.?.address_ip6.?));
    for ([_][]const u8{ "127.0.0.1:0", "224.0.0.1:2" }) |address| {
        const invalid = test_request(&storage, 18, .{
            .listen = "127.0.0.1:0",
            .bootstrap = address,
        });
        try std.testing.expectError(error.InvalidDhtBootstrap, decode(invalid));
    }
    const mismatches = [_]TestFields{
        .{ .listen = "127.0.0.1:0", .bootstrap = "[::1]:1" },
        .{ .listen = "[::1]:0", .listen_ip6 = "[::1]:0" },
        .{ .listen = "127.0.0.1:0", .listen_ip6 = "127.0.0.1:0" },
        .{ .listen = "127.0.0.1:0", .public = "[2001:db8::1]:1" },
    };
    for (mismatches) |fields| {
        const invalid = test_request(&storage, 18, fields);
        try std.testing.expectError(error.AddressFamilyUnsupported, decode(invalid));
    }
    const named = test_request(&storage, 18, .{
        .listen = "127.0.0.1:0",
        .bootstrap = "router.example.org:6881",
    });
    const named_config = (try decode(named)).config.?;
    try std.testing.expectEqualStrings("router.example.org", named_config.bootstrap_name().?);
    try std.testing.expectEqual(@as(u16, 6881), named_config.bootstrap_port);
    try std.testing.expect(named_config.bootstrap == null);
    for ([_][]const u8{ "router.example.org", "bad_host:1", "host:0", ":1", "h:99999" }) |text| {
        const invalid = test_request(&storage, 18, .{ .listen = "127.0.0.1:0", .bootstrap = text });
        try std.testing.expectError(error.InvalidDhtBootstrap, decode(invalid));
    }
    const ipv6 = test_request(&storage, 18, .{ .listen = "[::1]:0", .bootstrap = "[::1]:1" });
    const config = (try decode(ipv6)).config.?;
    try std.testing.expect(config.address_ip4 == null and config.address_ip6 != null);
}

fn test_status() dht_node.Status {
    return .{
        .ip4 = .{
            .phase = .listening,
            .bound_address = .{ .ip4 = .loopback(42000) },
            .node_id = @splat(7),
            .traffic = .{},
            .error_name = "",
        },
        .ip4_enabled = true,
    };
}

test "native ABI DHT listener: explicit public bootstrap identity and read only are bounded" {
    var storage: [512]u8 = undefined;
    const bytes = test_request(&storage, 18, .{
        .listen = "127.0.0.1:0",
        .resolver = "127.0.0.1:53",
        .public = "8.8.8.8:6881",
    });
    write_u32(bytes, 8, 1);
    write_u32(bytes, 32, 250);
    const config = (try decode(bytes)).config.?;
    try std.testing.expect(config.read_only);
    try std.testing.expectEqual(@as(u32, 250), config.router_timeout_ms);
    try std.testing.expectEqual(@as(u16, 53), config.resolver.?.getPort());
    try std.testing.expectEqual(@as(u16, 6881), config.public_address_ip4.?.getPort());
    try std.testing.expect(config.public_address_ip6 == null);
    for ([_]u32{ 0, 1001, std.math.maxInt(u32) }) |timeout| {
        write_u32(bytes, 32, timeout);
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes));
    }
    write_u32(bytes, 32, 250);
    @memcpy(bytes[bytes.len - 12 ..], "127.0.0.1:11");
    try std.testing.expectError(error.InvalidDhtBootstrap, decode(bytes));
    write_u32(bytes, 4, 19);
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes));
}

test "native ABI DHT listener: counters retain every u64 bit above JavaScript integer range" {
    var status = test_status();
    const base: u64 = (1 << 53) + 3;
    status.ip4.traffic = .{
        .received = base,
        .sent = base + 1,
        .received_bytes = base + 2,
        .sent_bytes = base + 3,
        .truncated = base + 4,
        .protocol_dropped = base + 5,
        .amplification_dropped = base + 6,
        .network_errors = base + 7,
        .quota = .{
            .admitted = base + 8,
            .global_denied = base + 9,
            .source_denied = base + 10,
            .sources_full = base + 11,
        },
        .routing_sent = base + 12,
        .routing_sent_bytes = base + 13,
        .routing_responses = base + 14,
        .routing_ignored = base + 15,
        .routing_nodes = 1234,
        .routing = .{
            .queued = 64,
            .active = 3,
            .verified = base + 16,
            .failed = base + 17,
            .requests = base + 18,
            .capacity_denied = base + 19,
        },
    };
    status.ip6.traffic.routing_nodes = 6;
    status.torrents = 9;
    var output: [result_bytes_max]u8 = undefined;
    const bytes = try encode(&output, 27, status);
    try std.testing.expectEqual(@as(usize, result_header_bytes), bytes.len);
    try std.testing.expectEqualStrings("ZTD1", bytes[0..4]);
    try std.testing.expectEqual(@as(u32, 27), read_u32(bytes, 4));
    try std.testing.expectEqual(@as(u32, 2), read_u32(bytes, 8));
    try std.testing.expectEqual(@as(u32, 1), read_u32(bytes, 12));
    try std.testing.expectEqual(@as(u32, 42000), read_u32(bytes, 16));
    try std.testing.expectEqual(@as(u32, 4), read_u32(bytes, 20));
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, bytes[24..28]);
    try std.testing.expect(std.mem.allEqual(u8, bytes[28..40], 0));
    try std.testing.expectEqual(@as(u32, 1240), read_u32(bytes, 68));
    try std.testing.expectEqual(@as(u32, 64), read_u32(bytes, 72));
    try std.testing.expectEqual(@as(u32, 3), read_u32(bytes, 76));
    try std.testing.expectEqual(@as(u32, 9), read_u32(bytes, 80));
    try std.testing.expectEqual(@as(u32, 0), read_u32(bytes, 84));
    for (0..20) |index| {
        const actual = std.mem.readInt(u64, bytes[88 + index * 8 ..][0..8], .little);
        try std.testing.expectEqual(base + index, actual);
    }
    try std.testing.expect(std.mem.allEqual(u8, bytes[248..288], 0));
    const refused = try encode_with_proxy(&output, 27, status, .{
        .state = .retrying,
        .last_error = error.ProxyUdpAssociateFailed,
        .retries = 2,
    });
    try std.testing.expectEqual(@as(usize, result_header_bytes), refused.len);
    try std.testing.expectEqual(@as(u32, 2), read_u32(refused, proxy_offset));
    try std.testing.expectEqual(
        @as(u32, @backingInt(errors.from_name("ProxyUdpAssociateFailed")) + 1),
        read_u32(refused, proxy_offset + 4),
    );
    try std.testing.expectEqual(@as(u32, 2), read_u32(refused, proxy_offset + 8));
    try std.testing.expectEqual(@as(u32, 0), read_u32(refused, proxy_offset + 12));
}

test "native ABI DHT listener: result errors IPv6 secondary absent address and alias checks" {
    var status = test_status();
    status.ip6_enabled = true;
    status.ip6.bound_address = try std.Io.net.IpAddress.parseLiteral("[::1]:42001");
    status.ip4.phase = .failed;
    status.ip4.error_name = "InputOutput";
    var output: [result_bytes_max]u8 = @splat(0xff);
    const bytes = try encode(&output, 28, status);
    try std.testing.expectEqual(@as(u32, 3), read_u32(bytes, 12));
    try std.testing.expectEqual(@as(u32, 42001), read_u32(bytes, 248));
    try std.testing.expectEqual(@as(u32, 6), read_u32(bytes, 252));
    try std.testing.expectEqual(@as(u8, 1), bytes[271]);
    try std.testing.expectEqual(
        @as(u32, @backingInt(errors.from_name("InputOutput")) + 1),
        read_u32(bytes, 60),
    );
    try std.testing.expectEqualStrings("InputOutput", bytes[result_header_bytes..]);
    status = .{ .ip6_enabled = true, .ip6 = test_status().ip4 };
    status.ip6.bound_address = try std.Io.net.IpAddress.parseLiteral("[::1]:42002");
    const ipv6 = try encode(&output, 29, status);
    try std.testing.expectEqual(@as(u32, 1), read_u32(ipv6, 12));
    try std.testing.expectEqual(@as(u32, 6), read_u32(ipv6, 20));
    status = .{};
    _ = try encode(&output, 29, status);
    try std.testing.expect(std.mem.allEqual(u8, output[12..40], 0));
    for (0..result_header_bytes) |length| {
        @memset(&output, 0xff);
        try std.testing.expectError(error.OutputTooSmall, encode(output[0..length], 1, status));
        try std.testing.expect(std.mem.allEqual(u8, &output, 0xff));
    }
    const long_error: [129]u8 = @splat('E');
    status.ip4.phase = .failed;
    status.ip4.error_name = &long_error;
    const truncated = try encode(&output, 30, status);
    try std.testing.expectEqual(@as(usize, result_bytes_max), truncated.len);
    try std.testing.expectEqual(@as(u32, 128), read_u32(truncated, 64));
    try std.testing.expectEqualSlices(u8, long_error[0..128], truncated[result_header_bytes..]);
    status.ip4.error_name = output[0..4];
    try std.testing.expectError(error.BufferOverlap, encode(&output, 1, status));
}

test "native ABI DHT listener: bounded request mutation fuzzing" {
    try std.testing.fuzz({}, fuzz_request, .{});
}

fn fuzz_request(_: void, smith: *std.testing.Smith) !void {
    var storage: [512]u8 = undefined;
    var length: usize = 0;
    if (smith.value(bool)) {
        const operation = @as(u32, 18) + @as(u32, @intCast(smith.index(3)));
        const bytes = test_request(&storage, operation, .{
            .listen = if (operation == 18) "127.0.0.1:0" else "",
        });
        length = bytes.len;
        if (smith.value(bool)) write_u32(bytes, smith.index(10) * 4, smith.value(u32));
        if (smith.value(bool)) length = smith.index(bytes.len + 1);
    } else {
        length = smith.index(storage.len + 1);
        for (storage[0..length]) |*byte| byte.* = smith.value(u8);
    }
    const request = decode(storage[0..length]) catch return;
    try std.testing.expect(request.operation >= 18 and request.operation <= 20);
    if (request.config) |config| {
        try std.testing.expectEqual(@as(u32, 18), request.operation);
        try std.testing.expect(config.address_ip4 != null or config.address_ip6 != null);
    } else {
        try std.testing.expectEqual(@as(usize, request_header_bytes), length);
    }
}

fn test_operation(output: []u8, kind: operations.Kind, tail: []const u8) []u8 {
    const bytes = output[0 .. operation_fixed_bytes + tail.len];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, operation_start);
    write_u32(bytes, 12, @backingInt(kind));
    write_u32(bytes, 16, 2000);
    write_u32(bytes, 20, 500);
    write_u32(bytes, 36, 9);
    @memcpy(bytes[operation_fixed_bytes..], tail);
    return bytes;
}

test "native ABI DHT operations: start payloads borrow bounded fields exactly" {
    var storage: [operation_request_bytes_max]u8 = undefined;
    const bootstrap = "127.0.0.1:6881";
    const get = test_operation(&storage, .get_item, bootstrap ++ "salt");
    @memset(get[40..60], 7);
    write_u32(get, 24, flag_mutable | flag_seq);
    std.mem.writeInt(i64, get[60..68], 42, .little);
    write_u32(get, 28, bootstrap.len);
    write_u32(get, 176, 4);
    const decoded = try decode_operation(get);
    try std.testing.expectEqual(@as(u32, 9), decoded.session);
    const request = decoded.request.?;
    try std.testing.expectEqual(@as(u32, 2000), request.timing.timeout_ms);
    try std.testing.expectEqual(@as(u16, 6881), request.timing.bootstrap.?.getPort());
    const query = request.operation.get_item;
    try std.testing.expectEqual(operations.ItemKind.mutable, query.kind);
    try std.testing.expectEqual(@as(?i64, 42), query.seq_min);
    try std.testing.expectEqualStrings("salt", query.salt);
    try std.testing.expectEqual(@intFromPtr(get.ptr) + get.len - 4, @intFromPtr(query.salt.ptr));
    const short = get[0 .. get.len - 1];
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(short));
    write_u32(get, 24, flag_signed);
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(get));
    write_u32(get, 24, 0);
    write_u32(get, 180, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(get));
    write_u32(get, 180, 0);
    write_u32(get, 12, 9);
    try std.testing.expectError(error.InvalidDhtOperation, decode_operation(get));
    const scrape = test_operation(&storage, .scrape, "");
    write_u32(scrape, 172, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(scrape));
    const sample = test_operation(&storage, .sample_infohashes, "");
    write_u32(sample, 172, 300);
    try std.testing.expectError(error.InvalidDhtCrawl, decode_operation(sample));
    write_u32(sample, 172, 4);
    write_u32(sample, 24, flag_reset);
    const crawl = (try decode_operation(sample)).request.?.operation.sample_infohashes;
    try std.testing.expect(crawl.reset and crawl.queries_max == 4);
}

test "native ABI DHT operations: put signing and controls reject hidden fields" {
    var storage: [operation_request_bytes_max]u8 = undefined;
    const plain = test_operation(&storage, .put_item, "3:abc");
    write_u32(plain, 32, 5);
    try std.testing.expectEqualStrings("3:abc", (try decode_operation(plain)).request.?
        .operation.put_item.value);
    plain[100] = 1;
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(plain));
    plain[100] = 0;
    plain[45] = 1;
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(plain));
    const signed = test_operation(&storage, .put_item, "s" ++ "3:abc");
    write_u32(signed, 24, flag_signed | flag_cas);
    write_u32(signed, 32, 5);
    write_u32(signed, 176, 1);
    std.mem.writeInt(i64, signed[60..68], 3, .little);
    std.mem.writeInt(i64, signed[68..76], 2, .little);
    @memset(signed[76..108], 4);
    @memset(signed[108..172], 5);
    const signing = (try decode_operation(signed)).request.?.operation.put_item.signing.?;
    try std.testing.expectEqual(@as(i64, 3), signing.seq);
    try std.testing.expectEqual(@as(?i64, 2), signing.cas);
    try std.testing.expectEqualStrings("s", signing.salt);
    try std.testing.expectEqual(@as(u8, 5), signing.signature[63]);
    var control: [request_header_bytes]u8 = @splat(0);
    @memcpy(control[0..4], "ZTE1");
    write_u32(&control, 4, operation_poll);
    try std.testing.expectError(error.InvalidDhtOperation, decode_operation(&control));
    write_u32(&control, 8, 3);
    try std.testing.expectEqual(@as(u32, 3), (try decode_operation(&control)).job);
    write_u32(&control, 20, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(&control));
    write_u32(&control, 4, operation_release + 1);
    try std.testing.expectError(error.InvalidEngineOperation, decode_operation(&control));
}

test "native ABI DHT operations: results encode every outcome without truncation" {
    var output: [operation_output_bytes_max]u8 = undefined;
    const pending: OperationHeader = .{ .session = 2, .job = 5, .phase = .running };
    const done: OperationHeader = .{ .session = 2, .job = 5, .phase = .complete };
    const running = try encode_operation(&output, pending, null);
    try std.testing.expectEqual(@as(usize, operation_result_bytes), running.len);
    try std.testing.expectEqualStrings("ZTQ1", running[0..4]);
    try std.testing.expectEqual(@as(u32, 0), read_u32(running, 16));
    const item = try encode_operation(&output, done, .{
        .get_item = .{ .value = "3:abc", .seq = 7, .key = @splat(1), .signature = @splat(2) },
    });
    try std.testing.expectEqualStrings("3:abc", item[operation_result_bytes..]);
    try std.testing.expectEqual(@as(u32, 7), read_u32(item, 20));
    try std.testing.expectEqual(@as(i64, 7), read_i64(item, 24));
    try std.testing.expectEqual(@as(u32, 5), read_u32(item, 128));
    var hashes: [operations.infohashes_max][20]u8 = undefined;
    for (&hashes, 0..) |*hash, index| hash.* = @splat(@truncate(index));
    const samples = try encode_operation(&output, done, .{
        .sample_infohashes = .{
            .infohashes = &hashes,
            .queried = 3,
            .responded = 2,
            .skipped = 1,
            .full = true,
        },
    });
    try std.testing.expectEqual(output.len, samples.len);
    try std.testing.expectEqual(@as(u32, operations.infohashes_max), read_u32(samples, 24));
    try std.testing.expectEqual(@as(u8, 255), samples[samples.len - 1]);
    const scrape = try encode_operation(&output, done, .{
        .scrape = .{ .seeds = 1.5, .peers = 2.25, .responders = 4 },
    });
    try std.testing.expectEqual(@as(f64, 2.25), @as(f64, @bitCast(std.mem.readInt(
        u64,
        scrape[32..40],
        .little,
    ))));
    const put = try encode_operation(&output, done, .{
        .put_item = .{ .attempted = 3, .acknowledged = 1, .rejected = 2, .failure_code = 302 },
    });
    try std.testing.expectEqual(@as(u32, 302), read_u32(put, 36));
    try std.testing.expectError(error.InvalidDhtOperation, encode_operation(&output, done, null));
    const tiny = output[0 .. operation_result_bytes - 1];
    try std.testing.expectError(error.OutputTooSmall, encode_operation(tiny, pending, null));
}

test "native ABI DHT operations: mutable torrent resolution carries magnet and known state" {
    var storage: [operation_request_bytes_max]u8 = undefined;
    const key = "8543d3e6115f0f98c944077a4493dcd543e49c739fd998550a1f614ab36ed63e";
    const link = "magnet:?xs=urn:btpk:" ++ key ++ "&s=6e";
    const plain = test_operation(&storage, .resolve_mutable_torrent, link);
    write_u32(plain, 32, link.len);
    const first = (try decode_operation(plain)).request.?.operation.resolve_mutable_torrent;
    try std.testing.expectEqualStrings("n", first.source.salt());
    try std.testing.expect(first.current == null);
    plain[45] = 1;
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(plain));
    write_u32(plain, 24, flag_seq);
    std.mem.writeInt(i64, plain[60..68], 9, .little);
    const known = (try decode_operation(plain)).request.?.operation.resolve_mutable_torrent;
    try std.testing.expectEqual(@as(i64, 9), known.current.?.seq);
    try std.testing.expectEqual(@as(u8, 1), known.current.?.info_hash[5]);
    plain[100] = 1;
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(plain));
    plain[100] = 0;
    write_u32(plain, 24, flag_mutable);
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(plain));
    const classic = "magnet:?xt=urn:btih:" ++ key[0..40];
    const missing = test_operation(&storage, .resolve_mutable_torrent, classic);
    write_u32(missing, 32, classic.len);
    try std.testing.expectError(error.MissingPublicKey, decode_operation(missing));
    var output: [operation_output_bytes_max]u8 = undefined;
    const encoded = try encode_operation(&output, .{
        .session = 2,
        .job = 5,
        .phase = .complete,
    }, .{ .resolve_mutable_torrent = .{
        .update = .republished,
        .info_hash = @splat(7),
        .seq = 11,
    } });
    try std.testing.expectEqual(@as(usize, operation_result_bytes), encoded.len);
    try std.testing.expectEqual(@as(u32, 5), read_u32(encoded, 16));
    try std.testing.expectEqual(@as(u32, 2), read_u32(encoded, 20));
    try std.testing.expectEqual(@as(i64, 11), read_i64(encoded, 24));
    try std.testing.expectEqual(@as(u8, 7), encoded[51]);
    try std.testing.expectEqual(@as(u8, 0), encoded[52]);
}

test "native ABI DHT operations: mutable torrent publish carries seed, salt, seq and cas" {
    var storage: [operation_request_bytes_max]u8 = undefined;
    const request = test_operation(&storage, .publish_mutable_torrent, "feed");
    write_u32(request, 176, 4);
    @memset(request[40..60], 0x3c);
    @memset(request[76..108], 0x21);
    const automatic = (try decode_operation(request)).request.?.operation.publish_mutable_torrent;
    try std.testing.expectEqualStrings("feed", automatic.salt);
    try std.testing.expectEqual(@as(u8, 0x3c), automatic.info_hash[19]);
    try std.testing.expectEqual(@as(u8, 0x21), automatic.seed[31]);
    try std.testing.expect(automatic.seq == null and automatic.cas == null);
    std.mem.writeInt(i64, request[60..68], 4, .little);
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(request));
    write_u32(request, 24, flag_seq | flag_cas);
    std.mem.writeInt(i64, request[68..76], 3, .little);
    const explicit = (try decode_operation(request)).request.?.operation.publish_mutable_torrent;
    try std.testing.expectEqual(@as(?i64, 4), explicit.seq);
    try std.testing.expectEqual(@as(?i64, 3), explicit.cas);
    request[120] = 1;
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(request));
    request[120] = 0;
    write_u32(request, 24, flag_signed);
    try std.testing.expectError(error.InvalidEngineRequest, decode_operation(request));
    var output: [operation_output_bytes_max]u8 = undefined;
    const encoded = try encode_operation(&output, .{
        .session = 2,
        .job = 6,
        .phase = .complete,
    }, .{ .publish_mutable_torrent = .{
        .key = @splat(9),
        .info_hash = @splat(8),
        .seq = 5,
        .put = .{ .attempted = 4, .acknowledged = 3, .rejected = 1, .failure_code = null },
    } });
    try std.testing.expectEqual(@as(usize, operation_result_bytes), encoded.len);
    try std.testing.expectEqual(@as(u32, 6), read_u32(encoded, 16));
    try std.testing.expectEqual(@as(u32, 0), read_u32(encoded, 20));
    try std.testing.expectEqual(@as(u32, 3), read_u32(encoded, 28));
    try std.testing.expectEqual(@as(i64, 5), read_i64(encoded, 40));
    try std.testing.expectEqual(@as(u8, 8), encoded[67]);
    try std.testing.expectEqual(@as(u8, 9), encoded[99]);
    try std.testing.expectEqual(@as(u8, 0), encoded[100]);
}
