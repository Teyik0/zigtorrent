const std = @import("std");

pub const Policy = enum { disabled, enabled, forced };
pub const Level = enum(u32) { plaintext = 1, rc4 = 2, both = 3 };
pub const Mode = enum(u32) { plaintext = 1, rc4 = 2 };
pub const Attempt = enum { plaintext_handshake, encrypted_handshake };

pub const Settings = struct {
    out_policy: Policy = .disabled,
    in_policy: Policy = .disabled,
    allowed_level: Level = .both,
    prefer_rc4: bool = false,
};

pub const libtorrent_defaults: Settings = .{
    .out_policy = .enabled,
    .in_policy = .enabled,
    .allowed_level = .both,
    .prefer_rc4 = false,
};

pub fn crypto_provide(level: Level) u32 {
    return @backingInt(level);
}

pub fn select_crypto(provide: u32, level: Level, prefer_rc4: bool) !Mode {
    const candidates = provide & @backingInt(level);
    if (candidates == 0) return error.UnsupportedCryptoProvide;
    if (candidates == @backingInt(Level.both)) return if (prefer_rc4) .rc4 else .plaintext;
    return @fromBackingInt(@intCast(candidates));
}

pub fn accept_selection(selected: u32, provided: u32) !Mode {
    if (selected != @backingInt(Mode.plaintext) and selected != @backingInt(Mode.rc4))
        return error.InvalidCryptoSelection;
    if (selected & provided == 0) return error.UnsupportedCryptoSelection;
    return @fromBackingInt(@intCast(selected));
}

pub fn first_attempt(settings: Settings, pe_support: bool) Attempt {
    return switch (settings.out_policy) {
        .disabled => .plaintext_handshake,
        .forced => .encrypted_handshake,
        .enabled => if (pe_support) .encrypted_handshake else .plaintext_handshake,
    };
}

pub fn retry_attempt(settings: Settings, failed: Attempt) ?Attempt {
    if (settings.out_policy != .enabled) return null;
    return switch (failed) {
        .encrypted_handshake => .plaintext_handshake,
        .plaintext_handshake => .encrypted_handshake,
    };
}

pub fn pe_support_after_failure(settings: Settings, failed: Attempt) bool {
    const retry = retry_attempt(settings, failed) orelse return failed == .encrypted_handshake;
    return retry == .encrypted_handshake;
}

pub fn accepts_incoming(settings: Settings, attempt: Attempt) bool {
    return switch (settings.in_policy) {
        .disabled => attempt == .plaintext_handshake,
        .forced => attempt == .encrypted_handshake,
        .enabled => true,
    };
}

test "MSE policy: responder selection follows allowed level and prefer_rc4 masks" {
    try std.testing.expectEqual(Mode.plaintext, try select_crypto(3, .both, false));
    try std.testing.expectEqual(Mode.rc4, try select_crypto(3, .both, true));
    try std.testing.expectEqual(Mode.rc4, try select_crypto(0xff, .rc4, false));
    try std.testing.expectEqual(Mode.plaintext, try select_crypto(1, .both, true));
    try std.testing.expectError(error.UnsupportedCryptoProvide, select_crypto(1, .rc4, true));
    try std.testing.expectError(error.UnsupportedCryptoProvide, select_crypto(4, .both, true));
}

test "MSE policy: initiator rejects multi-bit unknown and unoffered selections" {
    try std.testing.expectEqual(Mode.rc4, try accept_selection(2, 3));
    try std.testing.expectError(error.InvalidCryptoSelection, accept_selection(3, 3));
    try std.testing.expectError(error.InvalidCryptoSelection, accept_selection(0, 3));
    try std.testing.expectError(error.UnsupportedCryptoSelection, accept_selection(1, 2));
}

test "MSE policy: outgoing attempts and retries mirror libtorrent pe_support toggling" {
    const enabled: Settings = .{ .out_policy = .enabled };
    try std.testing.expectEqual(Attempt.encrypted_handshake, first_attempt(enabled, true));
    try std.testing.expectEqual(Attempt.plaintext_handshake, first_attempt(enabled, false));
    try std.testing.expectEqual(
        Attempt.plaintext_handshake,
        retry_attempt(enabled, .encrypted_handshake).?,
    );
    try std.testing.expectEqual(
        Attempt.encrypted_handshake,
        retry_attempt(enabled, .plaintext_handshake).?,
    );
    try std.testing.expect(!pe_support_after_failure(enabled, .encrypted_handshake));
    try std.testing.expect(pe_support_after_failure(enabled, .plaintext_handshake));
    const forced: Settings = .{ .out_policy = .forced };
    try std.testing.expectEqual(Attempt.encrypted_handshake, first_attempt(forced, false));
    try std.testing.expect(retry_attempt(forced, .encrypted_handshake) == null);
    try std.testing.expectEqual(Attempt.plaintext_handshake, first_attempt(.{}, true));
    try std.testing.expect(retry_attempt(.{}, .plaintext_handshake) == null);
}

test "MSE policy: incoming policy admits only the configured handshake families" {
    try std.testing.expect(accepts_incoming(.{}, .plaintext_handshake));
    try std.testing.expect(!accepts_incoming(.{}, .encrypted_handshake));
    const forced: Settings = .{ .in_policy = .forced };
    try std.testing.expect(!accepts_incoming(forced, .plaintext_handshake));
    try std.testing.expect(accepts_incoming(forced, .encrypted_handshake));
    try std.testing.expect(accepts_incoming(libtorrent_defaults, .plaintext_handshake));
    try std.testing.expect(accepts_incoming(libtorrent_defaults, .encrypted_handshake));
}
