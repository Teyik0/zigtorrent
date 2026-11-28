const std = @import("std");
const Io = std.Io;
const dns = @import("dns.zig");

pub const Name = dns.Name;
pub const Error = dns.Error;
pub const a_type: u16 = 1;
pub const cname_type: u16 = 5;
pub const ptr_type: u16 = 12;
pub const txt_type: u16 = 16;
pub const aaaa_type: u16 = 28;
pub const srv_type: u16 = 33;
pub const class_in: u16 = 1;
pub const class_mask: u16 = 0x7fff;
pub const targets_max = 16;
pub const questions_max = 16;
pub const labels_max = 127;
pub const Charset = enum { host, any };
pub const Section = enum { answer, authority, additional };

pub fn encode_typed_query(
    transaction_id: u16,
    host: []const u8,
    kind: u16,
    output: []u8,
) Error![]const u8 {
    const query = try dns.encode_query(.{
        .transaction_id = transaction_id,
        .host = host,
        .kind = .a,
    }, output);
    put_u16(output[query.len - 4 ..][0..2], kind);
    return query;
}

pub fn encode_srv_query(transaction_id: u16, host: []const u8, output: []u8) Error![]const u8 {
    return encode_typed_query(transaction_id, host, srv_type, output);
}

pub fn encode_ptr_query(transaction_id: u16, host: []const u8, output: []u8) Error![]const u8 {
    return encode_typed_query(transaction_id, host, ptr_type, output);
}

pub const DecodedName = struct { name: Name, end: usize };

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
            if (pointers == dns.pointers_max) return error.CompressionLimit;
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
    if (@as(usize, name.length) + needed > dns.name_bytes_max) return error.InvalidName;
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
        .host => std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_',
        .any => byte != '.' and byte != 0,
    };
}

pub const Header = struct {
    transaction_id: u16,
    flags: u16,
    questions: u16,
    answers: u16,
    authorities: u16,
    additionals: u16,

    pub fn records(self: Header) u32 {
        return @as(u32, self.answers) + self.authorities + self.additionals;
    }
};

pub fn read_header(packet: []const u8) Error!Header {
    if (packet.len > dns.packet_bytes_max) return error.PacketTooLarge;
    if (packet.len < 12) return error.UnexpectedEof;
    return .{
        .transaction_id = get_u16(packet[0..2]),
        .flags = get_u16(packet[2..4]),
        .questions = get_u16(packet[4..6]),
        .answers = get_u16(packet[6..8]),
        .authorities = get_u16(packet[8..10]),
        .additionals = get_u16(packet[10..12]),
    };
}

pub const Question = struct { name: Name, kind: u16, class: u16, end: usize };

pub fn read_question(packet: []const u8, start: usize, charset: Charset) Error!Question {
    const decoded = try read_name(packet, start, charset);
    if (packet.len - decoded.end < 4) return error.UnexpectedEof;
    return .{
        .name = decoded.name,
        .kind = get_u16(packet[decoded.end..][0..2]),
        .class = get_u16(packet[decoded.end + 2 ..][0..2]),
        .end = decoded.end + 4,
    };
}

pub fn skip_questions(packet: []const u8, header: Header, charset: Charset) Error!usize {
    if (header.questions > questions_max) return error.TooManyRecords;
    var position: usize = 12;
    for (0..header.questions) |_| position = (try read_question(packet, position, charset)).end;
    return position;
}

pub const Record = struct {
    section: Section,
    owner: u16,
    kind: u16,
    class: u16,
    ttl_s: u32,
    data: u16,
    length: u16,

    pub fn bytes(self: Record, packet: []const u8) []const u8 {
        return packet[self.data..][0..self.length];
    }

    pub fn owner_name(self: Record, packet: []const u8, charset: Charset) Error!Name {
        return (try read_name(packet, self.owner, charset)).name;
    }
};

pub const Walker = struct {
    packet: []const u8,
    header: Header,
    position: usize,
    index: u32 = 0,
    charset: Charset,

    pub fn init(packet: []const u8, start: usize, charset: Charset) Error!Walker {
        const header = try read_header(packet);
        if (header.records() > dns.records_max) return error.TooManyRecords;
        if (start < 12 or start > packet.len) return error.UnexpectedEof;
        return .{ .packet = packet, .header = header, .position = start, .charset = charset };
    }

    pub fn next(self: *Walker) Error!?Record {
        if (self.index == self.header.records()) {
            if (self.position != self.packet.len) return error.TrailingData;
            return null;
        }
        const owner = try read_name(self.packet, self.position, self.charset);
        if (self.packet.len - owner.end < 10) return error.UnexpectedEof;
        const fields = self.packet[owner.end..][0..10];
        const data = owner.end + 10;
        const length = get_u16(fields[8..10]);
        if (self.packet.len - data < length) return error.UnexpectedEof;
        const record = Record{
            .section = self.section(),
            .owner = @intCast(self.position),
            .kind = get_u16(fields[0..2]),
            .class = get_u16(fields[2..4]),
            .ttl_s = std.mem.readInt(u32, fields[4..8], .big),
            .data = @intCast(data),
            .length = length,
        };
        self.index += 1;
        self.position = data + length;
        return record;
    }

    fn section(self: *const Walker) Section {
        if (self.index < self.header.answers) return .answer;
        if (self.index < @as(u32, self.header.answers) + self.header.authorities) return .authority;
        return .additional;
    }
};

pub fn validate_response(packet: []const u8, request: []const u8) Error!usize {
    const header = try read_header(packet);
    if (request.len < 12) return error.InvalidHeader;
    if (header.transaction_id != get_u16(request[0..2])) return error.TransactionMismatch;
    if (header.flags & 0xf840 != 0x8000 or header.questions != 1) return error.InvalidHeader;
    if (!dns.question_echoed(packet, request)) return error.QuestionMismatch;
    if (header.flags & 0x0200 != 0) return error.TruncatedResponse;
    return switch (header.flags & 15) {
        0 => request.len,
        3 => error.NameNotFound,
        else => error.NameServerFailure,
    };
}

pub const Target = struct { priority: u16, weight: u16, port: u16, host: Name };
pub const SrvAnswer = struct { targets: []const Target, unavailable: bool };

pub fn decode_srv(packet: []const u8, request: []const u8, output: []Target) Error!SrvAnswer {
    const start = try validate_response(packet, request);
    const question = try read_question(request, 12, .host);
    var walker = try Walker.init(packet, start, .host);
    var count: usize = 0;
    var unavailable = false;
    while (try walker.next()) |record| {
        if (record.section != .answer or record.kind != srv_type) continue;
        if (record.class != class_in) continue;
        const owner = try record.owner_name(packet, .host);
        if (!owner.eql(&question.name)) continue;
        const target = try srv_target(packet, record);
        if (target.host.length == 0) {
            unavailable = true;
            continue;
        }
        if (duplicate_target(output[0..count], target)) continue;
        if (count == output.len) return error.BufferTooSmall;
        output[count] = target;
        count += 1;
    }
    sort_targets(output[0..count]);
    return .{ .targets = output[0..count], .unavailable = unavailable and count == 0 };
}

pub fn srv_target(packet: []const u8, record: Record) Error!Target {
    if (record.kind != srv_type or record.length < 7) return error.InvalidRecord;
    const fields = packet[record.data..][0..6];
    const host = try read_name(packet, @as(usize, record.data) + 6, .host);
    if (host.end != @as(usize, record.data) + record.length) return error.InvalidRecord;
    return .{
        .priority = get_u16(fields[0..2]),
        .weight = get_u16(fields[2..4]),
        .port = get_u16(fields[4..6]),
        .host = host.name,
    };
}

fn duplicate_target(previous: []const Target, target: Target) bool {
    for (previous) |item| {
        if (item.port == target.port and item.host.eql(&target.host)) return true;
    }
    return false;
}

pub fn sort_targets(targets: []Target) void {
    if (targets.len < 2) return;
    for (1..targets.len) |index| {
        const current = targets[index];
        var position = index;
        while (position > 0 and precedes(current, targets[position - 1])) : (position -= 1) {
            targets[position] = targets[position - 1];
        }
        targets[position] = current;
    }
}

fn precedes(left: Target, right: Target) bool {
    if (left.priority != right.priority) return left.priority < right.priority;
    return left.weight > right.weight;
}

const Found = union(enum) { none, pointer: Name, alias: Name };

pub fn decode_ptr(packet: []const u8, request: []const u8) Error!?Name {
    const start = try validate_response(packet, request);
    var current = (try read_question(request, 12, .host)).name;
    for (0..dns.aliases_max + 1) |_| {
        switch (try find_pointer(packet, start, current)) {
            .none => return null,
            .pointer => |name| return name,
            .alias => |name| current = name,
        }
    }
    return error.AliasLimit;
}

fn find_pointer(packet: []const u8, start: usize, owner: Name) Error!Found {
    var walker = try Walker.init(packet, start, .host);
    var alias: ?Name = null;
    while (try walker.next()) |record| {
        if (record.section != .answer or record.class != class_in) continue;
        if (record.kind != ptr_type and record.kind != cname_type) continue;
        const name = try record.owner_name(packet, .host);
        if (!name.eql(&owner)) continue;
        const target = try read_name(packet, record.data, .host);
        if (target.end != @as(usize, record.data) + record.length) return error.InvalidRecord;
        if (target.name.length == 0) return error.InvalidRecord;
        if (record.kind == ptr_type) return .{ .pointer = target.name };
        if (alias) |previous| if (!previous.eql(&target.name)) return error.ConflictingAlias;
        alias = target.name;
    }
    return if (alias) |name| .{ .alias = name } else .none;
}

pub fn reverse_name(address: Io.net.IpAddress) Name {
    var name: Name = .{};
    switch (address) {
        .ip4 => |ip4| {
            var index: usize = 4;
            while (index > 0) {
                index -= 1;
                append_decimal(&name, ip4.bytes[index]);
                append_text(&name, ".");
            }
            append_text(&name, "in-addr.arpa");
        },
        .ip6 => |ip6| {
            var index: usize = 16;
            while (index > 0) {
                index -= 1;
                append_text(&name, &.{ hex_digit(ip6.bytes[index] & 15), '.' });
                append_text(&name, &.{ hex_digit(ip6.bytes[index] >> 4), '.' });
            }
            append_text(&name, "ip6.arpa");
        },
    }
    return name;
}

fn append_decimal(name: *Name, value: u8) void {
    var digits: [3]u8 = undefined;
    var remaining = value;
    var count: usize = 0;
    while (true) {
        digits[count] = '0' + remaining % 10;
        count += 1;
        remaining /= 10;
        if (remaining == 0) break;
    }
    while (count > 0) {
        count -= 1;
        append_text(name, digits[count..][0..1]);
    }
}

fn append_text(name: *Name, text: []const u8) void {
    std.debug.assert(@as(usize, name.length) + text.len <= dns.name_bytes_max);
    @memcpy(name.bytes[name.length..][0..text.len], text);
    name.length += @intCast(text.len);
}

fn hex_digit(value: u8) u8 {
    return "0123456789abcdef"[value];
}

pub fn get_u16(source: []const u8) u16 {
    return std.mem.readInt(u16, source[0..2], .big);
}

pub fn put_u16(output: []u8, value: u16) void {
    std.mem.writeInt(u16, output[0..2], value, .big);
}

const test_service = "_bittorrent-tracker._tcp.pacbell.net";
const expect_error = std.testing.expectError;

fn test_append_record(
    writer: *Io.Writer,
    owner: []const u8,
    kind: u16,
    data: []const u8,
) !void {
    try writer.writeAll(owner);
    try writer.writeInt(u16, kind, .big);
    try writer.writeInt(u16, class_in, .big);
    try writer.writeInt(u32, 600, .big);
    try writer.writeInt(u16, @intCast(data.len), .big);
    try writer.writeAll(data);
}

fn test_response(
    output: []u8,
    request: []const u8,
    counts: [3]u16,
) !Io.Writer {
    @memcpy(output[0..request.len], request);
    put_u16(output[2..4], 0x8180);
    put_u16(output[6..8], counts[0]);
    put_u16(output[8..10], counts[1]);
    put_u16(output[10..12], counts[2]);
    var writer: Io.Writer = .fixed(output);
    writer.end = request.len;
    return writer;
}

fn test_srv_data(output: []u8, priority: u16, weight: u16, port: u16, host: []const u8) []u8 {
    put_u16(output[0..2], priority);
    put_u16(output[2..4], weight);
    put_u16(output[4..6], port);
    @memcpy(output[6..][0..host.len], host);
    return output[0 .. 6 + host.len];
}

test "DNS SRV: query vectors patch the question type" {
    var bytes: [300]u8 = undefined;
    const srv = try encode_srv_query(0x4321, "Tracker.Test.", &bytes);
    try std.testing.expectEqualStrings(
        "\x43\x21\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00" ++
            "\x07tracker\x04test\x00\x00\x21\x00\x01",
        srv,
    );
    const ptr = try encode_ptr_query(1, "14.0.107.69.in-addr.arpa", &bytes);
    try std.testing.expectEqualSlices(u8, "\x00\x0c\x00\x01", ptr[ptr.len - 4 ..]);
    try std.testing.expectError(error.InvalidHostName, encode_srv_query(1, "", &bytes));
    try expect_error(error.BufferTooSmall, encode_srv_query(1, test_service, bytes[0..20]));
}

test "DNS SRV: BEP22 example answer yields the local tracker and ignores additionals" {
    var request_bytes: [300]u8 = undefined;
    const request = try encode_srv_query(7, test_service, &request_bytes);
    var bytes: [512]u8 = undefined;
    var writer = try test_response(&bytes, request, .{ 1, 0, 1 });
    var data: [64]u8 = undefined;
    const target = test_srv_data(&data, 5, 0, 6969, "\x05cache\x07pacbell\x03net\x00");
    try test_append_record(&writer, "\xc0\x0c", srv_type, target);
    try test_append_record(&writer, "\x05cache\x07pacbell\x03net\x00", a_type, "\x45\x6b\x00\x01");
    var targets: [targets_max]Target = undefined;
    const answer = try decode_srv(writer.buffered(), request, &targets);
    try std.testing.expect(!answer.unavailable);
    try std.testing.expectEqual(@as(usize, 1), answer.targets.len);
    try std.testing.expectEqual(@as(u16, 5), answer.targets[0].priority);
    try std.testing.expectEqual(@as(u16, 0), answer.targets[0].weight);
    try std.testing.expectEqual(@as(u16, 6969), answer.targets[0].port);
    try std.testing.expectEqualStrings("cache.pacbell.net", answer.targets[0].host.slice());
    try expect_error(error.BufferTooSmall, decode_srv(writer.buffered(), request, targets[0..0]));
}

test "DNS SRV: priority then weight ordering duplicates and dot target" {
    var request_bytes: [300]u8 = undefined;
    const request = try encode_srv_query(9, test_service, &request_bytes);
    var bytes: [512]u8 = undefined;
    var writer = try test_response(&bytes, request, .{ 4, 0, 0 });
    var data: [64]u8 = undefined;
    const records = .{
        .{ 10, 5, 1, "\x01c\x00" },
        .{ 5, 1, 2, "\x01a\x00" },
        .{ 5, 9, 3, "\x01b\x00" },
        .{ 5, 9, 3, "\x01B\x00" },
    };
    inline for (records) |record| {
        const srv = test_srv_data(&data, record[0], record[1], record[2], record[3]);
        try test_append_record(&writer, "\xc0\x0c", srv_type, srv);
    }
    var targets: [targets_max]Target = undefined;
    const answer = try decode_srv(writer.buffered(), request, &targets);
    try std.testing.expectEqual(@as(usize, 3), answer.targets.len);
    try std.testing.expectEqualStrings("b", answer.targets[0].host.slice());
    try std.testing.expectEqualStrings("a", answer.targets[1].host.slice());
    try std.testing.expectEqualStrings("c", answer.targets[2].host.slice());
    var empty = try test_response(&bytes, request, .{ 1, 0, 0 });
    try test_append_record(&empty, "\xc0\x0c", srv_type, test_srv_data(&data, 0, 0, 0, "\x00"));
    const unavailable = try decode_srv(empty.buffered(), request, &targets);
    try std.testing.expect(unavailable.unavailable);
    try std.testing.expectEqual(@as(usize, 0), unavailable.targets.len);
}

test "DNS SRV: hostile headers names and record framing fail explicitly" {
    var request_bytes: [300]u8 = undefined;
    const request = try encode_srv_query(3, test_service, &request_bytes);
    var bytes: [512]u8 = undefined;
    var targets: [targets_max]Target = undefined;
    var writer = try test_response(&bytes, request, .{ 0, 0, 0 });
    const base = writer.buffered();
    put_u16(base[2..4], 0x8183);
    try std.testing.expectError(error.NameNotFound, decode_srv(base, request, &targets));
    put_u16(base[2..4], 0x8382);
    try std.testing.expectError(error.TruncatedResponse, decode_srv(base, request, &targets));
    put_u16(base[2..4], 0x8182);
    try std.testing.expectError(error.NameServerFailure, decode_srv(base, request, &targets));
    put_u16(base[2..4], 0x0100);
    try std.testing.expectError(error.InvalidHeader, decode_srv(base, request, &targets));
    put_u16(base[2..4], 0x8180);
    put_u16(base[0..2], 4);
    try std.testing.expectError(error.TransactionMismatch, decode_srv(base, request, &targets));
    put_u16(base[0..2], 3);
    base[14] ^= 1;
    try std.testing.expectError(error.QuestionMismatch, decode_srv(base, request, &targets));
    base[14] ^= 1;
    _ = try decode_srv(base, request, &targets);
    var trailing = try test_response(&bytes, request, .{ 0, 0, 0 });
    try trailing.writeByte(0);
    try expect_error(error.TrailingData, decode_srv(trailing.buffered(), request, &targets));
    var forward = try test_response(&bytes, request, .{ 1, 0, 0 });
    try test_append_record(&forward, "\xc1\x00", srv_type, "");
    try expect_error(error.InvalidName, decode_srv(forward.buffered(), request, &targets));
    var short = try test_response(&bytes, request, .{ 1, 0, 0 });
    try test_append_record(&short, "\xc0\x0c", srv_type, "\x00\x00\x00");
    try expect_error(error.InvalidRecord, decode_srv(short.buffered(), request, &targets));
    var excess = try test_response(&bytes, request, .{ dns.records_max + 1, 0, 0 });
    try expect_error(error.TooManyRecords, decode_srv(excess.buffered(), request, &targets));
}

test "DNS SRV: compression pointers are backward and bounded" {
    var packet: [64]u8 = @splat(0);
    @memcpy(packet[0..4], "\x01a\xc0\x00");
    try std.testing.expectError(error.CompressionLimit, read_name(&packet, 0, .host));
    @memcpy(packet[10..14], "\x01b\xc0\x30");
    try std.testing.expectError(error.InvalidName, read_name(&packet, 10, .host));
    @memcpy(packet[20..23], "\x01x\x00");
    @memcpy(packet[23..25], "\xc0\x14");
    const decoded = try read_name(&packet, 23, .host);
    try std.testing.expectEqualStrings("x", decoded.name.slice());
    try std.testing.expectEqual(@as(usize, 25), decoded.end);
    @memcpy(packet[30..34], "\x03a b");
    try std.testing.expectError(error.InvalidName, read_name(&packet, 30, .host));
    @memcpy(packet[34..35], "\x00");
    try std.testing.expectEqualStrings("a b", (try read_name(&packet, 30, .any)).name.slice());
    try std.testing.expectError(error.UnexpectedEof, read_name(packet[0..31], 30, .any));
}

test "DNS PTR: reverse names follow RFC 1035 and RFC 3596" {
    const ip4 = reverse_name(.{ .ip4 = .{ .bytes = .{ 69, 107, 0, 14 }, .port = 0 } });
    try std.testing.expectEqualStrings("14.0.107.69.in-addr.arpa", ip4.slice());
    var bytes: [16]u8 = @splat(0);
    bytes[0] = 0x20;
    bytes[1] = 0x01;
    bytes[2] = 0x0d;
    bytes[3] = 0xb8;
    bytes[15] = 0x01;
    const ip6 = reverse_name(.{ .ip6 = .{ .bytes = bytes, .port = 0 } });
    try std.testing.expectEqualStrings(
        "1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.8.b.d.0.1.0.0.2.ip6.arpa",
        ip6.slice(),
    );
    const widest = reverse_name(.{ .ip4 = .{ .bytes = @splat(255), .port = 0 } });
    try std.testing.expectEqualStrings("255.255.255.255.in-addr.arpa", widest.slice());
}

test "DNS PTR: BEP22 reverse answer and classless CNAME delegation" {
    var request_bytes: [300]u8 = undefined;
    const request = try encode_ptr_query(5, "14.0.107.69.in-addr.arpa", &request_bytes);
    var bytes: [512]u8 = undefined;
    var writer = try test_response(&bytes, request, .{ 1, 0, 0 });
    const domain = "\x10adsl-69-107-0-14\x03dsl\x06pltn13\x07pacbell\x03net\x00";
    try test_append_record(&writer, "\xc0\x0c", ptr_type, domain);
    const name = (try decode_ptr(writer.buffered(), request)).?;
    try std.testing.expectEqualStrings("adsl-69-107-0-14.dsl.pltn13.pacbell.net", name.slice());
    var alias = try test_response(&bytes, request, .{ 2, 0, 0 });
    const classless = "\x0214\x050-127\xc0\x0f";
    try test_append_record(&alias, "\xc0\x0c", cname_type, classless);
    try test_append_record(&alias, classless, ptr_type, "\x01h\x00");
    try std.testing.expectEqualStrings("h", (try decode_ptr(alias.buffered(), request)).?.slice());
    var empty = try test_response(&bytes, request, .{ 0, 0, 0 });
    try std.testing.expect((try decode_ptr(empty.buffered(), request)) == null);
    var loop = try test_response(&bytes, request, .{ 1, 0, 0 });
    try test_append_record(&loop, "\xc0\x0c", cname_type, "\xc0\x0c");
    try std.testing.expectError(error.AliasLimit, decode_ptr(loop.buffered(), request));
}

test "DNS SRV: fuzz responses without allocation" {
    try std.testing.fuzz({}, fuzz_responses, .{});
}

fn fuzz_responses(_: void, smith: *std.testing.Smith) !void {
    var request_bytes: [300]u8 = undefined;
    const request = try encode_srv_query(1, test_service, &request_bytes);
    var bytes: [512]u8 = undefined;
    var writer = try test_response(&bytes, request, .{ @intCast(smith.index(4)), 0, 0 });
    const tail = smith.index(bytes.len - writer.end + 1);
    for (bytes[writer.end..][0..tail]) |*byte| byte.* = smith.value(u8);
    writer.end += tail;
    var targets: [4]Target = undefined;
    const answer = decode_srv(writer.buffered(), request, &targets) catch return;
    try std.testing.expect(answer.targets.len <= targets.len);
    for (answer.targets) |target| try std.testing.expect(target.host.length != 0);
    _ = decode_ptr(writer.buffered(), request) catch {};
}
