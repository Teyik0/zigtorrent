const std = @import("std");

pub const bytes_max = 65536;
pub const tokens_max = 256;
pub const depth_max = 16;
pub const Kind = enum { object, array, string, scalar };
pub const Node = struct { kind: Kind, start: u32, end: u32, next: u16 };
const Frame = struct { node: u16, state: u8 = 0 };
pub const Workspace = struct {
    nodes: [tokens_max]Node = undefined,
    count: u16 = 0,
    stack: [depth_max]Frame = undefined,
    depth: usize = 0,
};

pub fn parse(workspace: *Workspace, source: []const u8) !void {
    if (source.len > bytes_max) return error.InputTooLarge;
    workspace.count = 0;
    workspace.depth = 0;
    var offset: usize = 0;
    whitespace(source, &offset);
    try value(workspace, source, &offset);
    while (workspace.depth != 0) {
        whitespace(source, &offset);
        if (offset == source.len) return error.InvalidJson;
        const frame = &workspace.stack[workspace.depth - 1];
        const object = workspace.nodes[frame.node].kind == .object;
        const closing: u8 = if (object) '}' else ']';
        if (frame.state == 0 and source[offset] == closing or
            frame.state == 3 and source[offset] == closing)
        {
            offset += 1;
            workspace.nodes[frame.node].end = @intCast(offset);
            workspace.nodes[frame.node].next = workspace.count;
            workspace.depth -= 1;
        } else if (frame.state == 3) {
            if (source[offset] != ',') return error.InvalidJson;
            offset += 1;
            frame.state = 4;
        } else if (object and (frame.state == 0 or frame.state == 4)) {
            if (source[offset] != '"') return error.InvalidJson;
            try string_node(workspace, source, &offset);
            frame.state = 1;
        } else if (object and frame.state == 1) {
            if (source[offset] != ':') return error.InvalidJson;
            offset += 1;
            frame.state = 2;
        } else {
            frame.state = 3;
            try value(workspace, source, &offset);
        }
    }
    whitespace(source, &offset);
    if (offset != source.len) return error.InvalidJson;
}

fn whitespace(source: []const u8, offset: *usize) void {
    while (offset.* < source.len) : (offset.* += 1) {
        switch (source[offset.*]) {
            ' ', '\t', '\r', '\n' => {},
            else => return,
        }
    }
}

fn append(workspace: *Workspace, kind: Kind, start: usize, end: usize) !u16 {
    if (workspace.count == tokens_max) return error.TooManyTokens;
    const index = workspace.count;
    workspace.count += 1;
    workspace.nodes[index] = .{
        .kind = kind,
        .start = @intCast(start),
        .end = @intCast(end),
        .next = workspace.count,
    };
    return index;
}

fn value(workspace: *Workspace, source: []const u8, offset: *usize) !void {
    whitespace(source, offset);
    if (offset.* == source.len) return error.InvalidJson;
    const start = offset.*;
    switch (source[start]) {
        '{', '[' => {
            if (workspace.depth == depth_max) return error.NestingTooDeep;
            const kind: Kind = if (source[start] == '{') .object else .array;
            const index = try append(workspace, kind, start, 0);
            workspace.stack[workspace.depth] = .{ .node = index };
            workspace.depth += 1;
            offset.* += 1;
        },
        '"' => try string_node(workspace, source, offset),
        else => {
            while (offset.* < source.len) : (offset.* += 1) {
                if (std.mem.indexOfScalar(u8, " \r\n\t,]}", source[offset.*]) != null) break;
            }
            const text = source[start..offset.*];
            if (!std.mem.eql(u8, text, "true") and !std.mem.eql(u8, text, "false") and
                !std.mem.eql(u8, text, "null")) try number(text);
            _ = try append(workspace, .scalar, start, offset.*);
        },
    }
}

fn number(text: []const u8) !void {
    var index: usize = 0;
    if (index < text.len and text[index] == '-') index += 1;
    if (index == text.len) return error.InvalidJson;
    if (text[index] == '0') {
        index += 1;
    } else {
        if (text[index] < '1' or text[index] > '9') return error.InvalidJson;
        while (index < text.len and std.ascii.isDigit(text[index])) index += 1;
    }
    if (index < text.len and text[index] == '.') {
        index += 1;
        const start = index;
        while (index < text.len and std.ascii.isDigit(text[index])) index += 1;
        if (start == index) return error.InvalidJson;
    }
    if (index < text.len and (text[index] == 'e' or text[index] == 'E')) {
        index += 1;
        if (index < text.len and (text[index] == '+' or text[index] == '-')) index += 1;
        const start = index;
        while (index < text.len and std.ascii.isDigit(text[index])) index += 1;
        if (start == index) return error.InvalidJson;
    }
    if (index != text.len) return error.InvalidJson;
}

fn string_node(workspace: *Workspace, source: []const u8, offset: *usize) !void {
    const start = offset.*;
    offset.* += 1;
    while (offset.* < source.len and source[offset.*] != '"') {
        _ = try codepoint(source, offset);
    }
    if (offset.* == source.len) return error.InvalidJson;
    offset.* += 1;
    _ = try append(workspace, .string, start, offset.*);
}

fn hex(source: []const u8, offset: *usize) !u16 {
    if (source.len - offset.* < 4) return error.InvalidJson;
    var result: u16 = 0;
    for (source[offset.*..][0..4]) |byte| {
        result = result * 16 + (std.fmt.charToDigit(byte, 16) catch return error.InvalidJson);
    }
    offset.* += 4;
    return result;
}

fn codepoint(source: []const u8, offset: *usize) !u21 {
    const byte = source[offset.*];
    offset.* += 1;
    if (byte < 0x20 or byte == '"') return error.InvalidJson;
    if (byte == '\\') {
        if (offset.* == source.len) return error.InvalidJson;
        const escaped = source[offset.*];
        offset.* += 1;
        switch (escaped) {
            '"', '\\', '/' => return escaped,
            'b' => return 8,
            'f' => return 12,
            'n' => return 10,
            'r' => return 13,
            't' => return 9,
            'u' => {
                const first = try hex(source, offset);
                if (first >= 0xdc00 and first <= 0xdfff) return error.InvalidJson;
                if (first < 0xd800 or first > 0xdbff) return first;
                if (source.len - offset.* < 6 or
                    !std.mem.eql(u8, source[offset.*..][0..2], "\\u")) return error.InvalidJson;
                offset.* += 2;
                const second = try hex(source, offset);
                if (second < 0xdc00 or second > 0xdfff) return error.InvalidJson;
                return 0x10000 + (@as(u21, first - 0xd800) << 10) + (second - 0xdc00);
            },
            else => return error.InvalidJson,
        }
    }
    const width = std.unicode.utf8ByteSequenceLength(byte) catch return error.InvalidJson;
    const start = offset.* - 1;
    if (width > source.len - start) return error.InvalidJson;
    offset.* = start + width;
    return std.unicode.utf8Decode(source[start..offset.*]) catch return error.InvalidJson;
}

pub fn decode(source: []const u8, node: Node, output: []u8, binary: bool) ![]const u8 {
    if (node.kind != .string) return error.InvalidTrackerReply;
    var offset: usize = node.start + 1;
    var length: usize = 0;
    while (offset < node.end - 1) {
        const point = try codepoint(source, &offset);
        if (binary) {
            if (point > 255) return error.InvalidTrackerIdentity;
            if (length == output.len) return error.OutputTooSmall;
            output[length] = @intCast(point);
            length += 1;
        } else {
            var bytes: [4]u8 = undefined;
            const count = std.unicode.utf8Encode(point, &bytes) catch return error.InvalidJson;
            if (count > output.len - length) return error.OutputTooSmall;
            @memcpy(output[length..][0..count], bytes[0..count]);
            length += count;
        }
    }
    return output[0..length];
}

pub fn field(workspace: *const Workspace, source: []const u8, object: u16, key: []const u8) !?u16 {
    if (workspace.nodes[object].kind != .object) return error.InvalidTrackerReply;
    var index: u16 = object + 1;
    var found: ?u16 = null;
    var buffer: [256]u8 = undefined;
    while (index < workspace.nodes[object].next) {
        const name = decode(source, workspace.nodes[index], &buffer, false) catch |err| {
            if (err == error.OutputTooSmall) {
                index = workspace.nodes[index + 1].next;
                continue;
            }
            return err;
        };
        const value_index = index + 1;
        if (std.mem.eql(u8, name, key)) {
            if (found != null) return error.DuplicateField;
            found = value_index;
        }
        index = workspace.nodes[value_index].next;
    }
    return found;
}

test "tracker JSON: strict full syntax hostile strings and numeric grammar" {
    var workspace: Workspace = .{};
    const invalid = [_][]const u8{
        "",
        "{}x",
        "[1,]",
        "{\"x\":}",
        "{,}",
        "[+1]",
        "[01]",
        "[1.]",
        "[1e]",

        "[NaN]",
        "[tru]",
        "{\"x\" 1}",
        "[\"\xff\"]",
        "[\"\xc0\x80\"]",
        "[\"\\uD800\"]",
        "[\"\\uDC00\"]",
        "[\"\\uD800\\u0041\"]",
        "[\"\\x41\"]",

        "[\"a\n\"]",
        "[\"\\u000z\"]",
        "[\"\\",
        "[1 2]",
        "{\"x\":1,}",
    };
    for (invalid) |source| {
        try std.testing.expectError(error.InvalidJson, parse(&workspace, source));
    }
    const valid = [_][]const u8{
        "{}",                   "[]", "[0,-0,1.2e-3,true,false,null]", "{\"x\":[{},[2]]}",
        "[\"\\uD83D\\uDE00\"]",
        " [\"é\"]\n",
    };
    for (valid) |source| try parse(&workspace, source);
    try parse(&workspace, "[\"\\uD83D\\uDE00\"]");
    var decoded: [4]u8 = undefined;
    try std.testing.expectEqualStrings("😀", try decode(
        "[\"\\uD83D\\uDE00\"]",
        workspace.nodes[1],
        &decoded,
        false,
    ));
    try std.testing.expectError(error.InvalidTrackerIdentity, decode(
        "[\"\\uD83D\\uDE00\"]",
        workspace.nodes[1],
        &decoded,
        true,
    ));
}

test "tracker JSON: source nesting and token quotas are fixed" {
    var workspace: Workspace = .{};
    const source: [bytes_max + 1]u8 = @splat(' ');
    try std.testing.expectError(error.InputTooLarge, parse(&workspace, &source));
    var nesting: [34]u8 = undefined;
    @memset(nesting[0..17], '[');
    @memset(nesting[17..], ']');
    try std.testing.expectError(error.NestingTooDeep, parse(&workspace, &nesting));
    var many: [600]u8 = undefined;
    many[0] = '[';
    for (0..256) |index| {
        many[1 + index * 2] = '0';
        many[2 + index * 2] = ',';
    }
    many[512] = ']';
    try std.testing.expectError(error.TooManyTokens, parse(&workspace, many[0..513]));
}

fn fuzz_json(_: void, smith: *std.testing.Smith) !void {
    var workspace: Workspace = .{};
    var buffer: [1024]u8 = undefined;
    const source = buffer[0..smith.slice(&buffer)];
    parse(&workspace, source) catch return;
    for (workspace.nodes[0..workspace.count]) |node| {
        try std.testing.expect(node.start <= node.end);
        try std.testing.expect(node.end <= source.len);
        try std.testing.expect(node.next <= workspace.count);
    }
}

test "tracker JSON: bounded hostile fuzz" {
    try std.testing.fuzz({}, fuzz_json, .{});
}
