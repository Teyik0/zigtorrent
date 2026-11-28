const std = @import("std");
const peer_id = @import("../peer/peer_id.zig");
const extension = @import("../peer/extension.zig");

pub const fingerprint_text_bytes_max = 64;
pub const client_version_bytes_max = extension.client_version_bytes_max;

pub const Identity = struct {
    fingerprint: [fingerprint_text_bytes_max]u8 = default_fingerprint,
    fingerprint_len: u8 = peer_id.own_fingerprint.len,
    client_version: extension.ClientVersion = .{},

    pub fn fingerprint_text(self: *const Identity) []const u8 {
        return self.fingerprint[0..self.fingerprint_len];
    }

    pub fn set_fingerprint(self: *Identity, text: []const u8) !void {
        if (text.len > fingerprint_text_bytes_max) return error.InvalidIdentitySettings;
        @memcpy(self.fingerprint[0..text.len], text);
        self.fingerprint_len = @intCast(text.len);
    }

    pub fn set_client_version(self: *Identity, text: []const u8) !void {
        self.client_version = extension.ClientVersion.init(text) catch
            return error.InvalidIdentitySettings;
    }

    pub fn peer_fingerprint(self: *const Identity) peer_id.Fingerprint {
        return .init(self.fingerprint_text());
    }
};

const default_fingerprint = fingerprint: {
    var bytes: [fingerprint_text_bytes_max]u8 = @splat(0);
    @memcpy(bytes[0..peer_id.own_fingerprint.len], peer_id.own_fingerprint);
    break :fingerprint bytes;
};

test "identity settings: fingerprint and client version are bounded and reach the peer id" {
    var identity: Identity = .{};
    try std.testing.expectEqualStrings(peer_id.own_fingerprint, identity.fingerprint_text());
    try std.testing.expectEqualStrings("", identity.client_version.text());
    try identity.set_fingerprint("-qB4650-");
    try identity.set_client_version("qBittorrent/4.6.5");
    try std.testing.expectEqualStrings("-qB4650-", identity.peer_fingerprint().text());
    try std.testing.expectEqualStrings("qBittorrent/4.6.5", identity.client_version.text());
    const long: [fingerprint_text_bytes_max + 1]u8 = @splat('a');
    try std.testing.expectError(error.InvalidIdentitySettings, identity.set_fingerprint(&long));
    try std.testing.expectError(
        error.InvalidIdentitySettings,
        identity.set_client_version(long[0 .. client_version_bytes_max + 1]),
    );
    try identity.set_fingerprint(long[0..30]);
    try std.testing.expectEqual(@as(usize, 20), identity.peer_fingerprint().text().len);
}
