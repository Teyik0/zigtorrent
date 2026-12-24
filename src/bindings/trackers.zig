const std = @import("std");
const Io = std.Io;
const errors = @import("errors.zig");
const engine_module = @import("../session/engine.zig");
const tracker_status = engine_module.tracker_status;
const tracker_tiers = @import("../tracker/tiers.zig");

pub const header_bytes = 40;
pub const operation_trackers = 95;
pub const operation_scrape_tracker = 96;
pub const operation_add_tracker = 97;
pub const operation_replace_trackers = 98;
pub const operation_similar_torrents = 99;
pub const operation_first = operation_trackers;
pub const operation_last = operation_similar_torrents;
pub const similar_header_bytes = 16;
pub const similar_record_bytes = 8;
pub const output_header_bytes = 24;
pub const record_bytes = 96;
pub const info_hash_v2_flag: u8 = 0x40;
pub const entry_header_bytes = 8;
pub const url_bytes_max = tracker_status.url_bytes_max;
pub const message_bytes_max = tracker_status.message_bytes_max;
pub const request_bytes_max = header_bytes +
    tracker_tiers.trackers_max * entry_header_bytes + tracker_tiers.urls_bytes_max;
pub const output_bytes_max = output_header_bytes +
    engine_module.tracker_list_max * (record_bytes + url_bytes_max + message_bytes_max);

pub const Replacement = struct { count: u32, entries: []const u8 };

pub const Command = union(enum) {
    trackers,
    scrape_tracker: ?u8,
    add_tracker: engine_module.TrackerEdit,
    replace_trackers: Replacement,
    similar_torrents,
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
    if (handle == 0) return error.InvalidTransferHandle;
    for ([_]usize{ 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    return .{
        .operation = operation,
        .handle = handle,
        .session = read_u32(bytes, 36),
        .command = try decode_command(operation, bytes),
    };
}

fn decode_command(operation: u32, bytes: []const u8) !Command {
    const first = read_u32(bytes, 12);
    const second = read_u32(bytes, 16);
    switch (operation) {
        operation_trackers, operation_similar_torrents => {
            if (first != 0 or second != 0 or bytes.len != header_bytes)
                return error.InvalidEngineRequest;
            return if (operation == operation_trackers) .trackers else .similar_torrents;
        },
        operation_scrape_tracker => {
            if (first > 256 or second != 0 or bytes.len != header_bytes)
                return error.InvalidEngineRequest;
            return .{ .scrape_tracker = if (first == 0) null else @intCast(first - 1) };
        },
        operation_add_tracker => {
            if (first > std.math.maxInt(u8)) return error.InvalidEngineRequest;
            if (second == 0 or second > url_bytes_max or bytes.len != header_bytes + second)
                return error.InvalidEngineRequest;
            const url = try text(bytes[header_bytes..]);
            return .{ .add_tracker = .{ .url = url, .tier = @intCast(first) } };
        },
        operation_replace_trackers => {
            if (first > tracker_tiers.trackers_max or bytes.len != header_bytes + second)
                return error.InvalidEngineRequest;
            return .{ .replace_trackers = .{ .count = first, .entries = bytes[header_bytes..] } };
        },
        else => return error.InvalidEngineOperation,
    }
}

pub fn prepare(
    replacement: Replacement,
    output: *[tracker_tiers.trackers_max]engine_module.TrackerEdit,
) ![]const engine_module.TrackerEdit {
    if (replacement.count > output.len) return error.TooManyTrackers;
    var offset: usize = 0;
    for (output[0..replacement.count]) |*entry| {
        const entries = replacement.entries;
        if (entries.len - offset < entry_header_bytes) return error.InvalidEngineRequest;
        const length: usize = read_u32(entries, offset);
        const tier = read_u32(entries, offset + 4);
        offset += entry_header_bytes;
        if (tier > std.math.maxInt(u8) or length == 0 or length > url_bytes_max or
            length > entries.len - offset) return error.InvalidEngineRequest;
        entry.* = .{ .url = try text(entries[offset..][0..length]), .tier = @intCast(tier) };
        offset += length;
    }
    if (offset != replacement.entries.len) return error.InvalidEngineRequest;
    return output[0..replacement.count];
}

fn text(value: []const u8) ![]const u8 {
    if (value.len == 0 or !std.unicode.utf8ValidateSlice(value) or
        std.mem.indexOfScalar(u8, value, 0) != null) return error.InvalidEngineText;
    return value;
}

pub const Listing = struct {
    session: u32,
    handle: u32,
    added: bool = false,
    now_ms: i64,
    entries: []const engine_module.TrackerEntry,
};

pub fn encode(output: []u8, listing: Listing) []const u8 {
    std.debug.assert(listing.entries.len <= engine_module.tracker_list_max);
    @memset(output[0..output_header_bytes], 0);
    @memcpy(output[0..4], "ZTK1");
    write_u32(output, 4, listing.session);
    write_u32(output, 8, listing.handle);
    write_u32(output, 12, @intCast(listing.entries.len));
    write_u32(output, 16, @intFromBool(listing.added));
    var offset: usize = output_header_bytes;
    for (listing.entries) |*entry| {
        const url = entry.url_text();
        const message = entry.status.entry.message_bytes();
        const record = output[offset..][0..record_bytes];
        encode_record(record, &entry.status, listing.now_ms);
        if (entry.info_hash_v2) record[11] |= info_hash_v2_flag;
        write_u32(record, 0, @intCast(url.len));
        write_u32(record, 4, @intCast(message.len));
        offset += record_bytes;
        @memcpy(output[offset..][0..url.len], url);
        offset += url.len;
        @memcpy(output[offset..][0..message.len], message);
        offset += message.len;
    }
    write_u32(output, 20, @intCast(offset));
    return output[0..offset];
}

pub fn encode_similar(
    output: []u8,
    session: u32,
    handle: u32,
    entries: []const engine_module.SimilarTorrent,
) []const u8 {
    const length = similar_header_bytes + entries.len * similar_record_bytes;
    @memset(output[0..length], 0);
    @memcpy(output[0..4], "ZTH1");
    write_u32(output, 4, session);
    write_u32(output, 8, handle);
    write_u32(output, 12, @intCast(entries.len));
    for (entries, 0..) |entry, index| {
        const offset = similar_header_bytes + index * similar_record_bytes;
        write_u32(output, offset, entry.handle);
        write_u32(output, offset + 4, @backingInt(entry.reason));
    }
    return output[0..length];
}

fn encode_record(record: []u8, status: *const tracker_status.Status, now_ms: i64) void {
    @memset(record, 0);
    const entry = &status.entry;
    record[8] = status.tier;
    record[9] = status.tracker_index;
    record[10] = @backingInt(entry.message_kind);
    const flags = [_]bool{
        status.started, status.working,        status.updating,
        status.retired, status.completed_sent, entry.scrape != null,
    };
    for (flags, 0..) |flag, index| record[11] |= @as(u8, @intFromBool(flag)) << @intCast(index);
    write_u32(record, 12, entry.failures);
    write_u32(record, 16, error_code(entry.error_name()));
    write_u32(record, 20, seconds_after(status.next_announce_ms, now_ms));
    write_u32(record, 24, seconds_after(status.min_announce_ms, now_ms));
    const swarm = entry.scrape;
    const words = [_]u32{
        entry.announces,
        entry.last_peers,
        entry.seeders,
        entry.leechers,
        entry.interval_seconds,
        entry.min_interval_seconds,
        if (swarm) |value| value.complete else 0,
        if (swarm) |value| value.incomplete else 0,
        if (swarm) |value| value.downloaded else 0,
        entry.scrapes,
        entry.scrape_failures,
        status.failed_rounds,
    };
    for (words, 0..) |word, index| write_u32(record, 28 + index * 4, word);
    endpoint(record[76..96], status.address);
}

fn seconds_after(value_ms: i64, now_ms: i64) u32 {
    if (value_ms <= now_ms) return 0;
    const seconds = @divFloor(value_ms - now_ms + std.time.ms_per_s - 1, std.time.ms_per_s);
    return @intCast(@min(seconds, std.math.maxInt(u32)));
}

fn error_code(name: []const u8) u32 {
    if (name.len == 0) return 0;
    return @backingInt(errors.from_name(name)) + 1;
}

fn endpoint(bytes: []u8, address: Io.net.IpAddress) void {
    if (address.getPort() == 0) return;
    switch (address) {
        .ip4 => |ip4| {
            bytes[0] = 4;
            @memcpy(bytes[4..8], &ip4.bytes);
        },
        .ip6 => |ip6| {
            bytes[0] = 6;
            @memcpy(bytes[4..20], &ip6.bytes);
        },
    }
    std.mem.writeInt(u16, bytes[2..4], address.getPort(), .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn request(operation: u32, first: u32, second: u32, payload: []const u8, output: []u8) []u8 {
    @memset(output[0..header_bytes], 0);
    @memcpy(output[0..4], "ZTE1");
    write_u32(output, 4, operation);
    write_u32(output, 8, 3);
    write_u32(output, 12, first);
    write_u32(output, 16, second);
    write_u32(output, 36, 9);
    @memcpy(output[header_bytes..][0..payload.len], payload);
    return output[0 .. header_bytes + payload.len];
}

test "tracker ABI: requests validate handles indices text and reserved fields" {
    var buffer: [256]u8 = undefined;
    const listing = try decode(request(operation_trackers, 0, 0, "", &buffer));
    try std.testing.expectEqual(@as(u32, 9), listing.session);
    try std.testing.expect(listing.command == .trackers);
    const all = try decode(request(operation_scrape_tracker, 0, 0, "", &buffer));
    try std.testing.expect(all.command.scrape_tracker == null);
    const one = try decode(request(operation_scrape_tracker, 4, 0, "", &buffer));
    try std.testing.expectEqual(@as(u8, 3), one.command.scrape_tracker.?);
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(request(operation_scrape_tracker, 257, 0, "", &buffer)),
    );
    const url = "udp://127.0.0.1:1";
    const added = try decode(request(operation_add_tracker, 2, url.len, url, &buffer));
    try std.testing.expectEqualStrings(url, added.command.add_tracker.url);
    try std.testing.expectEqual(@as(u8, 2), added.command.add_tracker.tier);
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(request(operation_add_tracker, 256, url.len, url, &buffer)),
    );
    try std.testing.expectError(
        error.InvalidEngineText,
        decode(request(operation_add_tracker, 0, 1, "\x00", &buffer)),
    );
    const reserved = request(operation_trackers, 0, 0, "", &buffer);
    write_u32(reserved, 24, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(reserved));
    write_u32(reserved, 24, 0);
    write_u32(reserved, 8, 0);
    try std.testing.expectError(error.InvalidTransferHandle, decode(reserved));
    const similar = try decode(request(operation_similar_torrents, 0, 0, "", &buffer));
    try std.testing.expect(similar.command == .similar_torrents);
    try std.testing.expectError(
        error.InvalidEngineOperation,
        decode(request(100, 0, 0, "", &buffer)),
    );
    var similar_output: [similar_header_bytes + similar_record_bytes]u8 = undefined;
    const encoded = encode_similar(&similar_output, 1, 2, &.{.{ .handle = 7, .reason = .both }});
    try std.testing.expectEqualStrings("ZTH1", encoded[0..4]);
    try std.testing.expectEqual(@as(u32, 7), read_u32(encoded, 16));
    try std.testing.expectEqual(@as(u32, 2), read_u32(encoded, 20));
}

test "tracker ABI: replacement entries are exact and bounded" {
    var buffer: [256]u8 = undefined;
    var payload: [64]u8 = undefined;
    write_u32(&payload, 0, 5);
    write_u32(&payload, 4, 1);
    @memcpy(payload[8..13], "udp:x");
    const command = try decode(request(operation_replace_trackers, 1, 13, payload[0..13], &buffer));
    var output: [tracker_tiers.trackers_max]engine_module.TrackerEdit = undefined;
    const entries = try prepare(command.command.replace_trackers, &output);
    try std.testing.expectEqualStrings("udp:x", entries[0].url);
    try std.testing.expectEqual(@as(u8, 1), entries[0].tier);
    const short = try decode(request(operation_replace_trackers, 1, 12, payload[0..12], &buffer));
    try std.testing.expectError(error.InvalidEngineRequest, prepare(
        short.command.replace_trackers,
        &output,
    ));
    const empty = try decode(request(operation_replace_trackers, 0, 0, "", &buffer));
    try std.testing.expectEqual(@as(usize, 0), (try prepare(
        empty.command.replace_trackers,
        &output,
    )).len);
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(request(
            operation_replace_trackers,
            tracker_tiers.trackers_max + 1,
            0,
            "",
            &buffer,
        )),
    );
}

test "tracker ABI: listings carry announce entry fields text and relative times" {
    var entries: [1]engine_module.TrackerEntry = undefined;
    entries[0] = .{
        .status = .{
            .url = &.{},
            .tier = 1,
            .tracker_index = 2,
            .address = .{ .ip4 = .loopback(6969) },
            .next_announce_ms = 10_500,
            .min_announce_ms = 5_000,
            .failed_rounds = 1,
            .retired = false,
            .started = true,
            .completed_sent = false,
            .working = true,
            .updating = false,
            .entry = .{},
        },
        .url = undefined,
        .url_len = 9,
    };
    @memcpy(entries[0].url[0..9], "udp://a:1");
    entries[0].status.entry.record_success(.{
        .interval_seconds = 60,
        .leechers = 2,
        .seeders = 3,
        .peers = &.{},
        .warning_message = "busy",
    });
    entries[0].status.entry.record_scrape(.{
        .complete = 7,
        .incomplete = 8,
        .downloaded = 9,
        .observed_ms = 0,
    });
    var output: [output_header_bytes + record_bytes + 64]u8 = undefined;
    const bytes = encode(&output, .{
        .session = 4,
        .handle = 5,
        .added = true,
        .now_ms = 10_000,
        .entries = &entries,
    });
    try std.testing.expectEqualStrings("ZTK1", bytes[0..4]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(bytes, 12));
    try std.testing.expectEqual(@as(u32, 1), read_u32(bytes, 16));
    try std.testing.expectEqual(bytes.len, read_u32(bytes, 20));
    const record = bytes[output_header_bytes..][0..record_bytes];
    try std.testing.expectEqual(@as(u32, 9), read_u32(record, 0));
    try std.testing.expectEqual(@as(u32, 4), read_u32(record, 4));
    try std.testing.expectEqual(@as(u8, 2), record[9]);
    try std.testing.expectEqual(@as(u8, 1), record[10]);
    try std.testing.expectEqual(@as(u8, 0b100011), record[11]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(record, 20));
    try std.testing.expectEqual(@as(u32, 0), read_u32(record, 24));
    try std.testing.expectEqual(@as(u32, 7), read_u32(record, 52));
    try std.testing.expectEqual(@as(u8, 4), record[76]);
    const tail = bytes[output_header_bytes + record_bytes ..];
    try std.testing.expectEqualStrings("udp://a:1busy", tail);
}
