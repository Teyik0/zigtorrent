const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const handshake = @import("handshake.zig");
const duplex_module = @import("duplex.zig");
const policy = @import("policy.zig");
const utp_stream = @import("../utp/stream.zig");
const Io = std.Io;

pub const Link = union(enum) {
    tcp: Io.net.Stream,
    utp: *utp_stream.Stream,
};

pub const plaintext_header = "\x13BitTorrent protocol";
pub const detect_bytes_len = plaintext_header.len;

pub const Outgoing = struct {
    info_hash: [20]u8,
    level: policy.Level,
    timeout: Io.Timeout,
};

pub const Incoming = struct {
    prefix: []const u8 = &.{},
    resolver: handshake.Resolver,
    level: policy.Level,
    prefer_rc4: bool = false,
    timeout: Io.Timeout,
};

pub fn peer_error(failure: anyerror) bool {
    return switch (failure) {
        error.CarriedBytesTooLarge,
        error.EncryptionStateLost,
        error.InitialPayloadTooLarge,
        error.InvalidCryptoSelection,
        error.InvalidPublicKey,
        error.InvalidVerificationConstant,
        error.PaddingTooLarge,
        error.PrefixTooLarge,
        error.ReadFailed,
        error.WriteFailed,
        error.ResponderInitialUnsupported,
        error.SynchronizationFailed,
        error.UnknownTorrent,
        error.UnsupportedCryptoProvide,
        error.UnsupportedCryptoSelection,
        error.EncryptionRequired,
        error.EncryptionDisabled,
        => true,
        else => false,
    };
}

pub fn classify(prefix: *const [detect_bytes_len]u8) policy.Attempt {
    if (std.mem.eql(u8, prefix, plaintext_header)) return .plaintext_handshake;
    return .encrypted_handshake;
}

pub fn initiate(
    io: Io,
    stream: Io.net.Stream,
    options: Outgoing,
    output: *duplex_module.Duplex,
) !void {
    return initiate_link(io, .{ .tcp = stream }, options, output);
}

pub fn initiate_utp(
    io: Io,
    stream: *utp_stream.Stream,
    options: Outgoing,
    output: *duplex_module.Duplex,
) !void {
    return initiate_link(io, .{ .utp = stream }, options, output);
}

pub fn initiate_link(
    io: Io,
    link: Link,
    options: Outgoing,
    output: *duplex_module.Duplex,
) !void {
    var transport: Transport = undefined;
    try transport.init(io, link, options.timeout, &.{});
    var material: Material = undefined;
    material.generate(io);
    defer material.clear();
    var session = handshake.initiate(&transport.reader, &transport.writer, options.info_hash, .{
        .level = options.level,
        .entropy = material.entropy,
        .padding = material.padding(),
    }) catch |err| return transport.translate(err);
    defer session.clear();
    try output.init(&session, transport.reader.buffered());
}

pub fn respond(
    io: Io,
    stream: Io.net.Stream,
    options: Incoming,
    output: *duplex_module.Duplex,
) !void {
    return respond_link(io, .{ .tcp = stream }, options, output);
}

pub fn respond_utp(
    io: Io,
    stream: *utp_stream.Stream,
    options: Incoming,
    output: *duplex_module.Duplex,
) !void {
    return respond_link(io, .{ .utp = stream }, options, output);
}

pub fn respond_link(
    io: Io,
    link: Link,
    options: Incoming,
    output: *duplex_module.Duplex,
) !void {
    var transport: Transport = undefined;
    try transport.init(io, link, options.timeout, options.prefix);
    var material: Material = undefined;
    material.generate(io);
    defer material.clear();
    var session = handshake.respond(&transport.reader, &transport.writer, options.resolver, .{
        .level = options.level,
        .prefer_rc4 = options.prefer_rc4,
        .entropy = material.entropy,
        .padding = material.padding(),
    }) catch |err| return transport.translate(err);
    defer session.clear();
    try output.init(&session, transport.reader.buffered());
}

const Material = struct {
    entropy: [20]u8,
    padding_storage: [handshake.padding_bytes_max]u8,
    padding_len: u16,

    fn generate(self: *Material, io: Io) void {
        io.random(&self.entropy);
        var length_bytes: [2]u8 = undefined;
        io.random(&length_bytes);
        const length = std.mem.readInt(u16, &length_bytes, .little);
        self.padding_len = length % (handshake.padding_bytes_max + 1);
        io.random(self.padding_storage[0..self.padding_len]);
    }

    fn padding(self: *const Material) []const u8 {
        return self.padding_storage[0..self.padding_len];
    }

    fn clear(self: *Material) void {
        std.crypto.secureZero(u8, &self.entropy);
    }
};

const Transport = struct {
    io: Io,
    link: Link,
    timeout: Io.Timeout,
    buffer: [duplex_module.carry_bytes_max]u8,
    reader: Io.Reader,
    writer: Io.Writer,
    failure: ?anyerror,

    fn init(
        self: *Transport,
        io: Io,
        link: Link,
        timeout: Io.Timeout,
        prefix: []const u8,
    ) !void {
        if (prefix.len > duplex_module.carry_bytes_max) return error.PrefixTooLarge;
        self.io = io;
        self.link = link;
        self.timeout = timeout.toDeadline(io);
        self.failure = null;
        @memcpy(self.buffer[0..prefix.len], prefix);
        self.reader = .{
            .vtable = &.{ .stream = read_stream },
            .buffer = &self.buffer,
            .seek = 0,
            .end = prefix.len,
        };
        self.writer = .{ .vtable = &.{ .drain = write_drain }, .buffer = &.{} };
    }

    fn translate(self: *const Transport, failure: anyerror) anyerror {
        if (failure == error.ReadFailed or failure == error.WriteFailed)
            return self.failure orelse failure;
        return failure;
    }

    fn read_stream(
        reader: *Io.Reader,
        writer: *Io.Writer,
        limit: Io.Limit,
    ) Io.Reader.StreamError!usize {
        const self: *Transport = @alignCast(@fieldParentPtr("reader", reader));
        if (limit == .nothing) return 0;
        var bytes: [duplex_module.carry_bytes_max]u8 = undefined;
        const count = self.receive(limit.slice(&bytes)) catch |err| {
            self.failure = err;
            return error.ReadFailed;
        };
        if (count == 0) return error.EndOfStream;
        try writer.writeAll(bytes[0..count]);
        return count;
    }

    fn receive(self: *Transport, output: []u8) !usize {
        try self.io.checkCancel();
        const stream = switch (self.link) {
            .tcp => |value| value,
            .utp => |value| {
                const finish_us = try value.timeout_deadline(self.timeout);
                return value.read_some(output, finish_us);
            },
        };
        var slices = [_][]u8{output};
        const result = try self.io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, self.timeout);
        return (try result.net_read).data_len;
    }

    fn write_drain(
        writer: *Io.Writer,
        data: []const []const u8,
        splat: usize,
    ) Io.Writer.Error!usize {
        const self: *Transport = @alignCast(@fieldParentPtr("writer", writer));
        var total: usize = 0;
        for (data, 0..) |bytes, index| {
            const repeats = if (index == data.len - 1) splat else 1;
            for (0..repeats) |_| {
                self.send(bytes) catch |err| {
                    self.failure = err;
                    return error.WriteFailed;
                };
                total += bytes.len;
            }
        }
        return total;
    }

    fn send(self: *Transport, bytes: []const u8) !void {
        const stream = switch (self.link) {
            .tcp => |value| value,
            .utp => |value| {
                try self.io.checkCancel();
                return value.write_all_until(bytes, try value.timeout_deadline(self.timeout));
            },
        };
        var offset: usize = 0;
        while (offset < bytes.len) {
            try self.io.checkCancel();
            const result = try self.io.operateTimeout(.{ .net_write = .{
                .socket_handle = stream.socket.handle,
                .data = &.{bytes[offset..]},
            } }, self.timeout);
            const count = try result.net_write;
            if (count == 0) return error.EndOfStream;
            offset += count;
        }
    }
};

const test_timeout: Io.Timeout = .{
    .duration = .{ .clock = .awake, .raw = .fromSeconds(10) },
};

const TestHashes = struct {
    hashes: []const [20]u8,

    fn resolve(context: *anyopaque, route: [20]u8) anyerror![20]u8 {
        const self: *const TestHashes = @ptrCast(@alignCast(context));
        for (self.hashes) |hash| {
            const expected = @import("cipher.zig").hash("req2", &hash, &.{});
            if (std.mem.eql(u8, &expected, &route)) return hash;
        }
        return error.UnknownTorrent;
    }

    fn resolver(self: *TestHashes) handshake.Resolver {
        return .{ .context = self, .resolve = resolve };
    }
};

const TestPair = struct {
    server: Io.net.Server,
    client: Io.net.Stream,
    accepted: Io.net.Stream,

    fn init(self: *TestPair, io: Io) !void {
        self.server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
        errdefer self.server.deinit(io);
        const tcp_deadline = @import("../tcp_deadline.zig");
        self.client = try tcp_deadline.connect(io, self.server.socket.address, test_timeout);
        errdefer self.client.close(io);
        self.accepted = try tcp_deadline.accept(io, &self.server, test_timeout);
    }

    fn deinit(self: *TestPair, io: Io) void {
        self.accepted.close(io);
        self.client.close(io);
        self.server.deinit(io);
    }
};

fn respond_task(
    io: Io,
    stream: Io.net.Stream,
    options: Incoming,
    output: *duplex_module.Duplex,
) anyerror!void {
    errdefer stream.shutdown(io, .both) catch {};
    return respond(io, stream, options, output);
}

fn expect_negotiated(
    io: Io,
    outgoing: policy.Level,
    incoming: policy.Level,
    prefer_rc4: bool,
) !policy.Mode {
    var pair: TestPair = undefined;
    try pair.init(io);
    defer pair.deinit(io);
    const hashes = [_][20]u8{ @splat(1), @splat(2), @splat(3) };
    var lookup: TestHashes = .{ .hashes = &hashes };
    var remote: duplex_module.Duplex = undefined;
    var responder = try io.concurrent(respond_task, .{ io, pair.accepted, Incoming{
        .resolver = lookup.resolver(),
        .level = incoming,
        .prefer_rc4 = prefer_rc4,
        .timeout = test_timeout,
    }, &remote });
    defer responder.cancel(io) catch {};
    var local: duplex_module.Duplex = undefined;
    const outcome = initiate(io, pair.client, .{
        .info_hash = hashes[2],
        .level = outgoing,
        .timeout = test_timeout,
    }, &local);
    try responder.await(io);
    defer remote.clear();
    try outcome;
    defer local.clear();
    try std.testing.expectEqual(local.mode, remote.mode);
    try std.testing.expectEqualSlices(u8, &hashes[2], &remote.info_hash);
    var bytes = "payload".*;
    local.send(&bytes);
    remote.receive(&bytes);
    try std.testing.expectEqualStrings("payload", &bytes);
    return local.mode;
}

test "MSE socket: allowed levels and prefer_rc4 negotiate over loopback with SKEY lookup" {
    const io = testing_io;
    try std.testing.expectEqual(policy.Mode.rc4, try expect_negotiated(io, .rc4, .rc4, false));
    try std.testing.expectEqual(policy.Mode.rc4, try expect_negotiated(io, .both, .rc4, false));
    try std.testing.expectEqual(
        policy.Mode.plaintext,
        try expect_negotiated(io, .both, .both, false),
    );
    try std.testing.expectEqual(policy.Mode.rc4, try expect_negotiated(io, .both, .both, true));
    try std.testing.expectEqual(
        policy.Mode.plaintext,
        try expect_negotiated(io, .plaintext, .both, true),
    );
}

test "MSE socket: incompatible levels fail on both ends without a selection" {
    const io = testing_io;
    try std.testing.expectError(
        error.UnsupportedCryptoProvide,
        expect_negotiated(io, .plaintext, .rc4, true),
    );
}

test "MSE socket: unknown SKEY is rejected by the responder" {
    const io = testing_io;
    var pair: TestPair = undefined;
    try pair.init(io);
    defer pair.deinit(io);
    var lookup: TestHashes = .{ .hashes = &.{@splat(1)} };
    var remote: duplex_module.Duplex = undefined;
    var responder = try io.concurrent(respond_task, .{ io, pair.accepted, Incoming{
        .resolver = lookup.resolver(),
        .level = .both,
        .timeout = test_timeout,
    }, &remote });
    defer responder.cancel(io) catch {};
    var local: duplex_module.Duplex = undefined;
    const outcome = initiate(io, pair.client, .{
        .info_hash = @splat(9),
        .level = .rc4,
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(500) } },
    }, &local);
    try std.testing.expectError(error.UnknownTorrent, responder.await(io));
    try std.testing.expect(std.meta.isError(outcome));
}

fn write_raw(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var buffer: [64]u8 = undefined;
    var writer = stream.writer(io, &buffer);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

test "MSE socket: garbage after a valid public key never synchronizes within 532 bytes" {
    const io = testing_io;
    var pair: TestPair = undefined;
    try pair.init(io);
    defer pair.deinit(io);
    var lookup: TestHashes = .{ .hashes = &.{@splat(1)} };
    var exchange = try @import("key_exchange.zig").KeyExchange.init(@splat(7));
    defer exchange.clear();
    var hostile: [96 + handshake.padding_bytes_max + 20 + 1]u8 = @splat(0x5a);
    @memcpy(hostile[0..96], &exchange.public);
    try write_raw(io, pair.client, &hostile);
    var output: duplex_module.Duplex = undefined;
    try std.testing.expectError(error.SynchronizationFailed, respond(io, pair.accepted, .{
        .resolver = lookup.resolver(),
        .level = .both,
        .timeout = test_timeout,
    }, &output));
}

test "MSE socket: truncated public key and truncated padding are explicit stream errors" {
    const io = testing_io;
    var lookup: TestHashes = .{ .hashes = &.{@splat(1)} };
    for ([_]usize{ 0, 50, 96, 200 }) |length| {
        var pair: TestPair = undefined;
        try pair.init(io);
        defer pair.deinit(io);
        var exchange = try @import("key_exchange.zig").KeyExchange.init(@splat(7));
        defer exchange.clear();
        var hostile: [200]u8 = @splat(0x5a);
        @memcpy(hostile[0..96], &exchange.public);
        try write_raw(io, pair.client, hostile[0..length]);
        try pair.client.shutdown(io, .send);
        var output: duplex_module.Duplex = undefined;
        try std.testing.expectError(error.EndOfStream, respond(io, pair.accepted, .{
            .resolver = lookup.resolver(),
            .level = .both,
            .timeout = test_timeout,
        }, &output));
    }
}

test "MSE socket: initiator rejects a responder whose VC is absent within 520 bytes" {
    const io = testing_io;
    var pair: TestPair = undefined;
    try pair.init(io);
    defer pair.deinit(io);
    var exchange = try @import("key_exchange.zig").KeyExchange.init(@splat(8));
    defer exchange.clear();
    var hostile: [96 + handshake.padding_bytes_max + 8 + 1]u8 = @splat(0x33);
    @memcpy(hostile[0..96], &exchange.public);
    try write_raw(io, pair.accepted, &hostile);
    var output: duplex_module.Duplex = undefined;
    try std.testing.expectError(error.SynchronizationFailed, initiate(io, pair.client, .{
        .info_hash = @splat(1),
        .level = .rc4,
        .timeout = test_timeout,
    }, &output));
}

test "MSE socket: handshake deadline bounds a silent peer" {
    const io = testing_io;
    var pair: TestPair = undefined;
    try pair.init(io);
    defer pair.deinit(io);
    var output: duplex_module.Duplex = undefined;
    try std.testing.expectError(error.Timeout, initiate(io, pair.client, .{
        .info_hash = @splat(1),
        .level = .rc4,
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(50) } },
    }, &output));
}

test "MSE socket: plaintext header classification is exact" {
    try std.testing.expectEqual(policy.Attempt.plaintext_handshake, classify(plaintext_header));
    var other = plaintext_header.*;
    other[19] ^= 1;
    try std.testing.expectEqual(policy.Attempt.encrypted_handshake, classify(&other));
}
