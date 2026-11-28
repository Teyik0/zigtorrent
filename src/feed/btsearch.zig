const std = @import("std");
const Io = std.Io;
const xml = @import("xml.zig");

pub const description_bytes_max = 64 * 1024;
pub const template_bytes_max = 2048;
pub const query_bytes_max = 512;
pub const search_terms = "{searchTerms}";

pub const Engine = struct {
    short_name: []const u8,
    description: []const u8,
    template: []const u8,
};

const Field = enum { none, short_name, description };

const Parser = struct {
    text: []u8,
    used: usize = 0,
    depth: usize = 0,
    field: Field = .none,
    value_start: usize = 0,
    engine: Engine = .{ .short_name = "", .description = "", .template = "" },
    short_names: u8 = 0,
    descriptions: u8 = 0,
    urls: u8 = 0,

    fn open(self: *Parser, element: xml.Element) !void {
        self.depth += 1;
        const name = element.name;
        if (self.depth == 1) {
            if (!std.mem.eql(u8, name, "OpenSearchDescription")) return error.NotSearchDescription;
            return;
        }
        if (self.depth != 2) return;
        self.value_start = self.used;
        if (std.mem.eql(u8, name, "ShortName")) {
            self.field = .short_name;
            self.short_names +|= 1;
        } else if (std.mem.eql(u8, name, "Description")) {
            self.field = .description;
            self.descriptions +|= 1;
        } else if (std.mem.eql(u8, name, "Url")) {
            self.urls +|= 1;
            self.engine.template = try template_text(element, self.text, &self.used);
        }
    }

    fn chunk(self: *Parser, raw: []const u8, cdata: bool) !void {
        if (self.field == .none or self.depth != 2) return;
        const free = self.text[self.used..];
        if (cdata) {
            if (free.len < raw.len) return error.BufferTooSmall;
            @memcpy(free[0..raw.len], raw);
            self.used += raw.len;
        } else self.used += (try xml.decode(raw, free)).len;
    }

    fn close(self: *Parser) void {
        if (self.depth == 2 and self.field != .none) {
            const value = std.mem.trim(u8, self.text[self.value_start..self.used], " \t\r\n");
            switch (self.field) {
                .short_name => self.engine.short_name = value,
                .description => self.engine.description = value,
                .none => {},
            }
            self.field = .none;
        }
        self.depth -= 1;
    }
};

pub fn parse(source: []const u8, text: []u8) !Engine {
    if (source.len > description_bytes_max) return error.InputTooLarge;
    var reader: xml.Reader = try .init(source);
    var parser: Parser = .{ .text = text };
    while (try reader.next()) |event| switch (event) {
        .open => |element| try parser.open(element),
        .close => parser.close(),
        .text => |raw| try parser.chunk(raw, false),
        .cdata => |raw| try parser.chunk(raw, true),
    };
    if (parser.short_names != 1) return error.InvalidShortName;
    if (parser.descriptions != 1) return error.InvalidDescription;
    if (parser.urls != 1) return error.InvalidUrlTemplate;
    return parser.engine;
}

fn template_text(element: xml.Element, text: []u8, used: *usize) ![]const u8 {
    const raw = try xml.attribute(element.attributes, "template") orelse
        return error.InvalidUrlTemplate;
    const decoded = try xml.decode(std.mem.trim(u8, raw, " \t\r\n"), text[used.*..]);
    used.* += decoded.len;
    try validate_template(decoded);
    return decoded;
}

pub fn validate_template(template: []const u8) !void {
    if (template.len == 0 or template.len > template_bytes_max) return error.InvalidUrlTemplate;
    if (!std.ascii.startsWithIgnoreCase(template, "http://") and
        !std.ascii.startsWithIgnoreCase(template, "https://")) return error.InvalidUrlTemplate;
    if (std.mem.indexOf(u8, template, search_terms) == null) return error.InvalidUrlTemplate;
    for (template) |byte| if (byte <= ' ' or byte >= 127) return error.InvalidUrlTemplate;
}

pub fn search_url(template: []const u8, query: []const u8, output: []u8) ![]const u8 {
    try validate_template(template);
    if (query.len > query_bytes_max) return error.QueryTooLarge;
    var writer: Io.Writer = .fixed(output);
    var rest = template;
    while (std.mem.indexOf(u8, rest, search_terms)) |start| {
        writer.writeAll(rest[0..start]) catch return error.BufferTooSmall;
        for (query) |byte| {
            const unreserved = std.ascii.isAlphanumeric(byte) or byte == '-' or
                byte == '.' or byte == '_' or byte == '~';
            if (unreserved) {
                writer.writeByte(byte) catch return error.BufferTooSmall;
            } else {
                writer.print("%{X:0>2}", .{byte}) catch return error.BufferTooSmall;
            }
        }
        rest = rest[start + search_terms.len ..];
    }
    writer.writeAll(rest) catch return error.BufferTooSmall;
    return writer.buffered();
}

test "BEP18 btsearch: specification example yields the search URL template" {
    const source =
        \\<?xml version="1.0"?>
        \\<OpenSearchDescription>
        \\<ShortName>BitTorrent</ShortName>
        \\<Description>Search torrents on BitTorrent.com</Description>
        \\<Url template="http://www.bittorrent.com/search?q={searchTerms}&category=All"/>
        \\</OpenSearchDescription>
    ;
    var text: [256]u8 = undefined;
    const engine = try parse(source, &text);
    try std.testing.expectEqualStrings("BitTorrent", engine.short_name);
    try std.testing.expectEqualStrings("Search torrents on BitTorrent.com", engine.description);
    var output: [256]u8 = undefined;
    try std.testing.expectEqualStrings(
        "http://www.bittorrent.com/search?q=free%20music%26art&category=All",
        try search_url(engine.template, "free music&art", &output),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        search_url(engine.template, "x", output[0..8]),
    );
}

test "BEP18 btsearch: cardinality and template rules are enforced" {
    var text: [256]u8 = undefined;
    const cases = .{
        .{ "<OpenSearch><ShortName>a</ShortName></OpenSearch>", error.NotSearchDescription },
        .{
            "<OpenSearchDescription><Description>d</Description>" ++
                "<Url template=\"http://a/{searchTerms}\"/></OpenSearchDescription>",
            error.InvalidShortName,
        },
        .{
            "<OpenSearchDescription><ShortName>a</ShortName><ShortName>b</ShortName>" ++
                "<Description>d</Description><Url template=\"http://a/{searchTerms}\"/>" ++
                "</OpenSearchDescription>",
            error.InvalidShortName,
        },
        .{
            "<OpenSearchDescription><ShortName>a</ShortName><Description>d</Description>" ++
                "</OpenSearchDescription>",
            error.InvalidUrlTemplate,
        },
        .{
            "<OpenSearchDescription><ShortName>a</ShortName><Description>d</Description>" ++
                "<Url template=\"ftp://a/{searchTerms}\"/></OpenSearchDescription>",
            error.InvalidUrlTemplate,
        },
        .{
            "<OpenSearchDescription><ShortName>a</ShortName><Description>d</Description>" ++
                "<Url template=\"http://a/\"/></OpenSearchDescription>",
            error.InvalidUrlTemplate,
        },
        .{
            "<OpenSearchDescription><ShortName>a</ShortName><Description>d</Description>" ++
                "<Url/></OpenSearchDescription>",
            error.InvalidUrlTemplate,
        },
    };
    inline for (cases) |case| try std.testing.expectError(case[1], parse(case[0], &text));
    const long: [query_bytes_max + 1]u8 = @splat('a');
    var output: [8]u8 = undefined;
    try std.testing.expectError(
        error.QueryTooLarge,
        search_url("http://a/{searchTerms}", &long, &output),
    );
}
