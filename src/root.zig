const std = @import("std");

pub const bencode = @import("bencode.zig");
pub const torrent = @import("torrent.zig");

test {
    _ = bencode;
    _ = torrent;
}
