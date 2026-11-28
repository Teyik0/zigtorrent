const std = @import("std");
const Sha1 = @import("../../crypto/sha1.zig").Sha1;
const http_url = @import("../../tracker/http_url.zig");

pub const header_bytes_max = 8192;
pub const message_bytes_max = 65536;
pub const frame_bytes_max = message_bytes_max + 14;
pub const fragments_max = 256;
pub const Url = http_url.Http;
pub const Opcode = enum(u4) {
    continuation = 0,
    text = 1,
    binary = 2,
    close = 8,
    ping = 9,
    pong = 10,
};
pub const MessageKind = enum { text, binary };
pub const Message = struct { kind: MessageKind, bytes: []const u8 };
pub const Frame = struct { opcode: Opcode, final: bool, payload: []const u8 };
pub const Decoded = struct { frame: Frame, consumed: u32 };
pub const Event = union(enum) {
    message: Message,
    ping: []const u8,
    pong: []const u8,
    close: []const u8,
};

pub fn parse_url(source: []const u8) !Url {
    if (source.len > http_url.url_bytes_max - 2) return error.WebSocketUrlTooLarge;
    const secure = std.ascii.startsWithIgnoreCase(source, "wss://");
    if (!secure and !std.ascii.startsWithIgnoreCase(source, "ws://"))
        return error.WebSocketSchemeUnsupported;
    var temporary: [http_url.url_bytes_max]u8 = undefined;
    @memcpy(temporary[0..4], "http");
    @memcpy(temporary[4..][0 .. source.len - 2], source[2..]);
    const parsed = try http_url.parse(temporary[0 .. source.len + 2]);
    const scheme_len: usize = if (secure) 6 else 5;
    const authority_end = scheme_len + parsed.authority.len;
    const host_offset = @intFromPtr(parsed.host.ptr) - @intFromPtr(&temporary) - 2;
    return .{
        .host = source[host_offset..][0..parsed.host.len],
        .port = parsed.port,
        .literal = parsed.literal,
        .target = if (authority_end == source.len) "/" else source[authority_end..],
        .authority = source[scheme_len..authority_end],
        .secure = secure,
    };
}

pub fn upgrade_request(options: struct { url: Url, nonce: [16]u8 }, output: []u8) ![]const u8 {
    try options.url.validate();
    if (overlap(output, options.url.authority) or overlap(output, options.url.target))
        return error.WebSocketAliasedBuffer;
    var key: [24]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&key, &options.nonce);
    return std.fmt.bufPrint(output, "GET {s}{s} HTTP/1.1\r\nHost: {s}\r\nUpgrade: websocket\r\n" ++
        "Connection: Upgrade\r\nSec-WebSocket-Key: {s}\r\n" ++
        "Sec-WebSocket-Version: 13\r\n\r\n", .{
        if (options.url.target[0] == '?') "/" else "", options.url.target,
        options.url.authority,                         key,
    });
}

pub fn accept_key(nonce: [16]u8) [28]u8 {
    var key: [24]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&key, &nonce);
    var hash = Sha1.init(.{});
    hash.update(&key);
    hash.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
    var digest: [20]u8 = undefined;
    hash.final(&digest);
    var output: [28]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&output, &digest);
    return output;
}

pub fn upgrade_response(source: []const u8, nonce: [16]u8) !u32 {
    const boundary = std.mem.indexOf(u8, source, "\r\n\r\n") orelse {
        if (source.len >= header_bytes_max) return error.WebSocketHeaderTooLarge;
        return error.WebSocketIncomplete;
    };
    if (boundary + 4 > header_bytes_max) return error.WebSocketHeaderTooLarge;
    var lines = std.mem.splitSequence(u8, source[0..boundary], "\r\n");
    const status = lines.next() orelse return error.WebSocketInvalidUpgrade;
    if (status.len > 1024) return error.WebSocketHeaderTooLarge;
    if (!std.mem.startsWith(u8, status, "HTTP/1.1 101") or
        (status.len > 12 and status[12] != ' ')) return error.WebSocketStatusRejected;
    try header_text(status);
    var fields: UpgradeFields = .{};
    var count: u8 = 0;
    while (lines.next()) |line| {
        if (count == 64 or line.len > 1024) return error.WebSocketHeaderTooLarge;
        try fields.accept(line, nonce);
        count += 1;
    }
    if (!fields.upgrade or !fields.connection or !fields.key)
        return error.WebSocketInvalidUpgrade;
    return @intCast(boundary + 4);
}

const UpgradeFields = struct {
    upgrade: bool = false,
    connection: bool = false,
    key: bool = false,

    fn accept(self: *UpgradeFields, line: []const u8, nonce: [16]u8) !void {
        try header_text(line);
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse
            return error.WebSocketInvalidUpgrade;
        const name = line[0..colon];
        try header_name(name);
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "upgrade")) {
            if (self.upgrade) return error.WebSocketDuplicateHeader;
            if (!std.ascii.eqlIgnoreCase(value, "websocket"))
                return error.WebSocketInvalidUpgrade;
            self.upgrade = true;
        } else if (std.ascii.eqlIgnoreCase(name, "connection")) {
            self.connection = self.connection or contains_token(value, "upgrade");
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-accept")) {
            if (self.key) return error.WebSocketDuplicateHeader;
            if (!std.mem.eql(u8, value, &accept_key(nonce))) return error.WebSocketAcceptMismatch;
            self.key = true;
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-extensions")) {
            return error.WebSocketExtensionsUnsupported;
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-protocol")) {
            return error.WebSocketSubprotocolUnsupported;
        } else if (std.ascii.eqlIgnoreCase(name, "transfer-encoding") or
            (std.ascii.eqlIgnoreCase(name, "content-length") and !std.mem.eql(u8, value, "0")))
        {
            return error.WebSocketUpgradeBodyUnsupported;
        }
    }
};

fn header_text(line: []const u8) !void {
    for (line) |byte| if ((byte < 32 and byte != 9) or byte > 126)
        return error.WebSocketInvalidUpgrade;
}

fn header_name(name: []const u8) !void {
    if (name.len == 0) return error.WebSocketInvalidUpgrade;
    for (name) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and
            std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) == null)
            return error.WebSocketInvalidUpgrade;
    }
}

fn contains_token(value: []const u8, expected: []const u8) bool {
    var tokens = std.mem.splitScalar(u8, value, ',');
    while (tokens.next()) |token| {
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, token, " \t"), expected)) return true;
    }
    return false;
}

pub fn decode_server(source: []const u8) !Decoded {
    if (source.len < 2) return error.WebSocketIncomplete;
    if (source[0] & 0x70 != 0) return error.WebSocketReservedBits;
    if (source[1] & 0x80 != 0) return error.WebSocketMaskedServer;
    const opcode = std.enums.fromInt(Opcode, source[0] & 15) orelse
        return error.WebSocketOpcodeUnsupported;
    const final = source[0] & 0x80 != 0;
    const short = source[1] & 127;
    const header_len: usize = if (short < 126) 2 else if (short == 126) 4 else 10;
    if (source.len < header_len) return error.WebSocketIncomplete;
    const length: u64 = switch (short) {
        126 => std.mem.readInt(u16, source[2..4], .big),
        127 => std.mem.readInt(u64, source[2..10], .big),
        else => short,
    };
    if ((short == 126 and length < 126) or (short == 127 and length < 65536))
        return error.WebSocketNonCanonicalLength;
    if (short == 127 and length >> 63 != 0) return error.WebSocketInvalidLength;
    if (length > message_bytes_max) return error.WebSocketFrameTooLarge;
    if (@backingInt(opcode) >= 8 and (!final or length > 125))
        return error.WebSocketInvalidControl;
    const end: usize = header_len + @as(usize, @intCast(length));
    if (source.len < end) return error.WebSocketIncomplete;
    const frame: Frame = .{ .opcode = opcode, .final = final, .payload = source[header_len..end] };
    try validate_frame(frame);
    return .{ .frame = frame, .consumed = @intCast(end) };
}

pub fn encode_client(options: struct { frame: Frame, mask: [4]u8 }, output: []u8) ![]const u8 {
    const frame = options.frame;
    try validate_frame(frame);
    if (overlap(frame.payload, output)) return error.WebSocketAliasedBuffer;
    const prefix: usize = if (frame.payload.len < 126)
        2
    else if (frame.payload.len <= 65535)
        4
    else
        10;
    const length = prefix + 4 + frame.payload.len;
    if (output.len < length) return error.BufferTooSmall;
    output[0] = @as(u8, @backingInt(frame.opcode)) | @as(u8, if (frame.final) 0x80 else 0);
    const length_tag: u8 = if (prefix == 2)
        @intCast(frame.payload.len)
    else if (prefix == 4)
        126
    else
        127;
    output[1] = 0x80 | length_tag;
    if (prefix == 4) std.mem.writeInt(u16, output[2..4], @intCast(frame.payload.len), .big);
    if (prefix == 10) std.mem.writeInt(u64, output[2..10], frame.payload.len, .big);
    @memcpy(output[prefix..][0..4], &options.mask);
    for (frame.payload, 0..) |byte, index| output[prefix + 4 + index] =
        byte ^ options.mask[index % 4];
    return output[0..length];
}

fn validate_frame(frame: Frame) !void {
    if (frame.payload.len > message_bytes_max) return error.WebSocketFrameTooLarge;
    if (@backingInt(frame.opcode) >= 8 and (!frame.final or frame.payload.len > 125))
        return error.WebSocketInvalidControl;
    if (frame.opcode == .close) try validate_close(frame.payload);
}

pub fn validate_close(payload: []const u8) !void {
    if (payload.len == 0) return;
    if (payload.len < 2 or payload.len > 125) return error.WebSocketInvalidClose;
    const code = std.mem.readInt(u16, payload[0..2], .big);
    if (!((code >= 1000 and code <= 1014 and code != 1004 and code != 1005 and code != 1006) or
        (code >= 3000 and code <= 4999))) return error.WebSocketInvalidClose;
    if (!std.unicode.utf8ValidateSlice(payload[2..])) return error.WebSocketInvalidUtf8;
}

pub const Receiver = struct {
    kind: ?MessageKind = null,
    length: u32 = 0,
    fragments: u16 = 0,
    buffer_address: usize = 0,
    buffer_capacity: usize = 0,
    loaned: bool = false,
    closed: bool = false,
    failure: ?anyerror = null,

    pub fn accept(self: *Receiver, frame: Frame, output: []u8) !?Event {
        if (self.failure) |err| return err;
        if (self.closed) return error.WebSocketClosed;
        if (self.loaned) return error.WebSocketBorrowed;
        if (overlap(std.mem.asBytes(self), frame.payload) or
            overlap(std.mem.asBytes(self), output)) return error.WebSocketAliasedBuffer;
        return self.accept_frame(frame, output) catch |err| {
            self.cancel();
            self.failure = err;
            return err;
        };
    }

    fn accept_frame(self: *Receiver, frame: Frame, output: []u8) !?Event {
        try validate_frame(frame);
        const event: ?Event = switch (frame.opcode) {
            .ping => .{ .ping = frame.payload },
            .pong => .{ .pong = frame.payload },
            .close => closed: {
                self.closed = true;
                self.kind = null;
                self.length = 0;
                self.fragments = 0;
                self.buffer_address = 0;
                self.buffer_capacity = 0;
                break :closed .{ .close = frame.payload };
            },
            else => try self.data_frame(frame, output),
        };
        self.loaned = event != null;
        return event;
    }

    fn data_frame(self: *Receiver, frame: Frame, output: []u8) !?Event {
        if (frame.opcode == .continuation) {
            if (self.kind == null) return error.WebSocketUnexpectedContinuation;
        } else {
            if (self.kind != null) return error.WebSocketUnexpectedData;
            self.kind = if (frame.opcode == .text) .text else .binary;
        }
        if (self.fragments == fragments_max) return error.WebSocketFragmentsFull;
        self.fragments += 1;
        const kind = self.kind.?;
        const payload = if (self.fragments == 1 and frame.final) frame.payload else append: {
            if (self.fragments == 1) {
                self.buffer_address = @intFromPtr(output.ptr);
                self.buffer_capacity = output.len;
            } else if (self.buffer_address != @intFromPtr(output.ptr) or
                self.buffer_capacity != output.len) return error.WebSocketWorkspaceChanged;
            if (self.length > output.len or frame.payload.len > output.len - self.length or
                self.length + frame.payload.len > message_bytes_max)
                return error.WebSocketMessageTooLarge;
            if (overlap(frame.payload, output)) return error.WebSocketAliasedBuffer;
            @memcpy(output[self.length..][0..frame.payload.len], frame.payload);
            self.length += @intCast(frame.payload.len);
            break :append output[0..self.length];
        };
        if (!frame.final) return null;
        if (kind == .text and !std.unicode.utf8ValidateSlice(payload))
            return error.WebSocketInvalidUtf8;
        self.kind = null;
        self.length = 0;
        self.fragments = 0;
        self.buffer_address = 0;
        self.buffer_capacity = 0;
        return .{ .message = .{ .kind = kind, .bytes = payload } };
    }

    pub fn release(self: *Receiver) !void {
        if (!self.loaned) return error.WebSocketNotBorrowed;
        self.loaned = false;
    }

    pub fn cancel(self: *Receiver) void {
        self.kind = null;
        self.length = 0;
        self.fragments = 0;
        self.buffer_address = 0;
        self.buffer_capacity = 0;
        self.loaned = false;
        self.closed = true;
    }
};

pub fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

const fixture_nonce = "the sample nonce".*;
const fixture_response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n" ++
    "Connection: keep-alive, Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n";

test "WebSocket: RFC6455 upgrade nonce and borrowed URL views" {
    try std.testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", &accept_key(fixture_nonce));
    for ([_][]const u8{ "ws://example.test?pass=x", "wss://[::1]:443/announce" }) |text| {
        const url = try parse_url(text);
        try url.validate();
        const start = @intFromPtr(text.ptr);
        try std.testing.expect(@intFromPtr(url.host.ptr) >= start);
        try std.testing.expect(@intFromPtr(url.host.ptr) + url.host.len <= start + text.len);
        try std.testing.expect(@intFromPtr(url.authority.ptr) >= start);
    }
    const url = try parse_url("ws://example.test?pass=x");
    var request: [1024]u8 = undefined;
    const bytes = try upgrade_request(.{ .url = url, .nonce = fixture_nonce }, &request);
    const expected = "GET /?pass=x HTTP/1.1\r\nHost: example.test\r\n" ++
        "Upgrade: websocket\r\nConnection: Upgrade\r\n" ++
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" ++
        "Sec-WebSocket-Version: 13\r\n\r\n";
    try std.testing.expectEqualStrings(expected, bytes);
    const consumed = try upgrade_response(fixture_response ++ "\x81\x00", fixture_nonce);
    try std.testing.expectEqual(@as(u32, fixture_response.len), consumed);
    try std.testing.expectError(
        error.WebSocketSchemeUnsupported,
        parse_url("https://example.test/"),
    );
}

test "WebSocket: upgrade truncation mismatch forbidden negotiation and duplicate key reject" {
    for (0..fixture_response.len) |length| {
        try std.testing.expectError(
            error.WebSocketIncomplete,
            upgrade_response(fixture_response[0..length], fixture_nonce),
        );
    }
    inline for (.{
        "Sec-WebSocket-Extensions: permessage-deflate\r\n",
        "Sec-WebSocket-Protocol: unknown\r\n",
        "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n",
        "Content-Length: 1\r\n",
        " invalid: header\r\n",
    }) |extra| {
        const source = fixture_response[0 .. fixture_response.len - 2] ++ extra ++ "\r\n";
        if (upgrade_response(source, fixture_nonce)) |_| {
            return error.InvalidUpgradeAccepted;
        } else |_| {}
    }
    try std.testing.expectError(
        error.WebSocketAcceptMismatch,
        upgrade_response(fixture_response, @splat(1)),
    );
}

test "WebSocket: RFC6455 client masking golden and buffer limits" {
    var output: [64]u8 = undefined;
    const bytes = try encode_client(.{
        .frame = .{ .opcode = .text, .final = true, .payload = "Hello" },
        .mask = .{ 0x37, 0xfa, 0x21, 0x3d },
    }, &output);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58 },
        bytes,
    );
    try std.testing.expectError(error.BufferTooSmall, encode_client(.{
        .frame = .{ .opcode = .binary, .final = true, .payload = "abc" },
        .mask = @splat(0),
    }, output[0..8]));
    try std.testing.expectError(error.WebSocketAliasedBuffer, encode_client(.{
        .frame = .{ .opcode = .binary, .final = true, .payload = output[0..1] },
        .mask = @splat(0),
    }, &output));
}

test "WebSocket: server length canonicality masking and control validation" {
    try std.testing.expectError(error.WebSocketMaskedServer, decode_server(&.{ 0x81, 0x80 }));
    try std.testing.expectError(error.WebSocketReservedBits, decode_server(&.{ 0xc1, 0 }));
    try std.testing.expectError(
        error.WebSocketNonCanonicalLength,
        decode_server(&.{ 0x81, 126, 0, 125 }),
    );
    try std.testing.expectError(
        error.WebSocketNonCanonicalLength,
        decode_server(&.{ 0x81, 127, 0, 0, 0, 0, 0, 0, 0, 126 }),
    );
    try std.testing.expectError(
        error.WebSocketInvalidLength,
        decode_server(&.{ 0x82, 127, 0x80, 0, 0, 0, 0, 0, 0, 0 }),
    );
    try std.testing.expectError(error.WebSocketInvalidControl, decode_server(&.{ 9, 0 }));
    try std.testing.expectError(
        error.WebSocketInvalidControl,
        decode_server(&.{ 0x89, 126, 0, 126 }),
    );
    const decoded = try decode_server("\x82\x03abcafter");
    try std.testing.expectEqualStrings("abc", decoded.frame.payload);
    try std.testing.expectEqual(@as(u32, 5), decoded.consumed);
}

test "WebSocket: fragment assembly interleaved ping UTF8 and application loans" {
    var receiver: Receiver = .{};
    var message: [64]u8 = undefined;
    try std.testing.expectEqual(null, try receiver.accept(.{
        .opcode = .text,
        .final = false,
        .payload = "\xe2",
    }, &message));
    const ping = (try receiver.accept(.{
        .opcode = .ping,
        .final = true,
        .payload = "ping",
    }, &message)).?;
    try std.testing.expectEqualStrings("ping", ping.ping);
    try std.testing.expectError(error.WebSocketBorrowed, receiver.accept(.{
        .opcode = .continuation,
        .final = true,
        .payload = "\x82\xac",
    }, &message));
    try receiver.release();
    const event = (try receiver.accept(.{
        .opcode = .continuation,
        .final = true,
        .payload = "\x82\xac",
    }, &message)).?;
    try std.testing.expectEqual(MessageKind.text, event.message.kind);
    try std.testing.expectEqualStrings("\xe2\x82\xac", event.message.bytes);
    try receiver.release();
    try std.testing.expectError(error.WebSocketNotBorrowed, receiver.release());
}

test "WebSocket: unfragmented payloads borrow input and invalid text closes receiver" {
    var receiver: Receiver = .{};
    var message: [64]u8 = undefined;
    const payload = "borrowed";
    const event = (try receiver.accept(.{
        .opcode = .text,
        .final = true,
        .payload = payload,
    }, &message)).?;
    try std.testing.expectEqual(@intFromPtr(payload.ptr), @intFromPtr(event.message.bytes.ptr));
    try receiver.release();
    try std.testing.expectError(error.WebSocketInvalidUtf8, receiver.accept(.{
        .opcode = .text,
        .final = true,
        .payload = "\xff",
    }, &message));
    try std.testing.expect(receiver.closed);
}

test "WebSocket: changed workspace overflow excess fragments and invalid close codes reject" {
    var receiver: Receiver = .{};
    var first: [4]u8 = undefined;
    var second: [4]u8 = undefined;
    _ = try receiver.accept(.{ .opcode = .binary, .final = false, .payload = "a" }, &first);
    try std.testing.expectError(error.WebSocketWorkspaceChanged, receiver.accept(.{
        .opcode = .continuation,
        .final = true,
        .payload = "b",
    }, &second));
    receiver = .{};
    _ = try receiver.accept(.{ .opcode = .binary, .final = false, .payload = "abcd" }, &first);
    try std.testing.expectError(error.WebSocketMessageTooLarge, receiver.accept(.{
        .opcode = .continuation,
        .final = true,
        .payload = "x",
    }, &first));
    receiver = .{};
    _ = try receiver.accept(.{ .opcode = .binary, .final = false, .payload = "" }, &first);
    for (1..fragments_max) |_| _ = try receiver.accept(.{
        .opcode = .continuation,
        .final = false,
        .payload = "",
    }, &first);
    try std.testing.expectError(error.WebSocketFragmentsFull, receiver.accept(.{
        .opcode = .continuation,
        .final = true,
        .payload = "",
    }, &first));
    for ([_]u16{ 999, 1004, 1005, 1006, 1015, 2000, 5000 }) |code| {
        var payload: [2]u8 = undefined;
        std.mem.writeInt(u16, &payload, code, .big);
        try std.testing.expectError(error.WebSocketInvalidClose, validate_close(&payload));
    }
}

test "WebSocket: header and frame size quotas reject before payload admission" {
    var source: [header_bytes_max + 1]u8 = undefined;
    @memset(&source, 'x');
    try std.testing.expectError(
        error.WebSocketHeaderTooLarge,
        upgrade_response(&source, fixture_nonce),
    );
    var writer = std.Io.Writer.fixed(&source);
    try writer.writeAll(fixture_response[0 .. fixture_response.len - 2]);
    for (0..65) |_| try writer.writeAll("X: a\r\n");
    try writer.writeAll("\r\n");
    try std.testing.expectError(
        error.WebSocketHeaderTooLarge,
        upgrade_response(writer.buffered(), fixture_nonce),
    );
    const unexpected_upgrade = "HTTP/1.1 101 Switching Protocols\r\n" ++
        "Upgrade: websocket, h2c\r\nConnection: upgrade\r\nSec-WebSocket-Accept: " ++
        "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n";
    try std.testing.expectError(
        error.WebSocketInvalidUpgrade,
        upgrade_response(unexpected_upgrade, fixture_nonce),
    );
    try std.testing.expectError(
        error.WebSocketFrameTooLarge,
        decode_server(&.{ 0x82, 127, 0, 0, 0, 0, 0, 1, 0, 1 }),
    );
}

test "WebSocket: hostile upgrade frame and interleaved receiver mutations stay bounded" {
    try std.testing.fuzz({}, fuzz_wire, .{});
}

fn fuzz_wire(_: void, smith: *std.testing.Smith) !void {
    var header: [header_bytes_max + 1]u8 = undefined;
    var length: usize = fixture_response.len;
    @memcpy(header[0..length], fixture_response);
    for (0..smith.index(9)) |_| header[smith.index(length)] = smith.value(u8);
    if (smith.value(bool)) length = smith.slice(&header);
    _ = upgrade_response(header[0..length], fixture_nonce) catch {};
    _ = parse_url(header[0..length]) catch {};
    var input: [512]u8 = undefined;
    const input_length = smith.slice(&input);
    _ = decode_server(input[0..input_length]) catch {};
    var receiver: Receiver = .{};
    var output: [1024]u8 = undefined;
    const opcodes = [_]Opcode{ .text, .binary, .continuation, .ping, .pong, .close };
    for (0..32) |_| {
        const payload_length = smith.slice(&input);
        const frame: Frame = .{
            .opcode = opcodes[smith.index(opcodes.len)],
            .final = smith.value(bool),
            .payload = input[0..payload_length],
        };
        if (receiver.accept(frame, &output) catch null) |event| {
            if (event == .message) {
                try std.testing.expect(event.message.bytes.len <= message_bytes_max);
                if (event.message.kind == .text)
                    try std.testing.expect(std.unicode.utf8ValidateSlice(event.message.bytes));
            }
        }
        if (receiver.loaned and smith.value(bool)) try receiver.release();
        if (smith.value(bool)) {
            receiver.cancel();
            receiver = .{};
        }
    }
    receiver.cancel();
    try std.testing.expect(receiver.closed and !receiver.loaned and receiver.length == 0);
}
