const std = @import("std");
const Io = std.Io;

pub const packet_bytes_max = 4096;
pub const name_bytes_max = 253;
pub const records_max = 128;
pub const aliases_max = 8;
pub const pointers_max = 32;
pub const QueryType = enum(u16) { a = 1, aaaa = 28 };
pub const text_type: u16 = 16;

pub const Error = error{
    InvalidHostName,
    BufferTooSmall,
    PacketTooLarge,
    UnexpectedEof,
    TransactionMismatch,
    QuestionMismatch,
    InvalidHeader,
    TruncatedResponse,
    NameNotFound,
    NameServerFailure,
    InvalidName,
    CompressionLimit,
    TooManyRecords,
    InvalidRecord,
    ConflictingAlias,
    AliasLoop,
    AliasLimit,
    TrailingData,
};

pub const Name = struct {
    bytes: [name_bytes_max]u8 = @splat(0),
    length: u8 = 0,

    pub fn slice(self: *const Name) []const u8 {
        return self.bytes[0..self.length];
    }

    pub fn init(host: []const u8) Error!Name {
        const text = if (host.len != 0 and host[host.len - 1] == '.')
            host[0 .. host.len - 1]
        else
            host;
        if (text.len == 0 or text.len > name_bytes_max) return error.InvalidHostName;
        var labels = std.mem.splitScalar(u8, text, '.');
        while (labels.next()) |label| {
            if (label.len == 0 or label.len > 63) return error.InvalidHostName;
            for (label) |byte| if (!label_byte(byte)) return error.InvalidHostName;
        }
        var name = Name{ .length = @intCast(text.len) };
        for (text, 0..) |byte, index| name.bytes[index] = std.ascii.toLower(byte);
        return name;
    }

    pub fn eql(self: *const Name, other: *const Name) bool {
        return std.mem.eql(u8, self.slice(), other.slice());
    }
};

fn label_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_';
}

pub const Query = struct { transaction_id: u16, host: []const u8, kind: QueryType };
pub const Expected = struct {
    transaction_id: u16,
    host: []const u8,
    kind: QueryType,
    port: u16,
};
pub const Response = struct { addresses: []const Io.net.IpAddress, canonical: Name, aliases: u8 };

pub fn encode_query(options: Query, output: []u8) Error![]const u8 {
    const name = try Name.init(options.host);
    if (output.len < name.length + @as(usize, 18)) return error.BufferTooSmall;
    @memset(output[0..12], 0);
    std.mem.writeInt(u16, output[0..2], options.transaction_id, .big);
    std.mem.writeInt(u16, output[2..4], 0x0100, .big);
    std.mem.writeInt(u16, output[4..6], 1, .big);
    var position: usize = 12;
    var labels = std.mem.splitScalar(u8, name.slice(), '.');
    while (labels.next()) |label| {
        output[position] = @intCast(label.len);
        position += 1;
        @memcpy(output[position..][0..label.len], label);
        position += label.len;
    }
    output[position] = 0;
    put_u16(output[position + 1 ..][0..2], @backingInt(options.kind));
    put_u16(output[position + 3 ..][0..2], 1);
    return output[0 .. position + 5];
}

pub fn encode_text_query(transaction_id: u16, host: []const u8, output: []u8) Error![]const u8 {
    const query = try encode_query(.{
        .transaction_id = transaction_id,
        .host = host,
        .kind = .a,
    }, output);
    put_u16(output[query.len - 4 ..][0..2], text_type);
    return query;
}

pub fn question_echoed(response: []const u8, request: []const u8) bool {
    if (request.len < 12 or response.len < request.len) return false;
    if (get_u16(response[0..2]) != get_u16(request[0..2])) return false;
    if (get_u16(response[2..4]) & 0x8000 == 0) return false;
    if (get_u16(response[4..6]) != 1) return false;
    return std.ascii.eqlIgnoreCase(response[12..request.len], request[12..]);
}

pub const Charset = enum { host, any };
pub const DecodedName = struct { name: Name, end: usize };
pub const labels_max = 127;

pub fn read_name(packet: []const u8, start: usize, charset: Charset) Error!DecodedName {
    var result = DecodedName{ .name = .{}, .end = start };
    var position = start;
    var jumped = false;
    var pointers: u8 = 0;
    var labels: u8 = 0;
    while (true) {
        if (position >= packet.len) return error.UnexpectedEof;
        const length = packet[position];
        if (length & 0xc0 == 0xc0) {
            if (packet.len - position < 2) return error.UnexpectedEof;
            const target = (@as(usize, length & 0x3f) << 8) | packet[position + 1];
            if (target >= position) return error.InvalidName;
            if (pointers == pointers_max) return error.CompressionLimit;
            pointers += 1;
            if (!jumped) result.end = position + 2;
            jumped = true;
            position = target;
            continue;
        }
        if (length & 0xc0 != 0) return error.InvalidName;
        position += 1;
        if (length == 0) {
            if (!jumped) result.end = position;
            return result;
        }
        if (labels == labels_max) return error.InvalidName;
        labels += 1;
        if (packet.len - position < length) return error.UnexpectedEof;
        try append_label(&result.name, packet[position..][0..length], charset);
        position += length;
    }
}

fn append_label(name: *Name, label: []const u8, charset: Charset) Error!void {
    const needed = label.len + @intFromBool(name.length != 0);
    if (@as(usize, name.length) + needed > name_bytes_max) return error.InvalidName;
    if (name.length != 0) {
        name.bytes[name.length] = '.';
        name.length += 1;
    }
    for (label) |byte| {
        if (!label_byte_allowed(byte, charset)) return error.InvalidName;
        name.bytes[name.length] = std.ascii.toLower(byte);
        name.length += 1;
    }
}

fn label_byte_allowed(byte: u8, charset: Charset) bool {
    return switch (charset) {
        .host => label_byte(byte),
        .any => byte != '.' and byte != 0,
    };
}

const Record = struct { owner: u16, data: u16, length: u16, kind: u16, class: u16 };
const Parsed = struct { records: [records_max]Record, answers: u16 };

pub fn decode(packet: []const u8, expected: Expected, output: []Io.net.IpAddress) Error!Response {
    if (packet.len > packet_bytes_max) return error.PacketTooLarge;
    if (packet.len < 12) return error.UnexpectedEof;
    if (get_u16(packet[0..2]) != expected.transaction_id) return error.TransactionMismatch;
    const flags = get_u16(packet[2..4]);
    if (flags & 0xf840 != 0x8000 or get_u16(packet[4..6]) != 1) return error.InvalidHeader;
    const name = try Name.init(expected.host);
    const question = try read_name(packet, 12, .host);
    if (!name.eql(&question.name) or packet.len - question.end < 4) {
        return error.QuestionMismatch;
    }
    if (get_u16(packet[question.end..][0..2]) != @backingInt(expected.kind) or
        get_u16(packet[question.end + 2 ..][0..2]) != 1) return error.QuestionMismatch;
    if (flags & 0x0200 != 0) return error.TruncatedResponse;
    switch (flags & 15) {
        0 => {},
        3 => return error.NameNotFound,
        else => return error.NameServerFailure,
    }
    const parsed = try records(packet, question.end + 4);
    return resolve_records(packet, parsed, name, expected, output);
}

fn records(packet: []const u8, start: usize) Error!Parsed {
    const answers = get_u16(packet[6..8]);
    const count = @as(u32, answers) + get_u16(packet[8..10]) + get_u16(packet[10..12]);
    if (count > records_max) return error.TooManyRecords;
    var parsed = Parsed{ .records = undefined, .answers = answers };
    var position = start;
    for (0..count) |index| {
        const owner = try read_name(packet, position, .host);
        if (packet.len - owner.end < 10) return error.UnexpectedEof;
        const data = owner.end + 10;
        const length = get_u16(packet[owner.end + 8 ..][0..2]);
        if (packet.len - data < length) return error.UnexpectedEof;
        const record = Record{
            .owner = @intCast(position),
            .data = @intCast(data),
            .length = length,
            .kind = get_u16(packet[owner.end..][0..2]),
            .class = get_u16(packet[owner.end + 2 ..][0..2]),
        };
        try validate_record(packet, record);
        parsed.records[index] = record;
        position = data + length;
    }
    if (position != packet.len) return error.TrailingData;
    return parsed;
}

fn validate_record(packet: []const u8, record: Record) Error!void {
    if (record.class != 1) return;
    if (record.kind == 1 and record.length != 4) return error.InvalidRecord;
    if (record.kind == 28 and record.length != 16) return error.InvalidRecord;
    if (record.kind == 5) {
        const target = try read_name(packet, record.data, .host);
        if (target.name.length == 0 or target.end != @as(usize, record.data) + record.length) {
            return error.InvalidRecord;
        }
    }
}

fn resolve_records(
    packet: []const u8,
    parsed: Parsed,
    initial: Name,
    expected: Expected,
    output: []Io.net.IpAddress,
) Error!Response {
    var names: [aliases_max + 1]Name = undefined;
    names[0] = initial;
    for (0..aliases_max + 1) |hop| {
        var next: ?Name = null;
        var count: usize = 0;
        for (parsed.records[0..parsed.answers]) |record| {
            const owner = try read_name(packet, record.owner, .host);
            if (record.class != 1 or !owner.name.eql(&names[hop])) continue;
            if (record.kind == @backingInt(expected.kind)) {
                const address = address_for(packet, record, expected.port);
                if (duplicate(output[0..count], address)) continue;
                if (count == output.len) return error.BufferTooSmall;
                output[count] = address;
                count += 1;
            } else if (record.kind == 5) {
                const target = (try read_name(packet, record.data, .host)).name;
                if (next) |previous| if (!previous.eql(&target)) return error.ConflictingAlias;
                next = target;
            }
        }
        if (next != null and count != 0) return error.ConflictingAlias;
        if (count != 0 or next == null) {
            return .{
                .addresses = output[0..count],
                .canonical = names[hop],
                .aliases = @intCast(hop),
            };
        }
        if (hop == aliases_max) return error.AliasLimit;
        for (names[0 .. hop + 1]) |previous| {
            if (previous.eql(&next.?)) return error.AliasLoop;
        }
        names[hop + 1] = next.?;
    }
    return error.AliasLimit;
}

fn address_for(packet: []const u8, record: Record, port: u16) Io.net.IpAddress {
    return if (record.kind == 1)
        .{ .ip4 = .{ .bytes = packet[record.data..][0..4].*, .port = port } }
    else
        .{ .ip6 = .{ .bytes = packet[record.data..][0..16].*, .port = port } };
}

fn duplicate(previous: []const Io.net.IpAddress, address: Io.net.IpAddress) bool {
    for (previous) |item| if (item.eql(&address)) return true;
    return false;
}

fn get_u16(source: []const u8) u16 {
    return std.mem.readInt(u16, source[0..2], .big);
}

fn put_u16(output: []u8, value: u16) void {
    std.mem.writeInt(u16, output[0..2], value, .big);
}

const test_host = "tracker.test";
const test_expected = Expected{
    .transaction_id = 0x1234,
    .host = test_host,
    .kind = .a,
    .port = 6881,
};

fn response_header(output: []u8, answers: u16) !usize {
    const query = try encode_query(.{
        .transaction_id = 0x1234,
        .host = test_host,
        .kind = .a,
    }, output);
    put_u16(output[2..4], 0x8180);
    put_u16(output[6..8], answers);
    return query.len;
}

fn append_record(writer: *std.Io.Writer, owner: []const u8, kind: u16, data: []const u8) !void {
    try writer.writeAll(owner);
    try writer.writeInt(u16, kind, .big);
    try writer.writeInt(u16, 1, .big);
    try writer.writeInt(u32, 60, .big);
    try writer.writeInt(u16, @intCast(data.len), .big);
    try writer.writeAll(data);
}

test "DNS: query vector and compressed address answer are bounded and correlated" {
    var bytes: [512]u8 = undefined;
    const query = try encode_query(.{
        .transaction_id = 0x1234,
        .host = "Tracker.Test.",
        .kind = .a,
    }, &bytes);
    try std.testing.expectEqualStrings("\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00" ++
        "\x07tracker\x04test\x00\x00\x01\x00\x01", query);
    const start = try response_header(&bytes, 1);
    var writer: std.Io.Writer = .fixed(bytes[start..]);
    try append_record(&writer, "\xc0\x0c", 1, "\x7f\x00\x00\x01");
    var addresses: [2]Io.net.IpAddress = undefined;
    const response = try decode(
        bytes[0 .. start + writer.buffered().len],
        test_expected,
        &addresses,
    );
    try std.testing.expectEqual(@as(usize, 1), response.addresses.len);
    try std.testing.expectEqual(@as(u16, 6881), response.addresses[0].getPort());
    try std.testing.expectEqualSlices(u8, "\x7f\x00\x00\x01", &response.addresses[0].ip4.bytes);
    var wrong = test_expected;
    wrong.transaction_id ^= 1;
    try std.testing.expectError(
        error.TransactionMismatch,
        decode(bytes[0 .. start + writer.buffered().len], wrong, &addresses),
    );
    wrong = test_expected;
    wrong.host = "other.test";
    try std.testing.expectError(
        error.QuestionMismatch,
        decode(bytes[0 .. start + writer.buffered().len], wrong, &addresses),
    );
    wrong = test_expected;
    wrong.kind = .aaaa;
    try std.testing.expectError(
        error.QuestionMismatch,
        decode(bytes[0 .. start + writer.buffered().len], wrong, &addresses),
    );
}

test "DNS: out of order alias records reach only the matching answer owner" {
    var bytes: [512]u8 = undefined;
    const start = try response_header(&bytes, 3);
    var writer: std.Io.Writer = .fixed(bytes[start..]);
    try append_record(&writer, "\x05alias\x04test\x00", 1, "\x01\x02\x03\x04");
    try append_record(&writer, "\x05other\x04test\x00", 1, "\x09\x09\x09\x09");
    try append_record(&writer, "\xc0\x0c", 5, "\x05alias\xc0\x14");
    var addresses: [2]Io.net.IpAddress = undefined;
    const response = try decode(
        bytes[0 .. start + writer.buffered().len],
        test_expected,
        &addresses,
    );
    try std.testing.expectEqual(@as(usize, 1), response.addresses.len);
    try std.testing.expectEqual(@as(u8, 1), response.aliases);
    try std.testing.expectEqualStrings("alias.test", response.canonical.slice());
    try std.testing.expectEqualSlices(u8, "\x01\x02\x03\x04", &response.addresses[0].ip4.bytes);
}

test "DNS: malformed names cycles truncation flags and record capacities fail explicitly" {
    var bytes: [512]u8 = undefined;
    const start = try response_header(&bytes, 1);
    var writer: std.Io.Writer = .fixed(bytes[start..]);
    try append_record(&writer, "\xc0\x0c", 1, "\x7f\x00\x00\x01");
    const packet = bytes[0 .. start + writer.buffered().len];
    var addresses: [1]Io.net.IpAddress = undefined;
    for (0..packet.len) |length| {
        if (decode(packet[0..length], test_expected, &addresses)) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    try std.testing.expectError(
        error.BufferTooSmall,
        decode(packet, test_expected, addresses[0..0]),
    );
    put_u16(bytes[2..4], 0x8380);
    try std.testing.expectError(error.TruncatedResponse, decode(packet, test_expected, &addresses));
    put_u16(bytes[2..4], 0x8183);
    try std.testing.expectError(error.NameNotFound, decode(packet, test_expected, &addresses));
    put_u16(bytes[2..4], 0x8182);
    try std.testing.expectError(error.NameServerFailure, decode(packet, test_expected, &addresses));
    put_u16(bytes[2..4], 0x8180);
    put_u16(bytes[6..8], records_max + 1);
    try std.testing.expectError(error.TooManyRecords, decode(packet, test_expected, &addresses));
    try std.testing.expectError(error.InvalidName, read_name("\xc0\x00", 0, .host));
    try std.testing.expectError(error.CompressionLimit, read_name("\x01a\xc0\x00", 0, .host));
    try std.testing.expectError(error.UnexpectedEof, read_name("\xc0", 0, .host));
    try std.testing.expectError(error.InvalidName, read_name("\x40", 0, .host));
}

test "DNS: alias conflicts and cycles do not return unrelated addresses" {
    var bytes: [512]u8 = undefined;
    const start = try response_header(&bytes, 2);
    var writer: std.Io.Writer = .fixed(bytes[start..]);
    try append_record(&writer, "\xc0\x0c", 5, "\x05alias\x04test\x00");
    try append_record(&writer, "\x05alias\x04test\x00", 5, "\xc0\x0c");
    var addresses: [2]Io.net.IpAddress = undefined;
    try std.testing.expectError(
        error.AliasLoop,
        decode(bytes[0 .. start + writer.buffered().len], test_expected, &addresses),
    );
    writer = .fixed(bytes[start..]);
    try append_record(&writer, "\xc0\x0c", 5, "\x05alias\x04test\x00");
    try append_record(&writer, "\xc0\x0c", 1, "\x01\x02\x03\x04");
    try std.testing.expectError(
        error.ConflictingAlias,
        decode(bytes[0 .. start + writer.buffered().len], test_expected, &addresses),
    );
}

test "DNS: IPv6 addresses and additional section isolation" {
    var bytes: [512]u8 = undefined;
    const query = try encode_query(.{
        .transaction_id = 0x1234,
        .host = test_host,
        .kind = .aaaa,
    }, &bytes);
    put_u16(bytes[2..4], 0x8180);
    put_u16(bytes[6..8], 1);
    var writer: std.Io.Writer = .fixed(bytes[query.len..]);
    var ip6: [16]u8 = @splat(0);
    ip6[15] = 1;
    try append_record(&writer, "\xc0\x0c", 28, &ip6);
    var addresses: [1]Io.net.IpAddress = undefined;
    var expected = test_expected;
    expected.kind = .aaaa;
    const packet = bytes[0 .. query.len + writer.buffered().len];
    const response = try decode(packet, expected, &addresses);
    try std.testing.expectEqualSlices(u8, &ip6, &response.addresses[0].ip6.bytes);
    put_u16(bytes[6..8], 0);
    put_u16(bytes[10..12], 1);
    const additional_only = try decode(packet, expected, &addresses);
    try std.testing.expectEqual(@as(usize, 0), additional_only.addresses.len);
}

test "DNS: fuzz packet names and record fields without allocation" {
    try std.testing.fuzz({}, fuzz_packets, .{});
}

fn fuzz_packets(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    var length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const start = try response_header(&bytes, 1);
        var writer: std.Io.Writer = .fixed(bytes[start..]);
        const kind: u16 = switch (smith.index(3)) {
            0 => 1,
            1 => 28,
            else => 5,
        };
        var data: [64]u8 = undefined;
        const size: usize = if (smith.value(bool))
            (if (kind == 1) 4 else if (kind == 28) 16 else 3)
        else
            smith.index(data.len + 1);
        for (data[0..size]) |*byte| byte.* = smith.value(u8);
        if (kind == 5 and size == 3) @memcpy(data[0..3], "\x01x\x00");
        try append_record(&writer, "\xc0\x0c", kind, data[0..size]);
        length = start + writer.buffered().len;
    } else if (length >= 12) {
        put_u16(bytes[0..2], 0x1234);
        put_u16(bytes[2..4], 0x8180);
        put_u16(bytes[4..6], 1);
    }
    var addresses: [16]Io.net.IpAddress = undefined;
    const capacity = smith.index(addresses.len + 1);
    const response = decode(bytes[0..length], test_expected, addresses[0..capacity]) catch return;
    try std.testing.expect(response.addresses.len <= capacity);
    try std.testing.expect(response.aliases <= aliases_max);
    try std.testing.expect(response.canonical.length <= name_bytes_max);
}

test "DNS: alias chain and hostname length budgets fail before unbounded work" {
    var bytes: [512]u8 = undefined;
    const start = try response_header(&bytes, aliases_max + 1);
    var writer: std.Io.Writer = .fixed(bytes[start..]);
    var name = [_]u8{ 1, 'a', 0 };
    try append_record(&writer, "\xc0\x0c", 5, &name);
    for (0..aliases_max) |_| {
        const previous = name;
        name[1] += 1;
        try append_record(&writer, &previous, 5, &name);
    }
    var addresses: [1]Io.net.IpAddress = undefined;
    try std.testing.expectError(
        error.AliasLimit,
        decode(bytes[0 .. start + writer.buffered().len], test_expected, &addresses),
    );
    var long_label: [64]u8 = @splat('a');
    try std.testing.expectError(error.InvalidHostName, Name.init(&long_label));
    try std.testing.expectError(error.InvalidHostName, Name.init("a..test"));
    try std.testing.expectError(error.InvalidHostName, Name.init("https://host"));
    try std.testing.expectError(error.InvalidHostName, Name.init("é.test"));
}

test "DNS: TXT query vector and echoed question checks reject unrelated replies" {
    var request_bytes: [300]u8 = undefined;
    const request = try encode_text_query(0x4321, "Tracker.Test.", &request_bytes);
    try std.testing.expectEqualStrings(
        "\x43\x21\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00" ++
            "\x07tracker\x04test\x00\x00\x10\x00\x01",
        request,
    );
    var response: [300]u8 = undefined;
    @memcpy(response[0..request.len], request);
    put_u16(response[2..4], 0x8180);
    try std.testing.expect(question_echoed(response[0..request.len], request));
    response[13] = 'T';
    try std.testing.expect(question_echoed(response[0..request.len], request));
    response[request.len - 3] = 1;
    try std.testing.expect(!question_echoed(response[0..request.len], request));
    response[request.len - 3] = 0x10;
    put_u16(response[2..4], 0x0100);
    try std.testing.expect(!question_echoed(response[0..request.len], request));
    put_u16(response[2..4], 0x8180);
    try std.testing.expect(!question_echoed(response[0 .. request.len - 1], request));
    put_u16(response[0..2], 1);
    try std.testing.expect(!question_echoed(response[0..request.len], request));
    try std.testing.expectError(error.InvalidHostName, encode_text_query(1, "", &request_bytes));
    try std.testing.expectError(
        error.BufferTooSmall,
        encode_text_query(1, "tracker.test", request_bytes[0..20]),
    );
}
