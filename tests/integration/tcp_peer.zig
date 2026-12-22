const std = @import("std");
const Io = std.Io;
const network = @import("network.zig");
const fixture = @import("fixture.zig");

pub const Mode = enum { valid, corrupt, wrong_hash, truncate, stall, unnegotiated, partial, crash };

const dont_have_handshake = "\x00\x00\x00\x1a\x14\x00d1:md11:lt_donthavei3eee";

pub const Observations = struct {
    pieces: u8 = 0,
    count: usize = 0,
    identity: ?[20]u8 = null,
    require_identity: bool = false,
    withdraw_verified: bool = false,
    ready: Io.Event = .unset,
    release: Io.Event = .unset,
    finished: Io.Event = .unset,
};

pub fn serve(io: Io, server: *Io.net.Server, mode: Mode, data: *const fixture.Fixture) !void {
    try serve_observed(io, server, mode, data, null);
}

pub fn serve_observed(
    io: Io,
    server: *Io.net.Server,
    mode: Mode,
    data: *const fixture.Fixture,
    observed: ?*Observations,
) !void {
    try network.bounded(io, exchange, .{ io, server, mode, data, observed }, 5000);
}

fn exchange(
    io: Io,
    server: *Io.net.Server,
    mode: Mode,
    data: *const fixture.Fixture,
    observed: ?*Observations,
) !void {
    const stream = try server.accept(io);
    defer stream.close(io);
    const connection = network.Connection{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 5000),
    };
    var hello: [68]u8 = undefined;
    try connection.read_exact(&hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expectEqualSlices(u8, &data.info_hash, hello[28..48]);
    if (observed) |record| {
        if (record.require_identity) try record.ready.waitTimeout(io, connection.timeout);
        if (record.identity) |identity| {
            try std.testing.expectEqualSlices(u8, &identity, hello[48..68]);
        }
    }
    if (mode == .stall) {
        try io.sleep(.fromMilliseconds(1000), .awake);
        return;
    }
    @memset(hello[20..28], 0);
    const withdraw = mode == .crash and if (observed) |record| record.withdraw_verified else false;
    if (withdraw) hello[25] = 16;
    if (mode == .wrong_hash) @memset(hello[28..48], 0);
    @memcpy(hello[48..68], "-ZGTEST-123456789012");
    try connection.write_all(hello[0..7]);
    try connection.write_all(hello[7..]);
    if (mode == .wrong_hash) return;
    if (mode == .unnegotiated) {
        try connection.write_all("\x00\x00\x00\x04\x14\x00de");
        return;
    }
    if (withdraw) try connection.write_all(dont_have_handshake);
    try connection.write_all("\x00\x00\x00\x02\x05\xc0\x00\x00\x00\x01\x01");
    try serve_requests(connection, mode, data, observed, withdraw);
}

fn serve_requests(
    connection: network.Connection,
    mode: Mode,
    data: *const fixture.Fixture,
    observed: ?*Observations,
    withdraw: bool,
) !void {
    var buffer: [16397]u8 = undefined;
    var sent_blocks: u8 = 0;
    var withdrawn = false;
    for (0..4096) |_| {
        const payload = connection.read_frame(&buffer) catch |err| switch (err) {
            error.EndOfStream => return,
            error.ConnectionResetByPeer => {
                if (mode == .valid and sent_blocks != 7) return err;
                return;
            },
            else => return err,
        };
        if (payload.len != 0 and payload[0] == 4 and mode == .crash) {
            const record = observed orelse return error.MissingObservation;
            record.ready.set(connection.io);
            try record.release.waitTimeout(connection.io, connection.timeout);
            return;
        }
        if (payload.len == 0 or payload[0] != 6) continue;
        if (payload.len != 13) return error.InvalidRequest;
        const index = std.mem.readInt(u32, payload[1..5], .big);
        if (observed) |record| {
            if (index > 1) return error.InvalidPiece;
            if (!withdrawn) {
                record.pieces |= @as(u8, 1) << @intCast(index);
                record.count += 1;
            }
        }
        const begin = std.mem.readInt(u32, payload[5..9], .big);
        const length = std.mem.readInt(u32, payload[9..13], .big);
        const offset = @as(u64, index) * fixture.piece_len + begin;
        const end_max = @min((@as(u64, index) + 1) * fixture.piece_len, data.data.len);
        if (length == 0 or length > 16384 or offset + length > end_max) {
            return error.InvalidRequest;
        }
        if (mode == .crash and index != 0) continue;
        var response: [16397]u8 = undefined;
        std.mem.writeInt(u32, response[0..4], length + 9, .big);
        response[4] = 7;
        @memcpy(response[5..13], payload[1..9]);
        @memcpy(response[13..][0..length], data.data[@intCast(offset)..][0..length]);
        if (mode == .corrupt) response[13] ^= 1;
        if (mode == .truncate or (mode == .partial and index == 1)) {
            try connection.write_all(response[0..12]);
            try connection.stream.shutdown(connection.io, .send);
            while (true) _ = connection.read_frame(&buffer) catch return;
        }
        write_fragmented(connection, response[0 .. 13 + length]) catch |err| {
            if (mode != .corrupt) return err;
            switch (err) {
                error.ConnectionResetByPeer, error.SocketUnconnected => return,
                else => return err,
            }
        };
        if (offset % 16384 == 0 and length == @min(16384, end_max - offset)) {
            sent_blocks |= @as(u8, 1) << @as(u3, @intCast(offset / 16384));
        }
        if (withdraw and index == 0 and sent_blocks & 3 == 3 and !withdrawn) {
            withdrawn = true;
            try connection.write_all("\x00\x00\x00\x06\x14\x03\x00\x00\x00\x00");
        }
    }
    return error.FrameBudgetExhausted;
}

fn write_fragmented(connection: network.Connection, response: []const u8) !void {
    try connection.write_all(response[0..1]);
    try connection.write_all(response[1..8]);
    try connection.write_all(response[8..]);
}
