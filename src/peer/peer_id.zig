const std = @import("std");

pub const PeerId = [20]u8;
pub const version_digits_max = 5;
pub const own_client_code = "ZT";
pub const own_version_digits = [4]u8{ 0, 0, 0, 1 };
pub const random_bytes_len = 12;

pub const Style = enum { azureus, shadow, mainline, unknown };

pub const Client = struct {
    style: Style,
    code: [2]u8 = .{ 0, 0 },
    name: []const u8,
    version_digits: [version_digits_max]u8 = @splat(0),
    version_digits_len: u8 = 0,

    pub fn version(self: *const Client) []const u8 {
        return self.version_digits[0..self.version_digits_len];
    }
};

const Known = struct { code: []const u8, name: []const u8 };

const azureus_clients = [_]Known{
    .{ .code = "AZ", .name = "Vuze" },
    .{ .code = "BC", .name = "BitComet" },
    .{ .code = "BI", .name = "BiglyBT" },
    .{ .code = "BT", .name = "BitTorrent" },
    .{ .code = "DE", .name = "Deluge" },
    .{ .code = "FD", .name = "Free Download Manager" },
    .{ .code = "KT", .name = "KTorrent" },
    .{ .code = "LT", .name = "libtorrent (Rasterbar)" },
    .{ .code = "lt", .name = "libTorrent (rakshasa)" },
    .{ .code = "qB", .name = "qBittorrent" },
    .{ .code = "TR", .name = "Transmission" },
    .{ .code = "UM", .name = "uTorrent Mac" },
    .{ .code = "UT", .name = "uTorrent" },
    .{ .code = "UW", .name = "uTorrent Web" },
    .{ .code = "WW", .name = "WebTorrent" },
    .{ .code = "WD", .name = "WebTorrent Desktop" },
    .{ .code = "XL", .name = "Xunlei" },
    .{ .code = "SD", .name = "Thunder" },
    .{ .code = "TX", .name = "Tixati" },
    .{ .code = own_client_code, .name = "ZigTorrent" },
};

const shadow_clients = [_]Known{
    .{ .code = "A", .name = "ABC" },
    .{ .code = "O", .name = "Osprey Permaseed" },
    .{ .code = "Q", .name = "BTQueue" },
    .{ .code = "R", .name = "Tribler" },
    .{ .code = "S", .name = "Shadow" },
    .{ .code = "T", .name = "BitTornado" },
    .{ .code = "U", .name = "UPnP NAT Bit Torrent" },
};

pub fn parse(id: *const PeerId) Client {
    if (parse_azureus(id)) |client| return client;
    if (parse_mainline(id)) |client| return client;
    if (parse_shadow(id)) |client| return client;
    return .{ .style = .unknown, .name = "unknown" };
}

fn lookup(table: []const Known, code: []const u8) ?[]const u8 {
    for (table) |known| if (std.mem.eql(u8, known.code, code)) return known.name;
    return null;
}

fn azureus_digit(byte: u8) ?u8 {
    return switch (byte) {
        '0'...'9' => byte - '0',
        'A'...'Z' => byte - 'A' + 10,
        'a'...'z' => byte - 'a' + 10,
        else => null,
    };
}

fn parse_azureus(id: *const PeerId) ?Client {
    if (id[0] != '-' or id[7] != '-') return null;
    if (!std.ascii.isAlphanumeric(id[1]) or !std.ascii.isAlphanumeric(id[2])) return null;
    var client: Client = .{
        .style = .azureus,
        .code = .{ id[1], id[2] },
        .name = lookup(&azureus_clients, id[1..3]) orelse "unknown",
        .version_digits_len = 4,
    };
    for (id[3..7], 0..) |byte, index| {
        client.version_digits[index] = azureus_digit(byte) orelse return null;
    }
    return client;
}

fn shadow_digit(byte: u8) ?u8 {
    return switch (byte) {
        '0'...'9' => byte - '0',
        'A'...'Z' => byte - 'A' + 10,
        'a'...'z' => byte - 'a' + 36,
        '.' => 62,
        else => null,
    };
}

fn parse_shadow(id: *const PeerId) ?Client {
    const name = lookup(&shadow_clients, id[0..1]) orelse return null;
    if (!std.mem.eql(u8, id[6..9], "---")) return null;
    var client: Client = .{ .style = .shadow, .code = .{ id[0], 0 }, .name = name };
    var padding = false;
    for (id[1..6]) |byte| {
        if (byte == '-') {
            padding = true;
            continue;
        }
        if (padding) return null;
        client.version_digits[client.version_digits_len] = shadow_digit(byte) orelse return null;
        client.version_digits_len += 1;
    }
    if (client.version_digits_len == 0) return null;
    return client;
}

fn parse_mainline(id: *const PeerId) ?Client {
    if (id[0] != 'M') return null;
    var client: Client = .{ .style = .mainline, .code = .{ 'M', 0 }, .name = "BitTorrent" };
    var position: usize = 1;
    for (0..3) |_| {
        const start = position;
        var value: u8 = 0;
        while (position < 8 and position - start < 2 and std.ascii.isDigit(id[position])) {
            value = value * 10 + (id[position] - '0');
            position += 1;
        }
        if (position == start) return null;
        if (position >= 8 or id[position] != '-') return null;
        position += 1;
        client.version_digits[client.version_digits_len] = value;
        client.version_digits_len += 1;
    }
    for (id[position..8]) |byte| if (byte != '-') return null;
    return client;
}

pub const GenerateOptions = struct {
    code: [2]u8 = own_client_code.*,
    version_digits: [4]u8 = own_version_digits,
    random: [random_bytes_len]u8,
};

pub const GenerateError = error{ InvalidClientCode, InvalidVersionDigit };

const random_alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

pub fn generate(options: GenerateOptions) GenerateError!PeerId {
    for (options.code) |byte| {
        if (!std.ascii.isAlphanumeric(byte)) return error.InvalidClientCode;
    }
    var id: PeerId = undefined;
    id[0] = '-';
    id[1] = options.code[0];
    id[2] = options.code[1];
    for (options.version_digits, 0..) |digit, index| {
        if (digit >= 36) return error.InvalidVersionDigit;
        id[3 + index] = random_alphabet[digit];
    }
    id[7] = '-';
    for (options.random, 0..) |byte, index| {
        id[8 + index] = random_alphabet[byte % random_alphabet.len];
    }
    return id;
}

pub const fingerprint_bytes_max = 20;
pub const own_fingerprint = "-ZT0001-";

pub const Fingerprint = struct {
    bytes: [fingerprint_bytes_max]u8 = own_fingerprint.* ++ @as([12]u8, @splat(0)),
    len: u8 = own_fingerprint.len,

    pub fn init(prefix: []const u8) Fingerprint {
        const kept = prefix[0..@min(prefix.len, fingerprint_bytes_max)];
        var result: Fingerprint = .{ .bytes = @splat(0), .len = @intCast(kept.len) };
        @memcpy(result.bytes[0..kept.len], kept);
        return result;
    }

    pub fn text(self: *const Fingerprint) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub fn fingerprinted(fingerprint: Fingerprint, random: [20]u8) PeerId {
    var id: PeerId = undefined;
    const prefix = fingerprint.text();
    @memcpy(id[0..prefix.len], prefix);
    for (id[prefix.len..], random[prefix.len..]) |*byte, entropy| {
        byte.* = random_alphabet[entropy % random_alphabet.len];
    }
    return id;
}

pub fn is_own(id: *const PeerId) bool {
    const client = parse_azureus(id) orelse return false;
    return std.mem.eql(u8, &client.code, own_client_code);
}

test "peer id: Azureus style common clients and version digits" {
    const cases = [_]struct { id: *const PeerId, name: []const u8, version: []const u8 }{
        .{ .id = "-LT2030-abcdefghijkl", .name = "libtorrent (Rasterbar)", .version = &.{
            2, 0, 3, 0,
        } },
        .{ .id = "-qB4630-abcdefghijkl", .name = "qBittorrent", .version = &.{ 4, 6, 3, 0 } },
        .{ .id = "-TR400B-abcdefghijkl", .name = "Transmission", .version = &.{ 4, 0, 0, 11 } },
        .{ .id = "-UT355W-abcdefghijkl", .name = "uTorrent", .version = &.{ 3, 5, 5, 32 } },
        .{ .id = "-DE13F0-abcdefghijkl", .name = "Deluge", .version = &.{ 1, 3, 15, 0 } },
        .{ .id = "-ZT0001-abcdefghijkl", .name = "ZigTorrent", .version = &.{ 0, 0, 0, 1 } },
        .{ .id = "-XX0001-abcdefghijkl", .name = "unknown", .version = &.{ 0, 0, 0, 1 } },
    };
    for (cases) |case| {
        const client = parse(case.id);
        try std.testing.expectEqual(Style.azureus, client.style);
        try std.testing.expectEqualStrings(case.name, client.name);
        try std.testing.expectEqualSlices(u8, case.version, client.version());
    }
}

test "peer id: Shadow and mainline styles decode version" {
    const shadow = parse("S58B-----abcdefghijk");
    try std.testing.expectEqual(Style.shadow, shadow.style);
    try std.testing.expectEqualStrings("Shadow", shadow.name);
    try std.testing.expectEqualSlices(u8, &.{ 5, 8, 11 }, shadow.version());
    const tornado = parse("T03I-----abcdefghijk");
    try std.testing.expectEqualStrings("BitTornado", tornado.name);
    try std.testing.expectEqualSlices(u8, &.{ 0, 3, 18 }, tornado.version());
    const mainline = parse("M4-3-6--abcdefghijkl");
    try std.testing.expectEqual(Style.mainline, mainline.style);
    try std.testing.expectEqualSlices(u8, &.{ 4, 3, 6 }, mainline.version());
    const mainline_wide = parse("M4-20-8-abcdefghijkl");
    try std.testing.expectEqualSlices(u8, &.{ 4, 20, 8 }, mainline_wide.version());
}

const zeros_id: PeerId = @splat(0);
const ones_id: PeerId = @splat(0xff);

test "peer id: hostile and random ids are unknown without faults" {
    const ids = [_]*const PeerId{
        "-LT20!0-abcdefghijkl", "-L 2030-abcdefghijkl", "-LT2030xabcdefghijkl",
        "S5-8-----abcdefghijk", "S--------abcdefghijk", "M4-3-6x-abcdefghijkl",
        "M444-3-6abcdefghijkl", &zeros_id,              &ones_id,
    };
    for (ids) |id| try std.testing.expectEqual(Style.unknown, parse(id).style);
}

test "peer id: session fingerprints prefix generated ids and truncate at twenty bytes" {
    var random: [20]u8 = undefined;
    for (&random, 0..) |*byte, index| byte.* = @truncate(index * 11);
    const own = fingerprinted(.{}, random);
    try std.testing.expectEqualStrings(own_fingerprint, own[0..8]);
    try std.testing.expect(is_own(&own));
    const generated = try generate(.{ .random = random[8..].* });
    try std.testing.expectEqualStrings(generated[0..8], own_fingerprint);
    const custom = fingerprinted(.init("-LT2120-"), random);
    try std.testing.expectEqualStrings("-LT2120-", custom[0..8]);
    for (custom[8..]) |byte| try std.testing.expect(std.ascii.isAlphanumeric(byte));
    const whole = fingerprinted(.init("0123456789abcdefghijKLMN"), random);
    try std.testing.expectEqualStrings("0123456789abcdefghij", &whole);
    const empty = fingerprinted(.init(""), random);
    for (empty) |byte| try std.testing.expect(std.ascii.isAlphanumeric(byte));
}

test "peer id: own generation follows Azureus convention and round trips" {
    var random: [random_bytes_len]u8 = undefined;
    for (&random, 0..) |*byte, index| byte.* = @truncate(index * 37);
    const id = try generate(.{ .random = random });
    try std.testing.expectEqualStrings("-ZT0001-", id[0..8]);
    for (id[8..]) |byte| try std.testing.expect(std.ascii.isAlphanumeric(byte));
    try std.testing.expect(is_own(&id));
    const client = parse(&id);
    try std.testing.expectEqualStrings("ZigTorrent", client.name);
    try std.testing.expectEqualSlices(u8, &own_version_digits, client.version());
    try std.testing.expectError(
        error.InvalidClientCode,
        generate(.{ .code = .{ '-', 'Z' }, .random = random }),
    );
    try std.testing.expectError(
        error.InvalidVersionDigit,
        generate(.{ .version_digits = .{ 0, 0, 0, 36 }, .random = random }),
    );
}

test "peer id: fuzz parse is total" {
    try std.testing.fuzz({}, fuzz_parse, .{});
}

fn fuzz_parse(_: void, smith: *std.testing.Smith) !void {
    var id: PeerId = undefined;
    for (&id) |*byte| byte.* = smith.value(u8);
    const client = parse(&id);
    try std.testing.expect(client.version_digits_len <= version_digits_max);
}
