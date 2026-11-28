const std = @import("std");

pub const blocks_max = 64;
pub const block_bytes_max = 16 * 1024;

pub const Error = error{
    InvalidOwner,
    InvalidHelper,
    TooManyBlocks,
    InvalidBlock,
    HelperBusy,
};

pub const Post = enum { accepted, stale, full };

pub const Block = struct { piece_index: u32, begin_bytes: u32, bytes: []const u8 };

pub const Mail = struct {
    piece_index: u32,
    begin_bytes: u32,
    length_bytes: u32,
    bytes: [block_bytes_max]u8,
};

pub fn Exchange(comptime owners_max: usize, comptime mailbox_len: usize) type {
    return struct {
        const Self = @This();

        pub const Slot = struct {
            piece_index: ?u32 = null,
            block_count: u32 = 0,
            received_mask: u64 = 0,
            owner_mask: u64 = 0,
            helper_mask: u64 = 0,
            helper: ?u8 = null,
            mail_used: [mailbox_len]bool = @splat(false),
            mail: [mailbox_len]Mail = undefined,
        };

        slots: [owners_max]Slot,

        pub fn reset(self: *Self) void {
            for (&self.slots) |*slot| slot.* = .{};
        }

        pub fn open(self: *Self, owner: u8, piece_index: u32, block_count: u32) Error!void {
            const slot = try self.owner_slot(owner);
            if (block_count == 0 or block_count > blocks_max) return error.TooManyBlocks;
            slot.* = .{ .piece_index = piece_index, .block_count = block_count };
        }

        pub fn close(self: *Self, owner: u8) void {
            const slot = self.owner_slot(owner) catch return;
            slot.* = .{};
        }

        pub fn leave(self: *Self, helper: u8) void {
            for (&self.slots) |*slot| {
                if (slot.helper != helper) continue;
                slot.helper = null;
                slot.helper_mask = 0;
            }
        }

        pub fn piece(self: *const Self, owner: u8) ?u32 {
            if (owner >= owners_max) return null;
            return self.slots[owner].piece_index;
        }

        pub fn joinable(self: *const Self, owner: u8, helper: u8) bool {
            if (owner >= owners_max or owner == helper) return false;
            const slot = self.slots[owner];
            if (slot.piece_index == null) return false;
            if (slot.helper != null and slot.helper != helper) return false;
            if (free_mail(slot) == 0) return false;
            return open_blocks(slot) & ~slot.owner_mask & ~slot.helper_mask != 0;
        }

        pub fn join(self: *Self, owner: u8, helper: u8) Error!void {
            if (!self.joinable(owner, helper)) return error.HelperBusy;
            if (helper >= owners_max) return error.InvalidHelper;
            self.slots[owner].helper = helper;
        }

        pub fn publish_owner(self: *Self, owner: u8, masks: struct {
            received: u64,
            requested: u64,
        }) Error!u64 {
            const slot = try self.owner_slot(owner);
            const blocks = full_mask(slot.block_count);
            slot.received_mask = masks.received & blocks;
            slot.owner_mask = masks.requested & blocks & ~slot.received_mask;
            return slot.helper_mask & ~slot.received_mask;
        }

        pub const View = struct {
            piece_index: u32,
            block_count: u32,
            received_mask: u64,
            owner_mask: u64,
            helper_mask: u64,
            free_mail: u32,
        };

        pub fn view(self: *const Self, owner: u8, helper: ?u8) ?View {
            if (owner >= owners_max) return null;
            const slot = self.slots[owner];
            const index = slot.piece_index orelse return null;
            if (helper) |value| if (slot.helper != value) return null;
            return .{
                .piece_index = index,
                .block_count = slot.block_count,
                .received_mask = slot.received_mask,
                .owner_mask = slot.owner_mask,
                .helper_mask = slot.helper_mask,
                .free_mail = free_mail(slot),
            };
        }

        pub fn set_helper_requests(self: *Self, owner: u8, helper: u8, mask: u64) Error!void {
            const slot = try self.owner_slot(owner);
            if (slot.helper != helper) return error.InvalidHelper;
            slot.helper_mask = mask & full_mask(slot.block_count);
        }

        pub fn post(
            self: *Self,
            owner: u8,
            helper: u8,
            block: Block,
        ) Error!Post {
            const slot = try self.owner_slot(owner);
            if (slot.helper != helper or slot.piece_index != block.piece_index) return .stale;
            if (block.bytes.len == 0 or block.bytes.len > block_bytes_max or
                block.begin_bytes % block_bytes_max != 0 or
                block.begin_bytes / block_bytes_max >= slot.block_count)
                return error.InvalidBlock;
            for (&slot.mail_used, &slot.mail) |*used, *mail| {
                if (used.*) continue;
                used.* = true;
                mail.piece_index = block.piece_index;
                mail.begin_bytes = block.begin_bytes;
                mail.length_bytes = @intCast(block.bytes.len);
                @memcpy(mail.bytes[0..block.bytes.len], block.bytes);
                return .accepted;
            }
            return .full;
        }

        pub fn take(self: *Self, owner: u8, output: *Mail) Error!bool {
            const slot = try self.owner_slot(owner);
            for (&slot.mail_used, &slot.mail) |*used, *mail| {
                if (!used.*) continue;
                used.* = false;
                output.piece_index = mail.piece_index;
                output.begin_bytes = mail.begin_bytes;
                output.length_bytes = mail.length_bytes;
                @memcpy(output.bytes[0..mail.length_bytes], mail.bytes[0..mail.length_bytes]);
                return true;
            }
            return false;
        }

        fn owner_slot(self: *Self, owner: u8) Error!*Slot {
            if (owner >= owners_max) return error.InvalidOwner;
            return &self.slots[owner];
        }
    };
}

pub fn full_mask(block_count: u32) u64 {
    if (block_count >= blocks_max) return std.math.maxInt(u64);
    return (@as(u64, 1) << @intCast(block_count)) - 1;
}

pub fn block_bit(block_index: u32) u64 {
    return @as(u64, 1) << @intCast(block_index);
}

fn open_blocks(slot: anytype) u64 {
    return full_mask(slot.block_count) & ~slot.received_mask;
}

fn free_mail(slot: anytype) u32 {
    var count: u32 = 0;
    for (slot.mail_used) |used| count += @intFromBool(!used);
    return count;
}

const TestExchange = Exchange(2, 2);

test "piece share: a helper joins an open piece and posts blocks to the owner mailbox" {
    const exchange = try std.testing.allocator.create(TestExchange);
    defer std.testing.allocator.destroy(exchange);
    exchange.reset();
    try std.testing.expect(!exchange.joinable(0, 1));
    try exchange.open(0, 9, 4);
    try std.testing.expect(!exchange.joinable(0, 0));
    try exchange.join(0, 1);
    try exchange.set_helper_requests(0, 1, 0b1000);
    const helper_mask = try exchange.publish_owner(0, .{ .received = 0b0011, .requested = 0b0111 });
    try std.testing.expectEqual(@as(u64, 0b1000), helper_mask);
    try std.testing.expectEqual(@as(u64, 0b0100), exchange.view(0, 1).?.owner_mask);
    try std.testing.expect(!exchange.joinable(0, 1));
    const block: [5]u8 = @splat(7);
    const posted = try exchange.post(0, 1, .{
        .piece_index = 9,
        .begin_bytes = 3 * block_bytes_max,
        .bytes = &block,
    });
    try std.testing.expectEqual(Post.accepted, posted);
    try std.testing.expectEqual(@as(u32, 1), exchange.view(0, 1).?.free_mail);
    var mail: Mail = undefined;
    try std.testing.expect(try exchange.take(0, &mail));
    try std.testing.expectEqual(@as(u32, 5), mail.length_bytes);
    try std.testing.expectEqualSlices(u8, &block, mail.bytes[0..5]);
    try std.testing.expect(!try exchange.take(0, &mail));
}

test "piece share: closed or replaced pieces make helper posts stale and full mailboxes refuse" {
    const exchange = try std.testing.allocator.create(TestExchange);
    defer std.testing.allocator.destroy(exchange);
    exchange.reset();
    try exchange.open(1, 2, 3);
    try exchange.join(1, 0);
    const bytes = [_]u8{1};
    const block: Block = .{ .piece_index = 2, .begin_bytes = 0, .bytes = &bytes };
    try std.testing.expectEqual(Post.accepted, try exchange.post(1, 0, block));
    try std.testing.expectEqual(Post.accepted, try exchange.post(1, 0, block));
    try std.testing.expectEqual(Post.full, try exchange.post(1, 0, block));
    exchange.close(1);
    try std.testing.expectEqual(Post.stale, try exchange.post(1, 0, block));
    try exchange.open(1, 3, 3);
    try std.testing.expectEqual(Post.stale, try exchange.post(1, 0, block));
    try std.testing.expectError(error.TooManyBlocks, exchange.open(0, 1, blocks_max + 1));
    try std.testing.expectError(error.InvalidOwner, exchange.open(2, 1, 1));
    try exchange.join(1, 0);
    try std.testing.expectError(error.InvalidBlock, exchange.post(1, 0, .{
        .piece_index = 3,
        .begin_bytes = 3 * block_bytes_max,
        .bytes = &bytes,
    }));
    exchange.leave(0);
    try std.testing.expect(exchange.view(1, 0) == null);
    try std.testing.expectEqual(std.math.maxInt(u64), full_mask(blocks_max));
}
