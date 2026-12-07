const std = @import("std");
const in_place = @import("../io/in_place.zig");
const metainfo = @import("../torrent/metainfo.zig");

pub const files_max = 64;
pub const entries_max = 1024;
pub const file_index_bound = 65536;
pub const path_bytes_max = 4096;
pub const paths_bytes_max = 65536;
pub const path_depth_max = 64;
pub const component_bytes_max = 255;
pub const Entry = struct { file_index: u32, path: []const u8 };
const Span = struct { start: u32, end: u32 };

pub const Mapping = struct {
    mask: u64 = 0,
    count: u32 align(8) = 0,
    length: u32 align(8) = 0,
    spans: [entries_max]Span = undefined,
    indices: [entries_max]u32 = undefined,
    bytes: [paths_bytes_max]u8 = undefined,

    pub fn copy_from(self: *Mapping, source: *const Mapping) void {
        std.debug.assert(source.length <= paths_bytes_max and source.count <= entries_max);
        @memcpy(self.bytes[0..source.length], source.bytes[0..source.length]);
        @memcpy(self.spans[0..source.count], source.spans[0..source.count]);
        @memcpy(self.indices[0..source.count], source.indices[0..source.count]);
        self.mask = source.mask;
        self.count = source.count;
        self.length = source.length;
    }

    pub fn prepare(self: *Mapping, entries: []const Entry) !void {
        if (entries.len > entries_max) return error.TooManyFiles;
        var length: usize = 0;
        for (entries, 0..) |entry, position| {
            if (entry.file_index >= file_index_bound) return error.InvalidFileIndex;
            for (entries[0..position]) |previous| {
                if (previous.file_index == entry.file_index) return error.InvalidFileIndex;
            }
            try validate_path(entry.path);
            if (overlaps(entry.path, std.mem.asBytes(self))) return error.OverlappingBuffers;
            length += entry.path.len;
            if (length > paths_bytes_max) return error.PathTooLong;
        }
        if (overlaps(std.mem.sliceAsBytes(entries), std.mem.asBytes(self)))
            return error.OverlappingBuffers;
        self.clear();
        for (entries) |entry| self.insert_unchecked(@intCast(entry.file_index), entry.path);
    }

    pub fn clear(self: *Mapping) void {
        self.count = 0;
        self.length = 0;
        self.mask = 0;
    }

    pub fn mapped_count(self: *const Mapping) u32 {
        return if (self.mask == 0) 0 else @min(self.count, entries_max);
    }

    pub fn get(self: *const Mapping, index: usize) !?[]const u8 {
        if (index >= file_index_bound) return error.InvalidFileIndex;
        if (self.mask & mask_bit(index) == 0) return null;
        const position = self.find(@intCast(index)) orelse return null;
        const span = self.spans[position];
        if (self.length > self.bytes.len or span.start > span.end or span.end > self.length)
            return error.InvalidPath;
        const path = self.bytes[span.start..span.end];
        try validate_path(path);
        return path;
    }

    pub fn set(self: *Mapping, index: usize, path: []const u8) !void {
        if (index >= file_index_bound) return error.InvalidFileIndex;
        try validate_path(path);
        if (overlaps(path, std.mem.asBytes(self))) return error.OverlappingBuffers;
        const existing = self.find(@intCast(index));
        if (existing == null and self.mapped_count() == entries_max) return error.TooManyFiles;
        if (path.len > paths_bytes_max - self.live_bytes(existing)) return error.PathTooLong;
        if (path.len > paths_bytes_max - self.length) self.compact();
        if (existing) |position| self.remove_position(position);
        self.insert_unchecked(@intCast(index), path);
    }

    fn live_bytes(self: *const Mapping, skipped: ?usize) usize {
        var total: usize = 0;
        for (0..self.mapped_count()) |position| {
            if (skipped != null and skipped.? == position) continue;
            total += self.spans[position].end - self.spans[position].start;
        }
        return total;
    }

    fn compact(self: *Mapping) void {
        const count = self.mapped_count();
        var cursor: u32 = 0;
        while (true) {
            var lowest: ?usize = null;
            for (0..count) |position| {
                const span = self.spans[position];
                if (span.start < cursor) continue;
                if (lowest == null or span.start < self.spans[lowest.?].start)
                    lowest = position;
            }
            const position = lowest orelse break;
            const span = self.spans[position];
            const span_length = span.end - span.start;
            std.mem.copyForwards(
                u8,
                self.bytes[cursor..][0..span_length],
                self.bytes[span.start..span.end],
            );
            self.spans[position] = .{ .start = cursor, .end = cursor + span_length };
            cursor += span_length;
            if (span_length == 0) break;
        }
        self.length = cursor;
    }

    fn find(self: *const Mapping, index: u32) ?usize {
        const count = self.mapped_count();
        var low: usize = 0;
        var high: usize = count;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (self.indices[middle] == index) return middle;
            if (self.indices[middle] < index) low = middle + 1 else high = middle;
        }
        return null;
    }

    fn remove_position(self: *Mapping, position: usize) void {
        const count = self.mapped_count();
        std.debug.assert(position < count);
        const last = count - 1;
        const next = position + 1;
        std.mem.copyForwards(u32, self.indices[position..last], self.indices[next..count]);
        std.mem.copyForwards(Span, self.spans[position..last], self.spans[next..count]);
        self.count = @intCast(count - 1);
        self.mask = 0;
        for (self.indices[0..self.count]) |index| self.mask |= mask_bit(index);
    }

    fn insert_unchecked(self: *Mapping, index: u32, path: []const u8) void {
        const count = self.mapped_count();
        std.debug.assert(count < entries_max and path.len <= paths_bytes_max - self.length);
        var position = count;
        while (position > 0 and self.indices[position - 1] > index) : (position -= 1) {
            self.indices[position] = self.indices[position - 1];
            self.spans[position] = self.spans[position - 1];
        }
        const start = self.length;
        @memcpy(self.bytes[start..][0..path.len], path);
        self.length += @intCast(path.len);
        self.indices[position] = index;
        self.spans[position] = .{ .start = start, .end = self.length };
        self.count = @intCast(count + 1);
        self.mask |= mask_bit(index);
        std.debug.assert(position == 0 or self.indices[position - 1] < index);
        std.debug.assert(position == count or self.indices[position + 1] > index);
    }

    pub fn validate_layout(self: *const Mapping, torrent: metainfo.Torrent) !void {
        try validate_file_count(torrent);
        const count = self.mapped_count();
        if (count == 0) return;
        for (self.indices[0..count], 0..) |index, position| {
            if (index >= torrent.files.len) return error.InvalidFileIndex;
            _ = try self.path_at(position);
        }
        var order_storage: [entries_max]u16 = undefined;
        const order = order_storage[0..count];
        for (order, 0..) |*slot, position| slot.* = @intCast(position);
        std.mem.sort(u16, order, self, mapped_path_less_than);
        for (order[0 .. count - 1], order[1..]) |previous, next| {
            if (conflicts(self.path_unchecked(previous), self.path_unchecked(next)))
                return error.ConflictingPaths;
        }
        var bytes: [path_bytes_max]u8 = undefined;
        for (0..torrent.files.len) |index| {
            if (self.find(@intCast(index)) != null) continue;
            const path = try resolve(torrent, index, null, &bytes);
            if (self.sorted_conflict(order, path)) return error.ConflictingPaths;
        }
    }

    fn path_at(self: *const Mapping, position: usize) ![]const u8 {
        const span = self.spans[position];
        if (self.length > self.bytes.len or span.start > span.end or span.end > self.length)
            return error.InvalidPath;
        const path = self.bytes[span.start..span.end];
        try validate_path(path);
        return path;
    }

    fn path_unchecked(self: *const Mapping, position: usize) []const u8 {
        const span = self.spans[position];
        return self.bytes[span.start..span.end];
    }

    fn mapped_path_less_than(self: *const Mapping, left: u16, right: u16) bool {
        return path_order(self.path_unchecked(left), self.path_unchecked(right)) == .lt;
    }

    fn sorted_conflict(self: *const Mapping, order: []const u16, path: []const u8) bool {
        const lower = self.lower_bound(order, path);
        if (lower < order.len and conflicts(path, self.path_unchecked(order[lower])))
            return true;
        var separator = std.mem.indexOfScalar(u8, path, '/');
        while (separator) |end| : (separator = std.mem.indexOfScalarPos(u8, path, end + 1, '/')) {
            const ancestor = path[0..end];
            const position = self.lower_bound(order, ancestor);
            if (position < order.len and
                std.mem.eql(u8, ancestor, self.path_unchecked(order[position]))) return true;
        }
        return false;
    }

    fn lower_bound(self: *const Mapping, order: []const u16, path: []const u8) usize {
        var low: usize = 0;
        var high: usize = order.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (path_order(self.path_unchecked(order[middle]), path) == .lt)
                low = middle + 1
            else
                high = middle;
        }
        return low;
    }

    pub fn validate_candidate(
        self: *const Mapping,
        torrent: metainfo.Torrent,
        index: usize,
        path: []const u8,
    ) !void {
        if (index >= torrent.files.len) return error.InvalidFileIndex;
        try validate_path(path);
        var other_bytes: [path_bytes_max]u8 = undefined;
        for (0..torrent.files.len) |other| {
            if (other == index) continue;
            const second = try resolve(torrent, other, self, &other_bytes);
            if (conflicts_ignore_case(path, second)) return error.ConflictingPaths;
        }
    }
};

fn mask_bit(index: usize) u64 {
    return @as(u64, 1) << @intCast(@min(index, 63));
}

pub fn validate_file_count(torrent: metainfo.Torrent) !void {
    if (torrent.files.len == 0 or torrent.files.len > file_index_bound)
        return error.TooManyFiles;
}

pub fn resolve(
    torrent: metainfo.Torrent,
    index: usize,
    mapping: ?*const Mapping,
    output: []u8,
) ![]const u8 {
    if (index >= torrent.files.len) return error.InvalidFileIndex;
    if (mapping) |paths| if (try paths.get(index)) |path| return path;
    const file = torrent.files[index];
    const start: usize = file.path_components_start;
    const count: usize = file.path_components_count;
    if (start > torrent.path_components.len or count == 0 or
        count > torrent.path_components.len - start) return error.InvalidPath;
    var length: usize = 0;
    for (torrent.path_components[start..][0..count], 0..) |span, position| {
        if (span.start > span.end or span.end > torrent.source.len) return error.InvalidPath;
        const name = torrent.source[span.start..span.end];
        try validate_component(name);
        const separator: usize = @intFromBool(position != 0);
        if (name.len + separator > output.len - length) return error.PathTooLong;
        if (separator != 0) {
            output[length] = '/';
            length += 1;
        }
        @memcpy(output[length..][0..name.len], name);
        length += name.len;
    }
    const path = output[0..length];
    try validate_path(path);
    return path;
}

pub fn validate_path(path: []const u8) !void {
    if (path.len == 0 or path.len > path_bytes_max) return error.InvalidPath;
    var depth: usize = 0;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |component| {
        depth += 1;
        if (depth > path_depth_max) return error.NestingTooDeep;
        try validate_component(component);
    }
}

pub fn validate_component(name: []const u8) !void {
    if (name.len == 0 or name.len > component_bytes_max or
        std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or
        name[name.len - 1] == '.' or name[name.len - 1] == ' ' or
        !std.unicode.utf8ValidateSlice(name)) return error.InvalidPath;
    for (name) |byte| {
        if (byte < 32 or byte == 127 or std.mem.indexOfScalar(u8, "/\\<>:\"|?*", byte) != null)
            return error.InvalidPath;
    }
    if (is_windows_device_name(name)) return error.InvalidPath;
}

const windows_device_names = [_][]const u8{
    "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "CLOCK$",
};
const windows_port_prefixes = [_][]const u8{ "COM", "LPT" };
const windows_superscript_digits = [_][]const u8{ "\u{b9}", "\u{b2}", "\u{b3}" };

fn is_windows_device_name(name: []const u8) bool {
    const stem_end = std.mem.indexOfScalar(u8, name, '.') orelse name.len;
    const stem = std.mem.trimEnd(u8, name[0..stem_end], " ");
    for (windows_device_names) |device| {
        if (std.ascii.eqlIgnoreCase(stem, device)) return true;
    }
    if (stem.len < 4) return false;
    const prefix_known = for (windows_port_prefixes) |prefix| {
        if (std.ascii.eqlIgnoreCase(stem[0..3], prefix)) break true;
    } else false;
    if (!prefix_known) return false;
    const suffix = stem[3..];
    if (suffix.len == 1 and std.ascii.isDigit(suffix[0])) return true;
    for (windows_superscript_digits) |digit| {
        if (std.mem.eql(u8, suffix, digit)) return true;
    }
    return false;
}

fn path_order(left: []const u8, right: []const u8) std.math.Order {
    const length = @min(left.len, right.len);
    for (left[0..length], right[0..length]) |a, b| {
        if (a == b) continue;
        const a_rank: u8 = if (a == '/') 0 else a;
        const b_rank: u8 = if (b == '/') 0 else b;
        return std.math.order(a_rank, b_rank);
    }
    return std.math.order(left.len, right.len);
}

fn conflicts(first: []const u8, second: []const u8) bool {
    const length = @min(first.len, second.len);
    if (!std.mem.eql(u8, first[0..length], second[0..length])) return false;
    return first.len == second.len or
        (first.len > length and first[length] == '/') or
        (second.len > length and second[length] == '/');
}

fn conflicts_ignore_case(first: []const u8, second: []const u8) bool {
    const length = @min(first.len, second.len);
    if (!std.ascii.eqlIgnoreCase(first[0..length], second[0..length])) return false;
    return first.len == second.len or
        (first.len > length and first[length] == '/') or
        (second.len > length and second[length] == '/');
}

fn overlaps(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

test "file mapping: owned paths and invalid updates preserve existing mappings" {
    var mapping: Mapping = undefined;
    in_place.assign_defaults(Mapping, &mapping);
    var path = [_]u8{ 'a', '/', 'b' };
    try mapping.prepare(&.{.{ .file_index = 0, .path = &path }});
    path[0] = 'z';
    try std.testing.expectEqualStrings("a/b", (try mapping.get(0)).?);
    for ([_][]const u8{ "", "/a", "a/../b", "a//b", "a/", "a\\b", "a/." }) |invalid| {
        try std.testing.expectError(error.InvalidPath, mapping.prepare(&.{.{
            .file_index = 1,
            .path = invalid,
        }}));
        try std.testing.expectEqualStrings("a/b", (try mapping.get(0)).?);
    }
    try std.testing.expectError(error.InvalidFileIndex, mapping.prepare(&.{
        .{ .file_index = 1, .path = "a" }, .{ .file_index = 1, .path = "b" },
    }));
    try std.testing.expectError(error.InvalidFileIndex, mapping.get(file_index_bound));
    try std.testing.expectError(error.OverlappingBuffers, mapping.prepare(&.{.{
        .file_index = 0,
        .path = (try mapping.get(0)).?,
    }}));
}

test "file paths: Windows device names are rejected on every platform" {
    for ([_][]const u8{
        "CON",         "con",    "Con.txt",   "NUL",      "nul.txt",  "nul.tar.gz",
        "PRN",         "aux.c",  "COM1",      "com9.log", "Lpt1",     "lpt5.txt",
        "COM0",        "CONIN$", "conout$.x", "CLOCK$",   "NUL .txt", "COM\u{b9}",
        "lpt\u{b3}.a",
    }) |device| {
        try std.testing.expectError(error.InvalidPath, validate_component(device));
    }
    for ([_][]const u8{
        "CONSOLE", "nully", "com10", "COM", "lpt", "auxiliary.txt", "con_1", "a.con", "xNUL",
        "COMA",    "COM1x",
    }) |allowed| try validate_component(allowed);
    try std.testing.expectError(error.InvalidPath, validate_path("dir/Nul.txt"));
    try validate_path("con_files/nul_x.txt");
}

fn layout_test_torrent(files: []const metainfo.File) metainfo.Torrent {
    const components = struct {
        const spans = [_]@import("../bencode.zig").Span{
            .{ .start = 0, .end = 1 }, .{ .start = 1, .end = 2 },
            .{ .start = 0, .end = 1 }, .{ .start = 2, .end = 3 },
            .{ .start = 3, .end = 4 },
        };
    };
    return .{
        .source = "abcd",
        .files = files,
        .path_components = &components.spans,
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{},
        .length_bytes = 3,
        .piece_length_bytes = 4,
        .info_hash = @splat(1),
        .multi_file = true,
    };
}

test "file mapping: layout conflicts are found against mapped and original paths" {
    const files = [_]metainfo.File{
        .{ .length_bytes = 1, .path_components_start = 0, .path_components_count = 2 },
        .{ .length_bytes = 1, .path_components_start = 2, .path_components_count = 2 },
        .{ .length_bytes = 1, .path_components_start = 4, .path_components_count = 1 },
    };
    const torrent = layout_test_torrent(&files);
    const Case = struct { entries: []const Entry, conflict: bool };
    const cases = [_]Case{
        .{ .entries = &.{.{ .file_index = 2, .path = "a/b" }}, .conflict = true },
        .{ .entries = &.{.{ .file_index = 2, .path = "a" }}, .conflict = true },
        .{ .entries = &.{.{ .file_index = 2, .path = "a/b/x" }}, .conflict = true },
        .{ .entries = &.{.{ .file_index = 2, .path = "a.txt" }}, .conflict = false },
        .{ .entries = &.{.{ .file_index = 2, .path = "a/bc" }}, .conflict = false },
        .{ .entries = &.{.{ .file_index = 0, .path = "d" }}, .conflict = true },
        .{ .entries = &.{
            .{ .file_index = 0, .path = "a/c" }, .{ .file_index = 1, .path = "a/b" },
        }, .conflict = false },
        .{ .entries = &.{
            .{ .file_index = 0, .path = "x/y" }, .{ .file_index = 2, .path = "x/y" },
        }, .conflict = true },
        .{ .entries = &.{
            .{ .file_index = 0, .path = "x" },
            .{ .file_index = 1, .path = "x.y" },
            .{ .file_index = 2, .path = "x/z" },
        }, .conflict = true },
        .{ .entries = &.{
            .{ .file_index = 0, .path = "x" }, .{ .file_index = 1, .path = "x.y" },
        }, .conflict = false },
    };
    var mapping: Mapping = undefined;
    in_place.assign_defaults(Mapping, &mapping);
    for (cases) |case| {
        try mapping.prepare(case.entries);
        if (case.conflict) {
            try std.testing.expectError(error.ConflictingPaths, mapping.validate_layout(torrent));
        } else {
            try mapping.validate_layout(torrent);
        }
    }
    try mapping.prepare(&.{.{ .file_index = 3, .path = "z" }});
    try std.testing.expectError(error.InvalidFileIndex, mapping.validate_layout(torrent));
}

test "file mapping: path and arena exhaustion reject without changing mappings" {
    var mapping: Mapping = undefined;
    in_place.assign_defaults(Mapping, &mapping);
    try mapping.prepare(&.{.{ .file_index = 0, .path = "original" }});
    var bytes: [path_bytes_max]u8 = undefined;
    @memset(&bytes, 'a');
    for (0..16) |index| bytes[index * 256 + 255] = '/';
    bytes[bytes.len - 1] = 'b';
    bytes[bytes.len - 2] = '/';
    var entries: [17]Entry = undefined;
    for (&entries, 0..) |*entry, index| entry.* = .{
        .file_index = @intCast(index),
        .path = &bytes,
    };
    try std.testing.expectError(error.PathTooLong, mapping.prepare(&entries));
    try std.testing.expectEqualStrings("original", (try mapping.get(0)).?);
    var deep: [129]u8 = undefined;
    for (&deep, 0..) |*byte, index| byte.* = if (index % 2 == 0) 'a' else '/';
    try std.testing.expectError(error.NestingTooDeep, mapping.prepare(&.{.{
        .file_index = 1,
        .path = &deep,
    }}));
    mapping.spans[0].end = paths_bytes_max + 1;
    try std.testing.expectError(error.InvalidPath, mapping.get(0));
}
