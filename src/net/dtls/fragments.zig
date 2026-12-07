const std = @import("std");
const keys = @import("keys.zig");

pub const header_bytes = 12;
pub const message_bytes_max = 32768;
pub const slots_max = 4;
const bitmap_bytes = message_bytes_max / 8;

pub const Fragment = struct {
    kind: u8,
    sequence: u16,
    total_bytes: u32,
    offset_bytes: u32,
    body: []const u8,
    consumed: u32,
};

pub fn parse(source: []const u8) !Fragment {
    if (source.len < header_bytes) return error.DtlsTruncatedHandshake;
    if (!valid_kind(source[0])) return error.DtlsUnsupportedHandshake;
    const total: u32 = std.mem.readInt(u24, source[1..4], .big);
    const offset: u32 = std.mem.readInt(u24, source[6..9], .big);
    const length: u32 = std.mem.readInt(u24, source[9..12], .big);
    if (total > message_bytes_max) return error.DtlsHandshakeTooLarge;
    if (offset > total or length > total - offset) return error.DtlsInvalidFragment;
    if (length > source.len - header_bytes) return error.DtlsTruncatedHandshake;
    if (total != 0 and length == 0) return error.DtlsEmptyFragment;
    return .{
        .kind = source[0],
        .sequence = std.mem.readInt(u16, source[4..6], .big),
        .total_bytes = total,
        .offset_bytes = offset,
        .body = source[header_bytes..][0..length],
        .consumed = header_bytes + length,
    };
}

pub const Encoding = struct {
    kind: u8,
    sequence: u16,
    total_bytes: u32,
    offset_bytes: u32,
    body: []const u8,
};

pub fn encode(options: Encoding, output: []u8) ![]const u8 {
    try validate(options);
    const length = header_bytes + options.body.len;
    if (output.len < length) return error.BufferTooSmall;
    if (keys.overlap(output[0..length], options.body)) return error.DtlsAliasedBuffer;
    write_header(options, output[0..header_bytes]);
    @memcpy(output[header_bytes..][0..options.body.len], options.body);
    return output[0..length];
}

pub fn validate(options: Encoding) !void {
    if (!valid_kind(options.kind)) return error.DtlsUnsupportedHandshake;
    if (options.total_bytes > message_bytes_max) return error.DtlsHandshakeTooLarge;
    if (options.offset_bytes > options.total_bytes or
        options.body.len > options.total_bytes - options.offset_bytes)
        return error.DtlsInvalidFragment;
    if (options.total_bytes != 0 and options.body.len == 0) return error.DtlsEmptyFragment;
}

pub const Message = struct { kind: u8, sequence: u16, body: []const u8 };
pub const Disposition = enum { accepted, duplicate, old, outside_window };
pub const Feed = struct { consumed: u32, disposition: Disposition };
pub const Workspace = struct {
    bodies: [slots_max][message_bytes_max]u8,
    seen: [slots_max][bitmap_bytes]u8,
};
const Slot = struct {
    active: bool = false,
    kind: u8 = 0,
    sequence: u16 = 0,
    total_bytes: u32 = 0,
    received_bytes: u32 = 0,
};

pub const Reassembler = struct {
    workspace: *Workspace,
    slots: [slots_max]Slot = @splat(.{}),
    expected: u32,
    borrowed: bool = false,
    closed: bool = false,

    pub fn init(workspace: *Workspace, first_sequence: u16) Reassembler {
        return .{ .workspace = workspace, .expected = first_sequence };
    }

    pub fn feed(self: *Reassembler, source: []const u8) !Feed {
        if (self.closed) return error.DtlsClosed;
        if (self.borrowed) return error.InputBusy;
        if (keys.overlap(source, std.mem.asBytes(self)) or
            keys.overlap(source, std.mem.asBytes(self.workspace))) return error.DtlsAliasedBuffer;
        const fragment = try parse(source);
        if (fragment.sequence < self.expected)
            return .{ .consumed = fragment.consumed, .disposition = .old };
        if (fragment.sequence - self.expected >= slots_max)
            return .{ .consumed = fragment.consumed, .disposition = .outside_window };
        const index = fragment.sequence % slots_max;
        const slot = &self.slots[index];
        if (slot.active) {
            if (slot.kind != fragment.kind or slot.sequence != fragment.sequence or
                slot.total_bytes != fragment.total_bytes) return error.DtlsConflictingFragment;
            try self.check_overlap(index, fragment);
        } else {
            @memset(&self.workspace.seen[index], 0);
            slot.* = .{
                .active = true,
                .kind = fragment.kind,
                .sequence = fragment.sequence,
                .total_bytes = fragment.total_bytes,
            };
        }
        const before = slot.received_bytes;
        for (fragment.body, fragment.offset_bytes..) |byte, offset| {
            if (self.has_byte(index, offset)) continue;
            self.workspace.bodies[index][offset] = byte;
            self.workspace.seen[index][offset / 8] |= @as(u8, 1) << @as(u3, @intCast(offset % 8));
            slot.received_bytes += 1;
        }
        return .{
            .consumed = fragment.consumed,
            .disposition = if (before == slot.received_bytes and fragment.total_bytes != 0)
                .duplicate
            else
                .accepted,
        };
    }

    fn check_overlap(self: *const Reassembler, index: usize, fragment: Fragment) !void {
        for (fragment.body, fragment.offset_bytes..) |byte, offset| {
            if (self.has_byte(index, offset) and self.workspace.bodies[index][offset] != byte)
                return error.DtlsConflictingFragment;
        }
    }

    fn has_byte(self: *const Reassembler, index: usize, offset: usize) bool {
        return self.workspace.seen[index][offset / 8] &
            (@as(u8, 1) << @as(u3, @intCast(offset % 8))) != 0;
    }

    pub fn peek(self: *Reassembler) !?Message {
        if (self.closed) return error.DtlsClosed;
        if (self.borrowed) return error.InputBusy;
        const index = self.expected % slots_max;
        const slot = self.slots[index];
        if (!slot.active or slot.sequence != self.expected or
            slot.received_bytes != slot.total_bytes) return null;
        self.borrowed = true;
        return .{
            .kind = slot.kind,
            .sequence = slot.sequence,
            .body = self.workspace.bodies[index][0..slot.total_bytes],
        };
    }

    pub fn release(self: *Reassembler) !void {
        if (self.closed) return error.DtlsClosed;
        if (!self.borrowed) return error.DtlsNoBorrow;
        self.slots[self.expected % slots_max].active = false;
        self.expected += 1;
        self.borrowed = false;
    }

    pub fn discard(self: *Reassembler) void {
        std.debug.assert(self.borrowed and !self.closed);
        self.slots[self.expected % slots_max] = .{};
        self.borrowed = false;
    }

    pub fn clear(self: *Reassembler) void {
        std.crypto.secureZero(u8, std.mem.asBytes(self.workspace));
        self.slots = @splat(.{});
        self.borrowed = false;
        self.closed = true;
    }
};

pub const Transcript = struct {
    hash: std.crypto.hash.sha2.Sha256 = .init(.{}),
    bytes: u32 = 0,
    messages: u16 = 0,

    pub fn add(self: *Transcript, message: Message) !void {
        if (!valid_kind(message.kind)) return error.DtlsUnsupportedHandshake;
        if (message.body.len > message_bytes_max) return error.DtlsHandshakeTooLarge;
        if (self.messages == 64 or header_bytes + message.body.len > 262144 - self.bytes)
            return error.DtlsTranscriptLimit;
        if (keys.overlap(message.body, std.mem.asBytes(self))) return error.DtlsAliasedBuffer;
        var header: [header_bytes]u8 = undefined;
        write_header(.{
            .kind = message.kind,
            .sequence = message.sequence,
            .total_bytes = @intCast(message.body.len),
            .offset_bytes = 0,
            .body = message.body,
        }, &header);
        self.hash.update(&header);
        self.hash.update(message.body);
        self.bytes += @intCast(header_bytes + message.body.len);
        self.messages += 1;
    }

    pub fn digest(self: *const Transcript) [32]u8 {
        var copy = self.hash;
        return copy.finalResult();
    }
};

fn write_header(options: Encoding, output: *[header_bytes]u8) void {
    output[0] = options.kind;
    std.mem.writeInt(u24, output[1..4], @intCast(options.total_bytes), .big);
    std.mem.writeInt(u16, output[4..6], options.sequence, .big);
    std.mem.writeInt(u24, output[6..9], @intCast(options.offset_bytes), .big);
    std.mem.writeInt(u24, output[9..12], @intCast(options.body.len), .big);
}

fn valid_kind(kind: u8) bool {
    return switch (kind) {
        1, 2, 3, 11, 12, 13, 14, 15, 16, 20 => true,
        else => false,
    };
}

test "DTLS fragments: out of order overlapping and duplicate fragments release in sequence" {
    var workspace: Workspace = undefined;
    var reassembler = Reassembler.init(&workspace, 0);
    var wire: [128]u8 = undefined;
    const future = try encode(.{
        .kind = 14,
        .sequence = 1,
        .total_bytes = 0,
        .offset_bytes = 0,
        .body = "",
    }, &wire);
    _ = try reassembler.feed(future);
    try std.testing.expect((try reassembler.peek()) == null);
    const tail = try encode(.{
        .kind = 11,
        .sequence = 0,
        .total_bytes = 8,
        .offset_bytes = 3,
        .body = "defgh",
    }, &wire);
    _ = try reassembler.feed(tail);
    try std.testing.expectEqual(Disposition.duplicate, (try reassembler.feed(tail)).disposition);
    const head = try encode(.{
        .kind = 11,
        .sequence = 0,
        .total_bytes = 8,
        .offset_bytes = 0,
        .body = "abcde",
    }, &wire);
    _ = try reassembler.feed(head);
    const message = (try reassembler.peek()).?;
    try std.testing.expectEqualStrings("abcdefgh", message.body);
    try std.testing.expectError(error.InputBusy, reassembler.feed(head));
    try std.testing.expectEqualStrings("abcdefgh", message.body);
    try reassembler.release();
    try std.testing.expectEqual(Disposition.old, (try reassembler.feed(head)).disposition);
    const done = (try reassembler.peek()).?;
    try std.testing.expectEqual(@as(u8, 14), done.kind);
    try std.testing.expectEqual(@as(usize, 0), done.body.len);
    try reassembler.release();
    try std.testing.expectError(error.DtlsNoBorrow, reassembler.release());
}

test "DTLS fragments: conflicting overlap and metadata reject atomically" {
    var workspace: Workspace = undefined;
    var reassembler = Reassembler.init(&workspace, 0);
    var wire: [128]u8 = undefined;
    _ = try reassembler.feed(try encode(.{
        .kind = 11,
        .sequence = 0,
        .total_bytes = 6,
        .offset_bytes = 3,
        .body = "def",
    }, &wire));
    const before = reassembler.slots;
    try std.testing.expectError(error.DtlsConflictingFragment, reassembler.feed(try encode(.{
        .kind = 11,
        .sequence = 0,
        .total_bytes = 6,
        .offset_bytes = 0,
        .body = "abcX",
    }, &wire)));
    try std.testing.expectEqualDeep(before, reassembler.slots);
    try std.testing.expect(!reassembler.has_byte(0, 0));
    try std.testing.expectEqualStrings("def", workspace.bodies[0][3..6]);
    try std.testing.expectError(error.DtlsConflictingFragment, reassembler.feed(try encode(.{
        .kind = 12,
        .sequence = 0,
        .total_bytes = 6,
        .offset_bytes = 3,
        .body = "def",
    }, &wire)));
    try std.testing.expectEqualDeep(before, reassembler.slots);
}

test "DTLS fragments: bounded future window maximum message and sequence exhaustion" {
    var workspace: Workspace = undefined;
    var reassembler = Reassembler.init(&workspace, 65532);
    var wire: [message_bytes_max + header_bytes]u8 = undefined;
    const payload: [message_bytes_max]u8 = @splat(0x5a);
    _ = try reassembler.feed(try encode(.{
        .kind = 11,
        .sequence = 65535,
        .total_bytes = payload.len,
        .offset_bytes = 0,
        .body = &payload,
    }, &wire));
    for (65532..65535) |sequence| {
        _ = try reassembler.feed(try encode(.{
            .kind = 14,
            .sequence = @intCast(sequence),
            .total_bytes = 0,
            .offset_bytes = 0,
            .body = "",
        }, &wire));
        _ = (try reassembler.peek()).?;
        try reassembler.release();
    }
    try std.testing.expectEqualSlices(u8, &payload, (try reassembler.peek()).?.body);
    try reassembler.release();
    try std.testing.expectEqual(@as(u32, 65536), reassembler.expected);
    try std.testing.expect((try reassembler.peek()) == null);
    try std.testing.expectEqual(Disposition.old, (try reassembler.feed(try encode(.{
        .kind = 14,
        .sequence = 0,
        .total_bytes = 0,
        .offset_bytes = 0,
        .body = "",
    }, &wire))).disposition);
    reassembler = Reassembler.init(&workspace, 0);
    try std.testing.expectEqual(Disposition.outside_window, (try reassembler.feed(try encode(.{
        .kind = 14,
        .sequence = slots_max,
        .total_bytes = 0,
        .offset_bytes = 0,
        .body = "",
    }, &wire))).disposition);
}

test "DTLS fragments: truncation lengths empty fragments and aliases preserve state" {
    var workspace: Workspace = undefined;
    var reassembler = Reassembler.init(&workspace, 0);
    var wire: [128]u8 = undefined;
    const encoded = try encode(.{
        .kind = 11,
        .sequence = 0,
        .total_bytes = 5,
        .offset_bytes = 0,
        .body = "hello",
    }, &wire);
    for (0..encoded.len) |length| {
        if (reassembler.feed(encoded[0..length])) |_| return error.TestExpectedError else |_| {}
    }
    try std.testing.expect(!reassembler.slots[0].active);
    wire[8] = 1;
    try std.testing.expectError(error.DtlsInvalidFragment, reassembler.feed(encoded));
    wire[8] = 0;
    std.mem.writeInt(u24, wire[9..12], 0, .big);
    try std.testing.expectError(error.DtlsEmptyFragment, reassembler.feed(encoded));
    try std.testing.expectError(
        error.DtlsAliasedBuffer,
        reassembler.feed(workspace.bodies[0][0..12]),
    );
    reassembler.clear();
    try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&workspace), 0));
    try std.testing.expectError(error.DtlsClosed, reassembler.feed(encoded));
}

test "DTLS transcript: canonical header includes sequence and fragmentation independent body" {
    var transcript: Transcript = .{};
    try transcript.add(.{ .kind = 11, .sequence = 7, .body = "abcdefgh" });
    const before = transcript.digest();
    const expected = @embedFile("testing/transcript.bin");
    try std.testing.expectEqualSlices(u8, expected, &before);
    try std.testing.expectEqualSlices(u8, &before, &transcript.digest());
    for (0..63) |_| try transcript.add(.{ .kind = 14, .sequence = 8, .body = "" });
    try std.testing.expectError(
        error.DtlsTranscriptLimit,
        transcript.add(.{ .kind = 14, .sequence = 8, .body = "" }),
    );
}

test "DTLS fragments: fuzz bounded hostile reordered and overlapping reassembly" {
    try std.testing.fuzz({}, fuzz_fragments, .{});
}

fn fuzz_fragments(_: void, smith: *std.testing.Smith) !void {
    var workspace: Workspace = undefined;
    var reassembler = Reassembler.init(&workspace, 0);
    var source: [128]u8 = undefined;
    const body = "abcdefghijklmnopqrstuvwxyz";
    for (0..32) |_| {
        var length = smith.index(source.len + 1);
        for (source[0..length]) |*byte| byte.* = smith.value(u8);
        if (smith.value(bool)) {
            const offset = smith.index(body.len);
            const count = 1 + smith.index(body.len - offset);
            length = (try encode(.{
                .kind = 11,
                .sequence = smith.value(u3),
                .total_bytes = body.len,
                .offset_bytes = @intCast(offset),
                .body = body[offset..][0..count],
            }, &source)).len;
            if (smith.value(bool)) source[smith.index(length)] ^= smith.value(u8);
        }
        const before = reassembler.slots;
        if (reassembler.feed(source[0..length])) |fed| {
            try std.testing.expect(fed.consumed <= length);
        } else |_| {
            try std.testing.expectEqualDeep(before, reassembler.slots);
        }
        for (reassembler.slots, 0..) |slot, index| {
            if (!slot.active) continue;
            try std.testing.expect(slot.received_bytes <= slot.total_bytes);
            var received: usize = 0;
            for (workspace.seen[index]) |byte| received += @popCount(byte);
            try std.testing.expectEqual(received, slot.received_bytes);
        }
        if (try reassembler.peek()) |_| try reassembler.release();
    }
}
