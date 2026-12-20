const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;

pub const header_alignment_bytes = 1024;
pub const slot_unallocated: u32 = std.math.maxInt(u32);
pub const pieces_max = 2 * 1024 * 1024;
pub const name_bytes = 1 + 40 + ".parts".len;

pub const Buffers = struct { slots: []u32, used: []u64 };

pub const Layout = struct {
    pieces_count: u32,
    piece_length_bytes: u32,

    pub fn header_bytes(self: Layout) u64 {
        const raw = 8 + @as(u64, self.pieces_count) * 4;
        return std.mem.alignForward(u64, raw, header_alignment_bytes);
    }

    pub fn validate(self: Layout) !void {
        if (self.pieces_count == 0 or self.pieces_count > pieces_max) return error.InvalidPartFile;
        if (self.piece_length_bytes == 0) return error.InvalidPartFile;
    }
};

pub fn used_words(pieces_count: u32) usize {
    return (@as(usize, pieces_count) + 63) / 64;
}

pub fn name(info_hash: [20]u8) [name_bytes]u8 {
    var output: [name_bytes]u8 = undefined;
    output[0] = '.';
    output[1..41].* = std.fmt.bytesToHex(info_hash, .lower);
    @memcpy(output[41..], ".parts");
    return output;
}

pub const PartFile = struct {
    file: Io.File,
    layout: Layout,
    slots: []u32,
    used: []u64,
    allocated_count: u32 = 0,
    frees_unsynced: bool = false,

    pub fn open(io: Io, file: Io.File, layout: Layout, buffers: Buffers) !PartFile {
        try layout.validate();
        if (buffers.slots.len < layout.pieces_count or
            buffers.used.len < used_words(layout.pieces_count)) return error.BufferTooSmall;
        var self: PartFile = .{
            .file = file,
            .layout = layout,
            .slots = buffers.slots[0..layout.pieces_count],
            .used = buffers.used[0..used_words(layout.pieces_count)],
        };
        @memset(self.slots, slot_unallocated);
        @memset(self.used, 0);
        const size = (try file.stat(io)).size;
        if (size == 0) {
            try self.write_header(io);
            return self;
        }
        if (size < layout.header_bytes()) return error.InvalidPartFile;
        try self.load(io);
        return self;
    }

    fn write_header(self: *PartFile, io: Io) !void {
        var prefix: [8]u8 = undefined;
        std.mem.writeInt(u32, prefix[0..4], self.layout.pieces_count, .big);
        std.mem.writeInt(u32, prefix[4..8], self.layout.piece_length_bytes, .big);
        try self.file.writePositionalAll(io, &prefix, 0);
        var chunk: [1024]u8 = @splat(0xff);
        var offset: u64 = 8;
        const end = 8 + @as(u64, self.layout.pieces_count) * 4;
        while (offset < end) {
            const count: usize = @intCast(@min(chunk.len, end - offset));
            try self.file.writePositionalAll(io, chunk[0..count], offset);
            offset += count;
        }
        const header_end = self.layout.header_bytes();
        if (header_end > end) {
            @memset(&chunk, 0);
            try self.file.writePositionalAll(io, chunk[0..@intCast(header_end - end)], end);
        }
    }

    fn load(self: *PartFile, io: Io) !void {
        var prefix: [8]u8 = undefined;
        if (try self.file.readPositionalAll(io, &prefix, 0) != prefix.len)
            return error.InvalidPartFile;
        if (std.mem.readInt(u32, prefix[0..4], .big) != self.layout.pieces_count or
            std.mem.readInt(u32, prefix[4..8], .big) != self.layout.piece_length_bytes)
            return error.InvalidPartFile;
        var chunk: [1024]u8 = undefined;
        var piece: u32 = 0;
        while (piece < self.layout.pieces_count) {
            const batch: u32 = @min(chunk.len / 4, self.layout.pieces_count - piece);
            const bytes = chunk[0 .. batch * 4];
            if (try self.file.readPositionalAll(io, bytes, 8 + @as(u64, piece) * 4) != bytes.len)
                return error.InvalidPartFile;
            for (0..batch) |offset| {
                const slot = std.mem.readInt(u32, bytes[offset * 4 ..][0..4], .big);
                try self.adopt(piece + @as(u32, @intCast(offset)), slot);
            }
            piece += batch;
        }
    }

    fn adopt(self: *PartFile, piece: u32, slot: u32) !void {
        if (slot == slot_unallocated) return;
        if (slot >= self.layout.pieces_count) return error.InvalidPartFile;
        if (self.slot_used(slot)) return error.InvalidPartFile;
        self.mark_used(slot, true);
        self.slots[piece] = slot;
        self.allocated_count += 1;
    }

    fn slot_used(self: *const PartFile, slot: u32) bool {
        return self.used[slot / 64] & (@as(u64, 1) << @intCast(slot % 64)) != 0;
    }

    fn mark_used(self: *PartFile, slot: u32, value: bool) void {
        const bit = @as(u64, 1) << @intCast(slot % 64);
        if (value) self.used[slot / 64] |= bit else self.used[slot / 64] &= ~bit;
    }

    fn first_free_slot(self: *const PartFile) ?u32 {
        for (self.used, 0..) |word, word_index| {
            if (word == std.math.maxInt(u64)) continue;
            const slot = word_index * 64 + @ctz(~word);
            if (slot >= self.layout.pieces_count) return null;
            return @intCast(slot);
        }
        return null;
    }

    pub fn contains(self: *const PartFile, piece: u32) bool {
        return piece < self.layout.pieces_count and self.slots[piece] != slot_unallocated;
    }

    fn data_offset(self: *const PartFile, slot: u32, offset_in_piece: u32) u64 {
        return self.layout.header_bytes() +
            @as(u64, slot) * self.layout.piece_length_bytes + offset_in_piece;
    }

    fn allocate(self: *PartFile, io: Io, piece: u32) !u32 {
        if (self.slots[piece] != slot_unallocated) return self.slots[piece];
        try self.sync_frees(io);
        const slot = self.first_free_slot() orelse return error.InvalidPartFile;
        var entry: [4]u8 = undefined;
        std.mem.writeInt(u32, &entry, slot, .big);
        try self.file.writePositionalAll(io, &entry, 8 + @as(u64, piece) * 4);
        self.mark_used(slot, true);
        self.slots[piece] = slot;
        self.allocated_count += 1;
        return slot;
    }

    pub fn write(
        self: *PartFile,
        io: Io,
        piece: u32,
        offset_in_piece: u32,
        bytes: []const u8,
    ) !void {
        try self.check_range(piece, offset_in_piece, bytes.len);
        const slot = try self.allocate(io, piece);
        try self.file.writePositionalAll(io, bytes, self.data_offset(slot, offset_in_piece));
    }

    pub fn read(self: *PartFile, io: Io, piece: u32, offset_in_piece: u32, output: []u8) !usize {
        try self.check_range(piece, offset_in_piece, output.len);
        const slot = self.slots[piece];
        if (slot == slot_unallocated) return 0;
        return self.file.readPositionalAll(io, output, self.data_offset(slot, offset_in_piece));
    }

    pub fn free(self: *PartFile, io: Io, piece: u32) !void {
        if (piece >= self.layout.pieces_count) return error.InvalidPieceIndex;
        const slot = self.slots[piece];
        if (slot == slot_unallocated) return;
        var entry: [4]u8 = @splat(0xff);
        try self.file.writePositionalAll(io, &entry, 8 + @as(u64, piece) * 4);
        self.mark_used(slot, false);
        self.slots[piece] = slot_unallocated;
        self.allocated_count -= 1;
        self.frees_unsynced = true;
    }

    pub fn sync_frees(self: *PartFile, io: Io) !void {
        if (!self.frees_unsynced) return;
        try self.file.sync(io);
        self.frees_unsynced = false;
    }

    fn check_range(self: *const PartFile, piece: u32, offset_in_piece: u32, length: usize) !void {
        if (piece >= self.layout.pieces_count) return error.InvalidPieceIndex;
        if (offset_in_piece > self.layout.piece_length_bytes or
            length > self.layout.piece_length_bytes - offset_in_piece)
            return error.InvalidStorageRange;
    }
};

test "part file: libtorrent header layout slots and reload" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "p.parts", .{ .read = true });
    defer file.close(io);
    var slots: [300]u32 = undefined;
    var used: [5]u64 = undefined;
    const layout: Layout = .{ .pieces_count = 300, .piece_length_bytes = 16 };
    try std.testing.expectEqual(@as(u64, 2048), layout.header_bytes());
    var part = try PartFile.open(io, file, layout, .{ .slots = &slots, .used = &used });
    try part.write(io, 299, 4, "abcd");
    try part.write(io, 7, 0, "xy");
    try std.testing.expect(part.contains(299) and part.contains(7) and !part.contains(8));
    var header: [8]u8 = undefined;
    _ = try file.readPositionalAll(io, &header, 0);
    try std.testing.expectEqual(@as(u32, 300), std.mem.readInt(u32, header[0..4], .big));
    try std.testing.expectEqual(@as(u32, 16), std.mem.readInt(u32, header[4..8], .big));
    var slot_bytes: [4]u8 = undefined;
    _ = try file.readPositionalAll(io, &slot_bytes, 8 + 299 * 4);
    try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, &slot_bytes, .big));
    var data: [4]u8 = undefined;
    _ = try file.readPositionalAll(io, &data, 2048 + 4);
    try std.testing.expectEqualStrings("abcd", &data);
    var reloaded = try PartFile.open(io, file, layout, .{ .slots = &slots, .used = &used });
    try std.testing.expectEqual(@as(usize, 4), try reloaded.read(io, 299, 4, &data));
    try std.testing.expectEqualStrings("abcd", &data);
    try std.testing.expectEqual(@as(usize, 0), try reloaded.read(io, 8, 0, &data));
    try reloaded.free(io, 299);
    try reloaded.write(io, 1, 0, "zz");
    try std.testing.expectEqual(@as(u32, 0), reloaded.slots[1]);
    try std.testing.expectError(error.InvalidStorageRange, reloaded.write(io, 1, 15, "ab"));
    try std.testing.expectError(error.InvalidPieceIndex, reloaded.write(io, 300, 0, "a"));
}

test "part file: hostile headers are rejected" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "p.parts", .{ .read = true });
    defer file.close(io);
    var slots: [4]u32 = undefined;
    var used: [1]u64 = undefined;
    const layout: Layout = .{ .pieces_count = 4, .piece_length_bytes = 16 };
    const buffers: Buffers = .{ .slots = &slots, .used = &used };
    _ = try PartFile.open(io, file, layout, buffers);
    try std.testing.expectError(error.InvalidPartFile, PartFile.open(io, file, .{
        .pieces_count = 4,
        .piece_length_bytes = 32,
    }, buffers));
    var duplicate: [8]u8 = undefined;
    std.mem.writeInt(u32, duplicate[0..4], 0, .big);
    std.mem.writeInt(u32, duplicate[4..8], 0, .big);
    try file.writePositionalAll(io, &duplicate, 8);
    try std.testing.expectError(error.InvalidPartFile, PartFile.open(io, file, layout, buffers));
    std.mem.writeInt(u32, duplicate[4..8], 9, .big);
    try file.writePositionalAll(io, &duplicate, 8);
    try std.testing.expectError(error.InvalidPartFile, PartFile.open(io, file, layout, buffers));
    try file.setLength(io, 100);
    try std.testing.expectError(error.InvalidPartFile, PartFile.open(io, file, layout, buffers));
    try std.testing.expectError(error.BufferTooSmall, PartFile.open(io, file, .{
        .pieces_count = 5,
        .piece_length_bytes = 16,
    }, buffers));
    const expected = name(@splat(0xab));
    try std.testing.expect(std.mem.startsWith(u8, &expected, ".abab"));
    try std.testing.expect(std.mem.endsWith(u8, &expected, ".parts"));
}

test "part file: a freed slot is reused only after its free is durable" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "p.parts", .{ .read = true });
    defer file.close(io);
    var slots: [4]u32 = undefined;
    var used: [1]u64 = undefined;
    const layout: Layout = .{ .pieces_count = 4, .piece_length_bytes = 16 };
    var part = try PartFile.open(io, file, layout, .{ .slots = &slots, .used = &used });
    try part.write(io, 0, 0, "ab");
    try std.testing.expect(!part.frees_unsynced);
    try part.free(io, 0);
    try std.testing.expect(part.frees_unsynced);
    try part.write(io, 0, 0, "ab");
    try std.testing.expect(!part.frees_unsynced);
    try part.write(io, 3, 0, "cd");
    try std.testing.expect(!part.frees_unsynced);
}
