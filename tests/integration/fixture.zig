const std = @import("std");

pub const data_len = 40001;
pub const piece_len = 32768;
pub const Fixture = struct {
    data: [data_len]u8,
    info: [128]u8,
    info_len: usize,
    info_hash: [20]u8,
    torrent: [160]u8,
    torrent_len: usize,

    pub fn init() Fixture {
        var result: Fixture = undefined;
        for (&result.data, 0..) |*byte, index| byte.* = @intCast(index % 251);
        const prefix = "d6:lengthi40001e4:name4:data12:piece lengthi32768e6:pieces40:";
        @memcpy(result.info[0..prefix.len], prefix);
        std.crypto.hash.Sha1.hash(result.data[0..piece_len], result.info[prefix.len..][0..20], .{});
        std.crypto.hash.Sha1.hash(
            result.data[piece_len..],
            result.info[prefix.len + 20 ..][0..20],
            .{},
        );
        result.info[prefix.len + 40] = 'e';
        result.info_len = prefix.len + 41;
        std.crypto.hash.Sha1.hash(result.info[0..result.info_len], &result.info_hash, .{});
        const torrent_prefix = "d8:announce1:x4:info";
        @memcpy(result.torrent[0..torrent_prefix.len], torrent_prefix);
        @memcpy(
            result.torrent[torrent_prefix.len..][0..result.info_len],
            result.info[0..result.info_len],
        );
        result.torrent_len = torrent_prefix.len + result.info_len + 1;
        result.torrent[result.torrent_len - 1] = 'e';
        return result;
    }
};
