const std = @import("std");
const engine_module = @import("../session/engine.zig");
const rules = @import("../net/ip_filter_rules.zig");
const filter_controller = @import("../net/ip_filter_controller.zig");
const peer_classes = @import("../session/peer_classes.zig");
const check_queue = @import("../session/check_queue.zig");
const choker = @import("../session/choker.zig");

pub const header_bytes = 40;
pub const ip_rule_bytes = 40;
pub const port_rule_bytes = 8;
pub const operation_first = 61;
pub const operation_last = 71;
pub const operation_extended = 72;
pub const extension_block_bytes = 64;
pub const resume_header_bytes = 24;
pub const file_priorities_max = @import("../session/file_policy.zig").files_capacity_max;
pub const request_bytes_max = header_bytes + rules.rules_max * ip_rule_bytes;
pub const filter_output_bytes = 48;
pub const class_output_bytes = 32;
pub const check_output_bytes = 32;

pub const Command = union(enum) {
    set_ip_rules: []const u8,
    set_port_rules: []const u8,
    ip_filter_snapshot,
    set_peer_class: struct { class: peer_classes.Class, info: peer_classes.Info },
    peer_class: peer_classes.Class,
    force_recheck: u8,
    check_position,
    cancel_check,
    set_check_paused: bool,
    set_active_checking: u8,
    save_resume_data,
    set_resume_directory: []const u8,
};

pub const Request = struct {
    operation: u32,
    handle: u32,
    session: u32,
    command: Command,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < operation_first or operation > operation_last)
        return error.InvalidEngineOperation;
    const handle = read_u32(bytes, 8);
    const handled = operation >= 65 and operation <= 68 or operation == 70;
    if (handled != (handle != 0)) return error.InvalidEngineRequest;
    return .{
        .operation = operation,
        .handle = handle,
        .session = read_u32(bytes, 36),
        .command = try decode_command(operation, bytes),
    };
}

fn decode_command(operation: u32, bytes: []const u8) !Command {
    return switch (operation) {
        61 => decode_rules(bytes),
        62 => fixed(bytes, &.{ 12, 16, 20, 24, 28, 32 }, .ip_filter_snapshot),
        63 => decode_class(bytes),
        64 => .{ .peer_class = try decode_class_index(bytes) },
        65 => .{ .force_recheck = try small(bytes, 255) },
        66 => fixed(bytes, &.{ 12, 16, 20, 24, 28, 32 }, .check_position),
        67 => fixed(bytes, &.{ 12, 16, 20, 24, 28, 32 }, .cancel_check),
        68 => .{ .set_check_paused = try small(bytes, 1) == 1 },
        69 => decode_active_checking(bytes),
        70 => fixed(bytes, &.{ 12, 16, 20, 24, 28, 32 }, .save_resume_data),
        71 => decode_directory(bytes),
        else => error.InvalidEngineOperation,
    };
}

fn fixed(bytes: []const u8, offsets: []const usize, command: Command) !Command {
    if (bytes.len != header_bytes) return error.InvalidEngineRequest;
    for (offsets) |offset| if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    return command;
}

fn small(bytes: []const u8, maximum: u32) !u8 {
    _ = try fixed(bytes, &.{ 16, 20, 24, 28, 32 }, .check_position);
    const value = read_u32(bytes, 12);
    if (value > maximum) return error.InvalidEngineRequest;
    return @intCast(value);
}

fn decode_active_checking(bytes: []const u8) !Command {
    const limit = try small(bytes, check_queue.entries_max);
    if (limit == 0) return error.InvalidCheckQueueLimit;
    return .{ .set_active_checking = limit };
}

fn decode_rules(bytes: []const u8) !Command {
    for ([_]usize{ 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const kind = read_u32(bytes, 12);
    const count = read_u32(bytes, 16);
    if (kind > 1) return error.InvalidEngineRequest;
    const record: usize = if (kind == 0) ip_rule_bytes else port_rule_bytes;
    const limit: usize = if (kind == 0) rules.rules_max else rules.port_rules_max;
    if (count > limit) return error.TooManyIpFilterRanges;
    if (bytes.len != header_bytes + count * record) return error.InvalidEngineRequest;
    const payload = bytes[header_bytes..];
    return if (kind == 0) .{ .set_ip_rules = payload } else .{ .set_port_rules = payload };
}

pub fn ip_rules(payload: []const u8, output: []rules.Rule) ![]const rules.Rule {
    const count = payload.len / ip_rule_bytes;
    if (payload.len % ip_rule_bytes != 0 or count > output.len) return error.InvalidEngineRequest;
    for (0..count) |index| {
        const record = payload[index * ip_rule_bytes ..][0..ip_rule_bytes];
        const family = read_u32(record, 0);
        output[index] = .{
            .first = try address(family, record[8..24]),
            .last = try address(family, record[24..40]),
            .flags = read_u32(record, 4),
        };
    }
    return output[0..count];
}

fn address(family: u32, bytes: *const [16]u8) !std.Io.net.IpAddress {
    if (family == 4) {
        if (!std.mem.allEqual(u8, bytes[4..], 0)) return error.InvalidEngineRequest;
        return .{ .ip4 = .{ .bytes = bytes[0..4].*, .port = 0 } };
    }
    if (family == 6) return .{ .ip6 = .{ .bytes = bytes.*, .port = 0 } };
    return error.AddressFamilyUnsupported;
}

pub fn port_rules(payload: []const u8, output: []rules.PortRule) ![]const rules.PortRule {
    const count = payload.len / port_rule_bytes;
    if (payload.len % port_rule_bytes != 0 or count > output.len) return error.InvalidEngineRequest;
    for (0..count) |index| {
        const record = payload[index * port_rule_bytes ..][0..port_rule_bytes];
        output[index] = .{
            .first = std.mem.readInt(u16, record[0..2], .little),
            .last = std.mem.readInt(u16, record[2..4], .little),
            .flags = read_u32(record, 4),
        };
    }
    return output[0..count];
}

fn decode_class_index(bytes: []const u8) !peer_classes.Class {
    if (bytes.len != header_bytes) return error.InvalidEngineRequest;
    for ([_]usize{ 16, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const class = read_u32(bytes, 12);
    if (class >= peer_classes.classes_count) return error.InvalidPeerClass;
    return @fromBackingInt(@intCast(class));
}

fn decode_class(bytes: []const u8) !Command {
    if (bytes.len != header_bytes) return error.InvalidEngineRequest;
    const class = read_u32(bytes, 12);
    const flags = read_u32(bytes, 24);
    const factor = read_u32(bytes, 28);
    const priorities = read_u32(bytes, 32);
    if (class >= peer_classes.classes_count) return error.InvalidPeerClass;
    if (flags > 1 or factor > std.math.maxInt(u16) or priorities > 0xffff)
        return error.InvalidPeerClass;
    const info: peer_classes.Info = .{
        .upload_limit_bytes_s = std.mem.readInt(i32, bytes[16..20], .little),
        .download_limit_bytes_s = std.mem.readInt(i32, bytes[20..24], .little),
        .ignore_unchoke_slots = flags == 1,
        .connection_limit_factor = @intCast(factor),
        .upload_priority = @truncate(priorities),
        .download_priority = @truncate(priorities >> 8),
    };
    try info.validate();
    return .{ .set_peer_class = .{ .class = @fromBackingInt(@intCast(class)), .info = info } };
}

fn decode_directory(bytes: []const u8) !Command {
    for ([_]usize{ 16, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const length = read_u32(bytes, 12);
    if (length > engine_module.path_bytes_max or bytes.len != header_bytes + length)
        return error.InvalidEngineRequest;
    return .{ .set_resume_directory = bytes[header_bytes..] };
}

pub fn encode_filter(output: []u8, session: u32, status: filter_controller.Snapshot) []const u8 {
    std.debug.assert(output.len >= filter_output_bytes);
    @memset(output[0..filter_output_bytes], 0);
    @memcpy(output[0..4], "ZTIF");
    write_u32(output, 4, session);
    std.mem.writeInt(u64, output[8..16], status.revision, .little);
    write_u32(output, 16, status.ranges_count);
    write_u32(output, 20, status.port_rules_count);
    std.mem.writeInt(u64, output[24..32], status.denied_checks, .little);
    std.mem.writeInt(u64, output[32..40], status.denied_ports, .little);
    write_u32(output, 40, status.tcp_connections);
    write_u32(output, 44, status.pending_tcp_shutdowns);
    return output[0..filter_output_bytes];
}

pub fn encode_class(
    output: []u8,
    session: u32,
    class: peer_classes.Class,
    info: peer_classes.Info,
) []const u8 {
    std.debug.assert(output.len >= class_output_bytes);
    @memset(output[0..class_output_bytes], 0);
    @memcpy(output[0..4], "ZTPC");
    write_u32(output, 4, session);
    write_u32(output, 8, @backingInt(class));
    std.mem.writeInt(i32, output[12..16], info.upload_limit_bytes_s, .little);
    std.mem.writeInt(i32, output[16..20], info.download_limit_bytes_s, .little);
    write_u32(output, 20, @intFromBool(info.ignore_unchoke_slots));
    write_u32(output, 24, info.connection_limit_factor);
    write_u32(output, 28, info.upload_priority | @as(u32, info.download_priority) << 8);
    return output[0..class_output_bytes];
}

pub const CheckResult = struct {
    handle: u32,
    position: ?check_queue.Position = null,
    cancelled: bool = false,
};

pub fn encode_check(output: []u8, session: u32, result: CheckResult) []const u8 {
    std.debug.assert(output.len >= check_output_bytes);
    @memset(output[0..check_output_bytes], 0);
    @memcpy(output[0..4], "ZTCQ");
    write_u32(output, 4, session);
    write_u32(output, 8, result.handle);
    write_u32(output, 12, @intFromBool(result.position != null));
    if (result.position) |position| {
        write_u32(output, 16, @backingInt(position.state));
        write_u32(output, 20, position.position);
        write_u32(output, 24, position.priority);
        write_u32(output, 28, @intFromBool(position.paused));
    }
    if (result.cancelled) write_u32(output, 12, 2);
    return output[0..check_output_bytes];
}

pub fn encode_resume_header(output: []u8, session: u32, handle: u32, length: usize) []const u8 {
    std.debug.assert(output.len >= resume_header_bytes + length);
    @memset(output[0..resume_header_bytes], 0);
    @memcpy(output[0..4], "ZTRD");
    write_u32(output, 4, session);
    write_u32(output, 8, handle);
    write_u32(output, 12, @intCast(length));
    return output[0 .. resume_header_bytes + length];
}

pub const Extension = struct {
    session: u32,
    inner: []const u8,
    tracker: ?engine_module.TrackerOptions = null,
    swarm: ?engine_module.SwarmTuning = null,
    seed_mode: bool = false,
    seed_choking: ?choker.Config = null,
    resume_data: []const u8 = &.{},
    file_priorities: []const u8 = &.{},
    sequential_download: bool = false,
};

pub const start_flag_sequential_download: u32 = 1;

pub fn decode_extension(bytes: []const u8) !Extension {
    const fixed_bytes = header_bytes + extension_block_bytes;
    if (bytes.len < fixed_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1") or
        read_u32(bytes, 4) != operation_extended) return error.InvalidEngineRequest;
    const mask = read_u32(bytes, 8);
    const inner_len = read_u32(bytes, 12);
    const resume_len = read_u32(bytes, 16);
    const dns_len = read_u32(bytes, 20);
    for ([_]usize{ 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const priorities_len: usize = if (bytes.len >= fixed_bytes)
        read_u32(bytes[header_bytes..fixed_bytes], 52)
    else
        0;
    if (mask & ~@as(u32, 63) != 0 or inner_len < header_bytes or
        resume_len > engine_module.resume_bytes_max or dns_len > 128 or
        priorities_len > file_priorities_max)
        return error.InvalidEngineRequest;
    if (bytes.len != fixed_bytes + dns_len + resume_len + priorities_len + inner_len)
        return error.InvalidEngineRequest;
    if ((mask & 8 != 0) != (resume_len != 0)) return error.InvalidEngineRequest;
    if ((mask & 16 != 0) != (priorities_len != 0)) return error.InvalidEngineRequest;
    const block = bytes[header_bytes..fixed_bytes];
    const dns = bytes[fixed_bytes..][0..dns_len];
    const priorities_start = fixed_bytes + dns_len + resume_len;
    var result: Extension = .{
        .session = read_u32(bytes, 36),
        .resume_data = bytes[fixed_bytes + dns_len ..][0..resume_len],
        .file_priorities = bytes[priorities_start..][0..priorities_len],
        .inner = bytes[priorities_start + priorities_len ..],
    };
    for (result.file_priorities) |priority|
        if (priority > 7) return error.InvalidFilePriority;
    if (mask & 1 != 0) result.tracker = try decode_tracker(block, dns);
    if (mask & 1 == 0 and dns_len != 0) return error.InvalidEngineRequest;
    if (read_u32(block, 60) != 0) return error.InvalidEngineRequest;
    const start_flags = read_u32(block, 56);
    if (mask & 32 == 0 and start_flags != 0) return error.InvalidEngineRequest;
    if (start_flags & ~start_flag_sequential_download != 0) return error.InvalidEngineRequest;
    result.sequential_download = start_flags & start_flag_sequential_download != 0;
    if (mask & 2 == 0 and read_u32(block, 48) != 0) return error.InvalidEngineRequest;
    if (mask & 2 != 0) result.swarm = try decode_swarm(block);
    if (mask & 4 != 0) try decode_seed(block, &result);
    return result;
}

fn decode_tracker(block: []const u8, dns: []const u8) !engine_module.TrackerOptions {
    const flags = read_u32(block, 0);
    if (flags & ~@as(u32, 7) != 0) return error.InvalidTrackerOptions;
    var result: engine_module.TrackerOptions = .{
        .scrape_interval_ms = read_u32(block, 4),
        .fanout = .{
            .announce_to_all_tiers = flags & 1 != 0,
            .announce_to_all_trackers = flags & 2 != 0,
        },
        .dns_policy = flags & 4 != 0,
    };
    if (dns.len != 0) result.dns_policy_server = std.Io.net.IpAddress.parseLiteral(dns) catch
        return error.InvalidTrackerOptions;
    return result;
}

fn decode_choker(block: []const u8) !choker.Config {
    if (block[24] > 1 or block[25] > 2 or read_u16(block, 30) != 0)
        return error.InvalidChokerConfig;
    const slots = read_u16(block, 26);
    const config: choker.Config = .{
        .algorithm = @fromBackingInt(@intCast(block[24])),
        .seed_algorithm = @fromBackingInt(@intCast(block[25])),
        .unchoke_slots_limit = if (slots == std.math.maxInt(u16)) null else slots,
        .optimistic_slots = read_u16(block, 28),
        .unchoke_interval_ms = read_u32(block, 32),
        .optimistic_interval_ms = read_u32(block, 36),
        .seeding_piece_quota = read_u32(block, 40),
    };
    try config.validate();
    return config;
}

fn decode_swarm(block: []const u8) !engine_module.SwarmTuning {
    const flags = read_u32(block, 8);
    if (flags & ~@as(u32, 31) != 0) return error.InvalidSwarmOptions;
    const peers_max = read_u32(block, 48);
    if (flags & 8 == 0 and peers_max != 0) return error.InvalidSwarmOptions;
    var result: engine_module.SwarmTuning = .{
        .send_redundant_have = flags & 1 != 0,
        .share_mode = if (flags & 2 != 0) .{ .ratio_target = read_u32(block, 20) } else null,
        .request_queue_time_ms = read_u32(block, 12),
        .max_out_request_queue = read_u32(block, 16),
        .choking = if (flags & 4 != 0) try decode_choker(block) else .{},
        .holepunch = flags & 16 == 0,
    };
    if (flags & 8 != 0)
        result.peers_max = std.math.cast(u8, peers_max) orelse return error.InvalidPeerLimit;
    if (flags & 2 == 0 and read_u32(block, 20) != 0) return error.InvalidSwarmOptions;
    try result.validate();
    return result;
}

fn decode_seed(block: []const u8, result: *Extension) !void {
    const flags = read_u32(block, 44);
    if (flags & ~@as(u32, 3) != 0) return error.InvalidSeedOptions;
    result.seed_mode = flags & 1 != 0;
    if (flags & 2 != 0) result.seed_choking = try decode_choker(block);
}

fn read_u16(bytes: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, bytes[offset..][0..2], .little);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn test_header(bytes: []u8, operation: u32, handle: u32) []u8 {
    @memset(bytes[0..header_bytes], 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, operation);
    write_u32(bytes, 8, handle);
    write_u32(bytes, 36, 7);
    return bytes[0..header_bytes];
}

test "native ABI session controls: rule records decode exact families flags and bounds" {
    var storage: [header_bytes + 2 * ip_rule_bytes]u8 = @splat(0);
    _ = test_header(&storage, 61, 0);
    write_u32(&storage, 16, 2);
    const first = storage[header_bytes..][0..ip_rule_bytes];
    write_u32(first, 0, 4);
    write_u32(first, 4, 1);
    @memcpy(first[8..12], &[_]u8{ 10, 0, 0, 0 });
    @memcpy(first[24..28], &[_]u8{ 10, 255, 255, 255 });
    const second = storage[header_bytes + ip_rule_bytes ..][0..ip_rule_bytes];
    write_u32(second, 0, 6);
    @memset(second[24..40], 0xff);
    const request = try decode(&storage);
    var output: [2]rules.Rule = undefined;
    const decoded = try ip_rules(request.command.set_ip_rules, &output);
    try std.testing.expectEqual(@as(u32, 1), decoded[0].flags);
    try std.testing.expectEqualSlices(u8, &.{ 10, 255, 255, 255 }, &decoded[0].last.ip4.bytes);
    try std.testing.expect(decoded[1].first == .ip6);
    for (0..storage.len) |length|
        try std.testing.expect(std.meta.isError(decode(storage[0..length])));
    write_u32(first, 0, 5);
    const payload = request.command.set_ip_rules;
    try std.testing.expectError(error.AddressFamilyUnsupported, ip_rules(payload, &output));
    write_u32(first, 0, 4);
    first[12] = 1;
    try std.testing.expectError(error.InvalidEngineRequest, ip_rules(payload, &output));
    write_u32(&storage, 20, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&storage));
}

test "native ABI session controls: handle classes checks and directories reject hidden fields" {
    var storage: [header_bytes + 8]u8 = undefined;
    const check = test_header(&storage, 65, 3);
    write_u32(check, 12, 9);
    try std.testing.expectEqual(@as(u8, 9), (try decode(check)).command.force_recheck);
    write_u32(check, 12, 256);
    try std.testing.expectError(error.InvalidEngineRequest, decode(check));
    try std.testing.expectError(error.InvalidEngineRequest, decode(test_header(&storage, 65, 0)));
    try std.testing.expectError(error.InvalidEngineRequest, decode(test_header(&storage, 62, 1)));
    const class = test_header(&storage, 63, 0);
    write_u32(class, 12, 3);
    std.mem.writeInt(i32, class[16..20], 1000, .little);
    std.mem.writeInt(i32, class[20..24], -1, .little);
    write_u32(class, 24, 1);
    write_u32(class, 28, 100);
    write_u32(class, 32, 0x0201);
    const info = (try decode(class)).command.set_peer_class;
    try std.testing.expectEqual(peer_classes.Class.local, info.class);
    try std.testing.expectEqual(@as(u8, 2), info.info.download_priority);
    write_u32(class, 12, 4);
    try std.testing.expectError(error.InvalidPeerClass, decode(class));
    const directory = test_header(&storage, 71, 0);
    write_u32(directory, 12, 4);
    @memcpy(storage[header_bytes..][0..4], "/tmp");
    const parsed = try decode(storage[0 .. header_bytes + 4]);
    try std.testing.expectEqualStrings("/tmp", parsed.command.set_resume_directory);
    const limit = test_header(&storage, 69, 0);
    try std.testing.expectError(error.InvalidCheckQueueLimit, decode(limit));
}

test "native ABI session controls: extension envelope carries tracker swarm seed and resume data" {
    var storage: [header_bytes + extension_block_bytes + 9 + 3 + header_bytes]u8 = @splat(0);
    _ = test_header(&storage, operation_extended, 0);
    write_u32(&storage, 8, 15);
    write_u32(&storage, 12, header_bytes);
    write_u32(&storage, 16, 3);
    write_u32(&storage, 20, 9);
    const block = storage[header_bytes..][0..extension_block_bytes];
    write_u32(block, 0, 5);
    write_u32(block, 4, 60000);
    write_u32(block, 8, 7);
    write_u32(block, 12, 3000);
    write_u32(block, 16, 32);
    write_u32(block, 20, 4);
    block[24] = 1;
    block[25] = 2;
    std.mem.writeInt(u16, block[26..28], std.math.maxInt(u16), .little);
    write_u32(block, 32, 15000);
    write_u32(block, 36, 30000);
    write_u32(block, 40, 20);
    write_u32(block, 44, 3);
    const tail = storage[header_bytes + extension_block_bytes ..];
    @memcpy(tail[0..9], "1.1.1.1:5");
    @memcpy(tail[9..12], "abc");
    _ = test_header(tail[12..], 1, 0);
    const extension = try decode_extension(&storage);
    try std.testing.expect(extension.tracker.?.fanout.announce_to_all_tiers);
    try std.testing.expect(extension.tracker.?.dns_policy);
    try std.testing.expectEqual(@as(u16, 5), extension.tracker.?.dns_policy_server.?.getPort());
    try std.testing.expectEqual(@as(u32, 4), extension.swarm.?.share_mode.?.ratio_target);
    try std.testing.expect(extension.swarm.?.choking.unchoke_slots_limit == null);
    try std.testing.expect(extension.seed_mode);
    const seed_algorithm = extension.seed_choking.?.seed_algorithm;
    try std.testing.expectEqual(choker.SeedAlgorithm.anti_leech, seed_algorithm);
    try std.testing.expectEqualStrings("abc", extension.resume_data);
    try std.testing.expectEqual(@as(usize, header_bytes), extension.inner.len);
    for (0..storage.len) |length|
        try std.testing.expect(std.meta.isError(decode_extension(storage[0..length])));
    try std.testing.expectEqual(@as(u8, 8), extension.swarm.?.peers_max);
    try std.testing.expect(extension.swarm.?.holepunch);
    write_u32(block, 16, 2049);
    try std.testing.expectError(error.InvalidSwarmOptions, decode_extension(&storage));
    write_u32(block, 16, 32);
    write_u32(block, 48, 32);
    try std.testing.expectError(error.InvalidSwarmOptions, decode_extension(&storage));
    write_u32(block, 8, 7 | 8 | 16);
    const tuned = try decode_extension(&storage);
    try std.testing.expectEqual(@as(u8, 32), tuned.swarm.?.peers_max);
    try std.testing.expect(!tuned.swarm.?.holepunch);
    write_u32(block, 48, 200);
    try std.testing.expectEqual(@as(u8, 200), (try decode_extension(&storage)).swarm.?.peers_max);
    write_u32(block, 48, 256);
    try std.testing.expectError(error.InvalidPeerLimit, decode_extension(&storage));
    write_u32(block, 48, 0);
    try std.testing.expectError(error.InvalidPeerLimit, decode_extension(&storage));
    write_u32(block, 8, 7);
    write_u32(block, 52, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_extension(&storage));
    write_u32(block, 52, 0);
    write_u32(&storage, 8, 31);
    try std.testing.expectError(error.InvalidEngineRequest, decode_extension(&storage));
    write_u32(&storage, 8, 15);
    write_u32(block, 56, start_flag_sequential_download);
    try std.testing.expectError(error.InvalidEngineRequest, decode_extension(&storage));
    write_u32(&storage, 8, 15 | 32);
    try std.testing.expect((try decode_extension(&storage)).sequential_download);
    write_u32(block, 56, 2);
    try std.testing.expectError(error.InvalidEngineRequest, decode_extension(&storage));
}

test "native ABI session controls: extension carries add-time file priorities beyond 64" {
    const count = 100;
    var storage: [header_bytes + extension_block_bytes + count + header_bytes]u8 = @splat(0);
    _ = test_header(&storage, operation_extended, 0);
    write_u32(&storage, 8, 16);
    write_u32(&storage, 12, header_bytes);
    const block = storage[header_bytes..][0..extension_block_bytes];
    write_u32(block, 52, count);
    const tail = storage[header_bytes + extension_block_bytes ..];
    @memset(tail[0..count], 0);
    tail[70] = 7;
    _ = test_header(tail[count..], 1, 0);
    const extension = try decode_extension(&storage);
    try std.testing.expectEqual(@as(usize, count), extension.file_priorities.len);
    try std.testing.expectEqual(@as(u8, 7), extension.file_priorities[70]);
    try std.testing.expectEqual(@as(usize, header_bytes), extension.inner.len);
    tail[71] = 8;
    try std.testing.expectError(error.InvalidFilePriority, decode_extension(&storage));
    tail[71] = 0;
    write_u32(&storage, 8, 0);
    try std.testing.expectError(error.InvalidEngineRequest, decode_extension(&storage));
    write_u32(&storage, 8, 16);
    write_u32(block, 52, file_priorities_max + 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode_extension(&storage));
}
