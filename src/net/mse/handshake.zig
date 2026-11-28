const std = @import("std");
const crypto = @import("cipher.zig");
const dh = @import("key_exchange.zig");
const policy = @import("policy.zig");
const Io = std.Io;
pub const padding_bytes_max = 512;
pub const initial_bytes_max = 4096;
pub const Mode = policy.Mode;

pub const Resolver = struct {
    context: *anyopaque,
    resolve: *const fn (*anyopaque, [20]u8) anyerror![20]u8,
};

pub const Options = struct {
    level: policy.Level,
    prefer_rc4: bool = false,
    entropy: [20]u8,
    padding: []const u8 = &.{},
    initial: []const u8 = &.{},
};

pub const Session = struct {
    ciphers: crypto.Pair,
    mode: Mode,
    infohash: [20]u8,
    initial: [initial_bytes_max]u8 = undefined,
    initial_len: usize = 0,

    pub fn clear(self: *Session) void {
        self.ciphers.clear();
        std.crypto.secureZero(u8, &self.initial);
        self.initial_len = 0;
    }
};

pub fn initiate(
    reader: *Io.Reader,
    writer: *Io.Writer,
    infohash: [20]u8,
    options: Options,
) !Session {
    try validate(options);
    var exchange = try dh.KeyExchange.init(options.entropy);
    defer exchange.clear();
    try write_public(writer, exchange.public, options.padding);
    var remote: [96]u8 = undefined;
    try reader.readSliceAll(&remote);
    var secret = try exchange.shared(remote);
    defer std.crypto.secureZero(u8, &secret);
    var session: Session = .{
        .ciphers = crypto.Pair.init(secret, infohash, true),
        .mode = .rc4,
        .infohash = infohash,
    };
    errdefer session.clear();
    try writer.writeAll(&crypto.hash("req1", &secret, &.{}));
    var route = crypto.hash("req2", &infohash, &.{});
    const mask = crypto.hash("req3", &secret, &.{});
    for (&route, mask) |*byte, other| byte.* ^= other;
    try writer.writeAll(&route);
    const offered = policy.crypto_provide(options.level);
    try write_header(writer, &session.ciphers.send, offered, options.padding);
    var length: [2]u8 = undefined;
    std.mem.writeInt(u16, &length, @intCast(options.initial.len), .big);
    try write_encrypted(writer, &session.ciphers.send, &length);
    try write_encrypted(writer, &session.ciphers.send, options.initial);
    try writer.flush();
    var vc: [8]u8 = @splat(0);
    session.ciphers.receive.apply(&vc);
    try synchronize(reader, &vc);
    const selected = try read_selection(reader, &session.ciphers.receive);
    session.mode = try policy.accept_selection(selected, offered);
    return session;
}

pub fn respond(
    reader: *Io.Reader,
    writer: *Io.Writer,
    resolver: Resolver,
    options: Options,
) !Session {
    try validate(options);
    if (options.initial.len != 0) return error.ResponderInitialUnsupported;
    var exchange = try dh.KeyExchange.init(options.entropy);
    defer exchange.clear();
    var remote: [96]u8 = undefined;
    try reader.readSliceAll(&remote);
    try write_public(writer, exchange.public, options.padding);
    var secret = try exchange.shared(remote);
    defer std.crypto.secureZero(u8, &secret);
    const sync = crypto.hash("req1", &secret, &.{});
    try synchronize(reader, &sync);
    var route: [20]u8 = undefined;
    try reader.readSliceAll(&route);
    const mask = crypto.hash("req3", &secret, &.{});
    for (&route, mask) |*byte, other| byte.* ^= other;
    const infohash = try resolver.resolve(resolver.context, route);
    const expected = crypto.hash("req2", &infohash, &.{});
    if (!std.crypto.timing_safe.eql([20]u8, route, expected)) return error.UnknownTorrent;
    var session: Session = .{
        .ciphers = crypto.Pair.init(secret, infohash, false),
        .mode = .rc4,
        .infohash = infohash,
    };
    errdefer session.clear();
    var vc: [8]u8 = undefined;
    try read_encrypted(reader, &session.ciphers.receive, &vc);
    if (!std.mem.allEqual(u8, &vc, 0)) return error.InvalidVerificationConstant;
    const offered = try read_selection(reader, &session.ciphers.receive);
    session.mode = try policy.select_crypto(offered, options.level, options.prefer_rc4);
    var length: [2]u8 = undefined;
    try read_encrypted(reader, &session.ciphers.receive, &length);
    session.initial_len = std.mem.readInt(u16, &length, .big);
    if (session.initial_len > initial_bytes_max) return error.InitialPayloadTooLarge;
    try read_encrypted(reader, &session.ciphers.receive, session.initial[0..session.initial_len]);
    try write_header(writer, &session.ciphers.send, @backingInt(session.mode), options.padding);
    try writer.flush();
    return session;
}

fn validate(options: Options) !void {
    if (options.padding.len > padding_bytes_max) return error.PaddingTooLarge;
    if (options.initial.len > initial_bytes_max) return error.InitialPayloadTooLarge;
}

fn write_public(writer: *Io.Writer, public: [96]u8, padding: []const u8) !void {
    try writer.writeAll(&public);
    try writer.writeAll(padding);
    try writer.flush();
}

fn synchronize(reader: *Io.Reader, expected: []const u8) !void {
    var window: [20]u8 = undefined;
    try reader.readSliceAll(window[0..expected.len]);
    for (0..padding_bytes_max + 1) |offset| {
        if (std.mem.eql(u8, window[0..expected.len], expected)) return;
        if (offset == padding_bytes_max) break;
        std.mem.copyForwards(u8, window[0 .. expected.len - 1], window[1..expected.len]);
        window[expected.len - 1] = try reader.takeByte();
    }
    return error.SynchronizationFailed;
}

fn write_header(
    writer: *Io.Writer,
    cipher: *crypto.Cipher,
    field: u32,
    padding: []const u8,
) !void {
    var header: [14]u8 = @splat(0);
    std.mem.writeInt(u32, header[8..12], field, .big);
    std.mem.writeInt(u16, header[12..14], @intCast(padding.len), .big);
    try write_encrypted(writer, cipher, &header);
    try write_encrypted(writer, cipher, padding);
}

fn read_selection(reader: *Io.Reader, cipher: *crypto.Cipher) !u32 {
    var header: [6]u8 = undefined;
    try read_encrypted(reader, cipher, &header);
    const padding_len = std.mem.readInt(u16, header[4..6], .big);
    if (padding_len > padding_bytes_max) return error.PaddingTooLarge;
    var padding: [padding_bytes_max]u8 = undefined;
    try read_encrypted(reader, cipher, padding[0..padding_len]);
    return std.mem.readInt(u32, header[0..4], .big);
}

fn read_encrypted(reader: *Io.Reader, cipher: *crypto.Cipher, output: []u8) !void {
    try reader.readSliceAll(output);
    cipher.apply(output);
}

fn write_encrypted(writer: *Io.Writer, cipher: *crypto.Cipher, source: []const u8) !void {
    var buffer: [512]u8 = undefined;
    var offset: usize = 0;
    while (offset < source.len) {
        const count = @min(buffer.len, source.len - offset);
        @memcpy(buffer[0..count], source[offset..][0..count]);
        cipher.apply(buffer[0..count]);
        try writer.writeAll(buffer[0..count]);
        offset += count;
    }
}

test "initiator transcript routes initial payload to responder without overread" {
    const infohash: [20]u8 = @splat(17);
    const initiator_options: Options = .{
        .level = .rc4,
        .entropy = @splat(3),
        .padding = "initiator padding",
        .initial = "initial peer handshake",
    };
    const responder_options: Options = .{
        .level = .rc4,
        .entropy = @splat(5),
        .padding = "responder padding",
    };
    var exchange = try dh.KeyExchange.init(responder_options.entropy);
    defer exchange.clear();
    var other = try dh.KeyExchange.init(initiator_options.entropy);
    defer other.clear();
    var secret = try exchange.shared(other.public);
    defer std.crypto.secureZero(u8, &secret);
    var ciphers = crypto.Pair.init(secret, infohash, false);
    defer ciphers.clear();
    var response_bytes: [1024]u8 = undefined;
    var response = Io.Writer.fixed(&response_bytes);
    try write_public(&response, exchange.public, responder_options.padding);
    try write_header(&response, &ciphers.send, 2, responder_options.padding);
    var incoming = Io.Reader.fixed(response.buffered());
    var request_bytes: [8192]u8 = undefined;
    var request = Io.Writer.fixed(&request_bytes);
    var outgoing_session = try initiate(&incoming, &request, infohash, initiator_options);
    defer outgoing_session.clear();
    try std.testing.expectEqual(@as(usize, 0), incoming.bufferedLen());
    try request.writeAll("sentinel");
    var request_reader = Io.Reader.fixed(request.buffered());
    var actual_bytes: [1024]u8 = undefined;
    var actual = Io.Writer.fixed(&actual_bytes);
    var context = infohash;
    const resolver: Resolver = .{ .context = &context, .resolve = test_resolve };
    var incoming_session = try respond(&request_reader, &actual, resolver, responder_options);
    defer incoming_session.clear();
    try std.testing.expectEqualSlices(u8, response.buffered(), actual.buffered());
    try std.testing.expectEqualStrings(
        "initial peer handshake",
        incoming_session.initial[0..incoming_session.initial_len],
    );
    try std.testing.expectEqualStrings("sentinel", request_reader.buffered());
    try std.testing.expectEqual(Mode.rc4, incoming_session.mode);
}

fn test_resolve(context: *anyopaque, request: [20]u8) ![20]u8 {
    const infohash: *[20]u8 = @ptrCast(@alignCast(context));
    const expected = crypto.hash("req2", infohash, &.{});
    if (!std.mem.eql(u8, &request, &expected)) return error.UnknownTorrent;
    return infohash.*;
}

test "sync rejects oversized padding and truncation" {
    var bytes: [padding_bytes_max + 21]u8 = @splat(1);
    var reader = Io.Reader.fixed(&bytes);
    const expected: [20]u8 = @splat(0);
    try std.testing.expectError(error.SynchronizationFailed, synchronize(&reader, &expected));
    var truncated = Io.Reader.fixed(&.{0});
    try std.testing.expectError(error.EndOfStream, synchronize(&truncated, &expected));
}

test "encrypted padding length above512 rejects before payload read" {
    var sender = crypto.Cipher.init(@splat(5));
    defer sender.clear();
    var receiver = crypto.Cipher.init(@splat(5));
    defer receiver.clear();
    var header: [6]u8 = .{ 0, 0, 0, 2, 2, 1 };
    sender.apply(&header);
    var reader = Io.Reader.fixed(&header);
    try std.testing.expectError(error.PaddingTooLarge, read_selection(&reader, &receiver));
}

test "encrypted padding truncation is an explicit error" {
    var sender = crypto.Cipher.init(@splat(5));
    defer sender.clear();
    var receiver = crypto.Cipher.init(@splat(5));
    defer receiver.clear();
    var header: [7]u8 = .{ 0, 0, 0, 2, 0, 2, 0 };
    sender.apply(&header);
    var reader = Io.Reader.fixed(&header);
    try std.testing.expectError(error.EndOfStream, read_selection(&reader, &receiver));
}
