const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const seed_peers = @import("seed_peers.zig");
const seed_server = @import("seed_server.zig");
const utp = @import("../net/utp/stream.zig");
const mux = @import("../net/utp/multiplexer.zig");

pub const active_connections_max = seed_server.active_connections_max;
pub const StartupNodes = [65536]bencode.Node;

pub fn PeerWorkspaces(comptime PeerWorkspace: type) type {
    return struct {
        peers: [active_connections_max]PeerWorkspace,
        transports: [active_connections_max]utp.Workspace,
        multiplexer: mux.Multiplexer,
    };
}

pub fn scratch_bytes_max(comptime PeerWorkspace: type) usize {
    return @max(@sizeOf(StartupNodes), @sizeOf(PeerWorkspaces(PeerWorkspace)));
}

pub fn scratch_alignment(comptime PeerWorkspace: type) usize {
    return @max(@alignOf(StartupNodes), @alignOf(PeerWorkspaces(PeerWorkspace)));
}

pub fn WorkspaceMethods(comptime Workspace: type, comptime PeerWorkspace: type) type {
    return struct {
        pub fn begin_startup(self: *Workspace) *StartupNodes {
            self.phase = .startup;
            return startup_nodes(self);
        }

        pub fn startup_nodes(self: *Workspace) *StartupNodes {
            std.debug.assert(self.phase == .startup);
            return @ptrCast(&self.scratch);
        }

        pub fn enter_peers(self: *Workspace, arena: ?seed_peers.Arena) void {
            self.phase = .peers;
            self.arena = arena;
        }

        pub fn peer(self: *Workspace, index: usize) *PeerWorkspace {
            std.debug.assert(self.phase == .peers);
            if (self.arena) |arena| return &seed_peers.peers(PeerWorkspace, arena)[index];
            std.debug.assert(index < active_connections_max);
            return &peers(self).peers[index];
        }

        pub fn transport(self: *Workspace, index: usize) *utp.Workspace {
            std.debug.assert(self.phase == .peers);
            if (self.arena) |arena| return &seed_peers.transports(PeerWorkspace, arena)[index];
            std.debug.assert(index < active_connections_max);
            return &peers(self).transports[index];
        }

        pub fn peers(self: *Workspace) *PeerWorkspaces(PeerWorkspace) {
            std.debug.assert(self.phase == .peers);
            return @ptrCast(&self.scratch);
        }
    };
}

pub fn duration_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

pub fn finish_us_for(io: Io, timeout: Io.Timeout) !u64 {
    const nanos = (try utp.timeout_finish_ns(io, timeout)) orelse return error.InvalidTimeout;
    if (nanos <= 0 or nanos > @as(i96, std.math.maxInt(u64)) * 1000)
        return error.InvalidTimeout;
    return @intCast(@divTrunc(nanos, 1000));
}

pub fn abort_best_effort(transport: *utp.Stream) void {
    const previous = transport.io.swapCancelProtection(.blocked);
    defer _ = transport.io.swapCancelProtection(previous);
    const finish = Io.Clock.awake.now(transport.io).nanoseconds + 25000000;
    if (finish < 0 or finish > @as(i96, std.math.maxInt(u64)) * 1000) return;
    transport.abort_until(@intCast(@divTrunc(finish, 1000))) catch {};
}

pub fn full_bitfield(count: u32, output: []u8) ![]const u8 {
    const length = count / 8 + @intFromBool(count % 8 != 0);
    if (output.len < length) return error.BufferTooSmall;
    const bits = output[0..length];
    @memset(bits, 0xff);
    const remainder: u3 = @intCast(count % 8);
    if (remainder != 0) bits[bits.len - 1] = ~(@as(u8, 0xff) >> remainder);
    return bits;
}

test "seed core: duration timeouts use the awake clock" {
    const timeout = duration_ms(1500);
    try std.testing.expectEqual(Io.Clock.awake, timeout.duration.clock);
    try std.testing.expectEqual(@as(i64, 1500), timeout.duration.raw.toMilliseconds());
}
