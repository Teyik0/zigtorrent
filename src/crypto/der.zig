const std = @import("std");

pub const bytes_max = 16384;
pub const depth_max = 16;
pub const nodes_max = 512;
pub const Error = error{
    InvalidDer,
    UnsupportedDerTag,
    DerTooLarge,
    NestingTooDeep,
    TooManyDerNodes,
};

pub const Element = struct {
    tag: u8,
    start: u32,
    content_start: u32,
    end: u32,

    pub fn content(self: Element, source: []const u8) []const u8 {
        return source[self.content_start..self.end];
    }

    pub fn encoded(self: Element, source: []const u8) []const u8 {
        return source[self.start..self.end];
    }
};

pub fn read(source: []const u8, offset: u32) Error!Element {
    if (source.len > bytes_max) return error.DerTooLarge;
    if (offset > source.len or source.len - offset < 2) return error.InvalidDer;
    const tag = source[offset];
    if (tag & 31 == 31) return error.UnsupportedDerTag;
    var cursor: u32 = offset + 2;
    const length_byte = source[offset + 1];
    var length: u32 = length_byte;
    if (length_byte >= 128) {
        const count = length_byte & 127;
        if (count == 0 or count > 4 or count > source.len - cursor) return error.InvalidDer;
        if (source[cursor] == 0) return error.InvalidDer;
        length = 0;
        for (source[cursor..][0..count]) |byte| length = (length << 8) | byte;
        cursor += count;
        if (length < 128) return error.InvalidDer;
    }
    if (length > source.len - cursor) return error.InvalidDer;
    const result = Element{
        .tag = tag,
        .start = offset,
        .content_start = cursor,
        .end = cursor + length,
    };
    try validate_value(tag, result.content(source));
    return result;
}

const Frame = struct { end: u32, tag: u8, previous: ?Element = null };

pub fn validate(source: []const u8) Error!void {
    const root = try read(source, 0);
    if (root.end != source.len) return error.InvalidDer;
    if (root.tag & 32 == 0) return;
    var stack: [depth_max]Frame = undefined;
    stack[0] = .{ .end = root.end, .tag = root.tag };
    var depth: usize = 1;
    var cursor = root.content_start;
    var count: usize = 1;
    while (depth != 0) {
        const frame = &stack[depth - 1];
        if (cursor == frame.end) {
            depth -= 1;
            continue;
        }
        if (cursor > frame.end) return error.InvalidDer;
        if (count == nodes_max) return error.TooManyDerNodes;
        const element = try read(source, cursor);
        if (element.end > frame.end) return error.InvalidDer;
        if (frame.tag == 0x31) {
            if (frame.previous) |previous| {
                if (std.mem.order(u8, previous.encoded(source), element.encoded(source)) == .gt) {
                    return error.InvalidDer;
                }
            }
            frame.previous = element;
        }
        count += 1;
        cursor = element.end;
        if (element.tag & 32 != 0) {
            if (depth == depth_max) return error.NestingTooDeep;
            stack[depth] = .{ .end = element.end, .tag = element.tag };
            depth += 1;
            cursor = element.content_start;
        }
    }
}

fn validate_value(tag: u8, value: []const u8) Error!void {
    if (tag & 192 != 0) return;
    if (tag == 0x30 or tag == 0x31) return;
    if (tag & 32 != 0) return error.InvalidDer;
    switch (tag) {
        1 => if (value.len != 1 or (value[0] != 0 and value[0] != 255)) return error.InvalidDer,
        2, 10 => try validate_integer(value),
        3 => try validate_bits(value),
        4 => {},
        5 => if (value.len != 0) return error.InvalidDer,
        6 => try validate_oid(value),
        12 => if (!std.unicode.utf8ValidateSlice(value)) return error.InvalidDer,
        18, 19, 20, 22, 23, 24, 26, 28, 30 => {},
        else => return error.UnsupportedDerTag,
    }
}

fn validate_integer(value: []const u8) Error!void {
    if (value.len == 0) return error.InvalidDer;
    if (value.len == 1) return;
    if ((value[0] == 0 and value[1] < 128) or
        (value[0] == 255 and value[1] >= 128)) return error.InvalidDer;
}

fn validate_bits(value: []const u8) Error!void {
    if (value.len == 0 or value[0] > 7) return error.InvalidDer;
    if (value.len == 1) {
        if (value[0] != 0) return error.InvalidDer;
        return;
    }
    const shift: u3 = @intCast(value[0]);
    if (value[value.len - 1] & ((@as(u8, 1) << shift) - 1) != 0) return error.InvalidDer;
}

pub fn validate_oid(value: []const u8) Error!void {
    if (value.len == 0) return error.InvalidDer;
    var first = true;
    for (value) |byte| {
        if (first and byte == 128) return error.InvalidDer;
        first = byte & 128 == 0;
    }
    if (!first) return error.InvalidDer;
}

test "DER: canonical lengths primitive values and set order" {
    for ([_][]const u8{
        "\x30\x06\x02\x01\x01\x05\x00\x05\x00",
        "\x02\x00",
        "\x02\x02\x00\x01",
        "\x01\x01\x01",
        "\x03\x02\x01\x01",
        "\x06\x01\x80",
        "\x04\x81\x01x",
        "\x30\x80\x00\x00",
        "\x31\x06\x02\x01\x02\x02\x01\x01",
        "\x05\x00x",
    }) |source| {
        if (validate(source)) |_| return error.TestUnexpectedResult else |_| {}
    }
    try validate("\x30\x05\x02\x01\x01\x05\x00");
    try validate("\x31\x06\x02\x01\x01\x02\x01\x02");
    try validate("\x03\x01\x00");
}

test "DER: truncations and fixed depth node byte budgets" {
    const source = "\x30\x05\x02\x01\x01\x05\x00";
    for (0..source.len) |length| {
        if (validate(source[0..length])) |_| return error.TestUnexpectedResult else |_| {}
    }
    var nested: [2 * (depth_max + 1)]u8 = undefined;
    for (0..depth_max + 1) |index| {
        nested[2 * index] = 0x30;
        nested[2 * index + 1] = @intCast(nested.len - 2 * index - 2);
    }
    try std.testing.expectError(error.NestingTooDeep, validate(&nested));
    var many: [4 + 2 * nodes_max]u8 = undefined;
    many[0..4].* = .{ 0x30, 0x82, 4, 0 };
    for (0..nodes_max) |index| many[4 + index * 2 ..][0..2].* = .{ 5, 0 };
    try std.testing.expectError(error.TooManyDerNodes, validate(&many));
    var large: [bytes_max + 1]u8 = undefined;
    try std.testing.expectError(error.DerTooLarge, read(&large, 0));
    try std.testing.expectError(error.UnsupportedDerTag, read(&.{ 0x1f, 0 }, 0));
}

test "DER: bounded hostile encoding fuzz remains within input" {
    try std.testing.fuzz({}, fuzz_der, .{});
}

fn fuzz_der(_: void, smith: *std.testing.Smith) !void {
    var buffer: [512]u8 = undefined;
    const source = buffer[0..smith.index(buffer.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    const element = read(source, smith.value(u32)) catch null;
    if (element) |value| {
        try std.testing.expect(value.start < value.content_start and value.end <= source.len);
    }
    validate(source) catch return;
    try std.testing.expectEqual(source.len, (try read(source, 0)).end);
}
