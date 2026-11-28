const std = @import("std");
const resume_module = @import("../storage/resume.zig");

pub const pieces_max = 65536;

pub const Picker = struct {
    piece_count: u32,
    normal_cursor: u32 = 0,
    priority_cursor: u32 = 0,
    previous_window: u64 = 0,

    pub fn init(piece_count: u32) error{TooManyPieces}!Picker {
        if (piece_count > pieces_max) return error.TooManyPieces;
        return .{ .piece_count = piece_count };
    }

    pub fn next(
        self: *Picker,
        verified: []const u8,
        window: u64,
    ) error{ BufferTooSmall, InvalidPriorityWindow }!?u32 {
        const bytes_needed = self.piece_count / 8 + @intFromBool(self.piece_count % 8 != 0);
        if (verified.len < bytes_needed) return error.BufferTooSmall;
        const first: u32 = @intCast(window >> 32);
        const end: u32 = @truncate(window);
        if (first > end or end > self.piece_count) return error.InvalidPriorityWindow;
        if (window != self.previous_window) {
            self.priority_cursor = first;
            self.previous_window = window;
        }
        if (advance(&self.priority_cursor, end, verified)) |index| return index;
        return advance(&self.normal_cursor, self.piece_count, verified);
    }
};

fn advance(cursor: *u32, end: u32, verified: []const u8) ?u32 {
    while (cursor.* < end) {
        if (cursor.* % 8 == 0 and end - cursor.* >= 8 and verified[cursor.* / 8] == 0xff) {
            cursor.* += 8;
            continue;
        }
        const index = cursor.*;
        cursor.* += 1;
        if (!resume_module.has_piece(verified, index)) return index;
    }
    return null;
}

fn mark(bits: []u8, index: u32) void {
    const shift: u3 = @intCast(index % 8);
    bits[index / 8] |= @as(u8, 0x80) >> shift;
}

test "picker: requested window precedes normal pieces without repeating verified data" {
    var picker = try Picker.init(8);
    var bits: [1]u8 = .{0x20};
    const window = (@as(u64, 4) << 32) | 7;
    for ([_]u32{ 4, 5, 6, 0, 1, 3, 7 }) |expected| {
        const actual = (try picker.next(&bits, window)) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(expected, actual);
        mark(&bits, actual);
    }
    try std.testing.expect((try picker.next(&bits, window)) == null);
}

test "picker: replacing the window changes the next piece and default stays sequential" {
    var picker = try Picker.init(12);
    var bits: [2]u8 = @splat(0);
    try std.testing.expectEqual(@as(?u32, 0), try picker.next(&bits, 0));
    mark(&bits, 0);
    try std.testing.expectEqual(@as(?u32, 9), try picker.next(&bits, (@as(u64, 9) << 32) | 12));
    mark(&bits, 9);
    try std.testing.expectEqual(@as(?u32, 4), try picker.next(&bits, (@as(u64, 4) << 32) | 6));
    mark(&bits, 4);
    try std.testing.expectEqual(@as(?u32, 1), try picker.next(&bits, 0));
}

test "picker: capacity bitfield and hostile windows fail explicitly" {
    try std.testing.expectError(error.TooManyPieces, Picker.init(pieces_max + 1));
    var picker = try Picker.init(9);
    try std.testing.expectError(error.BufferTooSmall, picker.next(&.{0}, 0));
    try std.testing.expectError(error.InvalidPriorityWindow, picker.next(&.{ 0, 0 }, 10));
    try std.testing.expectError(
        error.InvalidPriorityWindow,
        picker.next(&.{ 0, 0 }, (@as(u64, 8) << 32) | 7),
    );
    var empty = try Picker.init(0);
    try std.testing.expect((try empty.next(&.{}, 0)) == null);
}

test "picker: bounded fuzz never repeats a completed piece under changing priorities" {
    try std.testing.fuzz({}, fuzz_picker, .{});
}

fn fuzz_picker(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(257));
    var picker = try Picker.init(count);
    var bits: [32]u8 = @splat(0);
    var seen: [256]bool = @splat(false);
    for (0..count) |index| {
        if (!smith.value(bool)) continue;
        mark(&bits, @intCast(index));
        seen[index] = true;
    }
    for (0..count) |_| {
        const first: u32 = @intCast(smith.index(count + 1));
        const end: u32 = first + @as(u32, @intCast(smith.index(count - first + 1)));
        const window = (@as(u64, first) << 32) | end;
        const index = (try picker.next(&bits, window)) orelse break;
        try std.testing.expect(index < count and !seen[index]);
        seen[index] = true;
        mark(&bits, index);
    }
    try std.testing.expect((try picker.next(&bits, 0)) == null);
    for (seen[0..count]) |value| try std.testing.expect(value);
}
