const std = @import("std");
const bencode = @import("../bencode.zig");
const wire = @import("message.zig");
const extension = @import("extension.zig");
const metadata = @import("metadata.zig");

pub const local_id = 1;
pub const responses_factor = 4;
pub const output_bytes_max = metadata.header_bytes_max + metadata.block_bytes;
pub const metadata_bytes_limit = metadata.metadata_bytes_limit;

pub const Buffers = struct { nodes: []bencode.Node, output: []u8 };

pub const Service = struct {
    pex_id: u8 = 0,
    holepunch_id: u8 = 0,
    request_queue_max: ?u16 = null,
    upload_only: bool = false,
    source: []const u8,
    requests_remaining: u32,
    remote: extension.State = .{},
    client_version: extension.ClientVersion = .{},

    pub fn init(source: []const u8, hash: [20]u8, nodes: []bencode.Node) !Service {
        if (source.len == 0 or source.len > metadata.metadata_bytes_limit) {
            return error.InvalidMetadataSize;
        }
        var actual: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(source, &actual, .{});
        if (!std.mem.eql(u8, &hash, &actual)) return error.HashMismatch;
        return init_authenticated(source, nodes);
    }

    pub fn init_v2(source: []const u8, hash: [32]u8, nodes: []bencode.Node) !Service {
        if (source.len == 0 or source.len > metadata.metadata_bytes_limit) {
            return error.InvalidMetadataSize;
        }
        var actual: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(source, &actual, .{});
        if (!std.mem.eql(u8, &hash, &actual)) return error.HashMismatch;
        return init_authenticated(source, nodes);
    }

    fn init_authenticated(source: []const u8, nodes: []bencode.Node) !Service {
        const tree = try bencode.parse_with_buffer(source, nodes, .{
            .dict_keys_max = bencode.dict_keys_limit,
        });
        const root = tree.root() orelse return error.InvalidMetadata;
        if (root.data != .dict) return error.InvalidMetadata;
        return .{
            .source = source,
            .requests_remaining = requests_budget(source.len),
        };
    }

    pub fn handshake(self: Service, output: []u8) ![]const u8 {
        return extension.encode_handshake(.{
            .request_queue_max = self.request_queue_max,
            .metadata_id = local_id,
            .pex_id = self.pex_id,
            .holepunch_id = self.holepunch_id,
            .metadata_size = @intCast(self.source.len),
            .upload_only = self.upload_only,
            .client_version = self.client_version.text(),
        }, output);
    }

    pub fn receive(self: *Service, message: wire.Extended, buffers: Buffers) !?wire.Extended {
        if (message.id == 0) {
            try self.remote.apply(message.payload, buffers.nodes);
            return null;
        }
        if (message.id != local_id) return null;
        return answer(.{
            .source = self.source,
            .remote_id = self.remote.metadata_id,
            .payload = message.payload,
            .requests_remaining = &self.requests_remaining,
        }, buffers);
    }
};

pub const Request = struct {
    source: []const u8,
    remote_id: u8,
    payload: []const u8,
    requests_remaining: *u32,
};

pub fn requests_budget(source_len: usize) u32 {
    std.debug.assert(source_len <= metadata.metadata_bytes_limit);
    return responses_factor * metadata.block_count(@intCast(source_len));
}

pub fn answer(request: Request, buffers: Buffers) !?wire.Extended {
    std.debug.assert(request.source.len <= metadata.metadata_bytes_limit);
    const decoded = try metadata.decode(request.payload, buffers.nodes);
    if (decoded != .request) return null;
    if (request.remote_id == 0) return error.MetadataNotNegotiated;
    const piece = decoded.request;
    const size: u32 = @intCast(request.source.len);
    var response = metadata.Message{ .reject = piece };
    if (request.requests_remaining.* != 0 and piece < metadata.block_count(size)) {
        const start = piece * metadata.block_bytes;
        response = .{ .data = .{
            .piece = piece,
            .total_size = size,
            .block = request.source[start..@min(request.source.len, start + metadata.block_bytes)],
        } };
    }
    const payload = try metadata.encode(response, buffers.output);
    request.requests_remaining.* -|= 1;
    return .{ .id = request.remote_id, .payload = payload };
}

test "metadata service: verified source direction updates and bounded repeat requests" {
    var nodes: [32]bencode.Node = undefined;
    var output: [256]u8 = undefined;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("de", &hash, .{});
    var service = try Service.init("de", hash, &nodes);
    const buffers = Buffers{ .nodes = &nodes, .output = &output };
    var advertised: extension.State = .{};
    try advertised.apply(try service.handshake(&output), &nodes);
    try std.testing.expectEqual(@as(u8, local_id), advertised.metadata_id);
    try std.testing.expectEqual(@as(?u32, 2), advertised.metadata_size);
    try std.testing.expect(!advertised.upload_only);
    service.upload_only = true;
    try advertised.apply(try service.handshake(&output), &nodes);
    try std.testing.expect(advertised.upload_only);
    const request = wire.Extended{ .id = local_id, .payload = "d8:msg_typei0e5:piecei0ee" };
    try std.testing.expectError(error.MetadataNotNegotiated, service.receive(request, buffers));
    _ = try service.receive(.{ .id = 0, .payload = "d1:md11:ut_metadatai7eee" }, buffers);
    for (0..responses_factor) |index| {
        if (index == 1) {
            _ = try service.receive(.{ .id = 0, .payload = "d1:md11:ut_metadatai9eee" }, buffers);
        }
        const response = (try service.receive(request, buffers)).?;
        try std.testing.expectEqual(@as(u8, if (index == 0) 7 else 9), response.id);
        const decoded = try metadata.decode(response.payload, &nodes);
        try std.testing.expectEqualStrings("de", decoded.data.block);
    }
    const rejected = (try service.receive(request, buffers)).?;
    try std.testing.expect((try metadata.decode(rejected.payload, &nodes)) == .reject);
    try std.testing.expectEqual(@as(u32, 0), service.requests_remaining);
    _ = try service.receive(.{ .id = 0, .payload = "d1:md11:ut_metadatai0eee" }, buffers);
    try std.testing.expectError(error.MetadataNotNegotiated, service.receive(request, buffers));
}

test "metadata service: constructor and capacity errors cannot expose unverified bytes" {
    var nodes: [16]bencode.Node = undefined;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("le", &hash, .{});
    try std.testing.expectError(error.InvalidMetadata, Service.init("le", hash, &nodes));
    try std.testing.expectError(error.HashMismatch, Service.init("de", hash, &nodes));
    try std.testing.expectError(error.InvalidMetadataSize, Service.init("", hash, &nodes));
    std.crypto.hash.Sha1.hash("de", &hash, .{});
    var service = try Service.init("de", hash, &nodes);
    var output: [1]u8 = undefined;
    const buffers = Buffers{ .nodes = &nodes, .output = &output };
    _ = try service.receive(.{ .id = 0, .payload = "d1:md11:ut_metadatai7eee" }, buffers);
    try std.testing.expectError(error.BufferTooSmall, service.receive(.{
        .id = local_id,
        .payload = "d8:msg_typei0e5:piecei0ee",
    }, buffers));
    try std.testing.expectEqual(@as(u32, responses_factor), service.requests_remaining);
    const unknown = wire.Extended{ .id = 99, .payload = "invalid" };
    try std.testing.expect((try service.receive(unknown, buffers)) == null);
}

test "metadata service: block boundaries final tail and out of range rejection" {
    var source: [metadata.block_bytes + 128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source);
    try writer.print("d1:x{d}:", .{metadata.block_bytes + 7});
    try writer.splatByteAll(0, metadata.block_bytes + 7);
    try writer.writeByte('e');
    const bytes = writer.buffered();
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(bytes, &hash, .{});
    var nodes: [32]bencode.Node = undefined;
    var output: [output_bytes_max]u8 = undefined;
    var service = try Service.init(bytes, hash, &nodes);
    const buffers = Buffers{ .nodes = &nodes, .output = &output };
    _ = try service.receive(.{ .id = 0, .payload = "d1:md11:ut_metadatai7eee" }, buffers);
    var request: [128]u8 = undefined;
    for ([_]u32{ 0, 1, 2, std.math.maxInt(u32) }) |piece| {
        const reply = (try service.receive(.{
            .id = local_id,
            .payload = try metadata.encode(.{ .request = piece }, &request),
        }, buffers)).?;
        const message = try metadata.decode(reply.payload, &nodes);
        if (piece < 2) {
            const start = piece * metadata.block_bytes;
            try std.testing.expectEqualSlices(
                u8,
                bytes[start..@min(bytes.len, start + metadata.block_bytes)],
                message.data.block,
            );
        } else {
            try std.testing.expectEqual(piece, message.reject);
        }
    }
}

test "metadata service: fuzz bounded negotiated request streams" {
    try std.testing.fuzz({}, fuzz_service, .{});
}

fn fuzz_service(_: void, smith: *std.testing.Smith) !void {
    var nodes: [64]bencode.Node = undefined;
    var output: [256]u8 = undefined;
    var source: [128]u8 = undefined;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("de", &hash, .{});
    var hash_v2: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("de", &hash_v2, .{});
    var service = if (smith.value(bool))
        try Service.init_v2("de", hash_v2, &nodes)
    else
        try Service.init("de", hash, &nodes);
    for (0..32) |_| {
        var message = wire.Extended{ .id = 0, .payload = &.{} };
        switch (smith.index(3)) {
            0 => message.payload = try extension.encode_handshake(.{
                .metadata_id = smith.value(u8),
            }, &source),
            1 => {
                message.id = local_id;
                message.payload = try metadata.encode(.{
                    .request = @intCast(smith.index(4)),
                }, &source);
            },
            else => {
                message.id = smith.value(u8);
                const bytes = source[0..smith.index(source.len + 1)];
                for (bytes) |*byte| byte.* = smith.value(u8);
                message.payload = bytes;
            },
        }
        const before = service;
        const response = service.receive(message, .{
            .nodes = &nodes,
            .output = output[0..smith.index(output.len + 1)],
        }) catch {
            try std.testing.expectEqualDeep(before, service);
            continue;
        };
        try std.testing.expect(service.requests_remaining <= before.requests_remaining);
        if (response) |reply| {
            try std.testing.expectEqual(service.remote.metadata_id, reply.id);
            try std.testing.expect(reply.id != 0);
            const parsed = try metadata.decode(reply.payload, &nodes);
            if (parsed == .data) try std.testing.expectEqualStrings("de", parsed.data.block);
        }
    }
}

test "metadata service: v2 authenticates all hash bytes and retains bounded response state" {
    var nodes: [16]bencode.Node = undefined;
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("de", &hash, .{});
    var service = try Service.init_v2("de", hash, &nodes);
    try std.testing.expectEqual(@as(u32, responses_factor), service.requests_remaining);
    var output: [256]u8 = undefined;
    const buffers = Buffers{ .nodes = &nodes, .output = &output };
    _ = try service.receive(.{ .id = 0, .payload = "d1:md11:ut_metadatai7eee" }, buffers);
    const response = (try service.receive(.{
        .id = local_id,
        .payload = "d8:msg_typei0e5:piecei0ee",
    }, buffers)).?;
    try std.testing.expectEqual(@as(u8, 7), response.id);
    const decoded = try metadata.decode(response.payload, &nodes);
    try std.testing.expectEqualStrings("de", decoded.data.block);
    try std.testing.expectEqual(@as(u32, responses_factor - 1), service.requests_remaining);
    hash[31] ^= 1;
    try std.testing.expectError(error.HashMismatch, Service.init_v2("de", hash, &nodes));
    try std.testing.expectError(error.InvalidMetadataSize, Service.init_v2("", hash, &nodes));
    std.crypto.hash.sha2.Sha256.hash("le", &hash, .{});
    try std.testing.expectError(error.InvalidMetadata, Service.init_v2("le", hash, &nodes));
}

test "metadata service: handshake advertises ut_holepunch when a relay id is set" {
    var nodes: [32]bencode.Node = undefined;
    const source = "d4:name1:xe";
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source, &hash, .{});
    var service = try Service.init(source, hash, &nodes);
    var output: [256]u8 = undefined;
    const plain = try service.handshake(&output);
    try std.testing.expect(std.mem.indexOf(u8, plain, "ut_holepunch") == null);
    service.pex_id = 2;
    service.holepunch_id = 4;
    const advertised = try service.handshake(&output);
    var state: extension.State = .{};
    try state.apply(advertised, &nodes);
    try std.testing.expectEqual(@as(u8, 4), state.holepunch_id);
    try std.testing.expectEqual(@as(u8, 2), state.pex_id);
}
