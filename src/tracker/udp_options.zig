const std = @import("std");

pub const url_data_bytes_max = 1024;
pub const output_bytes_max = url_data_bytes_max + 2 * ((url_data_bytes_max + 254) / 255) + 1;

pub fn encoded_len(length: usize) error{UrlDataTooLarge}!usize {
    if (length > url_data_bytes_max) return error.UrlDataTooLarge;
    return if (length == 0) 0 else length + 2 * ((length + 254) / 255) + 1;
}

pub fn encode_url_data(source: []const u8, output: []u8) ![]const u8 {
    const required = try encoded_len(source.len);
    if (output.len < required) return error.BufferTooSmall;
    if (source.len == 0) return output[0..0];
    var consumed: usize = 0;
    var written: usize = 0;
    while (consumed < source.len) {
        const length: usize = @min(255, source.len - consumed);
        output[written] = 2;
        output[written + 1] = @intCast(length);
        @memcpy(output[written + 2 ..][0..length], source[consumed..][0..length]);
        consumed += length;
        written += 2 + length;
    }
    output[written] = 0;
    return output[0..required];
}

test "tracker options: URLData exact vector and every chunk boundary" {
    var output: [output_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings(
        "\x02\x0c/dir?a=b&c=d\x00",
        try encode_url_data("/dir?a=b&c=d", &output),
    );
    var input: [url_data_bytes_max]u8 = undefined;
    for (&input, 0..) |*byte, index| byte.* = @truncate(index);
    for (0..input.len + 1) |length| {
        const encoded = try encode_url_data(input[0..length], &output);
        var consumed: usize = 0;
        var offset: usize = 0;
        while (consumed < length) {
            try std.testing.expectEqual(@as(u8, 2), encoded[offset]);
            const size: usize = @min(255, length - consumed);
            try std.testing.expectEqual(@as(u8, @intCast(size)), encoded[offset + 1]);
            try std.testing.expectEqualSlices(
                u8,
                input[consumed..][0..size],
                encoded[offset + 2 ..][0..size],
            );
            consumed += size;
            offset += 2 + size;
        }
        if (length != 0) try std.testing.expectEqual(@as(u8, 0), encoded[offset]);
        try std.testing.expectEqual(try encoded_len(length), encoded.len);
    }
}

test "tracker options: size and output exhaustion reject before writes" {
    var output: [8]u8 = @splat(0xa5);
    try std.testing.expectError(error.BufferTooSmall, encode_url_data("123456", &output));
    try std.testing.expectEqualSlices(u8, &@as([8]u8, @splat(0xa5)), &output);
    var oversized: [url_data_bytes_max + 1]u8 = undefined;
    try std.testing.expectError(error.UrlDataTooLarge, encode_url_data(&oversized, &output));
}
