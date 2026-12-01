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
    }

    pub fn validate_layout(self: *const Mapping, torrent: metainfo.Torrent) !void {
        try validate_file_count(torrent);
        const count = self.mapped_count();
        if (count == 0) return;
        for (self.indices[0..count]) |index| {
            if (index >= torrent.files.len) return error.InvalidFileIndex;
        }
        var first_bytes: [path_bytes_max]u8 = undefined;
        var second_bytes: [path_bytes_max]u8 = undefined;
        for (self.indices[0..count]) |mapped| {
            const first = try resolve(torrent, mapped, self, &first_bytes);
            for (0..torrent.files.len) |other| {
                if (other == mapped) continue;
                const second = try resolve(torrent, other, self, &second_bytes);
                if (conflicts(first, second)) return error.ConflictingPaths;
            }
        }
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
