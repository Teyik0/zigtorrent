const std = @import("std");
const bencode = @import("../bencode.zig");
const Sha1 = std.crypto.hash.Sha1;

pub const hash_bytes_len = 20;
pub const Hash = [hash_bytes_len]u8;
pub const height_max: u32 = 24;
pub const leaves_max: u32 = 1 << height_max;
pub const proof_entries_max: u32 = height_max + 2;
pub const filler_hash: Hash = @splat(0);

pub const ProofEntry = struct { node_index: u32, hash: Hash };

pub const Info = struct {
    root_hash: bencode.Span,
    piece_length_bytes: u64,
    length_bytes: u64,
    piece_count: u32,
    info_hash: Hash,
};

pub const VerifyOptions = struct {
    root_hash: Hash,
    piece_count: u32,
    piece_index: u32,
    piece_hash: Hash,
    proof: []const ProofEntry,
};

pub fn leaf_count(piece_count: u32) !u32 {
    if (piece_count == 0) return error.InvalidPieceCount;
    if (piece_count > leaves_max) return error.TooManyPieces;
    return std.math.ceilPowerOfTwo(u32, piece_count) catch error.TooManyPieces;
}

pub fn tree_nodes_count(piece_count: u32) !u32 {
    return 2 * try leaf_count(piece_count) - 1;
}

pub fn build_tree(piece_hashes: []const u8, tree: []Hash) ![]const Hash {
    if (piece_hashes.len % hash_bytes_len != 0) return error.InvalidPieces;
    const pieces = std.math.cast(u32, piece_hashes.len / hash_bytes_len) orelse
        return error.TooManyPieces;
    const leaves = try leaf_count(pieces);
    const count = 2 * leaves - 1;
    if (tree.len < count) return error.BufferTooSmall;
    for (0..leaves) |leaf| {
        tree[leaves - 1 + leaf] = if (leaf < pieces)
            piece_hashes[leaf * hash_bytes_len ..][0..hash_bytes_len].*
        else
            filler_hash;
    }
    var index: usize = leaves - 1;
    while (index > 0) {
        index -= 1;
        tree[index] = parent_hash(tree[2 * index + 1], tree[2 * index + 2]);
    }
    return tree[0..count];
}

pub fn root(piece_hashes: []const u8, tree: []Hash) !Hash {
    return (try build_tree(piece_hashes, tree))[0];
}

pub fn build_proof(
    tree: []const Hash,
    piece_count: u32,
    piece_index: u32,
    output: []ProofEntry,
) ![]const ProofEntry {
    const leaves = try leaf_count(piece_count);
    if (tree.len != 2 * leaves - 1) return error.InvalidTree;
    if (piece_index >= piece_count) return error.InvalidPieceIndex;
    var node = leaves - 1 + piece_index;
    var count: usize = 0;
    if (output.len == 0) return error.BufferTooSmall;
    output[0] = .{ .node_index = node, .hash = tree[node] };
    count = 1;
    while (node != 0) {
        const sibling = sibling_index(node);
        if (count == output.len) return error.BufferTooSmall;
        output[count] = .{ .node_index = sibling, .hash = tree[sibling] };
        count += 1;
        node = (node - 1) / 2;
    }
    if (count == output.len) return error.BufferTooSmall;
    output[count] = .{ .node_index = 0, .hash = tree[0] };
    return output[0 .. count + 1];
}

pub fn verify_piece(options: VerifyOptions) !void {
    const leaves = try leaf_count(options.piece_count);
    if (options.piece_index >= options.piece_count) return error.InvalidPieceIndex;
    try validate_proof(options.proof, 2 * leaves - 1);
    var node = leaves - 1 + options.piece_index;
    var current = options.piece_hash;
    if (find(options.proof, node)) |own| {
        if (!std.mem.eql(u8, &own, &current)) return error.MerkleRootMismatch;
    }
    var used: u32 = @intFromBool(find(options.proof, node) != null);
    while (node != 0) {
        const sibling = find(options.proof, sibling_index(node)) orelse
            return error.MissingProofHash;
        used += 1;
        current = if (node % 2 == 1)
            parent_hash(current, sibling)
        else
            parent_hash(sibling, current);
        node = (node - 1) / 2;
    }
    if (find(options.proof, 0)) |claimed| {
        used += 1;
        if (!std.mem.eql(u8, &claimed, &options.root_hash)) return error.MerkleRootMismatch;
    }
    if (used != options.proof.len) return error.InvalidProofNode;
    if (!std.mem.eql(u8, &current, &options.root_hash)) return error.MerkleRootMismatch;
}

fn validate_proof(proof: []const ProofEntry, nodes_count: u32) !void {
    if (proof.len > proof_entries_max) return error.TooManyProofEntries;
    for (proof, 0..) |entry, index| {
        if (entry.node_index >= nodes_count) return error.InvalidProofNode;
        for (proof[0..index]) |previous| {
            if (previous.node_index == entry.node_index) return error.DuplicateProofNode;
        }
    }
}

fn find(proof: []const ProofEntry, node_index: u32) ?Hash {
    for (proof) |entry| if (entry.node_index == node_index) return entry.hash;
    return null;
}

fn sibling_index(node: u32) u32 {
    return if (node % 2 == 1) node + 1 else node - 1;
}

fn parent_hash(left: Hash, right: Hash) Hash {
    var hasher = Sha1.init(.{});
    hasher.update(&left);
    hasher.update(&right);
    var output: Hash = undefined;
    hasher.final(&output);
    return output;
}

pub fn parse_hash_list(
    source: []const u8,
    nodes: []bencode.Node,
    output: []ProofEntry,
) ![]const ProofEntry {
    const tree = try bencode.parse_with_buffer(source, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const list = tree.root() orelse return error.InvalidHashList;
    if (list.data != .list) return error.InvalidHashList;
    if (list.child_count > proof_entries_max) return error.TooManyProofEntries;
    if (list.child_count > output.len) return error.BufferTooSmall;
    var current = list.first_child;
    for (0..list.child_count) |index| {
        const pair = tree.get_node(current) orelse return error.InvalidHashList;
        if (pair.data != .list or pair.child_count != 2) return error.InvalidHashList;
        const offset = tree.get_node(pair.first_child) orelse return error.InvalidHashList;
        const hash = tree.get_node(offset.next_sibling) orelse return error.InvalidHashList;
        if (offset.data != .integer or hash.data != .string) return error.InvalidHashList;
        const node_index = std.math.cast(u32, offset.data.integer) orelse
            return error.InvalidProofNode;
        const bytes = tree.bytes(hash.data.string) orelse return error.InvalidHashList;
        if (bytes.len != hash_bytes_len) return error.InvalidHashList;
        output[index] = .{ .node_index = node_index, .hash = bytes[0..hash_bytes_len].* };
        current = pair.next_sibling;
    }
    return output[0..list.child_count];
}

pub fn detect(source: []const u8, nodes: []bencode.Node) !?Info {
    const tree = try bencode.parse_with_buffer(source, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const top = tree.root() orelse return error.InvalidMetainfo;
    if (top.data != .dict) return error.InvalidMetainfo;
    const info_index = tree.get(tree.root_index, "info") orelse return error.MissingField;
    const info = tree.get_node(info_index) orelse return error.InvalidMetainfo;
    if (info.data != .dict) return error.InvalidMetainfo;
    const root_index = tree.get(info_index, "root hash") orelse return null;
    if (tree.get(info_index, "pieces") != null) return error.AmbiguousPieceHashes;
    const root_node = tree.get_node(root_index) orelse return error.InvalidMetainfo;
    if (root_node.data != .string) return error.InvalidFieldType;
    const root_span = root_node.data.string;
    if (root_span.end - root_span.start != hash_bytes_len) return error.InvalidRootHash;
    const piece_length = try integer(tree, info_index, "piece length");
    if (piece_length <= 0) return error.InvalidPieceLength;
    const length_bytes = try total_length(tree, info_index);
    const piece_length_bytes: u64 = @intCast(piece_length);
    const pieces = length_bytes / piece_length_bytes +
        @intFromBool(length_bytes % piece_length_bytes != 0);
    if (pieces == 0 or pieces > leaves_max) return error.InvalidPieceCount;
    var info_hash: Hash = undefined;
    Sha1.hash(tree.bytes(info.raw) orelse return error.InvalidMetainfo, &info_hash, .{});
    return .{
        .root_hash = root_span,
        .piece_length_bytes = piece_length_bytes,
        .length_bytes = length_bytes,
        .piece_count = @intCast(pieces),
        .info_hash = info_hash,
    };
}

fn integer(tree: bencode.Tree, dict: bencode.NodeIndex, key: []const u8) !i64 {
    const index = tree.get(dict, key) orelse return error.MissingField;
    const node = tree.get_node(index) orelse return error.InvalidMetainfo;
    if (node.data != .integer) return error.InvalidFieldType;
    return node.data.integer;
}

fn total_length(tree: bencode.Tree, info_index: bencode.NodeIndex) !u64 {
    const files_index = tree.get(info_index, "files") orelse {
        const length = try integer(tree, info_index, "length");
        if (length < 0) return error.InvalidLength;
        return @intCast(length);
    };
    if (tree.get(info_index, "length") != null) return error.InvalidFileMode;
    const files = tree.get_node(files_index) orelse return error.InvalidMetainfo;
    if (files.data != .list or files.child_count == 0) return error.InvalidFileMode;
    var total: u64 = 0;
    var current = files.first_child;
    for (0..files.child_count) |_| {
        const file = tree.get_node(current) orelse return error.InvalidMetainfo;
        const length = try integer(tree, current, "length");
        if (length < 0) return error.InvalidLength;
        total = std.math.add(u64, total, @intCast(length)) catch return error.Overflow;
        current = file.next_sibling;
    }
    return total;
}

fn test_hashes(comptime count: usize) [count * hash_bytes_len]u8 {
    var hashes: [count * hash_bytes_len]u8 = undefined;
    for (0..count) |index| {
        const data = [_]u8{@intCast(index)};
        Sha1.hash(&data, hashes[index * hash_bytes_len ..][0..hash_bytes_len], .{});
    }
    return hashes;
}

test "merkle v1: tree uses breadth first offsets and zero filler leaves" {
    const hashes = test_hashes(3);
    var tree: [7]Hash = undefined;
    const nodes = try build_tree(&hashes, &tree);
    try std.testing.expectEqual(@as(usize, 7), nodes.len);
    try std.testing.expectEqualSlices(u8, &filler_hash, &nodes[6]);
    const left = parent_hash(hashes[0..20].*, hashes[20..40].*);
    const right = parent_hash(hashes[40..60].*, filler_hash);
    const expected = parent_hash(left, right);
    try std.testing.expectEqualSlices(u8, &expected, &nodes[0]);
    var single: [1]Hash = undefined;
    try std.testing.expectEqualSlices(u8, hashes[0..20], &try root(hashes[0..20], &single));
    try std.testing.expectError(error.BufferTooSmall, build_tree(&hashes, tree[0..6]));
    try std.testing.expectError(error.InvalidPieceCount, build_tree("", &tree));
    try std.testing.expectError(error.InvalidPieces, build_tree(hashes[0..19], &tree));
}

test "merkle v1: every piece verifies with sibling and uncle hashes up to the root" {
    const hashes = test_hashes(5);
    var tree: [15]Hash = undefined;
    const nodes = try build_tree(&hashes, &tree);
    for (0..5) |index| {
        var proof_buffer: [proof_entries_max]ProofEntry = undefined;
        const proof = try build_proof(nodes, 5, @intCast(index), &proof_buffer);
        try std.testing.expectEqual(@as(usize, 5), proof.len);
        const options: VerifyOptions = .{
            .root_hash = nodes[0],
            .piece_count = 5,
            .piece_index = @intCast(index),
            .piece_hash = hashes[index * 20 ..][0..20].*,
            .proof = proof,
        };
        try verify_piece(options);
        try verify_piece(.{
            .root_hash = options.root_hash,
            .piece_count = 5,
            .piece_index = options.piece_index,
            .piece_hash = options.piece_hash,
            .proof = proof[1 .. proof.len - 1],
        });
        var tampered = options;
        tampered.piece_hash[0] ^= 1;
        try std.testing.expectError(error.MerkleRootMismatch, verify_piece(tampered));
        tampered = options;
        tampered.proof = proof[0 .. proof.len - 2];
        try std.testing.expectError(error.MissingProofHash, verify_piece(tampered));
    }
}

test "merkle v1: hostile proofs reject duplicates foreign nodes and wrong indices" {
    const hashes = test_hashes(4);
    var tree: [7]Hash = undefined;
    const nodes = try build_tree(&hashes, &tree);
    var proof_buffer: [proof_entries_max]ProofEntry = undefined;
    const proof = try build_proof(nodes, 4, 1, &proof_buffer);
    var hostile: [8]ProofEntry = undefined;
    @memcpy(hostile[0..proof.len], proof);
    hostile[proof.len] = proof[1];
    var options: VerifyOptions = .{
        .root_hash = nodes[0],
        .piece_count = 4,
        .piece_index = 1,
        .piece_hash = hashes[20..40].*,
        .proof = hostile[0 .. proof.len + 1],
    };
    try std.testing.expectError(error.DuplicateProofNode, verify_piece(options));
    hostile[proof.len] = .{ .node_index = 6, .hash = nodes[6] };
    try std.testing.expectError(error.InvalidProofNode, verify_piece(options));
    hostile[proof.len] = .{ .node_index = 7, .hash = nodes[6] };
    try std.testing.expectError(error.InvalidProofNode, verify_piece(options));
    options.proof = proof;
    options.piece_index = 4;
    try std.testing.expectError(error.InvalidPieceIndex, verify_piece(options));
    options.piece_index = 2;
    try std.testing.expectError(error.MissingProofHash, verify_piece(options));
    var forged = proof_buffer;
    forged[proof.len - 1].hash[0] ^= 1;
    options.piece_index = 1;
    options.proof = forged[0..proof.len];
    try std.testing.expectError(error.MerkleRootMismatch, verify_piece(options));
}

test "merkle v1: bencoded hash lists decode bounded offset hash pairs" {
    var hashes = test_hashes(2);
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try writer.writeAll("lli2e20:");
    try writer.writeAll(hashes[20..40]);
    try writer.writeAll("eli1e20:");
    try writer.writeAll(hashes[0..20]);
    try writer.writeAll("ee");
    var nodes: [16]bencode.Node = undefined;
    var entries: [4]ProofEntry = undefined;
    const proof = try parse_hash_list(writer.buffered(), &nodes, &entries);
    try std.testing.expectEqual(@as(usize, 2), proof.len);
    try std.testing.expectEqual(@as(u32, 2), proof[0].node_index);
    try std.testing.expectEqualSlices(u8, hashes[0..20], &proof[1].hash);
    var tree: [3]Hash = undefined;
    try verify_piece(.{
        .root_hash = try root(&hashes, &tree),
        .piece_count = 2,
        .piece_index = 1,
        .piece_hash = hashes[20..40].*,
        .proof = proof,
    });
    for ([_][]const u8{ "li1ee", "lli1ei2eee", "lli-1e1:aee", "lli1e3:abcee", "de" }) |bad| {
        if (parse_hash_list(bad, &nodes, &entries)) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    try std.testing.expectError(error.BufferTooSmall, parse_hash_list(
        writer.buffered(),
        &nodes,
        entries[0..1],
    ));
    hashes[0] ^= 1;
}

test "merkle v1: detection reads root hash geometry and rejects ambiguous layouts" {
    var nodes: [32]bencode.Node = undefined;
    const source = "d4:infod6:lengthi9e4:name1:a12:piece lengthi4e" ++
        "9:root hash20:aaaaaaaaaaaaaaaaaaaaee";
    const info = (try detect(source, &nodes)).?;
    try std.testing.expectEqual(@as(u32, 3), info.piece_count);
    try std.testing.expectEqual(@as(u64, 9), info.length_bytes);
    const root_hash = source[info.root_hash.start..][0..20];
    try std.testing.expectEqualStrings("aaaaaaaaaaaaaaaaaaaa", root_hash);
    const plain = "d4:infod6:lengthi0e4:name1:a12:piece lengthi4e6:pieces0:ee";
    try std.testing.expect((try detect(plain, &nodes)) == null);
    try std.testing.expectError(error.AmbiguousPieceHashes, detect(
        "d4:infod6:lengthi1e12:piece lengthi4e6:pieces20:aaaaaaaaaaaaaaaaaaaa" ++
            "9:root hash20:aaaaaaaaaaaaaaaaaaaaee",
        &nodes,
    ));
    try std.testing.expectError(error.InvalidRootHash, detect(
        "d4:infod6:lengthi1e12:piece lengthi4e9:root hash2:aaee",
        &nodes,
    ));
    try std.testing.expectError(error.InvalidPieceCount, detect(
        "d4:infod6:lengthi0e12:piece lengthi4e9:root hash20:aaaaaaaaaaaaaaaaaaaaee",
        &nodes,
    ));
    const multi = "d4:infod5:filesld6:lengthi3eed6:lengthi6eee12:piece lengthi4e" ++
        "9:root hash20:aaaaaaaaaaaaaaaaaaaaee";
    try std.testing.expectEqual(@as(u32, 3), (try detect(multi, &nodes)).?.piece_count);
}

test "merkle v1: leaf counts are powers of two within the declared height" {
    try std.testing.expectEqual(@as(u32, 1), try leaf_count(1));
    try std.testing.expectEqual(@as(u32, 4), try leaf_count(3));
    try std.testing.expectEqual(@as(u32, 1024), try leaf_count(1000));
    try std.testing.expectEqual(leaves_max, try leaf_count(leaves_max));
    try std.testing.expectError(error.TooManyPieces, leaf_count(leaves_max + 1));
    try std.testing.expectEqual(@as(u32, 7), try tree_nodes_count(3));
}
