const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const filter = @import("../net/ip_filter.zig");

pub const Class = enum(u2) { global, tcp, utp, local };
pub const classes_count = 4;
pub const Transport = enum { tcp, utp };

pub const Info = struct {
    upload_limit_bytes_s: i32 = -1,
    download_limit_bytes_s: i32 = -1,
    ignore_unchoke_slots: bool = false,
    connection_limit_factor: u16 = 100,
    upload_priority: u8 = 1,
    download_priority: u8 = 1,

    pub fn validate(self: Info) !void {
        if (self.upload_limit_bytes_s < -1 or self.download_limit_bytes_s < -1)
            return error.InvalidPeerClass;
        if (self.connection_limit_factor == 0) return error.InvalidPeerClass;
        if (self.upload_priority == 0 or self.download_priority == 0)
            return error.InvalidPeerClass;
    }
};

pub const Mask = struct {
    bits: u4 = 0,

    pub fn has(self: Mask, class: Class) bool {
        return self.bits & bit(class) != 0;
    }

    fn with(self: Mask, class: Class) Mask {
        return .{ .bits = self.bits | bit(class) };
    }

    fn bit(class: Class) u4 {
        return @as(u4, 1) << @backingInt(class);
    }
};

pub const Effective = struct {
    mask: Mask,
    upload_limit_bytes_s: i32,
    download_limit_bytes_s: i32,
    ignore_unchoke_slots: bool,
    connection_limit_factor: u16,
};

pub fn defaults() [classes_count]Info {
    var result: [classes_count]Info = @splat(.{});
    result[@backingInt(Class.local)].ignore_unchoke_slots = true;
    return result;
}

pub const Registry = struct {
    mutex: Io.Mutex = .init,
    infos: [classes_count]Info = defaults(),
    revision: u64 = 0,

    pub fn set(self: *Registry, io: Io, class: Class, info: Info) !u64 {
        try info.validate();
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.revision == std.math.maxInt(u64)) return error.GenerationExhausted;
        self.infos[@backingInt(class)] = info;
        self.revision += 1;
        return self.revision;
    }

    pub fn get(self: *Registry, io: Io, class: Class) Info {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.infos[@backingInt(class)];
    }

    pub fn resolve(
        self: *Registry,
        io: Io,
        address: Io.net.IpAddress,
        transport: Transport,
    ) Effective {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return combine(self.infos, classify(address, transport));
    }
};

pub fn classify(address: Io.net.IpAddress, transport: Transport) Mask {
    var mask: Mask = .{};
    mask = mask.with(if (transport == .tcp) .tcp else .utp);
    return mask.with(if (local_address(filter.peer_address(address))) .local else .global);
}

pub fn combine(infos: [classes_count]Info, mask: Mask) Effective {
    var result: Effective = .{
        .mask = mask,
        .upload_limit_bytes_s = -1,
        .download_limit_bytes_s = -1,
        .ignore_unchoke_slots = false,
        .connection_limit_factor = 100,
    };
    for (infos, 0..) |info, index| {
        if (!mask.has(@fromBackingInt(@intCast(index)))) continue;
        result.upload_limit_bytes_s = tighter(
            result.upload_limit_bytes_s,
            info.upload_limit_bytes_s,
        );
        result.download_limit_bytes_s = tighter(
            result.download_limit_bytes_s,
            info.download_limit_bytes_s,
        );
        result.ignore_unchoke_slots = result.ignore_unchoke_slots or info.ignore_unchoke_slots;
        result.connection_limit_factor = @min(
            result.connection_limit_factor,
            info.connection_limit_factor,
        );
    }
    return result;
}

fn tighter(current: i32, candidate: i32) i32 {
    if (candidate < 0) return current;
    if (current < 0) return candidate;
    return @min(current, candidate);
}

pub fn local_address(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| local_ip4(value.bytes),
        .ip6 => |value| local_ip6(value.bytes),
    };
}

fn local_ip4(bytes: [4]u8) bool {
    return bytes[0] == 10 or bytes[0] == 127 or
        (bytes[0] == 172 and bytes[1] & 0xf0 == 16) or
        (bytes[0] == 192 and bytes[1] == 168) or
        (bytes[0] == 169 and bytes[1] == 254);
}

fn local_ip6(bytes: [16]u8) bool {
    const loopback = std.mem.allEqual(u8, bytes[0..15], 0) and bytes[15] == 1;
    return loopback or (bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80) or bytes[0] & 0xfe == 0xfc;
}

fn ip4(bytes: [4]u8) Io.net.IpAddress {
    return .{ .ip4 = .{ .bytes = bytes, .port = 6881 } };
}

test "peer classes: local peers bypass global class and ignore unchoke slots by default" {
    var registry: Registry = .{};
    const io = testing_io;
    _ = try registry.set(io, .global, .{ .upload_limit_bytes_s = 1000 });
    _ = try registry.set(io, .tcp, .{ .upload_limit_bytes_s = 500, .download_limit_bytes_s = 64 });
    const remote = registry.resolve(io, ip4(.{ 203, 0, 113, 9 }), .tcp);
    try std.testing.expect(remote.mask.has(.global) and remote.mask.has(.tcp));
    try std.testing.expectEqual(@as(i32, 500), remote.upload_limit_bytes_s);
    try std.testing.expectEqual(@as(i32, 64), remote.download_limit_bytes_s);
    try std.testing.expect(!remote.ignore_unchoke_slots);
    const local = registry.resolve(io, ip4(.{ 192, 168, 1, 4 }), .utp);
    try std.testing.expect(local.mask.has(.local) and local.mask.has(.utp));
    try std.testing.expect(!local.mask.has(.global));
    try std.testing.expectEqual(@as(i32, -1), local.upload_limit_bytes_s);
    try std.testing.expect(local.ignore_unchoke_slots);
}

test "peer classes: invalid settings preserve the previous class and revision" {
    var registry: Registry = .{};
    const io = testing_io;
    const revision = try registry.set(io, .utp, .{ .download_limit_bytes_s = 7 });
    try std.testing.expectError(
        error.InvalidPeerClass,
        registry.set(io, .utp, .{ .download_limit_bytes_s = -2 }),
    );
    try std.testing.expectError(
        error.InvalidPeerClass,
        registry.set(io, .utp, .{ .connection_limit_factor = 0 }),
    );
    try std.testing.expectEqual(@as(i32, 7), registry.get(io, .utp).download_limit_bytes_s);
    try std.testing.expectEqual(revision, registry.revision);
}

test "peer classes: IPv6 local scopes and mapped IPv4 are classified as local" {
    var loopback: [16]u8 = @splat(0);
    loopback[15] = 1;
    try std.testing.expect(local_address(.{ .ip6 = .{ .bytes = loopback, .port = 0 } }));
    var link: [16]u8 = @splat(0);
    link[0] = 0xfe;
    link[1] = 0x80;
    try std.testing.expect(local_address(.{ .ip6 = .{ .bytes = link, .port = 0 } }));
    var mapped: [16]u8 = @splat(0);
    mapped[10] = 0xff;
    mapped[11] = 0xff;
    mapped[12] = 10;
    const mask = classify(.{ .ip6 = .{ .bytes = mapped, .port = 1 } }, .tcp);
    try std.testing.expect(mask.has(.local));
    try std.testing.expect(!local_address(ip4(.{ 8, 8, 8, 8 })));
}
