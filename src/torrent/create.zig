const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("metainfo.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const Sha1 = @import("../crypto/sha1.zig").Sha1;

pub const files_inline_max = 64;
pub const files_max = 65536;
pub const path_depth_max = 64;
pub const piece_length_bytes_max = 64 * 1024 * 1024;
pub const comment_bytes_max = 12288;
pub const created_by_bytes_max = 4096;
pub const padding_directory = ".pad";

pub const Options = struct {
    name: []const u8,
    files: []const metainfo.File,
    path_bytes: []const u8 = "",
    path_components: []const bencode.Span = &.{},
    piece_length_bytes: u32,
    multi_file: bool = false,
    announce: []const u8 = "",
    catalog: tracker_tiers.Catalog = .{},
    comment: []const u8 = "",
    created_by: []const u8 = "",
    private_torrent: bool = false,
    align_files: bool = false,
    order_scratch: []u32 = &.{},
};

pub const Buffers = struct {
    read: []u8,
    hashes: []u8,
    output: []u8,
};

pub const Result = struct {
    bytes: []const u8,
    info_hash: [20]u8,
};

pub const PieceHasher = struct {
    hashes: []u8,
    piece_length_bytes: u32,
    length_bytes: u64,
    received_bytes: u64 = 0,
    piece_bytes: u32 = 0,
    hashes_bytes: usize = 0,
    hash: Sha1 = Sha1.init(.{}),

    pub fn init(length_bytes: u64, piece_length_bytes: u32, hashes: []u8) !PieceHasher {
        try validate_piece_length(piece_length_bytes);
        const count = length_bytes / piece_length_bytes +
            @intFromBool(length_bytes % piece_length_bytes != 0);
        if (count > hashes.len / 20) return error.BufferTooSmall;
        return .{
            .hashes = hashes,
            .piece_length_bytes = piece_length_bytes,
            .length_bytes = length_bytes,
        };
    }

    pub fn update(self: *PieceHasher, bytes: []const u8) !void {
        if (bytes.len > self.length_bytes - self.received_bytes) return error.InvalidLength;
        if (overlap(bytes, self.hashes)) return error.OverlappingBuffers;
        var offset: usize = 0;
        while (offset < bytes.len) {
            const count = @min(bytes.len - offset, self.piece_length_bytes - self.piece_bytes);
            self.hash.update(bytes[offset..][0..count]);
            self.piece_bytes += @intCast(count);
            self.received_bytes += count;
            offset += count;
            if (self.piece_bytes == self.piece_length_bytes) self.finish_piece();
        }
    }

    pub fn finish(self: *PieceHasher) ![]const u8 {
        if (self.received_bytes != self.length_bytes) return error.TruncatedInput;
        if (self.piece_bytes != 0) self.finish_piece();
        return self.hashes[0..self.hashes_bytes];
    }

    fn finish_piece(self: *PieceHasher) void {
        self.hash.final(self.hashes[self.hashes_bytes..][0..20]);
        self.hashes_bytes += 20;
        self.hash = Sha1.init(.{});
        self.piece_bytes = 0;
    }
};

pub fn create(options: Options, reader: anytype, buffers: Buffers) !Result {
    const length_bytes = try content_length(options);
    try validate_output(options, buffers.output, buffers.hashes);
    try validate_output(options, buffers.read, buffers.output);
    try validate_output(options, buffers.hashes, buffers.read);
    if (buffers.read.len == 0) return error.BufferTooSmall;
    var hasher = try PieceHasher.init(length_bytes, options.piece_length_bytes, buffers.hashes);
    var offset_bytes: u64 = 0;
    for (options.files, 0..) |file, index| {
        try hash_source(reader, buffers.read, &hasher, file.length_bytes);
        offset_bytes += file.length_bytes;
        const padding_bytes = padding_after(options, index, offset_bytes);
        try hash_zeros(buffers.read, &hasher, padding_bytes);
        offset_bytes += padding_bytes;
    }
    return encode(options, try hasher.finish(), buffers.output);
}

fn hash_source(reader: anytype, read: []u8, hasher: *PieceHasher, length_bytes: u64) !void {
    var remaining_bytes = length_bytes;
    while (remaining_bytes != 0) {
        const count_max: usize = @intCast(@min(read.len, remaining_bytes));
        const count = try reader.read(read[0..count_max]);
        if (count == 0) return error.TruncatedInput;
        if (count > count_max) return error.InvalidReadLength;
        try hasher.update(read[0..count]);
        remaining_bytes -= count;
    }
}

fn hash_zeros(read: []u8, hasher: *PieceHasher, length_bytes: u64) !void {
    var remaining_bytes = length_bytes;
    while (remaining_bytes != 0) {
        const count: usize = @intCast(@min(read.len, remaining_bytes));
        @memset(read[0..count], 0);
        try hasher.update(read[0..count]);
        remaining_bytes -= count;
    }
}

pub fn padding_after(options: Options, index: usize, offset_bytes: u64) u64 {
    if (!options.align_files or !options.multi_file) return 0;
    if (index + 1 >= options.files.len) return 0;
    const remainder = offset_bytes % options.piece_length_bytes;
    if (remainder == 0) return 0;
    return options.piece_length_bytes - remainder;
}

pub fn content_length(options: Options) !u64 {
    var offset_bytes = try validate(options);
    if (!options.align_files or !options.multi_file) return offset_bytes;
    offset_bytes = 0;
    for (options.files, 0..) |file, index| {
        offset_bytes += file.length_bytes;
        const padding_bytes = padding_after(options, index, offset_bytes);
        offset_bytes = std.math.add(u64, offset_bytes, padding_bytes) catch
            return error.InvalidLength;
        if (offset_bytes > std.math.maxInt(i64)) return error.InvalidLength;
    }
    return offset_bytes;
}

pub fn encode(options: Options, piece_hashes: []const u8, output: []u8) !Result {
    const length_bytes = try content_length(options);
    const count = length_bytes / options.piece_length_bytes +
        @intFromBool(length_bytes % options.piece_length_bytes != 0);
    if (piece_hashes.len % 20 != 0 or piece_hashes.len / 20 != count) {
        return error.InvalidPieces;
    }
    try validate_output(options, output, piece_hashes);
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d");
    if (options.announce.len != 0) {
        try writer.writeAll("8:announce");
        try write_string(&writer, options.announce);
    }
    try options.catalog.write_fields(&writer);
    if (options.comment.len != 0) {
        try writer.writeAll("7:comment");
        try write_string(&writer, options.comment);
    }
    if (options.created_by.len != 0) {
        try writer.writeAll("10:created by");
        try write_string(&writer, options.created_by);
    }
    try writer.writeAll("4:info");
    const info_start = writer.buffered().len;
    try write_info(&writer, options, piece_hashes);
    const info_end = writer.buffered().len;
    try writer.writeAll("e");
    var info_hash: [20]u8 = undefined;
    Sha1.hash(output[info_start..info_end], &info_hash, .{});
    return .{ .bytes = writer.buffered(), .info_hash = info_hash };
}

fn write_info(writer: *std.Io.Writer, options: Options, hashes: []const u8) !void {
    try writer.writeAll("d");
    if (options.multi_file) {
        try writer.writeAll("5:filesl");
        var offset_bytes: u64 = 0;
        for (options.files, 0..) |file, index| {
            try writer.writeAll("d");
            try write_attributes(writer, file.attributes);
            try writer.print("6:lengthi{d}e4:pathl", .{file.length_bytes});
            for (components(options, file)) |span| {
                try write_string(writer, options.path_bytes[span.start..span.end]);
            }
            try writer.writeAll("ee");
            offset_bytes += file.length_bytes;
            const padding_bytes = padding_after(options, index, offset_bytes);
            if (padding_bytes != 0) try write_padding(writer, padding_bytes);
            offset_bytes += padding_bytes;
        }
        try writer.writeAll("e");
    } else {
        try write_attributes(writer, options.files[0].attributes);
        try writer.print("6:lengthi{d}e", .{options.files[0].length_bytes});
    }
    try writer.writeAll("4:name");
    try write_string(writer, options.name);
    try writer.print("12:piece lengthi{d}e6:pieces", .{options.piece_length_bytes});
    try write_string(writer, hashes);
    if (options.private_torrent) try writer.writeAll("7:privatei1e");
    try writer.writeAll("e");
}

pub fn write_attributes(writer: *std.Io.Writer, attributes: metainfo.Attributes) !void {
    if (!attributes.executable and !attributes.hidden) return;
    const executable: u8 = @intFromBool(attributes.executable);
    const count = executable + @intFromBool(attributes.hidden);
    try writer.print("4:attr{d}:", .{count});
    if (attributes.hidden) try writer.writeByte('h');
    if (attributes.executable) try writer.writeByte('x');
}

pub fn write_padding(writer: *std.Io.Writer, length_bytes: u64) !void {
    var digits: [20]u8 = undefined;
    const name = try std.fmt.bufPrint(&digits, "{d}", .{length_bytes});
    try writer.print("d4:attr1:p6:lengthi{d}e4:pathl", .{length_bytes});
    try write_string(writer, padding_directory);
    try write_string(writer, name);
    try writer.writeAll("ee");
}

pub fn write_string(writer: *std.Io.Writer, bytes: []const u8) !void {
    try writer.print("{d}:", .{bytes.len});
    try writer.writeAll(bytes);
}

pub fn validate(options: Options) !u64 {
    try validate_piece_length(options.piece_length_bytes);
    try validate_component(options.name);
    try options.catalog.validate();
    if (options.announce.len != 0 and options.catalog.len != 0)
        return error.InvalidTrackerList;
    try validate_text_field(options.comment, comment_bytes_max);
    try validate_text_field(options.created_by, created_by_bytes_max);
    if (options.files.len == 0 or options.files.len > files_max) return error.InvalidFileCount;
    if (!options.multi_file and options.files.len != 1) return error.InvalidFileCount;
    if (options.announce.len != 0 and
        (!std.unicode.utf8ValidateSlice(options.announce) or
            std.mem.indexOfScalar(u8, options.announce, 0) != null)) return error.InvalidAnnounce;
    var length_bytes: u64 = 0;
    for (options.files) |file| {
        if (file.attributes.padding or file.attributes.symlink)
            return error.UnsupportedFileAttributes;
        if (options.multi_file) try reject_padding_directory(options, file);
        if (file.length_bytes > std.math.maxInt(i64)) return error.InvalidLength;
        length_bytes = std.math.add(u64, length_bytes, file.length_bytes) catch
            return error.InvalidLength;
        if (length_bytes > std.math.maxInt(i64)) return error.InvalidLength;
        if (options.multi_file) try validate_file_path(options, file);
    }
    if (options.multi_file) try reject_conflicts(options);
    return length_bytes;
}

fn reject_conflicts(options: Options) !void {
    if (options.files.len > files_inline_max and options.order_scratch.len >= options.files.len)
        return reject_conflicts_sorted(options, options.order_scratch[0..options.files.len]);
    for (options.files, 0..) |file, index| {
        for (options.files[0..index]) |previous| {
            if (paths_conflict(options, file, previous)) return error.PathConflict;
        }
    }
}

fn reject_conflicts_sorted(options: Options, order: []u32) !void {
    for (order, 0..) |*slot, index| slot.* = @intCast(index);
    std.mem.sort(u32, order, options, path_less_than);
    for (order[0 .. order.len - 1], order[1..]) |left, right| {
        if (paths_conflict(options, options.files[left], options.files[right]))
            return error.PathConflict;
    }
}

fn path_less_than(options: Options, left: u32, right: u32) bool {
    const first = components(options, options.files[left]);
    const second = components(options, options.files[right]);
    for (first[0..@min(first.len, second.len)], second[0..@min(first.len, second.len)]) |a, b| {
        const order = std.mem.order(
            u8,
            options.path_bytes[a.start..a.end],
            options.path_bytes[b.start..b.end],
        );
        if (order != .eq) return order == .lt;
    }
    return first.len < second.len;
}

fn reject_padding_directory(options: Options, file: metainfo.File) !void {
    if (!options.align_files or file.path_components_count == 0) return;
    if (file.path_components_start >= options.path_components.len) return error.InvalidPath;
    const first = options.path_components[file.path_components_start];
    if (first.start > first.end or first.end > options.path_bytes.len) return error.InvalidPath;
    if (std.mem.eql(u8, options.path_bytes[first.start..first.end], padding_directory))
        return error.PathConflict;
}

fn validate_file_path(options: Options, file: metainfo.File) !void {
    const start: usize = file.path_components_start;
    const count: usize = file.path_components_count;
    if (count == 0 or count > path_depth_max or start > options.path_components.len or
        count > options.path_components.len - start) return error.InvalidPath;
    for (components(options, file)) |span| {
        if (span.start > span.end or span.end > options.path_bytes.len) return error.InvalidPath;
        try validate_component(options.path_bytes[span.start..span.end]);
    }
}

fn components(options: Options, file: metainfo.File) []const bencode.Span {
    const start: usize = file.path_components_start;
    return options.path_components[start..][0..file.path_components_count];
}

fn paths_conflict(options: Options, first: metainfo.File, second: metainfo.File) bool {
    const left = components(options, first);
    const right = components(options, second);
    for (left[0..@min(left.len, right.len)], right[0..@min(left.len, right.len)]) |a, b| {
        const left_component = options.path_bytes[a.start..a.end];
        const right_component = options.path_bytes[b.start..b.end];
        if (!std.mem.eql(u8, left_component, right_component)) {
            return false;
        }
    }
    return true;
}

fn validate_component(bytes: []const u8) !void {
    if (bytes.len == 0 or !std.unicode.utf8ValidateSlice(bytes) or
        std.mem.eql(u8, bytes, ".") or std.mem.eql(u8, bytes, "..")) return error.InvalidPath;
    for (bytes) |byte| {
        if (byte == 0 or byte == '/' or byte == '\\' or byte == ':') return error.InvalidPath;
    }
}

fn validate_piece_length(length_bytes: u32) !void {
    if (length_bytes == 0 or length_bytes > piece_length_bytes_max) {
        return error.InvalidPieceLength;
    }
}

fn validate_text_field(bytes: []const u8, bytes_max: usize) !void {
    if (bytes.len > bytes_max) return error.InputTooLarge;
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.indexOfScalar(u8, bytes, 0) != null)
        return error.InvalidText;
}

pub fn validate_output(options: Options, output: []u8, hashes: []const u8) !void {
    if (overlap(output, hashes) or overlap(output, options.name) or
        overlap(output, options.announce) or overlap(output, options.path_bytes) or
        overlap(output, options.comment) or overlap(output, options.created_by) or
        overlap(output, std.mem.sliceAsBytes(options.files)) or
        overlap(output, std.mem.sliceAsBytes(options.path_components)))
    {
        return error.OverlappingBuffers;
    }
    for (options.catalog.entries[0..options.catalog.len]) |entry| {
        if (overlap(output, entry.url)) return error.OverlappingBuffers;
    }
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left = @intFromPtr(first.ptr);
    const right = @intFromPtr(second.ptr);
    return if (left >= right) left - right < second.len else right - left < first.len;
}

const TestReader = struct {
    bytes: []const u8,
    offset: usize = 0,

    fn read(self: *TestReader, output: []u8) !usize {
        const count = @min(@min(output.len, 2), self.bytes.len - self.offset);
        @memcpy(output[0..count], self.bytes[self.offset..][0..count]);
        self.offset += count;
        return count;
    }
};

const TestBuffers = struct {
    nodes: [128]bencode.Node = undefined,
    files: [4]metainfo.File = undefined,
    paths: [8]bencode.Span = undefined,

    fn parse(self: *TestBuffers, source: []const u8) !metainfo.Torrent {
        return metainfo.parse(source, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

test "create: fragmented source produces canonical single-file metainfo and exact info hash" {
    const files = [_]metainfo.File{.{
        .length_bytes = 5,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    const options: Options = .{
        .name = "a.txt",
        .files = &files,
        .piece_length_bytes = 4,
        .announce = "https://tracker.example/announce",
        .private_torrent = true,
    };
    var reader: TestReader = .{ .bytes = "abcde" };
    var read_buffer: [3]u8 = undefined;
    var hashes: [40]u8 = undefined;
    var output: [512]u8 = undefined;
    const result = try create(options, &reader, .{
        .read = &read_buffer,
        .hashes = &hashes,
        .output = &output,
    });
    var parsed: TestBuffers = .{};
    const torrent = try parsed.parse(result.bytes);
    try std.testing.expectEqualSlices(u8, &result.info_hash, &torrent.info_hash);
    try std.testing.expect(torrent.private_torrent);
    try std.testing.expectEqual(@as(u32, 2), torrent.piece_count());
    var expected: [40]u8 = undefined;
    std.crypto.hash.Sha1.hash("abcd", expected[0..20], .{});
    std.crypto.hash.Sha1.hash("e", expected[20..40], .{});
    try std.testing.expectEqualSlices(u8, &expected, &hashes);
    try std.testing.expectEqualStrings(
        options.announce,
        torrent.source[torrent.announce.start..torrent.announce.end],
    );
}

test "create: multi-file piece crosses empty file and directory boundaries" {
    const files = [_]metainfo.File{
        .{ .length_bytes = 2, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 0, .path_components_start = 1, .path_components_count = 2 },
        .{ .length_bytes = 3, .path_components_start = 3, .path_components_count = 2 },
    };
    const paths = [_]bencode.Span{
        .{ .start = 0, .end = 1 },
        .{ .start = 1, .end = 2 },
        .{ .start = 2, .end = 3 },
        .{ .start = 1, .end = 2 },
        .{ .start = 3, .end = 4 },
    };
    var reader: TestReader = .{ .bytes = "abcde" };
    var read_buffer: [2]u8 = undefined;
    var hashes: [40]u8 = undefined;
    var output: [512]u8 = undefined;
    const result = try create(.{
        .name = "root",
        .files = &files,
        .path_bytes = "adbc",
        .path_components = &paths,
        .piece_length_bytes = 4,
        .multi_file = true,
    }, &reader, .{ .read = &read_buffer, .hashes = &hashes, .output = &output });
    var parsed: TestBuffers = .{};
    const torrent = try parsed.parse(result.bytes);
    try std.testing.expect(torrent.multi_file);
    try std.testing.expectEqual(@as(usize, 3), torrent.files.len);
    try std.testing.expectEqual(@as(u64, 5), torrent.length_bytes);
    var expected: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abcd", &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, hashes[0..20]);
}

test "create: empty torrent has no phantom piece and exact-sized output works" {
    const files = [_]metainfo.File{.{
        .length_bytes = 0,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    const options: Options = .{ .name = "empty", .files = &files, .piece_length_bytes = 4 };
    var output: [256]u8 = undefined;
    const first = try encode(options, "", &output);
    const size = first.bytes.len;
    var exact: [256]u8 = undefined;
    const second = try encode(options, "", exact[0..size]);
    try std.testing.expectEqualSlices(u8, first.bytes, second.bytes);
    try std.testing.expectError(error.WriteFailed, encode(options, "", exact[0 .. size - 1]));
    var parsed: TestBuffers = .{};
    const torrent = try parsed.parse(second.bytes);
    try std.testing.expectEqual(@as(u32, 0), torrent.piece_count());
}

test "create: rejects truncated sources and exhausted hash capacity before reading" {
    const files = [_]metainfo.File{.{
        .length_bytes = 5,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    const options: Options = .{ .name = "a", .files = &files, .piece_length_bytes = 4 };
    var reader: TestReader = .{ .bytes = "abcd" };
    var read_buffer: [3]u8 = undefined;
    var hashes: [40]u8 = undefined;
    var output: [256]u8 = undefined;
    const buffers: Buffers = .{ .read = &read_buffer, .hashes = &hashes, .output = &output };
    var small = buffers;
    small.hashes = hashes[0..39];
    try std.testing.expectError(error.BufferTooSmall, create(options, &reader, small));
    try std.testing.expectEqual(@as(usize, 0), reader.offset);
    try std.testing.expectError(error.TruncatedInput, create(options, &reader, buffers));
    try std.testing.expectError(error.InvalidPieces, encode(options, hashes[0..20], &output));
}

test "create: rejects hostile geometry paths and overlapping source buffers" {
    var files = [_]metainfo.File{
        .{ .length_bytes = 1, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 1, .path_components_start = 1, .path_components_count = 2 },
    };
    var paths = [_]bencode.Span{
        .{ .start = 0, .end = 1 },
        .{ .start = 0, .end = 1 },
        .{ .start = 1, .end = 2 },
    };
    var options: Options = .{
        .name = "root",
        .files = &files,
        .path_bytes = "ab",
        .path_components = &paths,
        .piece_length_bytes = 4,
        .multi_file = true,
    };
    var hashes: [20]u8 = @splat(0);
    var output: [512]u8 = undefined;
    try std.testing.expectError(error.PathConflict, encode(options, &hashes, &output));
    paths[1] = .{ .start = 1, .end = 2 };
    paths[2] = .{ .start = 0, .end = 1 };
    _ = try encode(options, &hashes, &output);
    paths[2].end = 3;
    try std.testing.expectError(error.InvalidPath, encode(options, &hashes, &output));
    paths[2].end = 1;
    files[1].path_components_count = path_depth_max + 1;
    try std.testing.expectError(error.InvalidPath, encode(options, &hashes, &output));
    files[1].path_components_count = 2;
    options.piece_length_bytes = 0;
    try std.testing.expectError(error.InvalidPieceLength, encode(options, &hashes, &output));
    options.piece_length_bytes = 4;
    options.name = "..";
    try std.testing.expectError(error.InvalidPath, encode(options, &hashes, &output));
    options.name = output[0..1];
    output[0] = 'a';
    try std.testing.expectError(error.OverlappingBuffers, encode(options, &hashes, &output));
    options.name = "root";
    files[0].length_bytes = std.math.maxInt(u64);
    try std.testing.expectError(error.InvalidLength, encode(options, &hashes, &output));
}

test "create: rejects writable buffers aliasing metadata before reading" {
    var bytes: [64]u8 = @splat('x');
    const files = [_]metainfo.File{.{
        .length_bytes = 1,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    const options: Options = .{
        .name = bytes[0..1],
        .files = &files,
        .piece_length_bytes = 4,
    };
    var reader: TestReader = .{ .bytes = "x" };
    var hashes: [20]u8 = undefined;
    var output: [256]u8 = undefined;
    try std.testing.expectError(error.OverlappingBuffers, create(options, &reader, .{
        .read = &bytes,
        .hashes = &hashes,
        .output = &output,
    }));
    try std.testing.expectError(error.OverlappingBuffers, create(options, &reader, .{
        .read = &hashes,
        .hashes = &bytes,
        .output = &output,
    }));
    try std.testing.expectEqual(@as(usize, 0), reader.offset);
    try std.testing.expectEqual(@as(u8, 'x'), bytes[0]);
}

test "create: incremental hashing is fragmentation independent and rejects extra bytes" {
    const input = "abcdefghijk";
    var reference: [60]u8 = undefined;
    std.crypto.hash.Sha1.hash(input[0..4], reference[0..20], .{});
    std.crypto.hash.Sha1.hash(input[4..8], reference[20..40], .{});
    std.crypto.hash.Sha1.hash(input[8..], reference[40..60], .{});
    for (1..input.len + 1) |stride| {
        var hashes: [60]u8 = undefined;
        var hasher = try PieceHasher.init(input.len, 4, &hashes);
        var offset: usize = 0;
        while (offset < input.len) {
            const count = @min(stride, input.len - offset);
            try hasher.update(input[offset..][0..count]);
            offset += count;
        }
        try std.testing.expectEqualSlices(u8, &reference, try hasher.finish());
        try std.testing.expectEqualSlices(u8, &reference, try hasher.finish());
        try std.testing.expectError(error.InvalidLength, hasher.update("x"));
    }
}

test "create: tracker tiers comment and creator round trip without changing the info hash" {
    const files = [_]metainfo.File{.{
        .length_bytes = 0,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    var options: Options = .{
        .name = "empty",
        .files = &files,
        .piece_length_bytes = 16384,
        .private_torrent = true,
    };
    var bare: [1024]u8 = undefined;
    const baseline = try encode(options, "", &bare);
    try options.catalog.append("https://one.example/announce", 0);
    try options.catalog.append("udp://two.example:80/announce", 0);
    try options.catalog.append("https://three.example/announce", 1);
    options.comment = "créé dans Tofu";
    options.created_by = "Tofu/0.1";
    var output: [1024]u8 = undefined;
    const result = try encode(options, "", &output);
    try std.testing.expectEqualSlices(u8, &baseline.info_hash, &result.info_hash);
    var parsed: TestBuffers = .{};
    const torrent = try parsed.parse(result.bytes);
    try std.testing.expect(torrent.private_torrent);
    try std.testing.expectEqualSlices(u8, &result.info_hash, &torrent.info_hash);
    const restored = try tracker_tiers.Catalog.init(torrent, &parsed.nodes);
    try std.testing.expectEqual(options.catalog.len, restored.len);
    for (options.catalog.entries[0..3], restored.entries[0..3]) |original, actual| {
        try std.testing.expectEqualStrings(original.url, actual.url);
        try std.testing.expectEqual(original.tier, actual.tier);
    }
    const tree = try bencode.parse_with_buffer(result.bytes, &parsed.nodes, .{});
    const comment = tree.get_node(tree.get(tree.root_index, "comment").?).?.data.string;
    const creator = tree.get_node(tree.get(tree.root_index, "created by").?).?.data.string;
    try std.testing.expectEqualStrings(options.comment, tree.bytes(comment).?);
    try std.testing.expectEqualStrings(options.created_by, tree.bytes(creator).?);
}

test "create: hostile envelope fields and scratch aliases reject before source reads" {
    const files = [_]metainfo.File{.{
        .length_bytes = 1,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    var options: Options = .{ .name = "a", .files = &files, .piece_length_bytes = 16384 };
    var reader: TestReader = .{ .bytes = "a" };
    var scratch: [20]u8 = @splat('a');
    var hashes: [20]u8 = @splat(0xff);
    var output: [1024]u8 = @splat(0xa5);
    const buffers: Buffers = .{ .read = &scratch, .hashes = &hashes, .output = &output };
    options.comment = &scratch;
    try std.testing.expectError(error.OverlappingBuffers, create(options, &reader, buffers));
    options.comment = "";
    options.created_by = &hashes;
    try std.testing.expectError(error.InvalidText, create(options, &reader, buffers));
    @memset(&hashes, 'b');
    try std.testing.expectError(error.OverlappingBuffers, create(options, &reader, buffers));
    options.created_by = "";
    try options.catalog.append(&scratch, 0);
    try std.testing.expectError(error.OverlappingBuffers, create(options, &reader, buffers));
    options.catalog.entries[0].url = "https://tracker.example/announce";
    options.catalog.entries[0].tier = 1;
    try std.testing.expectError(error.InvalidTrackerList, create(options, &reader, buffers));
    options.catalog.entries[0].tier = 0;
    options.announce = "https://other.example/announce";
    try std.testing.expectError(error.InvalidTrackerList, create(options, &reader, buffers));
    options.announce = "";
    options.comment = "\xff";
    try std.testing.expectError(error.InvalidText, create(options, &reader, buffers));
    options.comment = "embedded\x00nul";
    try std.testing.expectError(error.InvalidText, create(options, &reader, buffers));
    const oversized: [comment_bytes_max + 1]u8 = @splat('x');
    options.comment = &oversized;
    try std.testing.expectError(error.InputTooLarge, create(options, &reader, buffers));
    try std.testing.expectEqual(@as(usize, 0), reader.offset);
    try std.testing.expectEqualSlices(u8, &(@as([1024]u8, @splat(0xa5))), &output);
}

test "create: full Tofu UTF16 comment fits UTF8 bound and preserves info identity" {
    const files = [_]metainfo.File{.{
        .length_bytes = 1,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    var options: Options = .{ .name = "a", .files = &files, .piece_length_bytes = 16384 };
    var hashes: [20]u8 = undefined;
    Sha1.hash("a", &hashes, .{});
    var bare: [256]u8 = undefined;
    const first = try encode(options, &hashes, &bare);
    var comment_bytes: [comment_bytes_max]u8 = undefined;
    const character = "漢";
    for (0..4096) |index| {
        const offset = index * character.len;
        @memcpy(comment_bytes[offset..][0..character.len], character);
    }
    options.comment = &comment_bytes;
    try std.testing.expectEqual(@as(usize, comment_bytes_max), options.comment.len);
    var output: [16384]u8 = undefined;
    const result = try encode(options, &hashes, &output);
    try std.testing.expectEqualSlices(u8, &first.info_hash, &result.info_hash);
    var parsed: TestBuffers = .{};
    const tree = try bencode.parse_with_buffer(result.bytes, &parsed.nodes, .{});
    const comment = tree.get_node(tree.get(tree.root_index, "comment").?).?.data.string;
    try std.testing.expectEqualStrings(options.comment, tree.bytes(comment).?);
}

test "create: BEP 47 executable attributes and aligned padding round trip through the parser" {
    var files = [_]metainfo.File{
        .{ .length_bytes = 3, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 0, .path_components_start = 1, .path_components_count = 1 },
        .{ .length_bytes = 2, .path_components_start = 2, .path_components_count = 1 },
    };
    files[0].attributes.executable = true;
    files[2].attributes.hidden = true;
    const paths = [_]bencode.Span{
        .{ .start = 0, .end = 1 }, .{ .start = 1, .end = 2 }, .{ .start = 2, .end = 3 },
    };
    const options: Options = .{
        .name = "root",
        .files = &files,
        .path_bytes = "abc",
        .path_components = &paths,
        .piece_length_bytes = 4,
        .multi_file = true,
        .align_files = true,
    };
    try std.testing.expectEqual(@as(u64, 6), try content_length(options));
    var reader: TestReader = .{ .bytes = "xyzuv" };
    var read_buffer: [3]u8 = undefined;
    var hashes: [40]u8 = undefined;
    var output: [1024]u8 = undefined;
    const result = try create(options, &reader, .{
        .read = &read_buffer,
        .hashes = &hashes,
        .output = &output,
    });
    var parsed: TestBuffers = .{};
    const torrent = try parsed.parse(result.bytes);
    try std.testing.expectEqual(@as(usize, 4), torrent.files.len);
    try std.testing.expect(torrent.files[0].attributes.executable);
    try std.testing.expect(torrent.files[1].attributes.padding);
    try std.testing.expectEqual(@as(u64, 1), torrent.files[1].length_bytes);
    try std.testing.expect(torrent.files[3].attributes.hidden);
    try std.testing.expectEqual(@as(u64, 6), torrent.length_bytes);
    var expected: [40]u8 = undefined;
    std.crypto.hash.Sha1.hash("xyz\x00", expected[0..20], .{});
    std.crypto.hash.Sha1.hash("uv", expected[20..40], .{});
    try std.testing.expectEqualSlices(u8, &expected, &hashes);
}

test "create: aligned creation rejects reserved padding paths and symlink inputs" {
    var files = [_]metainfo.File{
        .{ .length_bytes = 1, .path_components_start = 0, .path_components_count = 2 },
        .{ .length_bytes = 1, .path_components_start = 2, .path_components_count = 1 },
    };
    const paths = [_]bencode.Span{
        .{ .start = 0, .end = 4 }, .{ .start = 4, .end = 5 }, .{ .start = 5, .end = 6 },
    };
    var options: Options = .{
        .name = "root",
        .files = &files,
        .path_bytes = ".padab",
        .path_components = &paths,
        .piece_length_bytes = 4,
        .multi_file = true,
        .align_files = true,
    };
    var hashes: [40]u8 = @splat(0);
    var output: [1024]u8 = undefined;
    try std.testing.expectError(error.PathConflict, encode(options, &hashes, &output));
    options.align_files = false;
    _ = try encode(options, hashes[0..20], &output);
    files[1].attributes.symlink = true;
    try std.testing.expectError(error.UnsupportedFileAttributes, encode(options, &hashes, &output));
}

test "create: single-file executable attribute precedes length in canonical order" {
    var files = [_]metainfo.File{.{
        .length_bytes = 0,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    files[0].attributes.executable = true;
    var output: [256]u8 = undefined;
    const options: Options = .{ .name = "run", .files = &files, .piece_length_bytes = 4 };
    const result = try encode(options, "", &output);
    var parsed: TestBuffers = .{};
    const torrent = try parsed.parse(result.bytes);
    try std.testing.expect(torrent.files[0].attributes.executable);
}
