const std = @import("std");

pub const depth_max = 32;
pub const bytes_len_max = 4 * 1024 * 1024;
pub const elements_max = 1 << 18;
pub const attributes_max = 32;
pub const name_bytes_max = 256;
pub const entity_bytes_max = 12;

pub const Element = struct {
    name: []const u8,
    attributes: []const u8,
    empty: bool,
};

pub const Event = union(enum) {
    open: Element,
    close: []const u8,
    text: []const u8,
    cdata: []const u8,
};

pub const Reader = struct {
    input: []const u8,
    offset: usize = 0,
    stack: [depth_max][]const u8 = undefined,
    depth: usize = 0,
    elements: usize = 0,
    root_closed: bool = false,
    pending_close: ?[]const u8 = null,

    pub fn init(input: []const u8) !Reader {
        if (input.len > bytes_len_max) return error.XmlTooLarge;
        if (!std.unicode.utf8ValidateSlice(input)) return error.InvalidXmlEncoding;
        for (input) |byte| {
            if (byte < 32 and byte != 9 and byte != 10 and byte != 13) {
                return error.InvalidXmlCharacter;
            }
        }
        const bom = "\xef\xbb\xbf";
        return .{ .input = input, .offset = if (std.mem.startsWith(u8, input, bom)) 3 else 0 };
    }

    pub fn next(self: *Reader) !?Event {
        if (self.pending_close) |name| {
            self.pending_close = null;
            return .{ .close = name };
        }
        while (self.offset < self.input.len) {
            if (self.input[self.offset] != '<') return try self.text();
            const rest = self.input[self.offset..];
            if (std.mem.startsWith(u8, rest, "<!--")) {
                try self.skip_past("-->", 4);
            } else if (std.mem.startsWith(u8, rest, "<?")) {
                try self.skip_past("?>", 2);
            } else if (std.mem.startsWith(u8, rest, "<![CDATA[")) {
                return try self.cdata();
            } else if (std.mem.startsWith(u8, rest, "<!")) {
                return error.XmlDoctypeForbidden;
            } else return try self.tag();
        }
        if (self.depth != 0 or !self.root_closed) return error.TruncatedXml;
        return null;
    }

    fn skip_past(self: *Reader, terminator: []const u8, prefix_len: usize) !void {
        const start = self.offset + prefix_len;
        const end = std.mem.indexOfPos(u8, self.input, start, terminator) orelse
            return error.TruncatedXml;
        self.offset = end + terminator.len;
    }

    fn text(self: *Reader) !Event {
        const start = self.offset;
        const end = std.mem.indexOfScalarPos(u8, self.input, start, '<') orelse self.input.len;
        self.offset = end;
        const raw = self.input[start..end];
        if (self.depth == 0 and std.mem.trim(u8, raw, " \r\n\t").len != 0) {
            return error.InvalidXml;
        }
        return .{ .text = raw };
    }

    fn cdata(self: *Reader) !Event {
        if (self.depth == 0) return error.InvalidXml;
        const start = self.offset + 9;
        const end = std.mem.indexOfPos(u8, self.input, start, "]]>") orelse
            return error.TruncatedXml;
        self.offset = end + 3;
        return .{ .cdata = self.input[start..end] };
    }

    fn tag(self: *Reader) !Event {
        const end = try tag_end(self.input, self.offset + 1);
        const token = self.input[self.offset + 1 .. end];
        self.offset = end + 1;
        if (token.len == 0) return error.InvalidXml;
        if (token[0] == '/') return try self.close(std.mem.trimEnd(u8, token[1..], " \t\r\n"));
        return try self.open(token);
    }

    fn close(self: *Reader, name: []const u8) !Event {
        if (self.depth == 0 or !std.mem.eql(u8, name, self.stack[self.depth - 1])) {
            return error.MismatchedXml;
        }
        self.depth -= 1;
        if (self.depth == 0) self.root_closed = true;
        return .{ .close = name };
    }

    fn open(self: *Reader, token: []const u8) !Event {
        if (self.root_closed) return error.MultipleRoots;
        const empty = token[token.len - 1] == '/';
        const content = if (empty) token[0 .. token.len - 1] else token;
        const name_end = std.mem.indexOfAny(u8, content, " \t\r\n") orelse content.len;
        const name = content[0..name_end];
        if (!valid_name(name)) return error.InvalidXmlName;
        const attributes = content[name_end..];
        try validate_attributes(attributes);
        if (self.depth == depth_max) return error.NestingTooDeep;
        if (self.elements == elements_max) return error.TooManyElements;
        self.elements += 1;
        if (empty) {
            self.pending_close = name;
            if (self.depth == 0) self.root_closed = true;
        } else {
            self.stack[self.depth] = name;
            self.depth += 1;
        }
        return .{ .open = .{ .name = name, .attributes = attributes, .empty = empty } };
    }
};

fn tag_end(input: []const u8, start: usize) !usize {
    var quote: ?u8 = null;
    var index = start;
    while (index < input.len) : (index += 1) {
        const byte = input[index];
        if (quote) |active| {
            if (byte == active) quote = null;
        } else if (byte == '"' or byte == '\'') {
            quote = byte;
        } else if (byte == '>') {
            return index;
        } else if (byte == '<') return error.InvalidXml;
    }
    return error.TruncatedXml;
}

pub fn local_name(name: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, name, ':') orelse return name;
    return name[colon + 1 ..];
}

fn valid_name(name: []const u8) bool {
    if (name.len == 0 or name.len > name_bytes_max) return false;
    const first = name[0];
    if (!(std.ascii.isAlphabetic(first) or first == '_' or first >= 0x80)) return false;
    for (name) |byte| {
        const allowed = std.ascii.isAlphanumeric(byte) or byte >= 0x80 or
            byte == '_' or byte == ':' or byte == '-' or byte == '.';
        if (!allowed) return false;
    }
    return true;
}

pub const Attribute = struct { name: []const u8, value: []const u8 };

pub const AttributeIterator = struct {
    rest: []const u8,
    count: usize = 0,

    pub fn init(attributes: []const u8) AttributeIterator {
        return .{ .rest = std.mem.trim(u8, attributes, " \t\r\n") };
    }

    pub fn next(self: *AttributeIterator) !?Attribute {
        if (self.rest.len == 0) return null;
        self.count += 1;
        if (self.count > attributes_max) return error.TooManyAttributes;
        const equal = std.mem.indexOfScalar(u8, self.rest, '=') orelse
            return error.InvalidAttribute;
        const name = std.mem.trim(u8, self.rest[0..equal], " \t\r\n");
        if (!valid_name(name)) return error.InvalidAttribute;
        var rest = std.mem.trimStart(u8, self.rest[equal + 1 ..], " \t\r\n");
        if (rest.len == 0 or (rest[0] != '"' and rest[0] != '\'')) return error.InvalidAttribute;
        const end = std.mem.indexOfScalarPos(u8, rest, 1, rest[0]) orelse
            return error.InvalidAttribute;
        const value = rest[1..end];
        if (std.mem.indexOfScalar(u8, value, '<') != null) return error.InvalidAttribute;
        rest = rest[end + 1 ..];
        if (rest.len != 0 and !std.ascii.isWhitespace(rest[0])) return error.InvalidAttribute;
        self.rest = std.mem.trimStart(u8, rest, " \t\r\n");
        return .{ .name = name, .value = value };
    }
};

fn validate_attributes(attributes: []const u8) !void {
    var iterator: AttributeIterator = .init(attributes);
    var names: [attributes_max][]const u8 = undefined;
    var count: usize = 0;
    while (try iterator.next()) |item| {
        for (names[0..count]) |previous| {
            if (std.mem.eql(u8, previous, item.name)) return error.DuplicateAttribute;
        }
        names[count] = item.name;
        count += 1;
    }
}

pub fn attribute(attributes: []const u8, name: []const u8) !?[]const u8 {
    var iterator: AttributeIterator = .init(attributes);
    while (try iterator.next()) |item| {
        if (std.mem.eql(u8, item.name, name)) return item.value;
    }
    return null;
}

pub fn attribute_ignore_case(attributes: []const u8, name: []const u8) !?[]const u8 {
    var iterator: AttributeIterator = .init(attributes);
    while (try iterator.next()) |item| {
        if (std.ascii.eqlIgnoreCase(item.name, name)) return item.value;
    }
    return null;
}

fn reference_end(raw: []const u8, start: usize) ?usize {
    var index = start + 1;
    while (index < raw.len and index - start <= entity_bytes_max) : (index += 1) {
        const byte = raw[index];
        if (byte == ';') return if (index == start + 1) null else index;
        if (!std.ascii.isAlphanumeric(byte) and byte != '#') return null;
    }
    return null;
}

fn entity(name: []const u8, output: *[4]u8) ![]const u8 {
    const named = [_]struct { []const u8, u8 }{
        .{ "lt", '<' },   .{ "gt", '>' },    .{ "amp", '&' },
        .{ "quot", '"' }, .{ "apos", '\'' },
    };
    for (named) |pair| {
        if (std.mem.eql(u8, name, pair[0])) {
            output[0] = pair[1];
            return output[0..1];
        }
    }
    if (name.len == 0 or name[0] != '#') return error.UnknownEntity;
    const hex = name.len > 1 and name[1] == 'x';
    const digits = if (hex) name[2..] else name[1..];
    if (digits.len == 0) return error.InvalidEntity;
    const code = std.fmt.parseUnsigned(u21, digits, if (hex) 16 else 10) catch
        return error.InvalidEntity;
    if (code == 0 or (code < 32 and code != 9 and code != 10 and code != 13)) {
        return error.InvalidEntity;
    }
    const length = std.unicode.utf8Encode(code, output) catch return error.InvalidEntity;
    return output[0..length];
}

pub fn needs_decoding(raw: []const u8) bool {
    return std.mem.indexOfScalar(u8, raw, '&') != null;
}

pub fn decode(raw: []const u8, output: []u8) ![]const u8 {
    var used: usize = 0;
    var index: usize = 0;
    while (index < raw.len) {
        var scratch: [4]u8 = undefined;
        var piece: []const u8 = raw[index .. index + 1];
        const end = if (raw[index] == '&') reference_end(raw, index) else null;
        if (end) |reference| {
            piece = try entity(raw[index + 1 .. reference], &scratch);
            index = reference + 1;
        } else index += 1;
        if (output.len - used < piece.len) return error.BufferTooSmall;
        @memcpy(output[used..][0..piece.len], piece);
        used += piece.len;
    }
    return output[0..used];
}

fn drain(input: []const u8) !usize {
    var reader: Reader = try .init(input);
    var count: usize = 0;
    while (try reader.next()) |_| count += 1;
    return count;
}

test "feed XML: comments instructions CDATA attributes and entities are bounded" {
    const input = "\xef\xbb\xbf<?xml version=\"1.0\" encoding=\"utf-8\"?><!-- c -->" ++
        "<rss a='1' b=\"x &amp; y\"><t>A &lt;b&gt; &#65;&#x42;</t><![CDATA[<raw>]]><e/></rss>";
    var reader: Reader = try .init(input);
    const root = (try reader.next()).?.open;
    try std.testing.expectEqualStrings("rss", root.name);
    try std.testing.expectEqualStrings("x &amp; y", (try attribute(root.attributes, "b")).?);
    try std.testing.expect(try attribute(root.attributes, "c") == null);
    var output: [64]u8 = undefined;
    try std.testing.expectEqualStrings("x & y", try decode("x &amp; y", &output));
    _ = (try reader.next()).?.open;
    const text = (try reader.next()).?.text;
    try std.testing.expectEqualStrings("A <b> AB", try decode(text, &output));
    _ = (try reader.next()).?.close;
    try std.testing.expectEqualStrings("<raw>", (try reader.next()).?.cdata);
    const empty = (try reader.next()).?.open;
    try std.testing.expect(empty.empty);
    try std.testing.expectEqualStrings("e", (try reader.next()).?.close);
    try std.testing.expectEqualStrings("rss", (try reader.next()).?.close);
    try std.testing.expect(try reader.next() == null);
    try std.testing.expectError(error.BufferTooSmall, decode("abc", output[0..2]));
}

test "feed XML: doctype entities mismatches truncation and depth fail explicitly" {
    const cases = .{
        .{ "<!DOCTYPE r [<!ENTITY x \"y\">]><r>&x;</r>", error.XmlDoctypeForbidden },
        .{ "<r></s>", error.MismatchedXml },
        .{ "<r>", error.TruncatedXml },
        .{ "<r><![CDATA[x</r>", error.TruncatedXml },
        .{ "<r/><r/>", error.MultipleRoots },
        .{ "text<r/>", error.InvalidXml },
        .{ "<r a='1' a='2'/>", error.DuplicateAttribute },
        .{ "<r a=1/>", error.InvalidAttribute },
        .{ "<1r/>", error.InvalidXmlName },
        .{ "<r a='<'/>", error.InvalidAttribute },
        .{ "<r>\x01</r>", error.InvalidXmlCharacter },
        .{ "<r>\xff</r>", error.InvalidXmlEncoding },
    };
    inline for (cases) |case| try std.testing.expectError(case[1], drain(case[0]));
    var output: [64]u8 = undefined;
    const references = .{
        .{ "&unknown;", error.UnknownEntity },
        .{ "&#0;", error.InvalidEntity },
        .{ "&#xD800;", error.InvalidEntity },
        .{ "&#x110000;", error.InvalidEntity },
        .{ "&#;", error.InvalidEntity },
    };
    inline for (references) |case| {
        try std.testing.expectError(case[1], decode(case[0], &output));
    }
    try std.testing.expectEqualStrings("a&b=c & d", try decode("a&b=c &amp; d", &output));
    try std.testing.expectEqualStrings("&;&", try decode("&;&", &output));
    var deep: [(depth_max + 1) * 3]u8 = undefined;
    for (0..depth_max + 1) |index| @memcpy(deep[index * 3 ..][0..3], "<a>");
    try std.testing.expectError(error.NestingTooDeep, drain(&deep));
    var many: [attributes_max * 8 + 8]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&many);
    try writer.writeAll("<r");
    for (0..attributes_max + 1) |index| try writer.print(" a{d}=''", .{index});
    try writer.writeAll("/>");
    try std.testing.expectError(error.TooManyAttributes, drain(writer.buffered()));
}

test "feed XML: fuzz arbitrary documents without unbounded work" {
    try std.testing.fuzz({}, fuzz_documents, .{});
}

fn fuzz_documents(_: void, smith: *std.testing.Smith) !void {
    var source: [512]u8 = undefined;
    const length = smith.index(source.len + 1);
    for (source[0..length]) |*byte| byte.* = smith.value(u8);
    var reader = Reader.init(source[0..length]) catch return;
    var output: [512]u8 = undefined;
    for (0..source.len + 2) |_| {
        const event = reader.next() catch return orelse return;
        switch (event) {
            .text => |raw| _ = decode(raw, &output) catch return,
            .open => |element| {
                var iterator: AttributeIterator = .init(element.attributes);
                while (iterator.next() catch return) |item| {
                    _ = decode(item.value, &output) catch return;
                }
            },
            else => {},
        }
    }
    return error.TestUnexpectedProgress;
}
