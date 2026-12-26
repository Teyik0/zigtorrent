const std = @import("std");
const bencode = @import("../bencode.zig");

pub const handshake_bytes_max = 4096;
pub const client_version_bytes_max = 32;
pub const metadata_bytes_max = 1024 * 1024;
pub const metadata_bytes_default = 4 * 1024 * 1024;
pub const metadata_bytes_limit = 32 * 1024 * 1024;

pub const Error = bencode.ParseError || error{
    HandshakeTooLarge,
    InvalidFieldType,
    InvalidExtensionId,
    DuplicateExtensionId,
    InvalidMetadataSize,
    InvalidListenPort,
    MetadataTooLarge,
    InvalidRequestQueue,
};

const mapped_names = [_][]const u8{
    "ut_metadata", "ut_pex", "lt_donthave", "lt_tex", "ut_holepunch",
};
const MappedIds = [mapped_names.len]u8;

pub const State = struct {
    metadata_id: u8 = 0,
    pex_id: u8 = 0,
    dont_have_id: u8 = 0,
    tex_id: u8 = 0,
    holepunch_id: u8 = 0,
    metadata_size: ?u32 = null,
    listen_port: ?u16 = null,
    request_queue_max: ?u16 = null,
    upload_only: bool = false,
    version: [client_version_bytes_max]u8 = @splat(0),
    version_len: u8 = 0,

    pub fn client_version(self: *const State) []const u8 {
        return self.version[0..self.version_len];
    }

    pub fn apply(self: *State, source: []const u8, nodes: []bencode.Node) Error!void {
        if (source.len > handshake_bytes_max) return error.HandshakeTooLarge;
        const tree = try bencode.parse_with_buffer(source, nodes, bencode.peer_message_options);
        const root = tree.root() orelse return error.InvalidFieldType;
        if (root.data != .dict) return error.InvalidFieldType;
        var next = self.*;
        if (tree.get(tree.root_index, "m")) |index| {
            const mapping = tree.get_node(index) orelse return error.InvalidFieldType;
            if (mapping.data != .dict) return error.InvalidFieldType;
            try next.apply_mapping(tree, mapping);
        }
        if (try integer_field(tree, "metadata_size")) |value| {
            if (value <= 0) return error.InvalidMetadataSize;
            if (value > metadata_bytes_limit) return error.MetadataTooLarge;
            next.metadata_size = @intCast(value);
        }
        if (try integer_field(tree, "p")) |value| {
            if (value < 0 or value > std.math.maxInt(u16)) return error.InvalidListenPort;
            next.listen_port = @intCast(value);
        }
        if (try integer_field(tree, "reqq")) |value| {
            if (value <= 0) return error.InvalidRequestQueue;
            next.request_queue_max = @intCast(@min(value, std.math.maxInt(u16)));
        }
        if (try integer_field(tree, "upload_only")) |value| next.upload_only = value != 0;
        if (string_field(tree, "v")) |value| {
            const length = version_prefix_len(value);
            @memcpy(next.version[0..length], value[0..length]);
            next.version_len = @intCast(length);
        }
        self.* = next;
    }

    fn mapped_ids(self: State) MappedIds {
        return .{
            self.metadata_id,
            self.pex_id,
            self.dont_have_id,
            self.tex_id,
            self.holepunch_id,
        };
    }

    fn apply_mapping(self: *State, tree: bencode.Tree, mapping: bencode.Node) Error!void {
        var seen: [256]bool = @splat(false);
        var found: [mapped_names.len]?u8 = @splat(null);
        var current = mapping.first_child;
        for (0..mapping.child_count) |_| {
            const node = tree.get_node(current) orelse return error.InvalidFieldType;
            if (node.data != .integer) return error.InvalidFieldType;
            const value = node.data.integer;
            if (value < 0 or value > 255) return error.InvalidExtensionId;
            const id: u8 = @intCast(value);
            if (id != 0) {
                if (seen[id]) return error.DuplicateExtensionId;
                seen[id] = true;
            }
            const key = tree.bytes(node.key) orelse return error.InvalidFieldType;
            for (mapped_names, 0..) |name, slot| {
                if (std.mem.eql(u8, key, name)) found[slot] = id;
            }
            current = node.next_sibling;
        }
        var next: MappedIds = undefined;
        for (found, self.mapped_ids(), 0..) |value, previous, slot| {
            if (value == null and previous != 0 and seen[previous])
                return error.DuplicateExtensionId;
            next[slot] = value orelse previous;
        }
        try validate_distinct(next);
        self.metadata_id = next[0];
        self.pex_id = next[1];
        self.dont_have_id = next[2];
        self.tex_id = next[3];
        self.holepunch_id = next[4];
    }
};

fn version_prefix_len(version: []const u8) usize {
    if (version.len <= client_version_bytes_max) return version.len;
    const split_bytes_max = 3;
    for (0..split_bytes_max + 1) |dropped| {
        const length = client_version_bytes_max - dropped;
        if (std.unicode.utf8ValidateSlice(version[0..length])) return length;
    }
    return client_version_bytes_max;
}

fn integer_field(tree: bencode.Tree, key: []const u8) Error!?i64 {
    const index = tree.get(tree.root_index, key) orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidFieldType;
    if (node.data != .integer) return error.InvalidFieldType;
    return node.data.integer;
}

fn string_field(tree: bencode.Tree, key: []const u8) ?[]const u8 {
    const index = tree.get(tree.root_index, key) orelse return null;
    const node = tree.get_node(index) orelse return null;
    if (node.data != .string) return null;
    return tree.bytes(node.data.string);
}

fn validate_distinct(ids: MappedIds) error{DuplicateExtensionId}!void {
    for (ids, 0..) |id, slot| {
        if (id == 0) continue;
        for (ids[0..slot]) |other| if (other == id) return error.DuplicateExtensionId;
    }
}

pub const Options = struct {
    listen_port: ?u16 = null,
    request_queue_max: ?u16 = null,
    metadata_id: u8,
    pex_id: u8 = 0,
    dont_have_id: u8 = 0,
    tex_id: u8 = 0,
    holepunch_id: u8 = 0,
    metadata_size: ?u32 = null,
    upload_only: bool = false,
    client_version: []const u8 = "",
};

pub const ClientVersion = struct {
    bytes: [client_version_bytes_max]u8 = @splat(0),
    len: u8 = 0,

    pub fn init(version: []const u8) !ClientVersion {
        if (version.len > client_version_bytes_max) return error.ClientVersionTooLong;
        var result: ClientVersion = .{ .len = @intCast(version.len) };
        @memcpy(result.bytes[0..version.len], version);
        return result;
    }

    pub fn text(self: *const ClientVersion) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub fn encode_handshake(options: Options, output: []u8) ![]const u8 {
    if (options.request_queue_max == 0) return error.InvalidRequestQueue;
    if (options.metadata_size) |size| {
        if (size == 0) return error.InvalidMetadataSize;
        if (size > metadata_bytes_limit) return error.MetadataTooLarge;
    }
    if (options.client_version.len > client_version_bytes_max)
        return error.ClientVersionTooLong;
    try validate_distinct(.{
        options.metadata_id,
        options.pex_id,
        options.dont_have_id,
        options.tex_id,
        options.holepunch_id,
    });
    var writer: std.Io.Writer = .fixed(output);
    encode_fields(options, &writer) catch return error.BufferTooSmall;
    return writer.buffered();
}

fn encode_fields(options: Options, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    try writer.writeAll("d1:md");
    if (options.dont_have_id != 0) try writer.print("11:lt_donthavei{d}e", .{options.dont_have_id});
    if (options.tex_id != 0) try writer.print("6:lt_texi{d}e", .{options.tex_id});
    if (options.holepunch_id != 0)
        try writer.print("12:ut_holepunchi{d}e", .{options.holepunch_id});
    try writer.print("11:ut_metadatai{d}e", .{options.metadata_id});
    if (options.pex_id != 0) try writer.print("6:ut_pexi{d}e", .{options.pex_id});
    try writer.writeByte('e');
    if (options.metadata_size) |size| try writer.print("13:metadata_sizei{d}e", .{size});
    if (options.listen_port) |port| try writer.print("1:pi{d}e", .{port});
    if (options.request_queue_max) |count| try writer.print("4:reqqi{d}e", .{count});
    if (options.upload_only) try writer.writeAll("11:upload_onlyi1e");
    const version = options.client_version;
    if (version.len != 0) try writer.print("1:v{d}:{s}", .{ version.len, version });
    try writer.writeByte('e');
}

test "extension: the session client version travels in the v field" {
    var output: [128]u8 = undefined;
    const encoded = try encode_handshake(.{
        .metadata_id = 2,
        .upload_only = true,
        .client_version = "ZigTorrent 0.1",
    }, &output);
    try std.testing.expectEqualStrings(
        "d1:md11:ut_metadatai2ee11:upload_onlyi1e1:v14:ZigTorrent 0.1e",
        encoded,
    );
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    try state.apply(encoded, &nodes);
    try std.testing.expectEqualStrings("ZigTorrent 0.1", state.client_version());
    const long: [client_version_bytes_max + 1]u8 = @splat('x');
    try std.testing.expectError(error.ClientVersionTooLong, ClientVersion.init(&long));
    try std.testing.expectError(error.ClientVersionTooLong, encode_handshake(.{
        .metadata_id = 2,
        .client_version = &long,
    }, &output));
}

test "extension: encode handshake and preserve additive peer-local mapping" {
    var output: [128]u8 = undefined;
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    const source = try encode_handshake(.{ .metadata_id = 3, .metadata_size = 31235 }, &output);
    try std.testing.expectEqualStrings(
        "d1:md11:ut_metadatai3ee13:metadata_sizei31235ee",
        source,
    );
    try state.apply(source, &nodes);
    try std.testing.expectEqual(@as(u8, 3), state.metadata_id);
    try std.testing.expectEqual(@as(?u32, 31235), state.metadata_size);
    try state.apply("d1:md6:ut_pexi8eee", &nodes);
    try std.testing.expectEqual(@as(u8, 3), state.metadata_id);
    try state.apply("d1:md11:ut_metadatai0eee", &nodes);
    try std.testing.expectEqual(@as(u8, 0), state.metadata_id);
    var other: State = .{};
    try other.apply("d1:md11:ut_metadatai9eee", &nodes);
    try std.testing.expectEqual(@as(u8, 9), other.metadata_id);
    try state.apply("de", &nodes);
    try std.testing.expectEqual(@as(u8, 0), state.metadata_id);
}

test "extension: hostile mappings and sizes do not change peer state" {
    const sources = [_][]const u8{
        "le",
        "d1:mi1ee",
        "d1:md11:ut_metadata1:xee",
        "d1:md11:ut_metadatai256eee",
        "d1:md11:ut_metadatai-1eee",
        "d1:md11:ut_metadatai2e6:ut_pexi2eee",
        "d1:md6:ut_pexi7eee",
        "d13:metadata_sizei0ee",
        "d13:metadata_sizei33554433ee",
        "d13:metadata_size1:xe",
    };
    var nodes: [32]bencode.Node = undefined;
    for (sources) |source| {
        var state = State{ .metadata_id = 7, .metadata_size = 99 };
        const before = state;
        if (state.apply(source, &nodes)) |_| return error.TestUnexpectedResult else |_| {}
        try std.testing.expectEqualDeep(before, state);
    }
}

test "extension: truncation, fixed capacity and disabled unknown extensions" {
    const source = "d1:md11:ut_metadatai1ee13:metadata_sizei42ee";
    var nodes: [32]bencode.Node = undefined;
    for (0..source.len) |length| {
        var state: State = .{};
        if (state.apply(source[0..length], &nodes)) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    var state: State = .{};
    try std.testing.expectError(error.BufferTooSmall, state.apply(source, nodes[0..2]));
    var output: [1]u8 = undefined;
    try std.testing.expectError(
        error.BufferTooSmall,
        encode_handshake(.{ .metadata_id = 1 }, &output),
    );
    var oversized: [handshake_bytes_max + 1]u8 = undefined;
    try std.testing.expectError(error.HandshakeTooLarge, state.apply(&oversized, &nodes));
    try state.apply("d1:md1:ai0e1:bi0eee", &nodes);
    try std.testing.expectEqual(@as(u8, 0), state.metadata_id);
}

test "extension: handshake with unsorted keys is accepted and duplicates still reject" {
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    try state.apply("d1:pi6881e1:md6:ut_pexi2e11:ut_metadatai1ee1:v3:abce", &nodes);
    try std.testing.expectEqual(@as(u8, 1), state.metadata_id);
    try std.testing.expectEqual(@as(u8, 2), state.pex_id);
    try std.testing.expectEqual(@as(?u16, 6881), state.listen_port);
    const before = state;
    try std.testing.expectError(
        error.DuplicateKey,
        state.apply("d1:pi1e1:md6:ut_pexi3ee1:pi2ee", &nodes),
    );
    try std.testing.expectEqualDeep(before, state);
}

test "extension: fuzz transactional bounded negotiation" {
    try std.testing.fuzz({}, fuzz_negotiation, .{});
}

fn fuzz_negotiation(_: void, smith: *std.testing.Smith) !void {
    var source_buffer: [512]u8 = undefined;
    var source: []const u8 = source_buffer[0..smith.index(source_buffer.len + 1)];
    for (source_buffer[0..source.len]) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const size: u32 = 1 + smith.value(u32) % metadata_bytes_max;
        const metadata_id = smith.value(u8);
        source = try encode_handshake(.{
            .metadata_id = metadata_id,
            .pex_id = metadata_id ^ 64,
            .dont_have_id = metadata_id ^ 128,
            .tex_id = metadata_id ^ 192,
            .holepunch_id = metadata_id ^ 32,
            .metadata_size = size,
            .upload_only = smith.value(bool),
        }, &source_buffer);
    }
    var nodes: [64]bencode.Node = undefined;
    var state = State{ .metadata_id = 7, .metadata_size = 99 };
    const before = state;
    state.apply(source, &nodes) catch {
        try std.testing.expectEqualDeep(before, state);
        return;
    };
    if (state.metadata_size) |size| {
        try std.testing.expect(size > 0 and size <= metadata_bytes_max);
    }
    var encoded_buffer: [256]u8 = undefined;
    const encoded = try encode_handshake(.{
        .metadata_id = state.metadata_id,
        .pex_id = state.pex_id,
        .dont_have_id = state.dont_have_id,
        .tex_id = state.tex_id,
        .holepunch_id = state.holepunch_id,
        .metadata_size = state.metadata_size,
        .listen_port = state.listen_port,
        .request_queue_max = state.request_queue_max,
        .upload_only = state.upload_only,
    }, &encoded_buffer);
    var copy: State = .{};
    try copy.apply(encoded, &nodes);
    try std.testing.expectEqualDeep(state, copy);
}

test "extension: PEX mapping updates swaps and disabling remain peer local" {
    var state: State = .{};
    var nodes: [32]bencode.Node = undefined;
    try state.apply("d1:md11:ut_metadatai7e6:ut_pexi9eee", &nodes);
    try std.testing.expectEqual(@as(u8, 9), state.pex_id);
    try state.apply("d1:md11:ut_metadatai9e6:ut_pexi7eee", &nodes);
    try std.testing.expectEqual(@as(u8, 7), state.pex_id);
    const before = state;
    try std.testing.expectError(
        error.DuplicateExtensionId,
        state.apply("d1:md11:ut_metadatai7eee", &nodes),
    );
    try std.testing.expectEqualDeep(before, state);
    try state.apply("d1:md6:ut_pexi0eee", &nodes);
    try std.testing.expectEqual(@as(u8, 0), state.pex_id);
    var output: [128]u8 = undefined;
    const encoded = try encode_handshake(.{ .metadata_id = 0, .pex_id = 2 }, &output);
    try std.testing.expectEqualStrings("d1:md11:ut_metadatai0e6:ut_pexi2eee", encoded);
    try std.testing.expectError(
        error.DuplicateExtensionId,
        encode_handshake(.{ .metadata_id = 2, .pex_id = 2 }, &output),
    );
}

test "extension: DontHave mapping is additive directional and transactional" {
    var state: State = .{};
    var nodes: [64]bencode.Node = undefined;
    try state.apply("d1:md11:lt_donthavei7e11:ut_metadatai1e6:ut_pexi2eee", &nodes);
    try std.testing.expectEqual(@as(u8, 7), state.dont_have_id);
    try state.apply("d1:md6:ut_pexi9eee", &nodes);
    try std.testing.expectEqual(@as(u8, 7), state.dont_have_id);
    const previous = state;
    for ([_][]const u8{
        "d1:md11:ut_metadatai7eee",
        "d1:md11:lt_donthavei9eee",
        "d1:md11:lt_donthavei1e11:ut_metadatai1eee",
        "d1:md11:lt_donthavei256eee",
        "d1:md11:lt_donthavei-1eee",
    }) |source| {
        if (state.apply(source, &nodes)) |_| return error.TestUnexpectedResult else |_| {}
        try std.testing.expectEqualDeep(previous, state);
    }
    try state.apply("d1:md11:lt_donthavei1e11:ut_metadatai7eee", &nodes);
    try std.testing.expectEqual(@as(u8, 1), state.dont_have_id);
    try state.apply("d1:md11:lt_donthavei0eee", &nodes);
    try std.testing.expectEqual(@as(u8, 0), state.dont_have_id);
    try std.testing.expectEqual(@as(u8, 7), state.metadata_id);
}

test "extension: DontHave encoding is canonical and rejects conflicting IDs" {
    var output: [128]u8 = undefined;
    const options: Options = .{ .metadata_id = 0, .pex_id = 2, .dont_have_id = 3 };
    const encoded = try encode_handshake(options, &output);
    try std.testing.expectEqualStrings(
        "d1:md11:lt_donthavei3e11:ut_metadatai0e6:ut_pexi2eee",
        encoded,
    );
    var state: State = .{};
    var nodes: [64]bencode.Node = undefined;
    try state.apply(encoded, &nodes);
    try std.testing.expectEqual(@as(u8, 3), state.dont_have_id);
    try std.testing.expectEqual(@as(u8, 2), state.pex_id);
    for ([_]Options{
        .{ .metadata_id = 1, .dont_have_id = 1 },
        .{ .metadata_id = 0, .pex_id = 2, .dont_have_id = 2 },
    }) |invalid| {
        try std.testing.expectError(error.DuplicateExtensionId, encode_handshake(invalid, &output));
    }
    try std.testing.expectError(error.BufferTooSmall, encode_handshake(options, output[0..16]));
}

test "extension: bounded request queue is advertised canonically and rejects zero" {
    var output: [128]u8 = undefined;
    const encoded = try encode_handshake(.{
        .metadata_id = 0,
        .request_queue_max = 512,
    }, &output);
    try std.testing.expectEqualStrings("d1:md11:ut_metadatai0ee4:reqqi512ee", encoded);
    try std.testing.expectError(error.InvalidRequestQueue, encode_handshake(.{
        .metadata_id = 0,
        .request_queue_max = 0,
    }, &output));
    try std.testing.expectError(error.BufferTooSmall, encode_handshake(.{
        .metadata_id = 0,
        .request_queue_max = 512,
    }, output[0 .. encoded.len - 1]));
}

test "extension: malformed TCP listen port cannot change negotiated mappings" {
    var nodes: [32]bencode.Node = undefined;
    const sources = [_][]const u8{
        "d1:md6:ut_pexi9ee1:pi-1ee",
        "d1:md6:ut_pexi9ee1:pi65536ee",
        "d1:md6:ut_pexi9ee1:p1:xe",
        "d1:md6:ut_pexi9ee1:plee",
    };
    for (sources) |source| {
        var state: State = .{ .pex_id = 7 };
        const before = state;
        if (state.apply(source, &nodes)) |_| return error.TestUnexpectedResult else |_| {}
        try std.testing.expectEqualDeep(before, state);
    }
}

test "extension: TCP listen port is optional additive bounded and explicitly withdrawable" {
    var nodes: [32]bencode.Node = undefined;
    var bytes: [128]u8 = undefined;
    var state: State = .{};
    try state.apply(try encode_handshake(.{ .metadata_id = 0 }, &bytes), &nodes);
    try std.testing.expectEqual(@as(?u16, null), state.listen_port);
    const ports = [_]u16{ 1, 6881, 65535, 0 };
    for (ports) |port| {
        const source = try encode_handshake(.{ .metadata_id = 0, .listen_port = port }, &bytes);
        try state.apply(source, &nodes);
        try std.testing.expectEqual(@as(?u16, port), state.listen_port);
        try state.apply("d1:md6:ut_pexi9eee", &nodes);
        try std.testing.expectEqual(@as(?u16, port), state.listen_port);
        try std.testing.expectEqual(@as(u8, 9), state.pex_id);
    }
}

test "extension: BEP 21 upload_only is advertised canonically parsed and additive" {
    var output: [160]u8 = undefined;
    const encoded = try encode_handshake(.{
        .metadata_id = 1,
        .request_queue_max = 250,
        .upload_only = true,
    }, &output);
    try std.testing.expectEqualStrings(
        "d1:md11:ut_metadatai1ee4:reqqi250e11:upload_onlyi1ee",
        encoded,
    );
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    try state.apply(encoded, &nodes);
    try std.testing.expect(state.upload_only);
    try state.apply("d1:md6:ut_pexi9eee", &nodes);
    try std.testing.expect(state.upload_only);
    try state.apply("d11:upload_onlyi0ee", &nodes);
    try std.testing.expect(!state.upload_only);
    const plain = try encode_handshake(.{ .metadata_id = 1 }, &output);
    try std.testing.expect(std.mem.indexOf(u8, plain, "upload_only") == null);
    const before = state;
    for ([_][]const u8{ "d11:upload_only1:1e", "d11:upload_onlylee" }) |source| {
        if (state.apply(source, &nodes)) |_| return error.TestUnexpectedResult else |_| {}
        try std.testing.expectEqualDeep(before, state);
    }
}

test "extension: BEP 28 lt_tex mapping is negotiated distinct and withdrawable" {
    var output: [160]u8 = undefined;
    const encoded = try encode_handshake(.{
        .metadata_id = 1,
        .pex_id = 2,
        .dont_have_id = 3,
        .tex_id = 4,
    }, &output);
    try std.testing.expectEqualStrings(
        "d1:md11:lt_donthavei3e6:lt_texi4e11:ut_metadatai1e6:ut_pexi2eee",
        encoded,
    );
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    try state.apply(encoded, &nodes);
    try std.testing.expectEqual(@as(u8, 4), state.tex_id);
    const before = state;
    try std.testing.expectError(
        error.DuplicateExtensionId,
        state.apply("d1:md6:lt_texi1eee", &nodes),
    );
    try std.testing.expectEqualDeep(before, state);
    try state.apply("d1:md6:lt_texi0eee", &nodes);
    try std.testing.expectEqual(@as(u8, 0), state.tex_id);
    try std.testing.expectError(
        error.DuplicateExtensionId,
        encode_handshake(.{ .metadata_id = 1, .tex_id = 1 }, &output),
    );
}

test "extension: BEP 55 ut_holepunch is emitted between lt_tex and ut_metadata" {
    var output: [192]u8 = undefined;
    const encoded = try encode_handshake(.{
        .metadata_id = 0,
        .pex_id = 2,
        .dont_have_id = 3,
        .tex_id = 5,
        .holepunch_id = 4,
    }, &output);
    try std.testing.expectEqualStrings(
        "d1:md11:lt_donthavei3e6:lt_texi5e12:ut_holepunchi4e11:ut_metadatai0e6:ut_pexi2eee",
        encoded,
    );
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    try state.apply(encoded, &nodes);
    try std.testing.expectEqual(@as(u8, 4), state.holepunch_id);
    try state.apply("d1:md6:ut_pexi9eee", &nodes);
    try std.testing.expectEqual(@as(u8, 4), state.holepunch_id);
    const before = state;
    try std.testing.expectError(
        error.DuplicateExtensionId,
        state.apply("d1:md12:ut_holepunchi9eee", &nodes),
    );
    try std.testing.expectEqualDeep(before, state);
    try state.apply("d1:md12:ut_holepunchi0eee", &nodes);
    try std.testing.expectEqual(@as(u8, 0), state.holepunch_id);
    try std.testing.expectError(
        error.DuplicateExtensionId,
        encode_handshake(.{ .metadata_id = 4, .holepunch_id = 4 }, &output),
    );
}

test "extension: remote reqq is parsed saturated additive and rejects non-positive values" {
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    try state.apply("d4:reqqi250ee", &nodes);
    try std.testing.expectEqual(@as(?u16, 250), state.request_queue_max);
    try state.apply("d1:md6:ut_pexi9eee", &nodes);
    try std.testing.expectEqual(@as(?u16, 250), state.request_queue_max);
    try state.apply("d4:reqqi9999999ee", &nodes);
    try std.testing.expectEqual(@as(?u16, 65535), state.request_queue_max);
    const before = state;
    for ([_][]const u8{ "d4:reqqi0ee", "d4:reqqi-5ee", "d4:reqq1:xe" }) |source| {
        if (state.apply(source, &nodes)) |_| return error.TestUnexpectedResult else |_| {}
        try std.testing.expectEqualDeep(before, state);
    }
}

test "extension: client version is copied with a bounded length and ignored when not a string" {
    var nodes: [16]bencode.Node = undefined;
    var state: State = .{};
    try state.apply("d1:v16:libtorrent/2.1.2e", &nodes);
    try std.testing.expectEqualStrings("libtorrent/2.1.2", state.client_version());
    try state.apply("d1:vi7ee", &nodes);
    try std.testing.expectEqualStrings("libtorrent/2.1.2", state.client_version());
    var long: State = .{};
    try long.apply("d1:v40:0123456789012345678901234567890123456789e", &nodes);
    try std.testing.expectEqual(@as(usize, client_version_bytes_max), long.client_version().len);
}

test "extension: a cut client version ends on a whole UTF-8 character" {
    const ascii: [client_version_bytes_max]u8 = @splat('x');
    const cases = [_]struct { version: []const u8, expected: []const u8 }{
        .{ .version = "\u{3bc}Torrent 3.6", .expected = "\u{3bc}Torrent 3.6" },
        .{ .version = ascii[0..30] ++ "\u{3bc}", .expected = ascii[0..30] ++ "\u{3bc}" },
        .{ .version = ascii[0..30] ++ "\u{3bc}x", .expected = ascii[0..30] ++ "\u{3bc}" },
        .{ .version = ascii[0..31] ++ "\u{3bc}", .expected = ascii[0..31] },
        .{ .version = ascii[0..30] ++ "\u{20ac}", .expected = ascii[0..30] },
        .{ .version = ascii[0..29] ++ "\u{1f600}", .expected = ascii[0..29] },
        .{ .version = "\xb5Torrent 3.6", .expected = "\xb5Torrent 3.6" },
        .{ .version = "\xb5" ++ ascii, .expected = "\xb5" ++ ascii[0..31] },
    };
    for (cases) |case| {
        var nodes: [16]bencode.Node = undefined;
        var source: [64]u8 = undefined;
        const handshake = try std.fmt.bufPrint(
            &source,
            "d1:v{d}:{s}e",
            .{ case.version.len, case.version },
        );
        var state: State = .{};
        try state.apply(handshake, &nodes);
        try std.testing.expectEqualStrings(case.expected, state.client_version());
    }
}
