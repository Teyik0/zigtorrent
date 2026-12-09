const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const network = @import("network.zig");

pub const Mode = enum {
    valid,
    updated_id,
    request_before_verified,
    reject,
    disabled,
    stall,
    flood,
    oversized_frame,
    truncated,
    oversized_metadata,
    unsolicited,
    size_mismatch,
    corrupt,
    wrong_hash,
    unsupported,
};

pub const Identity = struct {
    bytes: [20]u8 = undefined,
    set: bool = false,
    mutex: Io.Mutex = .init,
    ready: Io.Event = .unset,

    pub fn observe(self: *Identity, bytes: []const u8) !void {
        try self.mutex.lock(testing_io);
        defer self.mutex.unlock(testing_io);
        if (self.set) {
            try std.testing.expectEqualSlices(u8, &self.bytes, bytes);
        } else {
            @memcpy(&self.bytes, bytes);
            self.set = true;
            self.ready.set(testing_io);
        }
    }
};

pub fn large_info(buffer: []u8) []const u8 {
    const prefix = "d6:lengthi3e4:name4:data12:piece lengthi1e6:pieces60:";
    @memcpy(buffer[0..prefix.len], prefix);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("a", &hash, .{});
    for (0..3) |index| @memcpy(buffer[prefix.len + index * 20 ..][0..20], &hash);
    const extra = "1:x20000:";
    const start = prefix.len + 60;
    @memcpy(buffer[start..][0..extra.len], extra);
    @memset(buffer[start + extra.len ..][0..20000], 0);
    buffer[start + extra.len + 20000] = 'e';
    return buffer[0 .. start + extra.len + 20001];
}

pub fn send(connection: network.Connection, payload: []const u8) !void {
    var bytes: [32774]u8 = undefined;
    try connection.write_all(try network.frame(payload, &bytes));
}

pub fn serve(
    io: Io,
    listener: *Io.net.Server,
    mode: Mode,
    info: []const u8,
    identity: ?*Identity,
) !void {
    try network.bounded(io, exchange, .{ io, listener, mode, info, identity }, 5000);
}

fn exchange(
    io: Io,
    listener: *Io.net.Server,
    mode: Mode,
    info: []const u8,
    identity: ?*Identity,
) !void {
    const stream = try listener.accept(io);
    defer stream.close(io);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 3000),
    };
    var hello: [68]u8 = undefined;
    try connection.read_exact(&hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expect(hello[25] & 16 != 0);
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &digest, .{});
    try std.testing.expectEqualSlices(u8, &digest, hello[28..48]);
    if (identity) |record| try record.observe(hello[48..68]);
    @memset(hello[20..28], 0);
    if (mode != .unsupported) hello[25] = 16;
    if (mode == .wrong_hash) @memset(hello[28..48], 0);
    @memcpy(hello[48..68], "-ZGTEST-123456789012");
    try connection.write_all(hello[0..11]);
    try connection.write_all(hello[11..]);
    if (mode == .unsupported or mode == .wrong_hash) return;
    var buffer: [512]u8 = undefined;
    try std.testing.expectEqualStrings(
        "\x14\x00d1:md11:ut_metadatai1eee",
        try connection.read_frame(&buffer),
    );
    if (try early_response(connection, mode)) return;
    const size = if (mode == .oversized_metadata) 1048577 else info.len;
    const handshake = try std.fmt.bufPrint(
        &buffer,
        "\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei{d}ee",
        .{size},
    );
    try send(connection, "");
    try send(connection, "\x05\xff");
    try send(connection, "\x04\xff\xff\xff\xff");
    try send(connection, handshake);
    if (mode != .oversized_metadata) try blocks(connection, mode, info);
}

fn early_response(connection: network.Connection, mode: Mode) !bool {
    switch (mode) {
        .stall => try connection.io.sleep(.fromMilliseconds(500), .awake),
        .flood => {
            const zeros: [4096 * 4]u8 = @splat(0);
            try connection.write_all(&zeros);
        },
        .oversized_frame => try connection.write_all("\x00\x00\x80\x03"),
        .truncated => try connection.write_all("\x00\x00\x00\x19\x14\x00d"),
        else => return false,
    }
    return true;
}

fn blocks(connection: network.Connection, mode: Mode, info: []const u8) !void {
    var remote_id: u8 = 7;
    for (0..(info.len + 16383) / 16384) |piece| {
        var buffer: [512]u8 = undefined;
        const expected = try std.fmt.bufPrint(
            &buffer,
            "\x14{c}d8:msg_typei0e5:piecei{d}ee",
            .{ remote_id, piece },
        );
        var received: [512]u8 = undefined;
        try std.testing.expectEqualStrings(expected, try connection.read_frame(&received));
        if (mode == .reject) return send(connection, "\x14\x01d8:msg_typei2e5:piecei0ee");
        if (mode == .disabled) return send(connection, "\x14\x00d1:md11:ut_metadatai0eee");
        if (mode == .updated_id and piece == 0) {
            remote_id = 9;
            try send(connection, "\x14\x00d1:md11:ut_metadatai9eee");
        }
        if (mode == .request_before_verified and piece == 0) {
            try send(connection, "\x14\x01d8:msg_typei0e5:piecei0ee");
            try std.testing.expectEqualStrings(
                "\x14\x07d8:msg_typei2e5:piecei0ee",
                try connection.read_frame(&received),
            );
        }
        try block(connection, mode, info, piece);
        if (mode == .unsolicited or mode == .size_mismatch) return;
    }
}

fn block(connection: network.Connection, mode: Mode, info: []const u8, piece: usize) !void {
    const start = piece * 16384;
    const end = @min(start + 16384, info.len);
    const bytes = if (mode == .unsolicited) info[16384..] else info[start..end];
    var payload: [32770]u8 = undefined;
    const header = try std.fmt.bufPrint(
        &payload,
        "\x14\x01d8:msg_typei1e5:piecei{d}e10:total_sizei{d}ee",
        .{
            if (mode == .unsolicited) 1 else piece,
            info.len + @as(usize, if (mode == .size_mismatch) 1 else 0),
        },
    );
    @memcpy(payload[header.len..][0..bytes.len], bytes);
    const length = header.len + bytes.len;
    if (mode == .corrupt and start + bytes.len == info.len) payload[length - 1] ^= 1;
    var packet: [32774]u8 = undefined;
    const framed = try network.frame(payload[0..length], &packet);
    try connection.write_all(framed[0..13]);
    try connection.write_all(framed[13..]);
}
