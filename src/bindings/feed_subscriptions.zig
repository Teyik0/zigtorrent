const std = @import("std");
const metainfo = @import("../torrent/metainfo.zig");
const distributed = @import("../feed/distributed.zig");
const feeds = @import("feeds.zig");

pub const subscriptions_max = 8;
pub const seen_max = 4096;
pub const items_max = feeds.files_max;
pub const subscribe_header_bytes = 24;
pub const update_header_bytes = 40;
pub const item_header_bytes = 36;
pub const link_bytes_max = distributed.link_bytes_max;

const Slot = struct {
    session: u32 = 0,
    generation: u16 = 0,
    active: bool = false,
    seen: [seen_max][20]u8 = undefined,
    subscription: distributed.Subscription = .{ .seen = &.{} },
};

var slots: [subscriptions_max]Slot = @splat(.{});
var items: [items_max]distributed.Item = undefined;

pub const Layout = struct { header_bytes: usize, payload_length: usize, link_length: usize };

pub fn decode(bytes: []const u8, layout: Layout) !feeds.Command {
    const operation = read_u32(bytes, 4);
    const subscription = read_u32(bytes, 16);
    if (std.mem.readInt(u64, bytes[24..32], .little) != 0 or
        !std.mem.allEqual(u8, bytes[40..layout.header_bytes], 0))
        return error.InvalidEngineRequest;
    const carries_feed = operation == feeds.operation_accept_feed;
    if (!carries_feed and (layout.payload_length != 0 or layout.link_length != 0))
        return error.InvalidEngineRequest;
    if (carries_feed and layout.payload_length == 0) return error.InvalidEngineRequest;
    if (layout.link_length > link_bytes_max) return error.InvalidFeedLink;
    if ((operation == feeds.operation_subscribe) != (subscription == 0))
        return error.InvalidEngineRequest;
    const payload_start = layout.header_bytes + layout.link_length;
    return .{
        .operation = operation,
        .session = read_u32(bytes, 36),
        .payload = bytes[payload_start..],
        .originator = bytes[layout.header_bytes..payload_start],
        .subscription = subscription,
    };
}

pub fn execute(command: feeds.Command, output: []u8, buffers: metainfo.Buffers) ![]const u8 {
    return switch (command.operation) {
        feeds.operation_subscribe => subscribe(command, output),
        feeds.operation_accept_feed => accept(command, output, buffers),
        feeds.operation_unsubscribe => unsubscribe(command, output),
        else => error.InvalidEngineOperation,
    };
}

fn subscribe(command: feeds.Command, output: []u8) ![]const u8 {
    if (output.len < subscribe_header_bytes) return error.OutputTooSmall;
    for (&slots, 0..) |*slot, index| {
        if (slot.active) continue;
        slot.active = true;
        slot.session = command.session;
        slot.generation +%= 1;
        if (slot.generation == 0) slot.generation = 1;
        slot.subscription = distributed.Subscription.init(&slot.seen);
        return encode_subscription(command, output, identifier(index, slot.generation), slot);
    }
    return error.FeedSubscriptionsExhausted;
}

fn unsubscribe(command: feeds.Command, output: []u8) ![]const u8 {
    if (output.len < subscribe_header_bytes) return error.OutputTooSmall;
    const slot = try find(command);
    const result = encode_subscription(command, output, command.subscription, slot);
    slot.active = false;
    slot.session = 0;
    return result;
}

fn accept(command: feeds.Command, output: []u8, buffers: metainfo.Buffers) ![]const u8 {
    const slot = try find(command);
    const feed = try distributed.parse(command.payload, buffers);
    const obtained_from: ?[]const u8 = if (command.originator.len == 0)
        null
    else
        command.originator;
    const update = if (feed.archive)
        try slot.subscription.accept_archive(&feed, &items)
    else
        try slot.subscription.accept_head(&feed, obtained_from, &items);
    return encode_update(command, output, .{
        .update = update,
        .archive = feed.archive,
        .subscription = &slot.subscription,
    });
}

pub fn release_session(session: u32) void {
    for (&slots) |*slot| {
        if (!slot.active or slot.session != session) continue;
        slot.active = false;
        slot.session = 0;
    }
}

fn find(command: feeds.Command) !*Slot {
    const index = (command.subscription & 0xffff) -% 1;
    if (index >= subscriptions_max) return error.FeedSubscriptionNotFound;
    const slot = &slots[index];
    if (!slot.active or slot.session != command.session or
        slot.generation != command.subscription >> 16) return error.FeedSubscriptionNotFound;
    return slot;
}

fn identifier(index: usize, generation: u16) u32 {
    return (@as(u32, generation) << 16) | @as(u32, @intCast(index + 1));
}

fn encode_subscription(
    command: feeds.Command,
    output: []u8,
    subscription: u32,
    slot: *const Slot,
) []const u8 {
    @memset(output[0..subscribe_header_bytes], 0);
    write_header(output, "ZTF4", command);
    write_u32(output, 12, subscription);
    write_u32(output, 16, slot.subscription.revisions);
    write_u32(output, 20, @intCast(slot.subscription.seen_len));
    return output[0..subscribe_header_bytes];
}

const Accepted = struct {
    update: distributed.Update,
    archive: bool,
    subscription: *const distributed.Subscription,
};

fn encode_update(command: feeds.Command, output: []u8, accepted: Accepted) ![]const u8 {
    const update = accepted.update;
    const source = update.update_source orelse "";
    const archive_next = update.archive_next orelse "";
    var length: usize = update_header_bytes + source.len + archive_next.len;
    for (update.items) |item| length += item_header_bytes + item.name.len;
    if (output.len < length) return error.OutputTooSmall;
    @memset(output[0..update_header_bytes], 0);
    write_header(output, "ZTF5", command);
    var flags: u32 = 0;
    if (accepted.archive) flags |= 1;
    if (update.update_source != null) flags |= 2;
    if (update.archive_next != null) flags |= 4;
    write_u32(output, 12, flags);
    write_u32(output, 16, @intCast(update.items.len));
    write_u32(output, 20, @intCast(source.len));
    write_u32(output, 24, @intCast(archive_next.len));
    write_u32(output, 28, accepted.subscription.revisions);
    write_u32(output, 32, @intCast(accepted.subscription.seen_len));
    write_u32(output, 36, command.subscription);
    var cursor: usize = update_header_bytes;
    for (update.items) |item| cursor = encode_item(output, cursor, item);
    cursor = append(output, cursor, source);
    cursor = append(output, cursor, archive_next);
    std.debug.assert(cursor == length);
    return output[0..cursor];
}

fn encode_item(output: []u8, start: usize, item: distributed.Item) usize {
    const header = output[start..][0..item_header_bytes];
    write_u32(header, 0, item.file_index);
    std.mem.writeInt(u64, header[4..12], item.length_bytes, .little);
    @memcpy(header[12..32], &item.sha1);
    write_u32(header, 32, @intCast(item.name.len));
    return append(output, start + item_header_bytes, item.name);
}

fn write_header(output: []u8, magic: *const [4]u8, command: feeds.Command) void {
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

fn test_request(output: []u8, options: struct {
    operation: u32,
    subscription: u32 = 0,
    link: []const u8 = "",
    payload: []const u8 = "",
}) []u8 {
    const header_bytes = feeds.request_header_bytes;
    const bytes = output[0 .. header_bytes + options.link.len + options.payload.len];
    @memset(bytes[0..header_bytes], 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, options.operation);
    write_u32(bytes, 12, @intCast(options.payload.len));
    write_u32(bytes, 16, options.subscription);
    write_u32(bytes, 20, @intCast(options.link.len));
    write_u32(bytes, 36, 5);
    @memcpy(bytes[header_bytes..][0..options.link.len], options.link);
    @memcpy(bytes[header_bytes + options.link.len ..], options.payload);
    return bytes;
}

fn test_feed(output: []u8, names: []const u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d4:infod5:bep49de5:filesl");
    for (names) |name| {
        const digest: [20]u8 = @splat(name);
        try writer.print("d6:lengthi1e4:pathl1:{c}e4:sha120:", .{name});
        try writer.writeAll(&digest);
        try writer.writeAll("e");
    }
    try writer.writeAll("e4:name4:feed12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee");
    return writer.buffered();
}

test "feed subscription ABI: heads report new items once and identifiers are session scoped" {
    var request: [1024]u8 = undefined;
    var output: [4096]u8 = undefined;
    const opened = try feeds.execute(
        try feeds.decode(test_request(&request, .{ .operation = feeds.operation_subscribe })),
        &output,
    );
    try std.testing.expectEqualStrings("ZTF4", opened[0..4]);
    const id = read_u32(opened, 12);
    var first_bytes: [512]u8 = undefined;
    const first = try feeds.execute(try feeds.decode(test_request(&request, .{
        .operation = feeds.operation_accept_feed,
        .subscription = id,
        .payload = try test_feed(&first_bytes, "ab"),
    })), &output);
    try std.testing.expectEqualStrings("ZTF5", first[0..4]);
    try std.testing.expectEqual(@as(u32, 2), read_u32(first, 16));
    try std.testing.expectEqual(@as(u32, 1), read_u32(first, 28));
    const first_name = first[update_header_bytes + item_header_bytes ..][0..1];
    try std.testing.expectEqualStrings("a", first_name);
    var second_bytes: [512]u8 = undefined;
    const second = try feeds.execute(try feeds.decode(test_request(&request, .{
        .operation = feeds.operation_accept_feed,
        .subscription = id,
        .payload = try test_feed(&second_bytes, "abc"),
    })), &output);
    try std.testing.expectEqual(@as(u32, 1), read_u32(second, 16));
    try std.testing.expectEqual(@as(u8, 'c'), second[update_header_bytes + 12]);
    const foreign = test_request(&request, .{
        .operation = feeds.operation_unsubscribe,
        .subscription = id,
    });
    write_u32(foreign, 36, 6);
    try std.testing.expectError(
        error.FeedSubscriptionNotFound,
        feeds.execute(try feeds.decode(foreign), &output),
    );
    const closed = test_request(&request, .{
        .operation = feeds.operation_unsubscribe,
        .subscription = id,
    });
    _ = try feeds.execute(try feeds.decode(closed), &output);
    try std.testing.expectError(
        error.FeedSubscriptionNotFound,
        feeds.execute(try feeds.decode(closed), &output),
    );
}

test "feed subscription ABI: hostile requests fail before touching subscription state" {
    var request: [256]u8 = undefined;
    const subscribe_with_id = test_request(&request, .{
        .operation = feeds.operation_subscribe,
        .subscription = 1,
    });
    try std.testing.expectError(error.InvalidEngineRequest, feeds.decode(subscribe_with_id));
    const empty_accept = test_request(&request, .{
        .operation = feeds.operation_accept_feed,
        .subscription = 1,
    });
    try std.testing.expectError(error.InvalidEngineRequest, feeds.decode(empty_accept));
    const payload_unsubscribe = test_request(&request, .{
        .operation = feeds.operation_unsubscribe,
        .subscription = 1,
        .payload = "x",
    });
    try std.testing.expectError(error.InvalidEngineRequest, feeds.decode(payload_unsubscribe));
    const reserved = test_request(&request, .{ .operation = feeds.operation_subscribe });
    reserved[50] = 1;
    try std.testing.expectError(error.InvalidEngineRequest, feeds.decode(reserved));
    try std.testing.expectError(error.InvalidEngineOperation, feeds.execute(
        .{ .operation = 79, .session = 5, .payload = "" },
        &request,
    ));
}
