const std = @import("std");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const seed = @import("seed.zig");
const v2_seed = @import("v2_seed.zig");
const seed_handoff = @import("seed_handoff.zig");

pub const SeedAfterDownload = struct {
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    encryption: @import("../net/mse/policy.zig").Settings = .{},
    proxy: ?@import("../net/proxy/root.zig").Config = null,
    incoming_listener: ?@import("incoming_listener.zig").Binding = null,
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    peer_timeout_ms: u32 = 30000,
    tracker_timeout_ms: u32 = 3000,
    transport: ?@import("../net/tcp.zig").Transport = null,
    outgoing_only: bool = false,
};

pub fn seed_transport(
    config: SeedAfterDownload,
    download: @import("../net/tcp.zig").Transport,
) @import("../net/tcp.zig").Transport {
    if (config.incoming_listener != null) return .tcp;
    return config.transport orelse download;
}

pub fn inherit_peer_filter(
    config: SeedAfterDownload,
    filter: ?*@import("../net/ip_filter_controller.zig").Controller,
) !SeedAfterDownload {
    if (filter != null and config.peer_filter != null and config.peer_filter != filter)
        return error.InvalidPeerFilter;
    var result = config;
    result.peer_filter = config.peer_filter orelse filter;
    return result;
}

pub const Kind = enum { v1, v2 };
const workspace_bytes_max = @max(@sizeOf(seed.Workspace), @sizeOf(v2_seed.Workspace));
const workspace_alignment = @max(@alignOf(seed.Workspace), @alignOf(v2_seed.Workspace));

pub const Workspace = struct {
    bytes: [workspace_bytes_max]u8 align(workspace_alignment) = undefined,
    kind: Kind = undefined,
    handoff: seed_handoff.Stash = undefined,

    pub fn prepare_v1(self: *Workspace) *seed.Workspace {
        self.kind = .v1;
        return @ptrCast(&self.bytes);
    }

    pub fn prepare_v2(self: *Workspace) *v2_seed.Workspace {
        self.kind = .v2;
        return @ptrCast(&self.bytes);
    }
};

pub fn validate(config: ?SeedAfterDownload, bootstrap: ?Io.net.IpAddress) !void {
    const value = config orelse return;
    if (value.incoming_listener) |binding|
        if (binding.owner.peer_filter != value.peer_filter) return error.InvalidPeerFilter;
    if (value.peer_timeout_ms == 0 or value.peer_timeout_ms > 60000 or
        value.tracker_timeout_ms == 0 or value.tracker_timeout_ms > 60000)
        return error.InvalidTimeout;
    if (value.address == .ip6 and value.address.ip6.interface.index != 0)
        return error.ScopedAddressUnsupported;
    if (bootstrap) |address| {
        if (std.meta.activeTag(address) != std.meta.activeTag(value.address))
            return error.AddressFamilyUnsupported;
    }
}

test "auto seed: workspace retags only on explicit preparation within a fixed budget" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const v1 = workspace.prepare_v1();
    v1.phase = .startup;
    try std.testing.expectEqual(Kind.v1, workspace.kind);
    const v2 = workspace.prepare_v2();
    v2.phase = .startup;
    try std.testing.expectEqual(Kind.v2, workspace.kind);
    try std.testing.expectEqual(@intFromPtr(v1), @intFromPtr(v2));
    const payload = @max(@sizeOf(seed.Workspace), @sizeOf(v2_seed.Workspace));
    const handoff = @sizeOf(seed_handoff.Stash);
    try std.testing.expect(@sizeOf(Workspace) <= payload + handoff + 2 * @alignOf(Workspace));
}

test "auto seed: optional configuration validates timeouts scopes and address families" {
    try validate(null, null);
    try validate(.{}, null);
    var config: SeedAfterDownload = .{};
    config.peer_timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, validate(config, null));
    config.peer_timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, validate(config, null));
    config.peer_timeout_ms = 30000;
    config.tracker_timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, validate(config, null));
    config.tracker_timeout_ms = 3000;
    const ipv6: Io.net.IpAddress = .{ .ip6 = .{ .bytes = @splat(0), .port = 1 } };
    try std.testing.expectError(error.AddressFamilyUnsupported, validate(config, ipv6));
}

const Preparation = struct {
    workspace: *Workspace,

    fn run(self: Preparation) void {
        self.workspace.prepare_v1().phase = .startup;
        self.workspace.prepare_v2().phase = .startup;
    }
};

test "auto seed: preparation fits an actual 256 KiB worker stack" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const config: std.Thread.SpawnConfig = .{ .stack_size = 256 * 1024 };
    const arguments = .{Preparation{ .workspace = workspace }};
    const thread = try std.Thread.spawn(config, Preparation.run, arguments);
    thread.join();
    try std.testing.expectEqual(Kind.v2, workspace.kind);
}

test "auto seed IP filter: inheritance preserves explicit policy and rejects a conflicting parent" {
    const module = @import("../net/ip_filter_controller.zig");
    const first = try std.testing.allocator.create(module.Controller);
    defer std.testing.allocator.destroy(first);
    const second = try std.testing.allocator.create(module.Controller);
    defer std.testing.allocator.destroy(second);
    in_place.assign_defaults(@TypeOf(first.*), first);
    in_place.assign_defaults(@TypeOf(second.*), second);
    try std.testing.expect((try inherit_peer_filter(.{}, null)).peer_filter == null);
    try std.testing.expectEqual(first, (try inherit_peer_filter(.{}, first)).peer_filter.?);
    const configured: SeedAfterDownload = .{ .peer_filter = first };
    try std.testing.expectEqual(first, (try inherit_peer_filter(configured, null)).peer_filter.?);
    try std.testing.expectEqual(first, (try inherit_peer_filter(configured, first)).peer_filter.?);
    try std.testing.expectError(error.InvalidPeerFilter, inherit_peer_filter(configured, second));
    try std.testing.expectEqual(first, configured.peer_filter.?);
    var listener: @import("incoming_listener.zig").Listener = undefined;
    in_place.assign_defaults(@TypeOf(listener), &listener);
    listener.peer_filter = first;
    const binding: @import("incoming_listener.zig").Binding = .{ .owner = &listener, .handle = 1 };
    try std.testing.expectError(error.InvalidPeerFilter, validate(.{
        .incoming_listener = binding,
    }, null));
    try validate(.{ .incoming_listener = binding, .peer_filter = first }, null);
}
