const std = @import("std");
const bencode = @import("../bencode.zig");

pub const symlink_depth_max: u32 = 64;
pub const file_hash_bytes_len: u32 = 20;
pub const info_hash_bytes_len: u32 = 20;
pub const hint_entries_max: u32 = 1024;
pub const string_length_digits_max: u32 = 10;

pub const Error = error{
    InvalidFieldType,
    InvalidAttributes,
    InvalidSymlink,
    InvalidFileHash,
    InvalidLocalDataHints,
    InvalidList,
};

pub const Attributes = struct {
    padding: bool = false,
    executable: bool = false,
    hidden: bool = false,
    symlink: bool = false,

    pub fn parse(bytes: []const u8) Attributes {
        var result: Attributes = .{};
        for (bytes) |byte| switch (byte) {
            'p' => result.padding = true,
            'x' => result.executable = true,
            'h' => result.hidden = true,
            'l' => result.symlink = true,
            else => {},
        };
        return result;
    }

    pub fn eql_content(self: Attributes, other: Attributes) bool {
        return self.executable == other.executable and self.hidden == other.hidden and
            self.symlink == other.symlink;
    }

    pub fn any(self: Attributes) bool {
        return self.padding or self.executable or self.hidden or self.symlink;
    }
};

pub const Extras = struct {
    attributes: Attributes = .{},
    sha1: bencode.Span = .{},
    symlink_path: bencode.Span = .{},
};

pub const StringIterator = struct {
    source: []const u8,
    offset: usize,
    end: usize,

    pub fn init(source: []const u8, list: bencode.Span) Error!StringIterator {
        if (list.start == 0 and list.end == 0) return .{ .source = source, .offset = 0, .end = 0 };
        if (list.start >= list.end or list.end > source.len or list.end - list.start < 2 or
            source[list.start] != 'l' or source[list.end - 1] != 'e') return error.InvalidList;
        return .{ .source = source, .offset = list.start + 1, .end = list.end - 1 };
    }

    pub fn next(self: *StringIterator) Error!?[]const u8 {
        if (self.offset == self.end) return null;
        const window = self.source[0..self.end];
        const colon = std.mem.indexOfScalarPos(u8, window, self.offset, ':') orelse
            return error.InvalidList;
        const digits = self.source[self.offset..colon];
        if (digits.len == 0 or digits.len > string_length_digits_max) return error.InvalidList;
        if (digits.len > 1 and digits[0] == '0') return error.InvalidList;
        const length = std.fmt.parseUnsigned(usize, digits, 10) catch return error.InvalidList;
        if (length > self.end - colon - 1) return error.InvalidList;
        const start = colon + 1;
        self.offset = start + length;
        return self.source[start..self.offset];
    }

    pub fn count(self: StringIterator) Error!u32 {
        var copy = self;
        var total: u32 = 0;
        while (try copy.next()) |_| total += 1;
        return total;
    }
};

pub const HintIterator = struct {
    first: StringIterator,
    second: StringIterator,

    pub fn next(self: *HintIterator) Error!?[]const u8 {
        if (try self.first.next()) |bytes| return bytes;
        return self.second.next();
    }
};

pub const LocalDataHints = struct {
    similar_info: bencode.Span = .{},
    similar_root: bencode.Span = .{},
    collections_info: bencode.Span = .{},
    collections_root: bencode.Span = .{},

    pub fn similar(self: LocalDataHints, source: []const u8) Error!HintIterator {
        return .{
            .first = try StringIterator.init(source, self.similar_info),
            .second = try StringIterator.init(source, self.similar_root),
        };
    }

    pub fn collections(self: LocalDataHints, source: []const u8) Error!HintIterator {
        return .{
            .first = try StringIterator.init(source, self.collections_info),
            .second = try StringIterator.init(source, self.collections_root),
        };
    }
};

pub fn read_extras(tree: bencode.Tree, dict_index: bencode.NodeIndex) Error!Extras {
    var extras: Extras = .{};
    if (tree.get(dict_index, "attr")) |index| {
        const span = try string_span(tree, index);
        const bytes = tree.bytes(span) orelse return error.InvalidAttributes;
        extras.attributes = Attributes.parse(bytes);
    }
    if (extras.attributes.padding and extras.attributes.symlink) return error.InvalidAttributes;
    if (tree.get(dict_index, "sha1")) |index| {
        const span = try string_span(tree, index);
        if (span.end - span.start != file_hash_bytes_len) return error.InvalidFileHash;
        extras.sha1 = span;
    }
    const symlink_index = tree.get(dict_index, "symlink path");
    if ((symlink_index != null) != extras.attributes.symlink) return error.InvalidSymlink;
    if (symlink_index) |index| extras.symlink_path = try symlink_list(tree, index);
    return extras;
}

fn symlink_list(tree: bencode.Tree, index: bencode.NodeIndex) Error!bencode.Span {
    const list = tree.get_node(index) orelse return error.InvalidSymlink;
    if (list.data != .list) return error.InvalidFieldType;
    if (list.child_count == 0 or list.child_count > symlink_depth_max) return error.InvalidSymlink;
    var current = list.first_child;
    for (0..list.child_count) |_| {
        const component = tree.get_node(current) orelse return error.InvalidSymlink;
        if (component.data != .string) return error.InvalidFieldType;
        const bytes = tree.bytes(component.data.string) orelse return error.InvalidSymlink;
        validate_component(bytes) catch return error.InvalidSymlink;
        current = component.next_sibling;
    }
    return list.raw;
}

pub fn validate_component(bytes: []const u8) error{InvalidPath}!void {
    if (bytes.len == 0 or !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidPath;
    if (std.mem.eql(u8, bytes, ".") or std.mem.eql(u8, bytes, "..")) return error.InvalidPath;
    for (bytes) |byte| switch (byte) {
        0, '/', '\\', ':' => return error.InvalidPath,
        else => {},
    };
}

pub fn read_hints(
    tree: bencode.Tree,
    root_index: bencode.NodeIndex,
    info_index: bencode.NodeIndex,
) Error!LocalDataHints {
    return .{
        .similar_info = try hint_list(tree, info_index, "similar", .info_hash),
        .similar_root = try hint_list(tree, root_index, "similar", .info_hash),
        .collections_info = try hint_list(tree, info_index, "collections", .text),
        .collections_root = try hint_list(tree, root_index, "collections", .text),
    };
}

const HintKind = enum { info_hash, text };

fn hint_list(
    tree: bencode.Tree,
    dict_index: bencode.NodeIndex,
    key: []const u8,
    kind: HintKind,
) Error!bencode.Span {
    if (dict_index == .null) return .{};
    const index = tree.get(dict_index, key) orelse return .{};
    const list = tree.get_node(index) orelse return error.InvalidLocalDataHints;
    if (list.data != .list) return error.InvalidLocalDataHints;
    if (list.child_count > hint_entries_max) return error.InvalidLocalDataHints;
    var current = list.first_child;
    for (0..list.child_count) |_| {
        const entry = tree.get_node(current) orelse return error.InvalidLocalDataHints;
        if (entry.data != .string) return error.InvalidLocalDataHints;
        const bytes = tree.bytes(entry.data.string) orelse return error.InvalidLocalDataHints;
        switch (kind) {
            .info_hash => if (bytes.len != info_hash_bytes_len)
                return error.InvalidLocalDataHints,
            .text => if (bytes.len == 0 or !std.unicode.utf8ValidateSlice(bytes))
                return error.InvalidLocalDataHints,
        }
        current = entry.next_sibling;
    }
    return list.raw;
}

fn string_span(tree: bencode.Tree, index: bencode.NodeIndex) Error!bencode.Span {
    const node = tree.get_node(index) orelse return error.InvalidFieldType;
    return switch (node.data) {
        .string => |span| span,
        else => error.InvalidFieldType,
    };
}

fn parse_extras(source: []const u8) !Extras {
    var nodes: [32]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(source, &nodes, .{});
    return read_extras(tree, tree.root_index);
}

test "file attributes: flags parse in any order and unknown flags are ignored" {
    const parsed = Attributes.parse("hzxqp");
    try std.testing.expect(parsed.padding and parsed.executable and parsed.hidden);
    try std.testing.expect(!parsed.symlink);
    try std.testing.expect(!Attributes.parse("").any());
    try std.testing.expect(Attributes.parse("lx").eql_content(Attributes.parse("xl")));
    try std.testing.expect(!Attributes.parse("x").eql_content(Attributes.parse("h")));
    try std.testing.expect(Attributes.parse("px").eql_content(Attributes.parse("x")));
}

test "file attributes: symlink path sha1 and attribute combinations are validated" {
    const source = "d4:attr1:l4:sha120:0123456789abcdefghij12:symlink pathl1:a1:bee";
    const extras = try parse_extras(source);
    try std.testing.expect(extras.attributes.symlink);
    try std.testing.expectEqualStrings("0123456789abcdefghij", source[extras.sha1.start..][0..20]);
    var iterator = try StringIterator.init(source, extras.symlink_path);
    try std.testing.expectEqualStrings("a", (try iterator.next()).?);
    try std.testing.expectEqualStrings("b", (try iterator.next()).?);
    try std.testing.expect((try iterator.next()) == null);
    try std.testing.expectEqual(@as(u32, 2), try (try StringIterator.init(
        source,
        extras.symlink_path,
    )).count());
    const Case = struct { source: []const u8, expected: Error };
    for ([_]Case{
        .{ .source = "d4:attr1:le", .expected = error.InvalidSymlink },
        .{ .source = "d12:symlink pathl1:aee", .expected = error.InvalidSymlink },
        .{ .source = "d4:attr1:l12:symlink pathl2:..ee", .expected = error.InvalidSymlink },
        .{ .source = "d4:attr1:l12:symlink pathlee", .expected = error.InvalidSymlink },
        .{ .source = "d4:attr1:l12:symlink pathl3:a/bee", .expected = error.InvalidSymlink },
        .{ .source = "d4:attr1:l12:symlink path1:ae", .expected = error.InvalidFieldType },
        .{ .source = "d4:attr2:ple", .expected = error.InvalidAttributes },
        .{ .source = "d4:attri1ee", .expected = error.InvalidFieldType },
        .{ .source = "d4:sha13:abce", .expected = error.InvalidFileHash },
        .{ .source = "d4:sha1i1ee", .expected = error.InvalidFieldType },
    }) |case| {
        try std.testing.expectError(case.expected, parse_extras(case.source));
    }
}

test "file attributes: raw string iterator rejects hostile list encodings" {
    const hostile = [_][]const u8{ "l01:ae", "l2:ae", "l:ae", "l1ae", "le1", "x1:ae" };
    for (hostile) |source| {
        const span: bencode.Span = .{ .start = 0, .end = @intCast(source.len) };
        var iterator = StringIterator.init(source, span) catch continue;
        while (iterator.next() catch null) |_| {}
        try std.testing.expectError(error.InvalidList, (try StringIterator.init(
            source,
            span,
        )).count());
    }
    var absent = try StringIterator.init("", .{});
    try std.testing.expect((try absent.next()) == null);
}

test "file attributes: local data hints merge info and root lists with strict entries" {
    const info = "d11:collectionsl3:foo3:bare7:similarl20:aaaaaaaaaaaaaaaaaaaaee";
    const source = "d11:collectionsl3:baze4:info" ++ info ++
        "7:similarl20:bbbbbbbbbbbbbbbbbbbbee";
    var nodes: [32]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(source, &nodes, .{});
    const info_index = tree.get(tree.root_index, "info").?;
    const hints = try read_hints(tree, tree.root_index, info_index);
    var similar = try hints.similar(source);
    try std.testing.expectEqualStrings("aaaaaaaaaaaaaaaaaaaa", (try similar.next()).?);
    try std.testing.expectEqualStrings("bbbbbbbbbbbbbbbbbbbb", (try similar.next()).?);
    try std.testing.expect((try similar.next()) == null);
    var collections = try hints.collections(source);
    try std.testing.expectEqualStrings("foo", (try collections.next()).?);
    try std.testing.expectEqualStrings("bar", (try collections.next()).?);
    try std.testing.expectEqualStrings("baz", (try collections.next()).?);
    try std.testing.expect((try collections.next()) == null);
    const empty = try read_hints(tree, .null, .null);
    var none = try empty.similar(source);
    try std.testing.expect((try none.next()) == null);
    for ([_][]const u8{ "d7:similarl3:abcee", "d7:similar1:xe", "d11:collectionsl0:ee" }) |bad| {
        const hostile = try bencode.parse_with_buffer(bad, &nodes, .{});
        try std.testing.expectError(
            error.InvalidLocalDataHints,
            read_hints(hostile, hostile.root_index, .null),
        );
    }
}
