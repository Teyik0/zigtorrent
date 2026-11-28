const std = @import("std");

pub const depth_max = 32;
pub const bytes_len_max = 65536;
pub const Event = union(enum) { open: []const u8, close: []const u8, text: []const u8 };
pub const Reader = struct {
    input: []const u8,
    offset: usize = 0,
    stack: [depth_max][]const u8 = undefined,
    depth: usize = 0,
    elements: usize = 0,
    root_closed: bool = false,
    pending_close: ?[]const u8 = null,

    pub fn next(self: *Reader) !?Event {
        if (self.input.len > bytes_len_max) return error.XmlTooLarge;
        if (self.offset == 0) {
            if (!std.unicode.utf8ValidateSlice(self.input)) return error.InvalidXmlEncoding;
            for (self.input) |byte| {
                if (byte < 32 and byte != 9 and byte != 10 and byte != 13)
                    return error.InvalidXmlCharacter;
            }
            if (std.mem.startsWith(u8, self.input, "<?xml ")) {
                const end = std.mem.indexOf(u8, self.input, "?>") orelse
                    return error.TruncatedXml;
                if (end > 128) return error.InvalidXmlDeclaration;
                const declaration = self.input[6..end];
                if (!std.mem.startsWith(u8, declaration, "version=\"1.0\"") and
                    !std.mem.startsWith(u8, declaration, "version='1.0'"))
                    return error.InvalidXmlDeclaration;
                try validate_attributes(declaration);
                self.offset = end + 2;
            }
        }
        if (self.pending_close) |name| {
            self.pending_close = null;
            return .{ .close = name };
        }
        try self.skip_comments();
        if (self.offset == self.input.len) {
            if (self.depth != 0 or !self.root_closed) return error.TruncatedXml;
            return null;
        }
        if (self.input[self.offset] != '<') {
            const start = self.offset;
            while (self.offset < self.input.len and self.input[self.offset] != '<')
                self.offset += 1;
            const text = self.input[start..self.offset];
            try validate_entities(text);
            if (self.depth == 0 and std.mem.trim(u8, text, " \r\n\t").len != 0)
                return error.InvalidXml;
            return .{ .text = text };
        }
        const end = std.mem.indexOfScalarPos(u8, self.input, self.offset, '>') orelse
            return error.TruncatedXml;
        const token = self.input[self.offset + 1 .. end];
        self.offset = end + 1;
        if (token.len == 0 or token[0] == '!' or token[0] == '?')
            return error.XmlDeclarationForbidden;
        if (token[0] == '/') return try self.close(token[1..]);
        return try self.open(token);
    }

    fn skip_comments(self: *Reader) !void {
        while (std.mem.startsWith(u8, self.input[self.offset..], "<!--")) {
            const start = self.offset + 4;
            const end = std.mem.indexOfPos(u8, self.input, start, "-->") orelse
                return error.TruncatedXml;
            if (std.mem.indexOf(u8, self.input[start..end], "--") != null)
                return error.InvalidXmlComment;
            self.offset = end + 3;
        }
    }

    fn close(self: *Reader, name: []const u8) !Event {
        if (self.depth == 0 or !std.mem.eql(u8, name, self.stack[self.depth - 1]))
            return error.MismatchedXml;
        self.depth -= 1;
        if (self.depth == 0) self.root_closed = true;
        return .{ .close = local_name(name) };
    }

    fn open(self: *Reader, token: []const u8) !Event {
        if (self.root_closed) return error.MultipleRoots;
        const empty = token[token.len - 1] == '/';
        const content = if (empty) token[0 .. token.len - 1] else token;
        const name_end = std.mem.indexOfAny(u8, content, " \t\r\n") orelse content.len;
        const name = content[0..name_end];
        if (!valid_name(name)) return error.InvalidXmlName;
        try validate_attributes(content[name_end..]);
        if (self.depth == depth_max) return error.NestingTooDeep;
        self.elements += 1;
        if (self.elements > 2048) return error.TooManyElements;
        self.stack[self.depth] = name;
        if (empty) {
            self.pending_close = local_name(name);
            if (self.depth == 0) self.root_closed = true;
        } else self.depth += 1;
        return .{ .open = local_name(name) };
    }
};

pub fn local_name(name: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, name, ':') orelse return name;
    return name[colon + 1 ..];
}

fn valid_name(name: []const u8) bool {
    if (name.len == 0 or !(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
    for (name) |byte| {
        if (!(std.ascii.isAlphanumeric(byte) or byte == '_' or byte == ':' or
            byte == '-' or byte == '.')) return false;
    }
    return true;
}

fn validate_attributes(input: []const u8) !void {
    var rest = std.mem.trim(u8, input, " \t\r\n");
    var count: usize = 0;
    while (rest.len != 0) {
        count += 1;
        if (count > 16) return error.TooManyAttributes;
        const equal = std.mem.indexOfScalar(u8, rest, '=') orelse return error.InvalidAttribute;
        const name = std.mem.trim(u8, rest[0..equal], " \t\r\n");
        if (!valid_name(name)) return error.InvalidAttribute;
        rest = std.mem.trimStart(u8, rest[equal + 1 ..], " \t\r\n");
        if (rest.len == 0 or (rest[0] != '"' and rest[0] != '\''))
            return error.InvalidAttribute;
        const end = std.mem.indexOfScalarPos(u8, rest, 1, rest[0]) orelse
            return error.InvalidAttribute;
        if (std.mem.indexOfScalar(u8, rest[1..end], '<') != null)
            return error.InvalidAttribute;
        try validate_entities(rest[1..end]);
        rest = rest[end + 1 ..];
        if (rest.len != 0 and !std.ascii.isWhitespace(rest[0])) return error.InvalidAttribute;
        rest = std.mem.trimStart(u8, rest, " \t\r\n");
    }
}

const predefined_entities = [_][]const u8{ "amp;", "lt;", "gt;", "quot;", "apos;" };

fn validate_entities(text: []const u8) !void {
    var offset: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, offset, '&')) |start| {
        const rest = text[start + 1 ..];
        offset = start + 1;
        const known = for (predefined_entities) |entity| {
            if (std.mem.startsWith(u8, rest, entity)) break true;
        } else false;
        if (known) continue;
        if (rest.len < 3 or rest[0] != '#') return error.XmlEntityForbidden;
        const end = std.mem.indexOfScalar(u8, rest[0..@min(rest.len, 10)], ';') orelse
            return error.XmlEntityForbidden;
        const hex = rest[1] == 'x';
        const digits = rest[@as(usize, 1) + @intFromBool(hex) .. end];
        if (digits.len == 0) return error.XmlEntityForbidden;
        _ = std.fmt.parseInt(u21, digits, if (hex) 16 else 10) catch
            return error.XmlEntityForbidden;
    }
}

test "XML comments and predefined entities are skipped without expansion" {
    const input = "<?xml version=\"1.0\"?><!-- c --><r a=\"x&amp;y\"><a>AT&amp;T &#38;</a>" ++
        "<!-- inner --></r>";
    var reader: Reader = .{ .input = input };
    var texts: usize = 0;
    while (try reader.next()) |event| {
        if (event == .text) texts += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), texts);
    const malformed = [_][]const u8{
        "<r>&#;</r>",
        "<r>&#xZZ;</r>",
        "<r><!-- a -- b --></r>",
        "<r><!--",
    };
    for (malformed) |bad| {
        reader = .{ .input = bad };
        var rejected = false;
        for (0..8) |_| {
            const event = reader.next() catch {
                rejected = true;
                break;
            };
            if (event == null) break;
        }
        try std.testing.expect(rejected);
    }
}

test "bounded XML rejects entities declarations mismatched tags and truncation" {
    for ([_][]const u8{ "<r>&xx;</r>", "<!DOCTYPE r><r/>", "<r></s>", "<r>" }) |input| {
        var reader: Reader = .{ .input = input };
        var rejected = false;
        for (0..16) |_| {
            const event = reader.next() catch {
                rejected = true;
                break;
            };
            if (event == null) break;
        }
        try std.testing.expect(rejected);
    }
}

test "XML declaration accepted without entity resolution and depth bounded" {
    var reader: Reader = .{ .input = "<?xml version=\"1.0\"?><r><a>text</a></r>" };
    while (try reader.next()) |_| {}
    var input: [depth_max * 3 + 3]u8 = undefined;
    for (0..depth_max + 1) |index| @memcpy(input[index * 3 ..][0..3], "<a>");
    reader = .{ .input = &input };
    for (0..depth_max) |_| _ = try reader.next();
    try std.testing.expectError(error.NestingTooDeep, reader.next());
}
