const std = @import("std");

pub const extension_bytes_max: u32 = 32768;

pub const Extended = struct { id: u8, payload: []const u8 };

pub const block_bytes_max: u32 = 16 * 1024;

pub const Layout = struct {
    piece_count: u32,
    piece_length_bytes: u32,
    last_piece_length_bytes: u32,

    pub fn validate(self: Layout) Error!void {
        if (self.piece_length_bytes == 0) return error.InvalidLayout;
        if (self.piece_count == 0) {
            if (self.last_piece_length_bytes != 0) return error.InvalidLayout;
        } else if (self.last_piece_length_bytes == 0 or
            self.last_piece_length_bytes > self.piece_length_bytes)
        {
            return error.InvalidLayout;
        }
    }

    pub fn bitfield_bytes_len(self: Layout) u32 {
        return self.piece_count / 8 + @intFromBool(self.piece_count % 8 != 0);
    }
};

pub const Request = struct {
    piece_index: u32,
    begin_bytes: u32,
    length_bytes: u32,
};

pub const Piece = struct {
    piece_index: u32,
    begin_bytes: u32,
    block: []const u8,
};

pub const Message = union(enum) {
    keepalive,
    choke,
    unchoke,
    interested,
    not_interested,
    have: u32,
    bitfield: []const u8,
    request: Request,
    piece: Piece,
    cancel: Request,
    suggest_piece: u32,
    have_all,
    have_none,
    reject_request: Request,
    allowed_fast: u32,
    extended: Extended,
};

pub const Error = error{
    InvalidLayout,
    UnexpectedEof,
    MessageTooLarge,
    InvalidMessageLength,
    UnsupportedMessage,
    InvalidPieceIndex,
    InvalidBlockRange,
    InvalidBitfield,
    BufferTooSmall,
    UnexpectedFastExtension,
};

pub const Decoded = struct {
    message: Message,
    consumed_bytes: usize,
};

pub const DecodeOptions = struct { fast_enabled: bool = false };

pub fn decode(source: []const u8, layout: Layout) Error!Decoded {
    return decode_with_options(source, layout, .{});
}

pub fn decode_with_options(
    source: []const u8,
    layout: Layout,
    options: DecodeOptions,
) Error!Decoded {
    try layout.validate();
    if (source.len < 4) return error.UnexpectedEof;
    const length = read_u32(source[0..4]);
    if (length > @max(2 + extension_bytes_max, 1 + layout.bitfield_bytes_len())) {
        return error.MessageTooLarge;
    }
    if (length == 0) return .{ .message = .keepalive, .consumed_bytes = 4 };
    if (source.len < 5) return error.UnexpectedEof;
    try validate_negotiation(source[4], options);
    try validate_length(source[4], length, layout);
    if (source.len - 4 < length) return error.UnexpectedEof;
    const payload = source[5..][0 .. length - 1];
    const message: Message = switch (source[4]) {
        0 => .choke,
        1 => .unchoke,
        2 => .interested,
        3 => .not_interested,
        4 => .{ .have = read_u32(payload[0..4]) },
        5 => .{ .bitfield = payload },
        6 => .{ .request = read_request(payload) },
        7 => .{ .piece = .{
            .piece_index = read_u32(payload[0..4]),
            .begin_bytes = read_u32(payload[4..8]),
            .block = payload[8..],
        } },
        8 => .{ .cancel = read_request(payload) },
        13 => .{ .suggest_piece = read_u32(payload[0..4]) },
        14 => .have_all,
        15 => .have_none,
        16 => .{ .reject_request = read_request(payload) },
        17 => .{ .allowed_fast = read_u32(payload[0..4]) },
        20 => .{ .extended = .{ .id = payload[0], .payload = payload[1..] } },
        else => return error.UnsupportedMessage,
    };
    _ = try validated_length(message, layout);
    return .{ .message = message, .consumed_bytes = @as(usize, length) + 4 };
}

fn validate_negotiation(id: u8, options: DecodeOptions) Error!void {
    if (id >= 13 and id <= 17 and !options.fast_enabled) return error.UnexpectedFastExtension;
}

fn validate_length(id: u8, length: u32, layout: Layout) Error!void {
    if (id == 20) {
        if (length < 2 or length > 2 + extension_bytes_max) return error.InvalidMessageLength;
        return;
    }
    const expected: u32 = switch (id) {
        0...3, 14, 15 => 1,
        4, 13, 17 => 5,
        5 => 1 + layout.bitfield_bytes_len(),
        6, 8, 16 => 13,
        7 => {
            if (length < 10 or length > 9 + block_bytes_max) {
                return error.InvalidMessageLength;
            }
            return;
        },
        else => return error.UnsupportedMessage,
    };
    if (length != expected) return error.InvalidMessageLength;
}

fn validate_range(request: Request, layout: Layout) Error!void {
    if (request.piece_index >= layout.piece_count) return error.InvalidPieceIndex;
    const piece_length = if (request.piece_index == layout.piece_count - 1)
        layout.last_piece_length_bytes
    else
        layout.piece_length_bytes;
    if (request.length_bytes == 0 or request.length_bytes > block_bytes_max or
        request.begin_bytes >= piece_length or
        request.length_bytes > piece_length - request.begin_bytes)
    {
        return error.InvalidBlockRange;
    }
}

pub fn validated_length(message: Message, layout: Layout) Error!u32 {
    try layout.validate();
    return switch (message) {
        .keepalive => 0,
        .choke, .unchoke, .interested, .not_interested, .have_all, .have_none => 1,
        .have, .suggest_piece, .allowed_fast => |index| blk: {
            if (index >= layout.piece_count) return error.InvalidPieceIndex;
            break :blk 5;
        },
        .bitfield => |bits| blk: {
            if (bits.len != layout.bitfield_bytes_len()) return error.InvalidBitfield;
            const remainder: u3 = @intCast(layout.piece_count % 8);
            if (remainder != 0) {
                const unused_mask: u8 = @as(u8, 0xff) >> remainder;
                if (bits[bits.len - 1] & unused_mask != 0) return error.InvalidBitfield;
            }
            break :blk 1 + layout.bitfield_bytes_len();
        },
        .extended => |extended| blk: {
            if (extended.payload.len > extension_bytes_max) return error.MessageTooLarge;
            break :blk 2 + @as(u32, @intCast(extended.payload.len));
        },
        .request, .cancel, .reject_request => |request| blk: {
            try validate_range(request, layout);
            break :blk 13;
        },
        .piece => |piece| blk: {
            if (piece.block.len > block_bytes_max) return error.InvalidBlockRange;
            try validate_range(.{
                .piece_index = piece.piece_index,
                .begin_bytes = piece.begin_bytes,
                .length_bytes = @intCast(piece.block.len),
            }, layout);
            break :blk 9 + @as(u32, @intCast(piece.block.len));
        },
    };
}

pub fn encode(message: Message, layout: Layout, output: []u8) Error![]const u8 {
    const length = try validated_length(message, layout);
    if (output.len < 4 or output.len - 4 < length) return error.BufferTooSmall;
    write_u32(output[0..4], length);
    if (length == 0) return output[0..4];
    output[4] = switch (message) {
        .choke => 0,
        .unchoke => 1,
        .interested => 2,
        .not_interested => 3,
        .have => 4,
        .bitfield => 5,
        .request => 6,
        .piece => 7,
        .cancel => 8,
        .suggest_piece => 13,
        .have_all => 14,
        .have_none => 15,
        .reject_request => 16,
        .allowed_fast => 17,
        .extended => 20,
        .keepalive => return output[0..4],
    };
    switch (message) {
        .extended => |extended| {
            output[5] = extended.id;
            @memcpy(output[6..][0..extended.payload.len], extended.payload);
        },
        .have, .suggest_piece, .allowed_fast => |index| write_u32(output[5..9], index),
        .bitfield => |bits| @memcpy(output[5..][0..bits.len], bits),
        .request, .cancel, .reject_request => |request| {
            write_u32(output[5..9], request.piece_index);
            write_u32(output[9..13], request.begin_bytes);
            write_u32(output[13..17], request.length_bytes);
        },
        .piece => |piece| {
            write_u32(output[5..9], piece.piece_index);
            write_u32(output[9..13], piece.begin_bytes);
            @memcpy(output[13..][0..piece.block.len], piece.block);
        },
        else => {},
    }
    return output[0 .. @as(usize, length) + 4];
}

fn read_request(bytes: []const u8) Request {
    return .{
        .piece_index = read_u32(bytes[0..4]),
        .begin_bytes = read_u32(bytes[4..8]),
        .length_bytes = read_u32(bytes[8..12]),
    };
}

fn read_u32(bytes: []const u8) u32 {
    return std.mem.readInt(u32, bytes[0..4], .big);
}

fn write_u32(bytes: []u8, value: u32) void {
    std.mem.writeInt(u32, bytes[0..4], value, .big);
}

pub const Receiver = struct {
    buffer: []u8,
    layout: Layout,
    buffered_bytes: usize = 0,
    ready: bool = false,
    failed: bool = false,
    fast_enabled: bool = false,

    pub const Feed = struct {
        consumed_bytes: usize,
        message: ?Message,
    };

    pub fn init(buffer: []u8, layout: Layout) Error!Receiver {
        try layout.validate();
        if (buffer.len < 4) return error.BufferTooSmall;
        return .{ .buffer = buffer, .layout = layout };
    }

    pub fn feed(self: *Receiver, source: []const u8) (Error || error{
        MessagePending,
        ReceiverFailed,
    })!Feed {
        if (self.failed) return error.ReceiverFailed;
        if (self.ready) return error.MessagePending;
        return self.feed_frame(source) catch |err| {
            self.failed = true;
            return err;
        };
    }

    pub fn borrow(self: *Receiver, source: []const u8) (Error || error{
        MessagePending,
        ReceiverFailed,
    })!Feed {
        if (self.failed) return error.ReceiverFailed;
        if (self.ready or self.buffered_bytes != 0) return error.MessagePending;
        return self.borrow_frame(source) catch |err| {
            self.failed = true;
            return err;
        };
    }

    fn borrow_frame(self: *const Receiver, source: []const u8) Error!Feed {
        const partial: Feed = .{ .consumed_bytes = 0, .message = null };
        const frame_bytes = try self.frame_length(source) orelse return partial;
        if (source.len < frame_bytes) return partial;
        const decoded = try decode_with_options(source[0..frame_bytes], self.layout, .{
            .fast_enabled = self.fast_enabled,
        });
        return .{ .consumed_bytes = frame_bytes, .message = decoded.message };
    }

    fn frame_length(self: *const Receiver, header: []const u8) Error!?usize {
        if (header.len < 4) return null;
        const length = read_u32(header[0..4]);
        const length_max = @max(2 + extension_bytes_max, 1 + self.layout.bitfield_bytes_len());
        if (length > length_max) return error.MessageTooLarge;
        const frame_bytes: usize = @as(usize, length) + 4;
        if (frame_bytes > self.buffer.len) return error.BufferTooSmall;
        if (length == 0) return frame_bytes;
        if (header.len < 5) return null;
        try validate_negotiation(header[4], .{ .fast_enabled = self.fast_enabled });
        try validate_length(header[4], length, self.layout);
        return frame_bytes;
    }

    fn feed_frame(self: *Receiver, source: []const u8) Error!Feed {
        var consumed: usize = 0;
        self.copy_until(source, &consumed, 4);
        if (self.buffered_bytes >= 4 and read_u32(self.buffer[0..4]) != 0) {
            _ = try self.frame_length(self.buffer[0..4]);
            self.copy_until(source, &consumed, 5);
        }
        const frame_bytes = try self.frame_length(self.buffer[0..self.buffered_bytes]) orelse
            return .{ .consumed_bytes = consumed, .message = null };
        self.copy_until(source, &consumed, frame_bytes);
        if (self.buffered_bytes != frame_bytes) {
            return .{ .consumed_bytes = consumed, .message = null };
        }
        const decoded = try decode_with_options(self.buffer[0..frame_bytes], self.layout, .{
            .fast_enabled = self.fast_enabled,
        });
        self.ready = true;
        return .{ .consumed_bytes = consumed, .message = decoded.message };
    }

    fn copy_until(self: *Receiver, source: []const u8, consumed: *usize, target: usize) void {
        if (self.buffered_bytes >= target) return;
        const count = @min(target - self.buffered_bytes, source.len - consumed.*);
        @memcpy(self.buffer[self.buffered_bytes..][0..count], source[consumed.*..][0..count]);
        self.buffered_bytes += count;
        consumed.* += count;
    }

    pub fn release(self: *Receiver) void {
        self.ready = false;
        self.buffered_bytes = 0;
    }
};

const test_layout = Layout{
    .piece_count = 10,
    .piece_length_bytes = 32768,
    .last_piece_length_bytes = 7,
};
const test_request = Request{ .piece_index = 9, .begin_bytes = 3, .length_bytes = 4 };
const test_messages = [_]Message{
    .keepalive,
    .choke,
    .unchoke,
    .interested,
    .not_interested,
    .{ .have = 9 },
    .{ .bitfield = "\xff\xc0" },
    .{ .request = test_request },
    .{ .piece = .{ .piece_index = 9, .begin_bytes = 3, .block = "data" } },
    .{ .cancel = test_request },
    .{ .suggest_piece = 9 },
    .have_all,
    .have_none,
    .{ .reject_request = test_request },
    .{ .allowed_fast = 9 },
    .{ .extended = .{ .id = 0, .payload = "de" } },
};

test "peer messages: every message, truncation, capacity and zero copy" {
    var output: [64]u8 = undefined;
    for (test_messages) |message| {
        const encoded = try encode(message, test_layout, &output);
        const decoded = try decode_test(encoded, test_layout);
        try std.testing.expectEqualDeep(message, decoded.message);
        try std.testing.expectEqual(encoded.len, decoded.consumed_bytes);
        for (0..encoded.len) |length| {
            try std.testing.expectError(
                error.UnexpectedEof,
                decode_test(encoded[0..length], test_layout),
            );
            var short: [64]u8 = @splat(0xa5);
            try std.testing.expectError(
                error.BufferTooSmall,
                encode(message, test_layout, short[0..length]),
            );
            try std.testing.expectEqual(@as(u8, 0xa5), short[0]);
        }
        if (decoded.message == .piece) {
            try std.testing.expectEqual(
                @intFromPtr(&output[13]),
                @intFromPtr(decoded.message.piece.block.ptr),
            );
        }
    }
}

test "peer messages: independent request vector and concatenated frames" {
    const bytes = "\x00\x00\x00\x0d\x06\x00\x00\x00\x09" ++
        "\x00\x00\x00\x03\x00\x00\x00\x04\x00\x00\x00\x00";
    const request = try decode_test(bytes, test_layout);
    try std.testing.expectEqualDeep(test_request, request.message.request);
    try std.testing.expectEqual(@as(usize, 17), request.consumed_bytes);
    const keepalive = try decode_test(bytes[request.consumed_bytes..], test_layout);
    try std.testing.expect(keepalive.message == .keepalive);
    var output: [17]u8 = undefined;
    try std.testing.expectEqualSlices(
        u8,
        bytes[0..17],
        try encode(request.message, test_layout, &output),
    );
}

test "fast extension: wire opcodes and hostile lengths are exact" {
    const messages = [_]Message{
        .{ .suggest_piece = 9 },             .have_all,              .have_none,
        .{ .reject_request = test_request }, .{ .allowed_fast = 9 },
    };
    const opcodes = [_]u8{ 13, 14, 15, 16, 17 };
    const lengths = [_]u32{ 5, 1, 1, 13, 5 };
    var output: [32]u8 = undefined;
    for (messages, opcodes, lengths) |message, opcode, length| {
        const encoded = try encode(message, test_layout, &output);
        try std.testing.expectEqual(opcode, encoded[4]);
        try std.testing.expectEqual(length, read_u32(encoded[0..4]));
        write_u32(output[0..4], length + 1);
        try std.testing.expectError(
            error.InvalidMessageLength,
            decode_test(output[0..5], test_layout),
        );
    }
    for ([_]Message{ .{ .suggest_piece = 10 }, .{ .allowed_fast = 10 } }) |message| {
        try std.testing.expectError(
            error.InvalidPieceIndex,
            encode(message, test_layout, &output),
        );
    }
    try std.testing.expectError(error.InvalidBlockRange, encode(.{ .reject_request = .{
        .piece_index = 9,
        .begin_bytes = 0,
        .length_bytes = 8,
    } }, test_layout, &output));
}

test "peer messages: hostile lengths and unsupported message ids fail early" {
    try std.testing.expectError(
        error.MessageTooLarge,
        decode_test("\xff\xff\xff\xff", test_layout),
    );
    try std.testing.expectError(
        error.InvalidMessageLength,
        decode_test("\x00\x00\x00\x02\x00", test_layout),
    );
    try std.testing.expectError(
        error.UnsupportedMessage,
        decode_test("\x00\x00\x00\x01\x15", test_layout),
    );
    try std.testing.expectError(
        error.InvalidMessageLength,
        decode_test("\x00\x00\x00\x09\x07", test_layout),
    );
}

test "peer messages: piece boundaries, empty torrents and bitfield padding" {
    var output: [64]u8 = undefined;
    const invalid = [_]Message{
        .{ .have = 10 },
        .{ .bitfield = "\xff\xc1" },
        .{ .bitfield = "\xff" },
        .{ .request = .{ .piece_index = 9, .begin_bytes = 4, .length_bytes = 4 } },
        .{ .cancel = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 16385 } },
        .{ .request = .{ .piece_index = 0, .begin_bytes = 0xffffffff, .length_bytes = 1 } },
        .{ .request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 0 } },
    };
    const errors = [_]Error{
        error.InvalidPieceIndex,
        error.InvalidBitfield,
        error.InvalidBitfield,
        error.InvalidBlockRange,
        error.InvalidBlockRange,
        error.InvalidBlockRange,
        error.InvalidBlockRange,
    };
    for (invalid, errors) |message, expected| {
        try std.testing.expectError(expected, encode(message, test_layout, &output));
    }
    const empty = Layout{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 };
    _ = try decode_test(try encode(.{ .bitfield = "" }, empty, &output), empty);
    try std.testing.expectError(error.InvalidPieceIndex, encode(.{ .have = 0 }, empty, &output));
}

test "peer messages: fuzz bounded frames" {
    try std.testing.fuzz({}, fuzz_messages, .{});
}

fn fuzz_messages(_: void, smith: *std.testing.Smith) !void {
    var input: [128]u8 = undefined;
    const source = input[0..smith.index(input.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const message = test_messages[smith.index(test_messages.len)];
        _ = try encode(message, test_layout, &input);
        if (source.len > 0 and smith.value(bool)) {
            source[smith.index(source.len)] = smith.value(u8);
        }
    }
    const decoded = decode_test(source, test_layout) catch return;
    try std.testing.expect(decoded.consumed_bytes <= source.len);
    var output: [128]u8 = undefined;
    const encoded = try encode(decoded.message, test_layout, &output);
    try std.testing.expectEqualSlices(u8, source[0..decoded.consumed_bytes], encoded);
    var receive_buffer: [128]u8 = undefined;
    var receiver = try Receiver.init(&receive_buffer, test_layout);
    receiver.fast_enabled = true;
    var offset: usize = 0;
    while (offset < decoded.consumed_bytes) {
        const chunk_len = 1 + smith.index(source.len - offset);
        const result = try receiver.feed(source[offset..][0..chunk_len]);
        try std.testing.expect(result.consumed_bytes != 0);
        offset += result.consumed_bytes;
        if (result.message) |message| {
            try std.testing.expectEqualDeep(decoded.message, message);
            try std.testing.expectEqual(decoded.consumed_bytes, offset);
            break;
        }
    }
}

test "peer messages: receiver handles every fragmentation and coalesced next frame" {
    var encoded_buffer: [64]u8 = undefined;
    for (test_messages) |message| {
        const encoded = try encode(message, test_layout, &encoded_buffer);
        for (0..encoded.len + 1) |split| {
            var buffer: [64]u8 = undefined;
            var receiver = try Receiver.init(&buffer, test_layout);
            receiver.fast_enabled = true;
            const first = try receiver.feed(encoded[0..split]);
            try std.testing.expectEqual(split, first.consumed_bytes);
            const result = if (split == encoded.len) first else try receiver.feed(encoded[split..]);
            try std.testing.expectEqualDeep(message, result.message.?);
            try std.testing.expectError(error.MessagePending, receiver.feed(""));
            receiver.release();
            const next = try receiver.feed("\x00\x00\x00\x00extra");
            try std.testing.expectEqual(@as(usize, 4), next.consumed_bytes);
            try std.testing.expect(next.message.? == .keepalive);
        }
    }
}

test "peer messages: receiver fails closed on capacity and malicious prefix" {
    var buffer: [4]u8 = undefined;
    var receiver = try Receiver.init(&buffer, test_layout);
    try std.testing.expectError(error.BufferTooSmall, receiver.feed("\x00\x00\x00\x01"));
    var joined = try Receiver.init(&buffer, test_layout);
    try std.testing.expectError(error.BufferTooSmall, joined.feed("\x00\x00\x00\x01\x00"));
    receiver.release();
    try std.testing.expectError(error.ReceiverFailed, receiver.feed("\x00\x00\x00\x00"));
    receiver = try Receiver.init(&buffer, test_layout);
    try std.testing.expectError(error.MessageTooLarge, receiver.feed("\xff\xff\xff\xff"));
    try std.testing.expectEqual(@as(usize, 4), receiver.buffered_bytes);
}

test "peer messages: malformed incoming ranges and padding are rejected" {
    var output: [64]u8 = undefined;
    _ = try encode(.{ .request = test_request }, test_layout, &output);
    write_u32(output[9..13], 0xffffffff);
    try std.testing.expectError(error.InvalidBlockRange, decode_test(output[0..17], test_layout));
    write_u32(output[5..9], 0xffffffff);
    try std.testing.expectError(error.InvalidPieceIndex, decode_test(output[0..17], test_layout));
    _ = try encode(.{ .bitfield = "\xff\xc0" }, test_layout, &output);
    output[6] |= 1;
    try std.testing.expectError(error.InvalidBitfield, decode_test(output[0..7], test_layout));
}

test "peer messages: maximum block and u32 layouts stay bounded" {
    var block: [block_bytes_max]u8 = @splat(0x42);
    var output: [block_bytes_max + 13]u8 = undefined;
    const message = Message{ .piece = .{
        .piece_index = 0,
        .begin_bytes = block_bytes_max,
        .block = &block,
    } };
    const encoded = try encode(message, test_layout, &output);
    try std.testing.expectEqualDeep(message, (try decode_test(encoded, test_layout)).message);
    var buffer: [block_bytes_max + 13]u8 = undefined;
    var receiver = try Receiver.init(&buffer, test_layout);
    for (encoded, 0..) |byte, index| {
        const result = try receiver.feed(&.{byte});
        try std.testing.expectEqual(@as(usize, 1), result.consumed_bytes);
        try std.testing.expectEqual(index == encoded.len - 1, result.message != null);
    }
    const largest = Layout{
        .piece_count = 0xffffffff,
        .piece_length_bytes = 0xffffffff,
        .last_piece_length_bytes = 0xffffffff,
    };
    try largest.validate();
    try std.testing.expectEqual(@as(u32, 536870912), largest.bitfield_bytes_len());
    receiver = try Receiver.init(&buffer, largest);
    try std.testing.expectError(error.BufferTooSmall, receiver.feed("\x20\x00\x00\x01"));
}

test "peer messages: invalid layouts return errors" {
    const invalid = [_]Layout{
        .{ .piece_count = 1, .piece_length_bytes = 0, .last_piece_length_bytes = 0 },
        .{ .piece_count = 1, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        .{ .piece_count = 1, .piece_length_bytes = 1, .last_piece_length_bytes = 2 },
        .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 1 },
    };
    for (invalid) |layout| {
        try std.testing.expectError(error.InvalidLayout, decode_test("", layout));
    }
}

test "peer messages: bounded extension payload is borrowed and roundtrips" {
    var payload: [extension_bytes_max + 1]u8 = @splat(0x42);
    var output: [extension_bytes_max + 6]u8 = undefined;
    const message = Message{ .extended = .{ .id = 9, .payload = payload[0..extension_bytes_max] } };
    const encoded = try encode(message, test_layout, &output);
    try std.testing.expectEqual(@as(usize, extension_bytes_max + 6), encoded.len);
    const decoded = try decode_test(encoded, test_layout);
    try std.testing.expectEqualDeep(message, decoded.message);
    try std.testing.expectEqual(
        @intFromPtr(&output[6]),
        @intFromPtr(decoded.message.extended.payload.ptr),
    );
    try std.testing.expectError(error.MessageTooLarge, encode(.{
        .extended = .{ .id = 9, .payload = &payload },
    }, test_layout, &output));
    try std.testing.expectError(
        error.InvalidMessageLength,
        decode_test("\x00\x00\x00\x01\x14", test_layout),
    );
}

fn decode_test(source: []const u8, layout: Layout) Error!Decoded {
    return decode_with_options(source, layout, .{ .fast_enabled = true });
}

test "fast extension: raw and fragmented decoders reject absent negotiation" {
    var encoded: [32]u8 = undefined;
    const messages = [_]Message{
        .have_all,              .have_none,                          .{ .suggest_piece = 1 },
        .{ .allowed_fast = 1 }, .{ .reject_request = test_request },
    };
    for (messages) |message| {
        const frame = try encode(message, test_layout, &encoded);
        try std.testing.expectError(error.UnexpectedFastExtension, decode(frame, test_layout));
        var buffer: [32]u8 = undefined;
        var receiver = try Receiver.init(&buffer, test_layout);
        _ = try receiver.feed(frame[0..4]);
        try std.testing.expectError(error.UnexpectedFastExtension, receiver.feed(frame[4..]));
        try std.testing.expectError(error.ReceiverFailed, receiver.feed(frame));
        receiver = try Receiver.init(&buffer, test_layout);
        receiver.fast_enabled = true;
        const result = try receiver.feed(frame);
        try std.testing.expectEqualDeep(message, result.message.?);
    }
}
