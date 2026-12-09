const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;
const bencode = @import("../bencode.zig");
const magnet = @import("magnet.zig");
const mutable_item = @import("../dht/mutable_item.zig");
const item_lookup = @import("../dht/item_lookup.zig");
const driver = @import("../dht/query_driver.zig");

pub const info_hash_bytes = 20;
pub const value_bytes = 29;
pub const value_nodes_max = 64;

pub const Source = struct {
    key: [mutable_item.key_bytes]u8,
    salt_bytes: [mutable_item.salt_bytes_max]u8 = undefined,
    salt_len: u8 = 0,

    pub fn init(key: [mutable_item.key_bytes]u8, salt_value: []const u8) !Source {
        if (salt_value.len > mutable_item.salt_bytes_max) return error.DhtItemSaltTooLarge;
        var result: Source = .{ .key = key, .salt_len = @intCast(salt_value.len) };
        @memcpy(result.salt_bytes[0..salt_value.len], salt_value);
        return result;
    }

    pub fn salt(self: *const Source) []const u8 {
        return self.salt_bytes[0..self.salt_len];
    }

    pub fn target(self: *const Source) [20]u8 {
        return mutable_item.mutable_target(self.key, self.salt());
    }
};

pub fn source_from_magnet(link: magnet.Magnet) !Source {
    const key = link.public_key orelse return error.MissingPublicKey;
    var salt_buffer: [mutable_item.salt_bytes_max]u8 = undefined;
    const salt_value = magnet.salt(link, &salt_buffer) catch |err| switch (err) {
        error.BufferTooSmall => return error.DhtItemSaltTooLarge,
        else => return err,
    };
    return Source.init(key, salt_value);
}

pub fn encode_link(source: *const Source, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    writer.writeAll("magnet:?xs=urn:btpk:") catch return error.BufferTooSmall;
    writer.print("{x}", .{&source.key}) catch return error.BufferTooSmall;
    if (source.salt_len != 0) {
        writer.print("&s={x}", .{source.salt()}) catch return error.BufferTooSmall;
    }
    return writer.buffered();
}

pub fn encode_value(info_hash: [info_hash_bytes]u8, output: *[value_bytes]u8) []const u8 {
    @memcpy(output[0..8], "d2:ih20:");
    @memcpy(output[8..28], &info_hash);
    output[28] = 'e';
    return output;
}

pub fn decode_value(value: []const u8) ![info_hash_bytes]u8 {
    if (value.len > mutable_item.value_bytes_max) return error.DhtItemValueTooLarge;
    var nodes: [value_nodes_max]bencode.Node = undefined;
    const tree = bencode.parse_with_buffer(value, &nodes, .{}) catch
        return error.InvalidMutableTorrentValue;
    const root = tree.root() orelse return error.InvalidMutableTorrentValue;
    if (root.data != .dict) return error.InvalidMutableTorrentValue;
    const index = tree.get(tree.root_index, "ih") orelse return error.MissingInfoHash;
    const node = tree.get_node(index) orelse return error.InvalidMutableTorrentValue;
    if (node.data != .string) return error.InvalidInfoHash;
    const bytes = tree.bytes(node.data.string) orelse return error.InvalidInfoHash;
    if (bytes.len != info_hash_bytes) return error.InvalidInfoHash;
    return bytes[0..info_hash_bytes].*;
}

pub const Resolved = struct {
    info_hash: [info_hash_bytes]u8,
    seq: i64,
};

pub fn resolved_from_item(source: *const Source, found: item_lookup.Item) !Resolved {
    const key = found.key orelse return error.DhtItemKindMismatch;
    if (!std.mem.eql(u8, &key, &source.key)) return error.DhtItemSignatureInvalid;
    const seq = found.seq orelse return error.DhtItemSequenceInvalid;
    const signature = found.signature orelse return error.DhtItemSignatureInvalid;
    try mutable_item.verify(.{
        .key = key,
        .signature = signature,
        .signed = .{ .salt = source.salt(), .seq = seq, .value = found.value },
    });
    return .{ .info_hash = try decode_value(found.value), .seq = seq };
}

pub const ResolveOptions = struct {
    node_id: [20]u8,
    source: *const Source,
    seq_known: ?i64 = null,
    seeds: driver.Seeds,
    timing: driver.Timing,
    transaction_seed: ?u32 = null,
};

pub fn resolve(io: Io, options: ResolveOptions, workspace: *item_lookup.Workspace) !Resolved {
    const found = try item_lookup.get(io, get_options(options), workspace);
    return resolved_from_item(options.source, found);
}

pub fn resolve_with_socket(
    io: Io,
    options: ResolveOptions,
    socket: Io.net.Socket,
    workspace: *item_lookup.Workspace,
) !Resolved {
    const found = try item_lookup.get_with_socket(io, get_options(options), socket, workspace);
    return resolved_from_item(options.source, found);
}

fn get_options(options: ResolveOptions) item_lookup.GetOptions {
    return .{
        .node_id = options.node_id,
        .target = options.source.target(),
        .kind = .mutable,
        .salt = options.source.salt(),
        .seq_min = options.seq_known,
        .seeds = options.seeds,
        .timing = options.timing,
        .transaction_seed = options.transaction_seed,
    };
}

pub const Update = union(enum) {
    unchanged,
    republished: i64,
    changed: Resolved,
};

pub fn compare(current: ?Resolved, latest: Resolved) Update {
    const previous = current orelse return .{ .changed = latest };
    if (latest.seq <= previous.seq) return .unchanged;
    if (std.mem.eql(u8, &latest.info_hash, &previous.info_hash)) {
        return .{ .republished = latest.seq };
    }
    return .{ .changed = latest };
}

pub const PollOptions = struct {
    node_id: [20]u8,
    source: *const Source,
    current: ?Resolved,
    seeds: driver.Seeds,
    timing: driver.Timing,
    transaction_seed: ?u32 = null,
};

pub fn poll(io: Io, options: PollOptions, workspace: *item_lookup.Workspace) !Update {
    const latest = resolve(io, .{
        .node_id = options.node_id,
        .source = options.source,
        .seq_known = if (options.current) |current| current.seq else null,
        .seeds = options.seeds,
        .timing = options.timing,
        .transaction_seed = options.transaction_seed,
    }, workspace) catch |err| switch (err) {
        error.DhtItemNotFound => if (options.current != null) return .unchanged else return err,
        else => return err,
    };
    return compare(options.current, latest);
}

pub const Publication = struct {
    value: [value_bytes]u8,
    signing: item_lookup.Signing,

    pub fn put_options(self: *const Publication, timing: driver.Timing) item_lookup.PutOptions {
        return .{ .value = &self.value, .signing = self.signing, .timing = timing };
    }
};

pub const PublicationOptions = struct {
    key_pair: Ed25519.KeyPair,
    source: *const Source,
    info_hash: [info_hash_bytes]u8,
    seq: i64,
    cas: ?i64 = null,
};

pub fn publication(options: PublicationOptions) !Publication {
    const key = options.key_pair.public_key.toBytes();
    if (!std.mem.eql(u8, &key, &options.source.key)) return error.PublisherKeyMismatch;
    var result: Publication = .{ .value = undefined, .signing = undefined };
    _ = encode_value(options.info_hash, &result.value);
    result.signing = .{
        .key = key,
        .signature = try mutable_item.sign(options.key_pair, .{
            .salt = options.source.salt(),
            .seq = options.seq,
            .value = &result.value,
        }),
        .seq = options.seq,
        .salt = options.source.salt(),
        .cas = options.cas,
    };
    return result;
}

pub fn next_seq(found: ?item_lookup.Item) !i64 {
    const item = found orelse return 1;
    const seq = item.seq orelse return error.DhtItemSequenceInvalid;
    if (seq == std.math.maxInt(i64)) return error.DhtItemSequenceExhausted;
    return seq + 1;
}

pub const PublishOptions = struct {
    node_id: [20]u8,
    key_pair: Ed25519.KeyPair,
    source: *const Source,
    info_hash: [info_hash_bytes]u8,
    seeds: driver.Seeds,
    timing: driver.Timing,
    transaction_seed: ?u32 = null,
};

pub const Published = struct {
    seq: i64,
    put: item_lookup.PutResult,
};

pub fn publish(
    io: Io,
    options: PublishOptions,
    workspace: *item_lookup.Workspace,
) !Published {
    const get = get_options(.{
        .node_id = options.node_id,
        .source = options.source,
        .seeds = options.seeds,
        .timing = options.timing,
        .transaction_seed = options.transaction_seed,
    });
    const found: ?item_lookup.Item = item_lookup.get(io, get, workspace) catch |err| switch (err) {
        error.DhtItemNotFound => null,
        else => return err,
    };
    const seq = try next_seq(found);
    const cas = if (found) |item| item.seq else null;
    const prepared = try publication(.{
        .key_pair = options.key_pair,
        .source = options.source,
        .info_hash = options.info_hash,
        .seq = seq,
        .cas = cas,
    });
    var put = prepared.put_options(options.timing);
    put.transaction_seed = options.transaction_seed;
    return .{ .seq = seq, .put = try item_lookup.put(io, put, workspace) };
}

pub fn republish_options(
    source: *const Source,
    found: item_lookup.Item,
    timing: driver.Timing,
) !item_lookup.PutOptions {
    const resolved = try resolved_from_item(source, found);
    return .{
        .value = found.value,
        .signing = .{
            .key = source.key,
            .signature = found.signature.?,
            .seq = resolved.seq,
            .salt = source.salt(),
        },
        .timing = timing,
    };
}

fn repeated(comptime byte: u8, comptime length: usize) [length]u8 {
    return @splat(byte);
}

fn hex(comptime length: usize, comptime text: []const u8) [length]u8 {
    return comptime decoded: {
        var bytes: [length]u8 = undefined;
        _ = std.fmt.hexToBytes(&bytes, text) catch @compileError("invalid hex vector");
        break :decoded bytes;
    };
}

const vector_key = hex(32, "8543d3e6115f0f98c944077a4493dcd543e49c739fd998550a1f614ab36ed63e");
const vector_link = "magnet:?xs=urn:btpk:" ++
    "8543d3e6115f0f98c944077a4493dcd543e49c739fd998550a1f614ab36ed63e";

fn parsed_source(link: []const u8) !Source {
    var parameters: [8]magnet.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const parsed = try magnet.parse_updatable(link, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    return source_from_magnet(parsed);
}

test "BEP46 vectors: magnet links map to mutable item target identifiers" {
    const plain = try parsed_source(vector_link);
    try std.testing.expectEqualSlices(
        u8,
        &hex(20, "cc3f9d90b572172053626f9980ce261a850d050b"),
        &plain.target(),
    );
    const salted = try parsed_source(vector_link ++ "&s=6e");
    try std.testing.expectEqualStrings("n", salted.salt());
    try std.testing.expectEqualSlices(
        u8,
        &hex(20, "59ee7c2cb9b4f7eb1986ee2d18fd2fdb8a56554f"),
        &salted.target(),
    );
    var output: [256]u8 = undefined;
    try std.testing.expectEqualStrings(vector_link ++ "&s=6e", try encode_link(&salted, &output));
    try std.testing.expectEqualStrings(vector_link, try encode_link(&plain, &output));
    try std.testing.expectError(error.BufferTooSmall, encode_link(&plain, output[0..10]));
    var parameters: [8]magnet.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const classic = try magnet.parse("magnet:?xt=urn:btih:" ++ repeated('0', 40), .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    try std.testing.expectError(error.MissingPublicKey, source_from_magnet(classic));
}

test "BEP46 value: info hash dictionary round trips and hostile values fail" {
    const info_hash: [20]u8 = @splat(0xab);
    var output: [value_bytes]u8 = undefined;
    const value = encode_value(info_hash, &output);
    try std.testing.expectEqualStrings("d2:ih20:" ++ repeated(0xab, 20) ++ "e", value);
    try std.testing.expectEqualSlices(u8, &info_hash, &try decode_value(value));
    const extended = "d2:ih20:" ++ repeated(1, 20) ++ "1:xi1ee";
    try std.testing.expectEqual(@as(u8, 1), (try decode_value(extended))[0]);
    const cases = .{
        .{ "i1e", error.InvalidMutableTorrentValue },
        .{ "d2:ih3:abce", error.InvalidInfoHash },
        .{ "d2:ihi1ee", error.InvalidInfoHash },
        .{ "d1:xi1ee", error.MissingInfoHash },
        .{ "d2:ih20:" ++ repeated(1, 20), error.InvalidMutableTorrentValue },
        .{ "d2:ih20:" ++ repeated(1, 20) ++ "ee", error.InvalidMutableTorrentValue },
    };
    inline for (cases) |case| try std.testing.expectError(case[1], decode_value(case[0]));
    const oversized: [mutable_item.value_bytes_max + 1]u8 = @splat('x');
    try std.testing.expectError(error.DhtItemValueTooLarge, decode_value(&oversized));
}

test "BEP46 publication: signed items resolve and forgeries or wrong keys fail" {
    const key_pair = try Ed25519.KeyPair.generateDeterministic(@splat(9));
    const source = try Source.init(key_pair.public_key.toBytes(), "feed");
    const info_hash: [20]u8 = @splat(0x33);
    const prepared = try publication(.{
        .key_pair = key_pair,
        .source = &source,
        .info_hash = info_hash,
        .seq = 4,
    });
    const found: item_lookup.Item = .{
        .value = &prepared.value,
        .seq = 4,
        .key = source.key,
        .signature = prepared.signing.signature,
    };
    const resolved = try resolved_from_item(&source, found);
    try std.testing.expectEqualSlices(u8, &info_hash, &resolved.info_hash);
    try std.testing.expectEqual(@as(i64, 4), resolved.seq);
    const timing: driver.Timing = .{ .deadline_ms = 0, .timeout_ms = 1 };
    const republished = try republish_options(&source, found, timing);
    try std.testing.expectEqual(@as(i64, 4), republished.signing.?.seq);
    var forged = found;
    forged.seq = 5;
    try std.testing.expectError(error.DhtItemSignatureInvalid, resolved_from_item(&source, forged));
    const other = try Source.init(@splat(1), "feed");
    try std.testing.expectError(error.DhtItemSignatureInvalid, resolved_from_item(&other, found));
    try std.testing.expectError(error.PublisherKeyMismatch, publication(.{
        .key_pair = key_pair,
        .source = &other,
        .info_hash = info_hash,
        .seq = 1,
    }));
    var immutable = found;
    immutable.key = null;
    try std.testing.expectError(error.DhtItemKindMismatch, resolved_from_item(&source, immutable));
    const long_salt: [mutable_item.salt_bytes_max + 1]u8 = @splat('s');
    try std.testing.expectError(error.DhtItemSaltTooLarge, Source.init(source.key, &long_salt));
}

test "BEP46 polling: sequence comparison distinguishes updates from republication" {
    const first: Resolved = .{ .info_hash = @splat(1), .seq = 3 };
    try std.testing.expectEqual(Update{ .changed = first }, compare(null, first));
    try std.testing.expectEqual(Update.unchanged, compare(first, first));
    const stale: Resolved = .{ .info_hash = @splat(2), .seq = 2 };
    try std.testing.expectEqual(Update.unchanged, compare(first, stale));
    const same: Resolved = .{ .info_hash = @splat(1), .seq = 9 };
    try std.testing.expectEqual(Update{ .republished = 9 }, compare(first, same));
    const newer: Resolved = .{ .info_hash = @splat(2), .seq = 4 };
    try std.testing.expectEqual(Update{ .changed = newer }, compare(first, newer));
    try std.testing.expectEqual(@as(i64, 1), try next_seq(null));
    const item: item_lookup.Item = .{ .value = "", .seq = 7, .key = null, .signature = null };
    try std.testing.expectEqual(@as(i64, 8), try next_seq(item));
    var exhausted = item;
    exhausted.seq = std.math.maxInt(i64);
    try std.testing.expectError(error.DhtItemSequenceExhausted, next_seq(exhausted));
}

const test_timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
const test_node_id: [20]u8 = @splat(0x44);

fn serve_mutable(io: Io, socket: Io.net.Socket, prepared: *const Publication) !void {
    try serve_once(io, socket, prepared, true);
    try serve_once(io, socket, prepared, false);
}

fn serve_once(io: Io, socket: Io.net.Socket, prepared: *const Publication, full: bool) !void {
    var bytes: [1500]u8 = undefined;
    const request = try socket.receiveTimeout(io, &bytes, test_timeout);
    var nodes: [64]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(request.data, &nodes, .{});
    const transaction_index = tree.get(tree.root_index, "t") orelse return error.TestUnexpected;
    const transaction = tree.bytes(tree.get_node(transaction_index).?.data.string).?;
    var response: [1500]u8 = undefined;
    var writer: Io.Writer = .fixed(&response);
    try writer.writeAll("d1:rd2:id20:" ++ test_node_id);
    if (full) {
        try writer.writeAll("1:k32:");
        try writer.writeAll(&prepared.signing.key);
    }
    try writer.print("5:nodes0:3:seqi{d}e", .{prepared.signing.seq});
    if (full) {
        try writer.writeAll("3:sig64:");
        try writer.writeAll(&prepared.signing.signature);
    }
    try writer.writeAll("5:token3:abc");
    if (full) {
        try writer.writeAll("1:v");
        try writer.writeAll(&prepared.value);
    }
    try writer.print("e1:t{d}:", .{transaction.len});
    try writer.writeAll(transaction);
    try writer.writeAll("1:y1:re");
    try socket.sendTimeout(io, &request.from, writer.buffered(), test_timeout);
}

test "BEP46 resolution: scripted DHT node returns the latest signed info hash" {
    const io = testing_io;
    const key_pair = try Ed25519.KeyPair.generateDeterministic(@splat(11));
    const source = try Source.init(key_pair.public_key.toBytes(), "");
    const prepared = try publication(.{
        .key_pair = key_pair,
        .source = &source,
        .info_hash = @splat(0x5c),
        .seq = 2,
    });
    const server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer server.close(io);
    var future = try io.concurrent(serve_mutable, .{ io, server, &prepared });
    defer future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(item_lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    const resolved = try resolve(io, .{
        .node_id = @splat(0x12),
        .source = &source,
        .seeds = .{ .bootstrap = server.address },
        .timing = .{ .deadline_ms = driver.now_ms(io) + 3000, .timeout_ms = 1000 },
    }, workspace);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(0x5c)), &resolved.info_hash);
    try std.testing.expectEqual(@as(i64, 2), resolved.seq);
    const update = try poll(io, .{
        .node_id = @splat(0x12),
        .source = &source,
        .current = resolved,
        .seeds = .{ .bootstrap = server.address },
        .timing = .{ .deadline_ms = driver.now_ms(io) + 3000, .timeout_ms = 1000 },
    }, workspace);
    try std.testing.expectEqual(Update.unchanged, update);
    try future.await(io);
}
