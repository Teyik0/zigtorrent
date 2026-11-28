const std = @import("std");
const wire = @import("../peer/message.zig");
const state = @import("../peer/state.zig");

pub const pieces_max = 65536;
pub const permissive_layout: wire.Layout = .{
    .piece_count = pieces_max,
    .piece_length_bytes = 1024 * 1024,
    .last_piece_length_bytes = 1024 * 1024,
};

pub const Early = struct {
    bitfield_length: ?u32 = null,
    greatest_have: ?u32 = null,
    received_message: bool = false,
    remote_choking: bool = true,
    remote_interested: bool = false,

    pub fn receive(self: *Early, frame: []const u8, available: []u8) !?wire.Extended {
        if (frame.len < 4) return error.InvalidMessageLength;
        if (frame.len == 4) return null;
        const id = frame[4];
        if (id == 20) {
            const decoded = try wire.decode(frame, permissive_layout);
            return decoded.message.extended;
        }
        if (id == 5) {
            if (self.received_message) return error.BitfieldOutOfOrder;
            if (frame.len - 5 > available.len) return error.InvalidBitfield;
            self.bitfield_length = @intCast(frame.len - 5);
            @memcpy(available[0 .. frame.len - 5], frame[5..]);
        } else if (id == 4) {
            if (frame.len != 9) return error.InvalidMessageLength;
            const index = std.mem.readInt(u32, frame[5..9], .big);
            if (index >= pieces_max) return error.InvalidPieceIndex;
            self.greatest_have = @max(self.greatest_have orelse 0, index);
            available[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
        } else if (id <= 3) {
            if (frame.len != 5) return error.InvalidMessageLength;
            switch (id) {
                0 => self.remote_choking = true,
                1 => self.remote_choking = false,
                2 => self.remote_interested = true,
                3 => self.remote_interested = false,
                else => return error.InvalidMessageLength,
            }
        } else return error.UnexpectedPeerData;
        self.received_message = true;
        return null;
    }

    pub fn validate(self: Early, layout: wire.Layout, available: []const u8) !void {
        if (self.greatest_have) |index| {
            if (index >= layout.piece_count) return error.InvalidPieceIndex;
        }
        if (self.bitfield_length) |length| {
            if (length != layout.bitfield_bytes_len()) return error.InvalidBitfield;
        }
        _ = try wire.validated_length(.{
            .bitfield = available[0..layout.bitfield_bytes_len()],
        }, layout);
    }

    pub fn restore(self: Early, peer: *state.Peer, available: []const u8) void {
        @memcpy(peer.available, available[0..peer.available.len]);
        peer.remote_choking = self.remote_choking;
        peer.remote_interested = self.remote_interested;
        peer.received_message = self.received_message;
    }
};

test "browser download: early availability validates exact geometry after authentication" {
    var available: [pieces_max / 8]u8 = @splat(0);
    var early: Early = .{};
    _ = try early.receive("\x00\x00\x00\x02\x05\xc0", &available);
    _ = try early.receive("\x00\x00\x00\x01\x01", &available);
    const layout: wire.Layout = .{
        .piece_count = 2,
        .piece_length_bytes = 16384,
        .last_piece_length_bytes = 1,
    };
    try early.validate(layout, &available);
    try std.testing.expect(!early.remote_choking);
    available[0] |= 1;
    try std.testing.expectError(error.InvalidBitfield, early.validate(layout, &available));
    available[0] &= 0xfe;
    _ = try early.receive("\x00\x00\x00\x05\x04\x00\x00\x00\x02", &available);
    try std.testing.expectError(error.InvalidPieceIndex, early.validate(layout, &available));
    try std.testing.expectError(
        error.BitfieldOutOfOrder,
        early.receive("\x00\x00\x00\x02\x05\xc0", &available),
    );
}
