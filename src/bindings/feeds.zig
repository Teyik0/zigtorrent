const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo.zig");
const signing = @import("../torrent/signing.zig");
const certificate = @import("../crypto/certificate.zig");
const feed_update = @import("../torrent/feed_update.zig");
const rss = @import("../feed/rss.zig");
const subscriptions = @import("feed_subscriptions.zig");

pub const operation_subscribe = 76;
pub const operation_accept_feed = 77;
pub const operation_unsubscribe = 78;
pub const operation_update_url = 80;
pub const operation_evaluate_update = 81;
pub const operation_parse_rss = 82;
pub const operation_first = operation_subscribe;
pub const operation_last = operation_parse_rss;
pub const request_header_bytes = 64;
pub const payload_bytes_max = 1024 * 1024;
pub const originator_bytes_max = certificate.bytes_max;
pub const request_bytes_max = request_header_bytes + originator_bytes_max + payload_bytes_max;
pub const update_header_bytes = 56;
pub const evaluate_header_bytes = 56;
pub const rss_header_bytes = 40;
pub const rss_item_header_bytes = 84;
pub const nodes_max = 65536;
pub const files_max = 4096;
pub const paths_max = 16384;
pub const signature_entries_max = 64;

pub const Command = struct {
    operation: u32,
    session: u32,
    payload: []const u8,
    originator: []const u8 = "",
    info_hash: [20]u8 = @splat(0),
    status: u16 = 0,
    now_sec: u64 = 0,
    subscription: u32 = 0,
};

const Workspace = struct {
    nodes: [nodes_max]bencode.Node = undefined,
    signature_nodes: [nodes_max]bencode.Node = undefined,
    files: [files_max]metainfo.File = undefined,
    paths: [paths_max]bencode.Span = undefined,
    entries: [signature_entries_max]signing.Entry = undefined,
    items: [rss.items_max]rss.Item = undefined,
    text: [payload_bytes_max]u8 = undefined,
};

var workspace: Workspace = .{};

pub fn decode(bytes: []const u8) !Command {
    if (bytes.len < request_header_bytes or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < operation_first or operation > operation_last)
        return error.InvalidEngineOperation;
    const payload_length: usize = read_u32(bytes, 12);
    const originator_length: usize = read_u32(bytes, 20);
    if (read_u32(bytes, 8) != 0 or read_u32(bytes, 32) != 0) return error.InvalidEngineRequest;
    if (payload_length > payload_bytes_max) return error.InputTooLarge;
    if (originator_length > originator_bytes_max) return error.InvalidOriginator;
    if (bytes.len != request_header_bytes + originator_length + payload_length)
        return error.InvalidEngineRequest;
    if (operation < operation_update_url) return subscriptions.decode(bytes, .{
        .header_bytes = request_header_bytes,
        .payload_length = payload_length,
        .link_length = originator_length,
    });
    const payload_start = request_header_bytes + originator_length;
    const command: Command = .{
        .operation = operation,
        .session = read_u32(bytes, 36),
        .payload = bytes[payload_start..],
        .originator = bytes[request_header_bytes..payload_start],
        .info_hash = bytes[40..60].*,
        .status = std.math.cast(u16, read_u32(bytes, 16)) orelse
            return error.InvalidEngineRequest,
        .now_sec = std.mem.readInt(u64, bytes[24..32], .little),
    };
    if (operation != operation_evaluate_update) try validate_plain(bytes, command);
    return command;
}

fn validate_plain(bytes: []const u8, command: Command) !void {
    if (command.originator.len != 0 or command.status != 0 or command.now_sec != 0 or
        !std.mem.allEqual(u8, bytes[40..64], 0)) return error.InvalidEngineRequest;
}

pub fn execute(command: Command, output: []u8) ![]const u8 {
    if (command.session == 0) return error.InvalidEngineSession;
    return switch (command.operation) {
        operation_subscribe,
        operation_accept_feed,
        operation_unsubscribe,
        => subscriptions.execute(command, output, .{
            .nodes = &workspace.nodes,
            .files = &workspace.files,
            .path_components = &workspace.paths,
        }),
        operation_update_url => encode_update_url(command, output),
        operation_evaluate_update => encode_evaluation(command, output),
        operation_parse_rss => encode_rss(command, output),
        else => error.InvalidEngineOperation,
    };
}

fn encode_update_url(command: Command, output: []u8) ![]const u8 {
    const feed = try feed_update.parse(command.payload, &workspace.nodes);
    const url = feed.update_url orelse "";
    const originator = feed.originator orelse "";
    var request_buffer: [feed_update.url_bytes_max + 64]u8 = undefined;
    const request = if (feed.update_url) |value|
        try feed_update.request_url(value, feed.info_hash, &request_buffer)
    else
        "";
    const length = update_header_bytes + url.len + request.len + originator.len;
    if (output.len < length) return error.OutputTooSmall;
    @memset(output[0..update_header_bytes], 0);
    write_header(output, "ZTF1", command);
    var flags: u32 = 0;
    if (feed.update_url != null) flags |= 1;
    if (feed.originator != null) flags |= 2;
    write_u32(output, 12, flags);
    write_u32(output, 16, @intCast(url.len));
    write_u32(output, 20, @intCast(request.len));
    write_u32(output, 24, @intCast(originator.len));
    @memcpy(output[32..52], &feed.info_hash);
    var cursor: usize = update_header_bytes;
    for ([_][]const u8{ url, request, originator }) |part| cursor = append(output, cursor, part);
    return output[0..cursor];
}

fn encode_evaluation(command: Command, output: []u8) ![]const u8 {
    const outcome = try feed_update.evaluate(
        .{ .status = command.status, .body = command.payload },
        .{
            .info_hash = command.info_hash,
            .originator = if (command.originator.len == 0) null else command.originator,
        },
        .{ .now_sec = command.now_sec },
        .{
            .torrent = .{
                .nodes = &workspace.nodes,
                .files = &workspace.files,
                .path_components = &workspace.paths,
            },
            .signature_nodes = &workspace.signature_nodes,
            .signature_entries = &workspace.entries,
        },
    );
    if (output.len < evaluate_header_bytes) return error.OutputTooSmall;
    @memset(output[0..evaluate_header_bytes], 0);
    write_header(output, "ZTF2", command);
    const update = switch (outcome) {
        .no_update => return finish_evaluation(output, 1),
        .unchanged => return finish_evaluation(output, 2),
        .update => |value| value,
    };
    const signer = update.signer orelse "";
    const next_url = update.next_update_url orelse "";
    const length = evaluate_header_bytes + signer.len + next_url.len;
    if (output.len < length) return error.OutputTooSmall;
    var flags: u32 = 0;
    if (update.automatic) flags |= 1;
    if (update.signer != null) flags |= 2;
    if (update.next_update_url != null) flags |= 4;
    write_u32(output, 12, 3);
    write_u32(output, 16, flags);
    write_u32(output, 20, @intCast(signer.len));
    write_u32(output, 24, @intCast(next_url.len));
    @memcpy(output[32..52], &update.info_hash);
    const cursor = append(output, append(output, evaluate_header_bytes, signer), next_url);
    return output[0..cursor];
}

fn finish_evaluation(output: []u8, outcome: u32) []const u8 {
    write_u32(output, 12, outcome);
    return output[0..evaluate_header_bytes];
}

fn encode_rss(command: Command, output: []u8) ![]const u8 {
    const channel = try rss.parse(command.payload, .{
        .items = &workspace.items,
        .text = workspace.text[0..command.payload.len],
    });
    const header_length = rss_header_bytes + channel.title.len;
    if (output.len < header_length) return error.OutputTooSmall;
    @memset(output[0..rss_header_bytes], 0);
    write_header(output, "ZTF3", command);
    if (channel.ttl_sec) |ttl| {
        write_u32(output, 12, 1);
        write_u32(output, 16, ttl);
    }
    write_u32(output, 20, @intCast(channel.items.len));
    write_u32(output, 28, channel.items_skipped);
    write_u32(output, 32, @intCast(channel.title.len));
    var cursor = append(output, rss_header_bytes, channel.title);
    var encoded: u32 = 0;
    for (channel.items) |item| {
        if (output.len - cursor < item_bytes(item)) break;
        cursor = encode_item(output, cursor, item);
        encoded += 1;
    }
    write_u32(output, 24, encoded);
    return output[0..cursor];
}

fn item_texts(item: rss.Item) [8][]const u8 {
    return .{
        item.title,
        item.guid,
        item.link,
        item.enclosure_url,
        item.media_url,
        item.magnet_uri,
        item.file_name,
        item.torrent_link,
    };
}

fn item_bytes(item: rss.Item) usize {
    var length: usize = rss_item_header_bytes;
    for (item_texts(item)) |text| length += text.len;
    return length;
}

fn encode_item(output: []u8, start: usize, item: rss.Item) usize {
    const header = output[start..][0..rss_item_header_bytes];
    @memset(header, 0);
    var flags: u32 = 0;
    if (item.info_hash) |hash| {
        flags |= 1;
        @memcpy(header[32..52], &hash);
    }
    const sizes = [_]?u64{
        item.enclosure_length_bytes,
        item.media_size_bytes,
        item.content_length_bytes,
    };
    for (sizes, 0..) |size, index| {
        const value = size orelse continue;
        flags |= @as(u32, 2) << @intCast(index);
        std.mem.writeInt(u64, header[8 + index * 8 ..][0..8], value, .little);
    }
    write_u32(header, 0, flags);
    write_u32(header, 4, @backingInt(item.torrent_link_source));
    var cursor = start + rss_item_header_bytes;
    for (item_texts(item), 0..) |text, index| {
        write_u32(header, 52 + index * 4, @intCast(text.len));
        cursor = append(output, cursor, text);
    }
    return cursor;
}

fn write_header(output: []u8, magic: *const [4]u8, command: Command) void {
    @memcpy(output[0..4], magic);
    write_u32(output, 4, command.session);
    write_u32(output, 8, command.operation);
}

fn append(output: []u8, cursor: usize, bytes: []const u8) usize {
    @memcpy(output[cursor..][0..bytes.len], bytes);
    return cursor + bytes.len;
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn test_request(output: []u8, operation: u32, originator: []const u8, payload: []const u8) []u8 {
    const bytes = output[0 .. request_header_bytes + originator.len + payload.len];
    @memset(bytes[0..request_header_bytes], 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, operation);
    write_u32(bytes, 12, @intCast(payload.len));
    write_u32(bytes, 20, @intCast(originator.len));
    write_u32(bytes, 36, 3);
    @memcpy(bytes[request_header_bytes..][0..originator.len], originator);
    @memcpy(bytes[request_header_bytes + originator.len ..], payload);
    return bytes;
}

const test_info = "d6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaa" ++
    "10:update-url18:http://feed.test/ae";
const test_torrent = "d4:info" ++ test_info ++ "e";
const test_other = "d4:infod6:lengthi3e4:name1:b12:piece lengthi16384e" ++
    "6:pieces20:aaaaaaaaaaaaaaaaaaaa10:update-url18:http://feed.test/bee";

test "feed ABI: update url inspection returns the BEP39 request url and info hash" {
    var storage: [512]u8 = undefined;
    var output: [1024]u8 = undefined;
    const command = try decode(test_request(&storage, operation_update_url, "", test_torrent));
    const encoded = try execute(command, &output);
    try std.testing.expectEqualStrings("ZTF1", encoded[0..4]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(encoded, 12));
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(test_info, &hash, .{});
    try std.testing.expectEqualSlices(u8, &hash, encoded[32..52]);
    const url = encoded[update_header_bytes..][0..read_u32(encoded, 16)];
    try std.testing.expectEqualStrings("http://feed.test/a", url);
    const request = encoded[update_header_bytes + url.len ..][0..read_u32(encoded, 20)];
    try std.testing.expect(std.mem.startsWith(u8, request, "http://feed.test/a?info_hash="));
    try std.testing.expectEqual(update_header_bytes + url.len + request.len, encoded.len);
    try std.testing.expectError(error.OutputTooSmall, execute(command, output[0..60]));
    const hidden = test_request(&storage, operation_update_url, "", test_torrent);
    write_u32(hidden, 16, 200);
    try std.testing.expectError(error.InvalidEngineRequest, decode(hidden));
    write_u32(hidden, 16, 0);
    write_u32(hidden, 12, payload_bytes_max + 1);
    try std.testing.expectError(error.InputTooLarge, decode(hidden));
    write_u32(hidden, 12, test_torrent.len - 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(hidden));
    write_u32(hidden, 4, operation_last + 1);
    try std.testing.expectError(error.InvalidEngineOperation, decode(hidden));
    const broken = try decode(test_request(&storage, operation_update_url, "", "d4:infoi1ee"));
    try std.testing.expectError(error.InvalidMetainfo, execute(broken, &output));
}

test "feed ABI: update evaluation reports missing unchanged and replacement torrents" {
    var storage: [512]u8 = undefined;
    var output: [1024]u8 = undefined;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(test_info, &hash, .{});
    const same = test_request(&storage, operation_evaluate_update, "", test_torrent);
    @memcpy(same[40..60], &hash);
    write_u32(same, 16, 200);
    try std.testing.expectEqual(@as(u32, 2), read_u32(try execute(try decode(same), &output), 12));
    write_u32(same, 16, 404);
    try std.testing.expectEqual(@as(u32, 1), read_u32(try execute(try decode(same), &output), 12));
    write_u32(same, 16, 70000);
    try std.testing.expectError(error.InvalidEngineRequest, decode(same));
    const next = test_request(&storage, operation_evaluate_update, "", test_other);
    @memcpy(next[40..60], &hash);
    write_u32(next, 16, 200);
    const encoded = try execute(try decode(next), &output);
    try std.testing.expectEqual(@as(u32, 3), read_u32(encoded, 12));
    try std.testing.expectEqual(@as(u32, 4), read_u32(encoded, 16));
    try std.testing.expectEqualStrings("http://feed.test/b", encoded[evaluate_header_bytes..]);
    const html = test_request(&storage, operation_evaluate_update, "", "<html>");
    write_u32(html, 16, 200);
    try std.testing.expectError(error.InvalidUpdateTorrent, execute(try decode(html), &output));
}

const test_feed = "<rss><channel><title>Feed &amp; co</title><ttl>30</ttl>" ++
    "<item><title>One</title><guid>e380a6c5ae0fb15f296d29964a56250780b05ad7</guid>" ++
    "<enclosure type=\"application/x-bittorrent\" url=\"http://a/one.torrent\" " ++
    "length=\"42\"/></item><item><title>Two</title><link>magnet:?xt=urn:btih:" ++
    "e380a6c5ae0fb15f296d29964a56250780b05ad7</link></item>" ++
    "<item><title>Skip</title></item></channel></rss>";

test "feed ABI: RSS items encode torrent links sizes hashes and cap to output" {
    var storage: [1024]u8 = undefined;
    var output: [1024]u8 = undefined;
    const command = try decode(test_request(&storage, operation_parse_rss, "", test_feed));
    const encoded = try execute(command, &output);
    try std.testing.expectEqualStrings("ZTF3", encoded[0..4]);
    try std.testing.expectEqual(@as(u32, 30), read_u32(encoded, 16));
    try std.testing.expectEqual(@as(u32, 2), read_u32(encoded, 20));
    try std.testing.expectEqual(@as(u32, 2), read_u32(encoded, 24));
    try std.testing.expectEqual(@as(u32, 1), read_u32(encoded, 28));
    try std.testing.expectEqualStrings("Feed & co", encoded[rss_header_bytes..][0..9]);
    const first = encoded[rss_header_bytes + 9 ..];
    try std.testing.expectEqual(@as(u32, 3), read_u32(first, 0));
    try std.testing.expectEqual(@as(u64, 42), std.mem.readInt(u64, first[8..16], .little));
    try std.testing.expectEqual(@as(u8, 0xe3), first[32]);
    const first_length = item_bytes(command_item(first));
    try std.testing.expectEqual(@as(u32, @backingInt(rss.LinkSource.link)), read_u32(
        first[first_length..],
        4,
    ));
    const capped = try execute(command, output[0 .. rss_header_bytes + 9 + first_length]);
    try std.testing.expectEqual(@as(u32, 1), read_u32(capped, 24));
    try std.testing.expectEqual(@as(u32, 2), read_u32(capped, 20));
    const invalid = try decode(test_request(&storage, operation_parse_rss, "", "<feed/>"));
    try std.testing.expectError(error.NotRssFeed, execute(invalid, &output));
}

fn command_item(header: []const u8) rss.Item {
    var lengths: usize = rss_item_header_bytes;
    for (0..8) |index| lengths += read_u32(header, 52 + index * 4);
    var item: rss.Item = .{};
    item.title = header[0 .. lengths - rss_item_header_bytes];
    return item;
}

test {
    _ = subscriptions;
}
