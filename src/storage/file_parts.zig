const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;

pub const parts_max = 8;

pub fn total_len(parts: []const []const u8) usize {
    var total: usize = 0;
    for (parts) |part| total += part.len;
    return total;
}

pub fn write_all(io: Io, file: Io.File, parts: []const []const u8, offset_bytes: u64) !void {
    const total = total_len(parts);
    var cursor: Cursor = .{ .parts = parts };
    while (cursor.taken_bytes < total) {
        const position = offset_bytes + cursor.taken_bytes;
        var pending = cursor;
        var segment: [parts_max][]const u8 = undefined;
        const written = try file.writePositional(io, pending.take(&segment, total), position);
        if (written == 0) return error.InputOutput;
        cursor.skip(written);
    }
}

pub const Cursor = struct {
    parts: []const []const u8,
    index: usize = 0,
    part_offset: usize = 0,
    taken_bytes: usize = 0,

    pub fn take(self: *Cursor, output: [][]const u8, limit_bytes: u64) []const []const u8 {
        var count: usize = 0;
        var left = limit_bytes;
        while (count < output.len and left != 0 and self.index < self.parts.len) {
            const rest = self.parts[self.index][self.part_offset..];
            const length: usize = @intCast(@min(rest.len, left));
            self.skip(length);
            if (length == 0) continue;
            output[count] = rest[0..length];
            count += 1;
            left -= length;
        }
        return output[0..count];
    }

    fn skip(self: *Cursor, length: usize) void {
        self.taken_bytes += length;
        var left = length;
        while (self.index < self.parts.len) {
            const rest = self.parts[self.index].len - self.part_offset;
            if (left < rest) {
                self.part_offset += left;
                return;
            }
            left -= rest;
            self.index += 1;
            self.part_offset = 0;
        }
        std.debug.assert(left == 0);
    }
};

test "file parts: a cursor cuts parts at a limit and resumes inside a part" {
    const parts = [_][]const u8{ "ab", "", "cde", "f" };
    var cursor: Cursor = .{ .parts = &parts };
    var output: [2][]const u8 = undefined;
    const first = cursor.take(&output, 3);
    try std.testing.expectEqual(@as(usize, 2), first.len);
    try std.testing.expectEqualStrings("ab", first[0]);
    try std.testing.expectEqualStrings("c", first[1]);
    const second = cursor.take(&output, 100);
    try std.testing.expectEqualStrings("de", second[0]);
    try std.testing.expectEqualStrings("f", second[1]);
    try std.testing.expectEqual(@as(usize, 6), cursor.taken_bytes);
    try std.testing.expectEqual(@as(usize, 0), cursor.take(&output, 100).len);
}

test "file parts: more parts than one call accepts reach the file in order" {
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const file = try directory.dir.createFile(testing_io, "data", .{ .read = true });
    defer file.close(testing_io);
    const text = "0123456789abcdefghij";
    var parts: [text.len][]const u8 = undefined;
    for (&parts, 0..) |*part, index| part.* = text[index..][0..1];
    try write_all(testing_io, file, &parts, 3);
    var output: [text.len]u8 = undefined;
    const length = try file.readPositionalAll(testing_io, &output, 3);
    try std.testing.expectEqualStrings(text, output[0..length]);
}
