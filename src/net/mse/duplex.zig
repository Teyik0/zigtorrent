const std = @import("std");
const crypto = @import("cipher.zig");
const handshake = @import("handshake.zig");
const policy = @import("policy.zig");

pub const carry_bytes_max = 1024;
pub const pending_bytes_max = handshake.initial_bytes_max + carry_bytes_max;
pub const chunk_bytes_max = 4096;

pub const Duplex = struct {
    mode: policy.Mode,
    info_hash: [20]u8,
    ciphers: crypto.Pair,
    pending: [pending_bytes_max]u8 = undefined,
    pending_offset: u16 = 0,
    pending_len: u16 = 0,
    failed: bool = false,

    pub fn init(self: *Duplex, session: *const handshake.Session, carried: []const u8) !void {
        if (carried.len > carry_bytes_max) return error.CarriedBytesTooLarge;
        if (session.initial_len > handshake.initial_bytes_max)
            return error.InitialPayloadTooLarge;
        self.mode = session.mode;
        self.info_hash = session.infohash;
        self.ciphers = session.ciphers;
        self.failed = false;
        self.pending_offset = 0;
        const initial = session.initial[0..session.initial_len];
        @memcpy(self.pending[0..initial.len], initial);
        const tail = self.pending[initial.len..][0..carried.len];
        @memcpy(tail, carried);
        self.receive(tail);
        self.pending_len = @intCast(initial.len + carried.len);
    }

    pub fn pending_bytes(self: *const Duplex) []const u8 {
        return self.pending[self.pending_offset..self.pending_len];
    }

    pub fn take_pending(self: *Duplex, output: []u8) usize {
        const available = self.pending_bytes();
        const count = @min(output.len, available.len);
        @memcpy(output[0..count], available[0..count]);
        self.pending_offset += @intCast(count);
        if (self.pending_offset == self.pending_len) {
            std.crypto.secureZero(u8, self.pending[0..self.pending_len]);
            self.pending_offset = 0;
            self.pending_len = 0;
        }
        return count;
    }

    pub fn receive(self: *Duplex, bytes: []u8) void {
        if (self.mode == .rc4) self.ciphers.receive.apply(bytes);
    }

    pub fn send(self: *Duplex, bytes: []u8) void {
        if (self.mode == .rc4) self.ciphers.send.apply(bytes);
    }

    pub fn require_usable(self: *const Duplex) !void {
        if (self.failed) return error.EncryptionStateLost;
    }

    pub fn clear(self: *Duplex) void {
        self.ciphers.clear();
        std.crypto.secureZero(u8, &self.pending);
        self.pending_offset = 0;
        self.pending_len = 0;
        self.failed = true;
    }
};

pub const Slot = struct {
    duplex: Duplex = undefined,
    used: std.atomic.Value(bool) = .init(false),

    pub fn release(self: *Slot) void {
        self.duplex.clear();
        self.used.store(false, .release);
    }
};

pub fn acquire(slots: []Slot) ?*Slot {
    for (slots) |*slot| {
        if (slot.used.cmpxchgStrong(false, true, .acquire, .monotonic) == null) return slot;
    }
    return null;
}

test "duplex: fixed slots are exclusive until released" {
    var slots: [2]Slot = @splat(.{});
    const first = acquire(&slots).?;
    const second = acquire(&slots).?;
    try std.testing.expect(first != second);
    try std.testing.expect(acquire(&slots) == null);
    second.release();
    try std.testing.expectEqual(second, acquire(&slots).?);
    first.release();
    second.release();
}

test "duplex: initial payload precedes decrypted carried bytes and drains incrementally" {
    var remote = crypto.Pair.init(@splat(4), @splat(6), true);
    defer remote.clear();
    var session: handshake.Session = .{
        .ciphers = crypto.Pair.init(@splat(4), @splat(6), false),
        .mode = .rc4,
        .infohash = @splat(6),
        .initial_len = 3,
    };
    defer session.clear();
    @memcpy(session.initial[0..3], "IA:");
    var carried = "carried".*;
    remote.send.apply(&carried);
    var duplex: Duplex = undefined;
    try duplex.init(&session, &carried);
    defer duplex.clear();
    var output: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), duplex.take_pending(&output));
    try std.testing.expectEqualStrings("IA:c", &output);
    var rest: [16]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 6), duplex.take_pending(&rest));
    try std.testing.expectEqualStrings("arried", rest[0..6]);
    try std.testing.expectEqual(@as(usize, 0), duplex.take_pending(&rest));
    var wire = "next".*;
    remote.send.apply(&wire);
    duplex.receive(&wire);
    try std.testing.expectEqualStrings("next", &wire);
}

test "duplex: plaintext mode passes carried bytes and rejects oversized carry" {
    var session: handshake.Session = .{
        .ciphers = crypto.Pair.init(@splat(4), @splat(6), false),
        .mode = .plaintext,
        .infohash = @splat(6),
    };
    defer session.clear();
    var duplex: Duplex = undefined;
    try duplex.init(&session, "plain");
    defer duplex.clear();
    try std.testing.expectEqualStrings("plain", duplex.pending_bytes());
    var bytes = "same".*;
    duplex.send(&bytes);
    try std.testing.expectEqualStrings("same", &bytes);
    const oversized: [carry_bytes_max + 1]u8 = @splat(0);
    var rejected: Duplex = undefined;
    try std.testing.expectError(error.CarriedBytesTooLarge, rejected.init(&session, &oversized));
    duplex.clear();
    try std.testing.expectError(error.EncryptionStateLost, duplex.require_usable());
}
