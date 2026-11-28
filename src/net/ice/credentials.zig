const std = @import("std");

pub const ufrag_bytes_max = 64;
pub const password_bytes_max = 256;
pub const username_bytes_max = ufrag_bytes_max * 2 + 1;

pub const Credentials = struct {
    fragment: [ufrag_bytes_max]u8 = @splat(0),
    secret: [password_bytes_max]u8 = @splat(0),
    fragment_length: u8 = 0,
    secret_length: u16 = 0,

    pub fn init(options: struct { ufrag: []const u8, password: []const u8 }) !Credentials {
        try validate(options.ufrag, 4, ufrag_bytes_max);
        try validate(options.password, 22, password_bytes_max);
        var result: Credentials = .{};
        @memcpy(result.fragment[0..options.ufrag.len], options.ufrag);
        @memcpy(result.secret[0..options.password.len], options.password);
        result.fragment_length = @intCast(options.ufrag.len);
        result.secret_length = @intCast(options.password.len);
        return result;
    }

    pub fn ufrag(self: *const Credentials) []const u8 {
        return self.fragment[0..self.fragment_length];
    }

    pub fn password(self: *const Credentials) []const u8 {
        return self.secret[0..self.secret_length];
    }

    pub fn validate_stored(self: *const Credentials) !void {
        if (self.fragment_length > self.fragment.len or self.secret_length > self.secret.len)
            return error.IceInvalidCredentials;
        try validate(self.ufrag(), 4, ufrag_bytes_max);
        try validate(self.password(), 22, password_bytes_max);
    }
};

fn validate(bytes: []const u8, length_min: usize, length_max: usize) !void {
    if (bytes.len < length_min or bytes.len > length_max) return error.IceInvalidCredentials;
    for (bytes) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '+' and byte != '/')
            return error.IceInvalidCredentials;
    }
}

pub fn username(options: struct {
    receiver: *const Credentials,
    sender: *const Credentials,
}, output: []u8) ![]const u8 {
    try options.receiver.validate_stored();
    try options.sender.validate_stored();
    const first = options.receiver.ufrag();
    const second = options.sender.ufrag();
    const length = first.len + 1 + second.len;
    if (output.len < length) return error.BufferTooSmall;
    @memcpy(output[0..first.len], first);
    output[first.len] = ':';
    @memcpy(output[first.len + 1 ..][0..second.len], second);
    return output[0..length];
}

test "ICE credentials: bounds characters ownership and username direction" {
    var text = "abcd".*;
    const first = try Credentials.init(.{ .ufrag = &text, .password = "abcdefghijklmnopqrstuv" });
    text[0] = 'z';
    try std.testing.expectEqualStrings("abcd", first.ufrag());
    const second = try Credentials.init(.{ .ufrag = "EF+/", .password = "ABCDEFGHIJKLMNOPQRSTUV" });
    var output: [username_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings(
        "EF+/:abcd",
        try username(.{ .receiver = &second, .sender = &first }, &output),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        username(.{ .receiver = &second, .sender = &first }, output[0..8]),
    );
    for ([_][]const u8{ "abc", "abcd:", "abcd=", "abcd\n" }) |fragment| {
        try std.testing.expectError(error.IceInvalidCredentials, Credentials.init(.{
            .ufrag = fragment,
            .password = "abcdefghijklmnopqrstuv",
        }));
    }
    try std.testing.expectError(error.IceInvalidCredentials, Credentials.init(.{
        .ufrag = "abcd",
        .password = "abcdefghijklmnopqrstu",
    }));
    var invalid = first;
    invalid.secret_length = 257;
    try std.testing.expectError(error.IceInvalidCredentials, invalid.validate_stored());
}
