const std = @import("std");
const bencode = @import("../bencode.zig");
const http_url = @import("http_url.zig");
const udp = @import("udp.zig");

pub const PeerIpv4 = struct {
    address: [4]u8,
    port: u16,
};

pub const ResponseBuffers = struct {
    nodes: []bencode.Node,
    peers: []PeerIpv4,
};

pub const AnnounceResponse = union(enum) {
    success: struct {
        interval_seconds: u64,
        min_interval_seconds: u64 = 0,
        peers: []const PeerIpv4,
        external_ip: ?udp.ExternalIp = null,
    },
    failure: []const u8,
};

pub const ResponseError = bencode.ParseError || error{
    MissingField,
    InvalidFieldType,
    InvalidInterval,
    InvalidPeers,
    InvalidExternalIp,
};

pub fn parse_announce_response(
    source: []const u8,
    buffers: ResponseBuffers,
) ResponseError!AnnounceResponse {
    const tree = try bencode.parse_with_buffer(source, buffers.nodes, .{});
    const root = tree.root() orelse return error.InvalidFieldType;
    if (root.data != .dict) return error.InvalidFieldType;

    if (tree.get(tree.root_index, "failure reason")) |index| {
        const node = tree.get_node(index) orelse return error.InvalidFieldType;
        if (node.data != .string) return error.InvalidFieldType;
        const message = tree.bytes(node.data.string) orelse
            return error.InvalidFieldType;
        return .{ .failure = message };
    }

    const interval = try response_field(tree, tree.root_index, "interval");
    if (interval.data != .integer) return error.InvalidFieldType;
    if (interval.data.integer <= 0) return error.InvalidInterval;
    const minimum = try response_minimum_interval(tree);

    const peers_node = try response_field(tree, tree.root_index, "peers");
    const peers = switch (peers_node.data) {
        .string => |span| try decode_compact_ipv4(
            tree.bytes(span) orelse return error.InvalidPeers,
            buffers.peers,
        ),
        .list => try decode_dictionary_peers(tree, peers_node, buffers.peers),
        else => return error.InvalidFieldType,
    };

    return .{ .success = .{
        .interval_seconds = @intCast(interval.data.integer),
        .min_interval_seconds = minimum,
        .peers = peers,
        .external_ip = try response_external_ip(tree),
    } };
}

fn response_external_ip(tree: bencode.Tree) ResponseError!?udp.ExternalIp {
    const index = tree.get(tree.root_index, "external ip") orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidFieldType;
    if (node.data != .string) return error.InvalidFieldType;
    const bytes = tree.bytes(node.data.string) orelse return error.InvalidExternalIp;
    return switch (bytes.len) {
        4 => .{ .ipv4 = bytes[0..4].* },
        16 => .{ .ipv6 = bytes[0..16].* },
        else => error.InvalidExternalIp,
    };
}

fn response_minimum_interval(tree: bencode.Tree) ResponseError!u64 {
    const index = tree.get(tree.root_index, "min interval") orelse return 0;
    const node = tree.get_node(index) orelse return error.InvalidFieldType;
    if (node.data != .integer) return error.InvalidFieldType;
    if (node.data.integer < 0) return error.InvalidInterval;
    return @intCast(node.data.integer);
}

test "HTTP tracker: minimum interval stays separate and rejects invalid types and negative hints" {
    var nodes: [16]bencode.Node = undefined;
    var peers: [1]PeerIpv4 = undefined;
    const buffers: ResponseBuffers = .{ .nodes = &nodes, .peers = &peers };
    const result = try parse_announce_response(
        "d8:intervali60e12:min intervali120e5:peers0:e",
        buffers,
    );
    try std.testing.expectEqual(@as(u64, 60), result.success.interval_seconds);
    try std.testing.expectEqual(@as(u64, 120), result.success.min_interval_seconds);
    try std.testing.expectError(error.InvalidInterval, parse_announce_response(
        "d8:intervali60e12:min intervali-1e5:peers0:e",
        buffers,
    ));
    try std.testing.expectError(error.InvalidFieldType, parse_announce_response(
        "d8:intervali60e12:min interval1:x5:peers0:e",
        buffers,
    ));
}

test "HTTP tracker: BEP 24 external ip decodes both families and rejects other shapes" {
    var nodes: [16]bencode.Node = undefined;
    var peers: [1]PeerIpv4 = undefined;
    const buffers: ResponseBuffers = .{ .nodes = &nodes, .peers = &peers };
    const ipv4 = try parse_announce_response(
        "d11:external ip4:\xc0\x00\x02\x018:intervali60e5:peers0:e",
        buffers,
    );
    try std.testing.expectEqualSlices(
        u8,
        &.{ 192, 0, 2, 1 },
        &ipv4.success.external_ip.?.ipv4,
    );
    const ipv6_bytes = "\x20\x01\x0d\xb8" ++ @as([11]u8, @splat(0)) ++ "\x01";
    const ipv6 = try parse_announce_response(
        "d11:external ip16:" ++ ipv6_bytes ++ "8:intervali60e5:peers0:e",
        buffers,
    );
    try std.testing.expectEqualSlices(u8, ipv6_bytes, &ipv6.success.external_ip.?.ipv6);
    const absent = try parse_announce_response("d8:intervali60e5:peers0:e", buffers);
    try std.testing.expect(absent.success.external_ip == null);
    try std.testing.expectError(error.InvalidExternalIp, parse_announce_response(
        "d11:external ip3:abc8:intervali60e5:peers0:e",
        buffers,
    ));
    try std.testing.expectError(error.InvalidFieldType, parse_announce_response(
        "d11:external ipi1e8:intervali60e5:peers0:e",
        buffers,
    ));
}

fn response_field(
    tree: bencode.Tree,
    dict_index: bencode.NodeIndex,
    key: []const u8,
) ResponseError!bencode.Node {
    const index = tree.get(dict_index, key) orelse return error.MissingField;
    return tree.get_node(index) orelse error.InvalidFieldType;
}

fn decode_dictionary_peers(
    tree: bencode.Tree,
    list: bencode.Node,
    output: []PeerIpv4,
) ResponseError![]const PeerIpv4 {
    if (list.child_count > output.len) return error.BufferTooSmall;

    var current = list.first_child;
    for (output[0..list.child_count]) |*peer| {
        const node = tree.get_node(current) orelse return error.InvalidFieldType;
        if (node.data != .dict) return error.InvalidFieldType;

        peer.* = try decode_dictionary_peer(tree, current);
        current = node.next_sibling;
    }
    return output[0..list.child_count];
}

fn decode_dictionary_peer(
    tree: bencode.Tree,
    dict_index: bencode.NodeIndex,
) ResponseError!PeerIpv4 {
    const ip_node = try response_field(tree, dict_index, "ip");
    if (ip_node.data != .string) return error.InvalidFieldType;
    const ip_text = tree.bytes(ip_node.data.string) orelse return error.InvalidPeers;

    const port_node = try response_field(tree, dict_index, "port");
    if (port_node.data != .integer) return error.InvalidFieldType;
    const port = port_node.data.integer;
    if (port <= 0 or port > std.math.maxInt(u16)) return error.InvalidPeers;

    const address = std.Io.net.Ip4Address.parse(ip_text, @intCast(port)) catch
        return error.InvalidPeers;
    return .{
        .address = address.bytes,
        .port = address.port,
    };
}

fn decode_compact_ipv4(
    source: []const u8,
    output: []PeerIpv4,
) ResponseError![]const PeerIpv4 {
    if (source.len % 6 != 0) return error.InvalidPeers;
    const peers_count = source.len / 6;
    if (peers_count > output.len) return error.BufferTooSmall;

    for (output[0..peers_count], 0..) |*peer, index| {
        const offset = index * 6;
        const port = (@as(u16, source[offset + 4]) << 8) |
            @as(u16, source[offset + 5]);
        if (port == 0) return error.InvalidPeers;

        peer.* = .{
            .address = source[offset..][0..4].*,
            .port = port,
        };
    }
    return output[0..peers_count];
}

pub const Event = enum { none, started, completed, stopped };

pub const AnnounceOptions = struct {
    info_hash: [20]u8,
    peer_id: [20]u8,
    port: u16,
    uploaded_bytes: u64,
    downloaded_bytes: u64,
    left_bytes: u64,
    event: Event = .started,
    key: ?u32 = null,
    num_want: ?i32 = null,
    no_peer_id: bool = false,
    addresses: http_url.AddressParameters = .{},
};

pub const BuildError = error{
    InvalidAnnounceUrl,
    UnsupportedScheme,
    InvalidPort,
    InvalidNumWant,
    BufferTooSmall,
};

pub fn build_announce_url(
    announce_url: []const u8,
    options: AnnounceOptions,
    output: []u8,
) BuildError![]const u8 {
    const uri = std.Uri.parse(announce_url) catch return error.InvalidAnnounceUrl;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "http") and
        !std.ascii.eqlIgnoreCase(uri.scheme, "https"))
    {
        return error.UnsupportedScheme;
    }
    const host = uri.host orelse return error.InvalidAnnounceUrl;
    if (host.isEmpty() or uri.fragment != null or
        uri.user != null or uri.password != null)
    {
        return error.InvalidAnnounceUrl;
    }
    for (announce_url) |byte| {
        if (byte <= 0x20 or byte >= 0x7f) return error.InvalidAnnounceUrl;
    }
    if (options.port == 0) return error.InvalidPort;
    if (options.num_want) |num_want| if (num_want < -1) return error.InvalidNumWant;

    var writer: std.Io.Writer = .fixed(output);
    write_announce_url(&writer, announce_url, uri, options) catch
        return error.BufferTooSmall;
    return writer.buffered();
}

fn write_announce_url(
    writer: *std.Io.Writer,
    announce_url: []const u8,
    uri: std.Uri,
    options: AnnounceOptions,
) std.Io.Writer.Error!void {
    try writer.writeAll(announce_url);
    if (uri.query == null) {
        try writer.writeByte('?');
    } else if (!uri.query.?.isEmpty() and
        !std.mem.endsWith(u8, announce_url, "&"))
    {
        try writer.writeByte('&');
    }

    try writer.writeAll("info_hash=");
    try write_binary_parameter(writer, &options.info_hash);
    try writer.writeAll("&peer_id=");
    try write_binary_parameter(writer, &options.peer_id);
    try writer.print(
        "&port={d}&uploaded={d}&downloaded={d}&left={d}",
        .{
            options.port,
            options.uploaded_bytes,
            options.downloaded_bytes,
            options.left_bytes,
        },
    );
    if (options.event != .none) try writer.print("&event={s}", .{@tagName(options.event)});
    try writer.writeAll("&compact=1");
    if (options.no_peer_id) try writer.writeAll("&no_peer_id=1");
    if (options.key) |key| try writer.print("&key={x:0>8}", .{key});
    if (options.num_want) |num_want| try writer.print("&numwant={d}", .{num_want});
    http_url.write_address_parameters(writer, options.addresses) catch
        return error.WriteFailed;
}

fn write_binary_parameter(
    writer: *std.Io.Writer,
    bytes: []const u8,
) std.Io.Writer.Error!void {
    for (bytes) |byte| {
        try writer.print("%{X:0>2}", .{byte});
    }
}
test "tracker: compact response decodes addresses and ports" {
    const source = "d8:intervali1800e5:peers12:" ++
        "\x7f\x00\x00\x01\x1a\xe1" ++
        "\xc0\xa8\x01\x02\x00\x50e";
    var nodes: [4]bencode.Node = undefined;
    var peers: [2]PeerIpv4 = undefined;
    const response = try parse_announce_response(source, .{
        .nodes = &nodes,
        .peers = &peers,
    });

    try std.testing.expect(response == .success);
    try std.testing.expectEqual(@as(u64, 1800), response.success.interval_seconds);
    const expected = [_]PeerIpv4{
        .{ .address = .{ 127, 0, 0, 1 }, .port = 6881 },
        .{ .address = .{ 192, 168, 1, 2 }, .port = 80 },
    };
    try std.testing.expectEqualDeep(@as([]const PeerIpv4, &expected), response.success.peers);

    try std.testing.expectError(
        error.BufferTooSmall,
        parse_announce_response(source, .{
            .nodes = &nodes,
            .peers = peers[0..1],
        }),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_announce_response(source, .{
            .nodes = nodes[0..3],
            .peers = &peers,
        }),
    );
}

test "tracker: empty peer list and borrowed failure message" {
    var nodes: [4]bencode.Node = undefined;
    var peers: [0]PeerIpv4 = .{};
    const buffers = ResponseBuffers{ .nodes = &nodes, .peers = &peers };

    const empty = try parse_announce_response(
        "d8:intervali60e5:peers0:e",
        buffers,
    );
    try std.testing.expect(empty == .success);
    try std.testing.expectEqual(@as(usize, 0), empty.success.peers.len);

    const source = "d14:failure reason6:deniede";
    const failure = try parse_announce_response(source, buffers);
    try std.testing.expect(failure == .failure);
    try std.testing.expectEqualStrings("denied", failure.failure);
    const offset = std.mem.indexOf(u8, source, "denied").?;
    try std.testing.expectEqual(
        @intFromPtr(source.ptr) + offset,
        @intFromPtr(failure.failure.ptr),
    );
}

test "tracker: malformed responses are rejected" {
    const cases = .{
        .{ "le", error.InvalidFieldType },
        .{ "de", error.MissingField },
        .{ "d14:failure reasoni1ee", error.InvalidFieldType },
        .{ "d8:interval1:xe", error.InvalidFieldType },
        .{ "d8:intervali0e5:peers0:e", error.InvalidInterval },
        .{ "d8:intervali-1e5:peers0:e", error.InvalidInterval },
        .{ "d8:intervali60ee", error.MissingField },
        .{ "d8:intervali60e5:peersi1ee", error.InvalidFieldType },
        .{ "d8:intervali60e5:peers1:xe", error.InvalidPeers },
        .{
            "d8:intervali60e5:peers6:\x7f\x00\x00\x01\x00\x00e",
            error.InvalidPeers,
        },
        .{ "d", error.UnexpectedEof },
    };
    var nodes: [8]bencode.Node = undefined;
    var peers: [2]PeerIpv4 = undefined;
    inline for (cases) |case| {
        try std.testing.expectError(
            case[1],
            parse_announce_response(case[0], .{
                .nodes = &nodes,
                .peers = &peers,
            }),
        );
    }
}

test "tracker: both peer formats produce the same destinations" {
    const sources = [_][]const u8{
        "d8:intervali1800e5:peers12:" ++
            "\x7f\x00\x00\x01\x1a\xe1" ++
            "\xc0\xa8\x01\x02\x00\x50e",
        "d8:intervali1800e5:peersl" ++
            "d2:ip9:127.0.0.17:peer id20:abcdefghijklmnopqrst4:porti6881ee" ++
            "d2:ip11:192.168.1.24:porti80ee" ++
            "ee",
    };
    const expected = [_]PeerIpv4{
        .{ .address = .{ 127, 0, 0, 1 }, .port = 6881 },
        .{ .address = .{ 192, 168, 1, 2 }, .port = 80 },
    };
    var nodes: [16]bencode.Node = undefined;
    var peers: [2]PeerIpv4 = undefined;

    for (sources) |source| {
        const response = try parse_announce_response(source, .{
            .nodes = &nodes,
            .peers = &peers,
        });
        try std.testing.expect(response == .success);
        try std.testing.expectEqual(@as(u64, 1800), response.success.interval_seconds);
        try std.testing.expectEqualDeep(
            @as([]const PeerIpv4, &expected),
            response.success.peers,
        );
        try std.testing.expectError(
            error.BufferTooSmall,
            parse_announce_response(source, .{
                .nodes = &nodes,
                .peers = peers[0..1],
            }),
        );
    }
}

test "tracker: empty dictionary peer list accepts an empty buffer" {
    var nodes: [4]bencode.Node = undefined;
    var peers: [0]PeerIpv4 = .{};
    const response = try parse_announce_response(
        "d8:intervali60e5:peerslee",
        .{ .nodes = &nodes, .peers = &peers },
    );
    try std.testing.expect(response == .success);
    try std.testing.expectEqual(@as(usize, 0), response.success.peers.len);
}

test "tracker: invalid dictionary peers are rejected" {
    const cases = .{
        .{ "i1e", error.InvalidFieldType },
        .{ "de", error.MissingField },
        .{ "d2:ipi1e4:porti80ee", error.InvalidFieldType },
        .{ "d2:ip9:127.0.0.1e", error.MissingField },
        .{ "d2:ip9:127.0.0.14:port1:xe", error.InvalidFieldType },
        .{ "d2:ip9:999.0.0.14:porti80ee", error.InvalidPeers },
        .{ "d2:ip0:4:porti80ee", error.InvalidPeers },
        .{ "d2:ip9:127.0.0.14:porti0ee", error.InvalidPeers },
        .{ "d2:ip9:127.0.0.14:porti-1ee", error.InvalidPeers },
        .{ "d2:ip9:127.0.0.14:porti65536ee", error.InvalidPeers },
    };
    var source_buffer: [256]u8 = undefined;
    var nodes: [16]bencode.Node = undefined;
    var peers: [1]PeerIpv4 = undefined;

    inline for (cases) |case| {
        const source = try std.fmt.bufPrint(
            &source_buffer,
            "d8:intervali60e5:peersl{s}ee",
            .{case[0]},
        );
        try std.testing.expectError(
            case[1],
            parse_announce_response(source, .{
                .nodes = &nodes,
                .peers = &peers,
            }),
        );
    }
}

const test_announce_options = AnnounceOptions{
    .info_hash = @splat(0),
    .peer_id = @splat(0xff),
    .port = 6881,
    .uploaded_bytes = 12,
    .downloaded_bytes = 34,
    .left_bytes = 56,
};

const test_announce_query =
    "info_hash=%00%00%00%00%00%00%00%00%00%00%00%00%00%00%00%00%00%00%00%00" ++
    "&peer_id=%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF%FF" ++
    "&port=6881&uploaded=12&downloaded=34&left=56" ++
    "&event=started&compact=1";

test "tracker: announce URL encodes binary identifiers and counters" {
    const expected = "http://tracker.example/announce?" ++ test_announce_query;
    var output: [expected.len]u8 = undefined;

    const actual = try build_announce_url(
        "http://tracker.example/announce",
        test_announce_options,
        &output,
    );
    try std.testing.expectEqualStrings(expected, actual);
    try std.testing.expectEqual(@intFromPtr(&output[0]), @intFromPtr(actual.ptr));

    try std.testing.expectError(
        error.BufferTooSmall,
        build_announce_url(
            "http://tracker.example/announce",
            test_announce_options,
            output[0 .. output.len - 1],
        ),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        build_announce_url(
            "http://tracker.example/announce",
            test_announce_options,
            output[0..0],
        ),
    );
}

test "tracker: announce URL preserves existing query parameters" {
    const bases = [_][]const u8{
        "https://tracker.example/announce?token=abc",
        "https://tracker.example/announce?token=abc&",
        "https://tracker.example/announce?",
        "https://tracker.example/announce?token=abc?",
    };
    const prefixes = [_][]const u8{
        "https://tracker.example/announce?token=abc&",
        "https://tracker.example/announce?token=abc&",
        "https://tracker.example/announce?",
        "https://tracker.example/announce?token=abc?&",
    };
    var output: [512]u8 = undefined;
    var expected_buffer: [512]u8 = undefined;

    for (bases, prefixes) |base, prefix| {
        const expected = try std.fmt.bufPrint(
            &expected_buffer,
            "{s}{s}",
            .{ prefix, test_announce_query },
        );
        const actual = try build_announce_url(base, test_announce_options, &output);
        try std.testing.expectEqualStrings(expected, actual);
    }
}

test "tracker: announce URL carries key numwant no_peer_id event and BEP 7 addresses" {
    var options = test_announce_options;
    options.event = .completed;
    options.key = 0xdeadbeef;
    options.num_want = 50;
    options.no_peer_id = true;
    options.addresses = .{ .ipv4 = .{ 10, 0, 0, 1 }, .ipv6 = @splat(0) };
    var output: [512]u8 = undefined;
    const actual = try build_announce_url("http://tracker.example/announce", options, &output);
    try std.testing.expect(std.mem.endsWith(
        u8,
        actual,
        "&left=56&event=completed&compact=1&no_peer_id=1&key=deadbeef&numwant=50" ++
            "&ipv4=10.0.0.1&ipv6=0%3A0%3A0%3A0%3A0%3A0%3A0%3A0",
    ));
    options.event = .none;
    options.num_want = -2;
    try std.testing.expectError(
        error.InvalidNumWant,
        build_announce_url("http://tracker.example/announce", options, &output),
    );
    options.num_want = null;
    const periodic = try build_announce_url("http://tracker.example/announce", options, &output);
    try std.testing.expect(std.mem.indexOf(u8, periodic, "event=") == null);
}

test "tracker: announce URL rejects unsupported or invalid inputs" {
    var output: [512]u8 = undefined;
    try std.testing.expectError(
        error.UnsupportedScheme,
        build_announce_url(
            "udp://tracker.example:6969/announce",
            test_announce_options,
            &output,
        ),
    );

    const invalid_urls = [_][]const u8{
        "",
        "/announce",
        "http:///announce",
        "http://tracker.example/announce#fragment",
        "http://user:password@tracker.example/announce",
        "http://tracker.example/ann ounce",
        "http://tracker.example/announce\r\n",
    };
    for (invalid_urls) |url| {
        try std.testing.expectError(
            error.InvalidAnnounceUrl,
            build_announce_url(url, test_announce_options, &output),
        );
    }

    var options = test_announce_options;
    options.port = 0;
    try std.testing.expectError(
        error.InvalidPort,
        build_announce_url("http://tracker.example/announce", options, &output),
    );
}
