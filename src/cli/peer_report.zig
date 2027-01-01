const std = @import("std");

pub fn peer_failed(address: ?std.Io.net.IpAddress, err: anyerror) void {
    const known = address orelse
        return std.debug.print("peer left: {s}\n", .{@errorName(err)});
    std.debug.print("peer {f} left: {s}\n", .{ known, @errorName(err) });
}
