const std = @import("std");

pub const Family = enum { ipv4, ipv6 };
pub const Event = enum(u32) { none = 0, completed = 1, started = 2, stopped = 3 };
pub const scrape_hashes_max = 74;

pub const Error = error{
    BufferTooSmall,
    UnexpectedEof,
    TransactionMismatch,
    UnexpectedAction,
    InvalidPort,
    InvalidNumWant,
    InvalidIpOverride,
    InvalidPeers,
    InvalidScrapeCount,
};

pub const Peer = union(Family) {
    ipv4: struct { address: [4]u8, port: u16 },
    ipv6: struct { address: [16]u8, port: u16 },
};

pub const AnnounceOptions = struct {
    connection_id: u64,
    transaction_id: u32,
    info_hash: [20]u8,
    peer_id: [20]u8,
    downloaded_bytes: u64 = 0,
    left_bytes: u64,
    uploaded_bytes: u64 = 0,
    event: Event = .none,
    ip_override: u32 = 0,
    key: u32,
    num_want: i32 = -1,
    port: u16,
    family: Family = .ipv4,
};

pub const ExternalIp = union(Family) {
    ipv4: [4]u8,
    ipv6: [16]u8,
};

pub const ConnectResponse = union(enum) { success: u64, failure: []const u8 };
pub const Announce = struct {
    interval_seconds: u32,
    min_interval_seconds: u32 = 0,
    leechers: u32,
    seeders: u32,
    peers: []const Peer,
    external_ip: ?ExternalIp = null,
    warning_message: []const u8 = &.{},
    tracker_id: []const u8 = &.{},

    pub fn regular_interval_seconds(self: Announce) u32 {
        return @max(self.interval_seconds, self.min_interval_seconds);
    }
};
pub const AnnounceResponse = union(enum) { success: Announce, failure: []const u8 };
pub const Scrape = struct { seeders: u32, completed: u32, leechers: u32 };
pub const ScrapeResponse = union(enum) { success: []const Scrape, failure: []const u8 };

pub fn connect_request(transaction_id: u32, output: []u8) Error![]const u8 {
    if (output.len < 16) return error.BufferTooSmall;
    put(u64, output[0..8], 0x41727101980);
    put(u32, output[8..12], 0);
    put(u32, output[12..16], transaction_id);
    return output[0..16];
}

pub fn connect_response(source: []const u8, transaction_id: u32) Error!ConnectResponse {
    if (try check_header(source, .{ .action = 0, .transaction_id = transaction_id })) |failure| {
        return .{ .failure = failure };
    }
    if (source.len < 16) return error.UnexpectedEof;
    return .{ .success = get(u64, source[8..16]) };
}

pub fn announce_request(options: AnnounceOptions, output: []u8) Error![]const u8 {
    if (options.port == 0) return error.InvalidPort;
    if (options.num_want < -1) return error.InvalidNumWant;
    if (options.family == .ipv6 and options.ip_override != 0) return error.InvalidIpOverride;
    if (output.len < 98) return error.BufferTooSmall;
    put(u64, output[0..8], options.connection_id);
    put(u32, output[8..12], 1);
    put(u32, output[12..16], options.transaction_id);
    @memcpy(output[16..36], &options.info_hash);
    @memcpy(output[36..56], &options.peer_id);
    put(u64, output[56..64], options.downloaded_bytes);
    put(u64, output[64..72], options.left_bytes);
    put(u64, output[72..80], options.uploaded_bytes);
    put(u32, output[80..84], @backingInt(options.event));
    put(u32, output[84..88], options.ip_override);
    put(u32, output[88..92], options.key);
    put(i32, output[92..96], options.num_want);
    put(u16, output[96..98], options.port);
    return output[0..98];
}

pub const ExpectedAnnounce = struct { transaction_id: u32, family: Family };

pub fn announce_response(
    source: []const u8,
    expected: ExpectedAnnounce,
    output: []Peer,
) Error!AnnounceResponse {
    const header = Header{ .action = 1, .transaction_id = expected.transaction_id };
    if (try check_header(source, header)) |failure| {
        return .{ .failure = failure };
    }
    if (source.len < 20) return error.UnexpectedEof;
    const stride: usize = if (expected.family == .ipv4) 6 else 18;
    const peers = source[20..];
    if (peers.len % stride != 0) return error.InvalidPeers;
    const count = peers.len / stride;
    var admitted: usize = 0;
    for (0..count) |index| {
        if (admitted == output.len) break;
        const peer = peers[index * stride ..][0..stride];
        const port = get(u16, peer[stride - 2 ..]);
        if (port == 0) continue;
        output[admitted] = switch (expected.family) {
            .ipv4 => .{ .ipv4 = .{ .address = peer[0..4].*, .port = port } },
            .ipv6 => .{ .ipv6 = .{ .address = peer[0..16].*, .port = port } },
        };
        admitted += 1;
    }
    return .{ .success = .{
        .interval_seconds = get(u32, source[8..12]),
        .leechers = get(u32, source[12..16]),
        .seeders = get(u32, source[16..20]),
        .peers = output[0..admitted],
    } };
}

pub const ScrapeOptions = struct { connection_id: u64, transaction_id: u32 };

pub fn scrape_request(
    options: ScrapeOptions,
    hashes: []const [20]u8,
    output: []u8,
) Error![]const u8 {
    if (hashes.len == 0 or hashes.len > scrape_hashes_max) return error.InvalidScrapeCount;
    const length = 16 + hashes.len * 20;
    if (output.len < length) return error.BufferTooSmall;
    put(u64, output[0..8], options.connection_id);
    put(u32, output[8..12], 2);
    put(u32, output[12..16], options.transaction_id);
    for (hashes, 0..) |hash, index| @memcpy(output[16 + index * 20 ..][0..20], &hash);
    return output[0..length];
}

pub const ExpectedScrape = struct { transaction_id: u32, hash_count: u32 };

pub fn scrape_response(
    source: []const u8,
    expected: ExpectedScrape,
    output: []Scrape,
) Error!ScrapeResponse {
    if (expected.hash_count == 0 or expected.hash_count > scrape_hashes_max) {
        return error.InvalidScrapeCount;
    }
    const header = Header{ .action = 2, .transaction_id = expected.transaction_id };
    if (try check_header(source, header)) |failure| {
        return .{ .failure = failure };
    }
    if (source.len < 8 + @as(usize, expected.hash_count) * 12) return error.UnexpectedEof;
    if (output.len < expected.hash_count) return error.BufferTooSmall;
    for (output[0..expected.hash_count], 0..) |*result, index| {
        const bytes = source[8 + index * 12 ..][0..12];
        result.* = .{
            .seeders = get(u32, bytes[0..4]),
            .completed = get(u32, bytes[4..8]),
            .leechers = get(u32, bytes[8..12]),
        };
    }
    return .{ .success = output[0..expected.hash_count] };
}

const Header = struct { action: u32, transaction_id: u32 };

fn check_header(source: []const u8, expected: Header) Error!?[]const u8 {
    if (source.len < 8) return error.UnexpectedEof;
    if (get(u32, source[4..8]) != expected.transaction_id) return error.TransactionMismatch;
    const action = get(u32, source[0..4]);
    if (action == 3) return source[8..];
    if (action != expected.action) return error.UnexpectedAction;
    return null;
}

fn get(comptime T: type, bytes: []const u8) T {
    return std.mem.readInt(T, bytes[0..@sizeOf(T)], .big);
}

fn put(comptime T: type, bytes: []u8, value: T) void {
    std.mem.writeInt(T, bytes[0..@sizeOf(T)], value, .big);
}

const test_options = AnnounceOptions{
    .connection_id = 0x0102030405060708,
    .transaction_id = 0x11223344,
    .info_hash = @splat(0x42),
    .peer_id = "-ZT0001-abcdefghijkl".*,
    .left_bytes = 123,
    .key = 0x55667788,
    .port = 6881,
};

test "tracker UDP: connect independent vector, extensions and all truncations" {
    var output: [16]u8 = undefined;
    try std.testing.expectEqualSlices(
        u8,
        "\x00\x00\x04\x17\x27\x10\x19\x80\x00\x00\x00\x00\x11\x22\x33\x44",
        try connect_request(test_options.transaction_id, &output),
    );
    const source = "\x00\x00\x00\x00\x11\x22\x33\x44\x01\x02\x03\x04\x05\x06\x07\x08";
    try std.testing.expectEqual(
        test_options.connection_id,
        (try connect_response(source ++ "future", test_options.transaction_id)).success,
    );
    for (0..16) |length| {
        try std.testing.expectError(
            error.UnexpectedEof,
            connect_response(source[0..length], test_options.transaction_id),
        );
        try std.testing.expectError(
            error.BufferTooSmall,
            connect_request(test_options.transaction_id, output[0..length]),
        );
    }
}

test "tracker UDP: announce binary fields and counters at exact offsets" {
    var output: [98]u8 = undefined;
    var options = test_options;
    options.downloaded_bytes = std.math.maxInt(u64);
    options.uploaded_bytes = 0x123456789abcdef0;
    options.event = .started;
    const bytes = try announce_request(options, &output);
    try std.testing.expectEqual(@as(usize, 98), bytes.len);
    try std.testing.expectEqual(@as(u32, 1), get(u32, bytes[8..12]));
    try std.testing.expectEqual(options.transaction_id, get(u32, bytes[12..16]));
    try std.testing.expectEqualSlices(u8, &options.info_hash, bytes[16..36]);
    try std.testing.expectEqualSlices(u8, &options.peer_id, bytes[36..56]);
    try std.testing.expectEqual(options.downloaded_bytes, get(u64, bytes[56..64]));
    try std.testing.expectEqual(options.left_bytes, get(u64, bytes[64..72]));
    try std.testing.expectEqual(options.uploaded_bytes, get(u64, bytes[72..80]));
    try std.testing.expectEqual(@as(u32, 2), get(u32, bytes[80..84]));
    try std.testing.expectEqual(options.key, get(u32, bytes[88..92]));
    try std.testing.expectEqual(@as(i32, -1), get(i32, bytes[92..96]));
    try std.testing.expectEqual(@as(u16, 6881), get(u16, bytes[96..98]));
    for (0..98) |length| {
        try std.testing.expectError(
            error.BufferTooSmall,
            announce_request(options, output[0..length]),
        );
    }
}

test "tracker UDP: IPv4 and IPv6 responses and caller buffer exhaustion" {
    const header = "\x00\x00\x00\x01\x11\x22\x33\x44" ++
        "\x00\x00\x07\x08\x00\x00\x00\x02\x00\x00\x00\x03";
    const ipv4 = header ++ "\x7f\x00\x00\x01\x1a\xe1";
    const ipv6 = header ++ "\x20\x01\x0d\xb8" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++ "\x01\x1a\xe1";
    var peers: [1]Peer = undefined;
    for ([_][]const u8{ ipv4, ipv6 }, [_]Family{ .ipv4, .ipv6 }) |source, family| {
        const expected = ExpectedAnnounce{
            .transaction_id = test_options.transaction_id,
            .family = family,
        };
        const result = (try announce_response(source, expected, &peers)).success;
        try std.testing.expectEqual(@as(u32, 1800), result.interval_seconds);
        try std.testing.expectEqual(@as(u32, 2), result.leechers);
        try std.testing.expectEqual(@as(u32, 3), result.seeders);
        try std.testing.expectEqual(@as(usize, 1), result.peers.len);
        switch (result.peers[0]) {
            .ipv4 => |peer| {
                try std.testing.expectEqualDeep([4]u8{ 127, 0, 0, 1 }, peer.address);
                try std.testing.expectEqual(@as(u16, 6881), peer.port);
            },
            .ipv6 => |peer| {
                try std.testing.expectEqualSlices(u8, ipv6[20..36], &peer.address);
                try std.testing.expectEqual(@as(u16, 6881), peer.port);
            },
        }
        const truncated = (try announce_response(source, expected, peers[0..0])).success;
        try std.testing.expectEqual(@as(usize, 0), truncated.peers.len);
        try std.testing.expectEqual(@as(u32, 1800), truncated.interval_seconds);
    }
}

test "tracker UDP: error messages borrow source and transactions are checked first" {
    const source = "\x00\x00\x00\x03\x11\x22\x33\x44denied";
    const result = try connect_response(source, test_options.transaction_id);
    try std.testing.expectEqualStrings("denied", result.failure);
    try std.testing.expectEqual(@intFromPtr(source.ptr) + 8, @intFromPtr(result.failure.ptr));
    try std.testing.expectError(error.TransactionMismatch, connect_response(source, 0));
    try std.testing.expectError(
        error.UnexpectedAction,
        connect_response("\x00\x00\x00\x01\x11\x22\x33\x44", test_options.transaction_id),
    );
}

test "tracker UDP: scrape is bounded and preserves request order" {
    var hashes: [2][20]u8 = .{ @splat(0x42), @splat(0x43) };
    var output: [56]u8 = undefined;
    const bytes = try scrape_request(.{
        .connection_id = test_options.connection_id,
        .transaction_id = test_options.transaction_id,
    }, &hashes, &output);
    try std.testing.expectEqualSlices(u8, &hashes[0], bytes[16..36]);
    try std.testing.expectEqualSlices(u8, &hashes[1], bytes[36..56]);
    const source = "\x00\x00\x00\x02\x11\x22\x33\x44" ++
        "\x00\x00\x00\x01\x00\x00\x00\x02\x00\x00\x00\x03" ++
        "\x00\x00\x00\x04\x00\x00\x00\x05\x00\x00\x00\x06";
    var stats: [2]Scrape = undefined;
    const expected = ExpectedScrape{
        .transaction_id = test_options.transaction_id,
        .hash_count = 2,
    };
    const response = try scrape_response(source ++ "future", expected, &stats);
    try std.testing.expectEqualDeep(
        Scrape{ .seeders = 1, .completed = 2, .leechers = 3 },
        response.success[0],
    );
    try std.testing.expectEqualDeep(
        Scrape{ .seeders = 4, .completed = 5, .leechers = 6 },
        response.success[1],
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        scrape_response(source, expected, stats[0..1]),
    );
    for (0..source.len) |length| {
        try std.testing.expectError(
            error.UnexpectedEof,
            scrape_response(source[0..length], expected, &stats),
        );
    }
}

test "tracker UDP: hostile fields and peer output remain bounded" {
    var output: [1496]u8 = @splat(0xa5);
    var options = test_options;
    options.port = 0;
    try std.testing.expectError(error.InvalidPort, announce_request(options, &output));
    try std.testing.expectEqual(@as(u8, 0xa5), output[0]);
    options = test_options;
    options.num_want = -2;
    try std.testing.expectError(error.InvalidNumWant, announce_request(options, &output));
    options = test_options;
    options.family = .ipv6;
    options.ip_override = 1;
    try std.testing.expectError(error.InvalidIpOverride, announce_request(options, &output));
    const scrape_options = ScrapeOptions{ .connection_id = 1, .transaction_id = 1 };
    var hashes: [75][20]u8 = undefined;
    try std.testing.expectError(
        error.InvalidScrapeCount,
        scrape_request(scrape_options, hashes[0..0], &output),
    );
    try std.testing.expectError(
        error.InvalidScrapeCount,
        scrape_request(scrape_options, &hashes, &output),
    );
    @memset(&hashes, @splat(0));
    try std.testing.expectEqual(
        @as(usize, 1496),
        (try scrape_request(scrape_options, hashes[0..74], &output)).len,
    );
    const source = "\x00\x00\x00\x01\x11\x22\x33\x44" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
        "\x7f\x00\x00\x01\x1a\xe1\x7f\x00\x00\x02\x00\x00";
    var peers: [2]Peer = .{
        .{ .ipv4 = .{ .address = @splat(0xa5), .port = 123 } },
        .{ .ipv4 = .{ .address = @splat(0xa5), .port = 123 } },
    };
    const expected = ExpectedAnnounce{
        .transaction_id = test_options.transaction_id,
        .family = .ipv4,
    };
    const decoded = try announce_response(source, expected, &peers);
    try std.testing.expectEqual(@as(usize, 1), decoded.success.peers.len);
    try std.testing.expectEqual(@as(u16, 6881), decoded.success.peers[0].ipv4.port);
    try std.testing.expectEqual(@as(u16, 123), peers[1].ipv4.port);
    try std.testing.expectError(
        error.InvalidPeers,
        announce_response(source[0..21], expected, &peers),
    );
    for (0..20) |length| {
        try std.testing.expectError(
            error.UnexpectedEof,
            announce_response(source[0..length], expected, &peers),
        );
    }
}

test "tracker UDP: fuzz bounded responses" {
    try std.testing.fuzz({}, fuzz_responses, .{});
}

fn fuzz_responses(_: void, smith: *std.testing.Smith) !void {
    var buffer: [128]u8 = undefined;
    const source = buffer[0..smith.index(buffer.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    const action: u32 = @intCast(smith.index(4));
    if (smith.value(bool)) {
        @memset(&buffer, 0);
        put(u32, buffer[0..4], action);
        put(u32, buffer[4..8], test_options.transaction_id);
        for (8..buffer.len) |index| buffer[index] = smith.value(u8);
    }
    switch (action) {
        0 => {
            const response = connect_response(source, test_options.transaction_id) catch return;
            if (response == .failure) try check_failure(source, response.failure);
        },
        1 => {
            var peers: [16]Peer = undefined;
            const family: Family = if (smith.value(bool)) .ipv4 else .ipv6;
            const response = announce_response(source, .{
                .transaction_id = test_options.transaction_id,
                .family = family,
            }, &peers) catch return;
            if (response == .failure) {
                try check_failure(source, response.failure);
            } else {
                try std.testing.expect(response.success.peers.len <= peers.len);
                for (response.success.peers) |peer| {
                    switch (peer) {
                        .ipv4 => |value| try std.testing.expect(value.port != 0),
                        .ipv6 => |value| try std.testing.expect(value.port != 0),
                    }
                }
            }
        },
        2 => {
            var stats: [4]Scrape = undefined;
            const count: u32 = @intCast(1 + smith.index(5));
            const response = scrape_response(source, .{
                .transaction_id = test_options.transaction_id,
                .hash_count = count,
            }, &stats) catch return;
            if (response == .failure) {
                try check_failure(source, response.failure);
            } else try std.testing.expectEqual(count, response.success.len);
        },
        3 => {
            const response = connect_response(source, test_options.transaction_id) catch return;
            if (response == .failure) try check_failure(source, response.failure);
        },
        else => return error.TestUnexpectedResult,
    }
}

fn check_failure(source: []const u8, failure: []const u8) !void {
    try std.testing.expectEqualSlices(u8, source[8..], failure);
    try std.testing.expectEqual(@intFromPtr(source.ptr) + 8, @intFromPtr(failure.ptr));
}
