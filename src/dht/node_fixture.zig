const std = @import("std");
const Io = std.Io;
const node_module = @import("node.zig");
const Runtime = @import("../io/runtime.zig").Runtime;
const Node = node_module.Node;

pub const permissive: node_module.Settings = .{
    .upload_rate_limit = 0,
    .block_ratelimit = 100_000,
    .packets_per_second_max = 100_000,
    .announce_interval_ms = 1000,
};
pub const poll_ms = 50;

pub fn Network(comptime nodes_len: usize) type {
    return struct {
        const Self = @This();
        runtime: *Runtime,
        nodes: [nodes_len]*Node,
        addresses: [nodes_len]Io.net.IpAddress,
        started: usize = 0,

        pub fn init(self: *Self, read_only_index: ?usize) !void {
            const allocator = std.testing.allocator;
            self.started = 0;
            self.runtime = try allocator.create(Runtime);
            errdefer allocator.destroy(self.runtime);
            try self.runtime.init();
            errdefer self.runtime.deinit();
            errdefer self.close_nodes();
            var writable_joined: u64 = 0;
            for (&self.nodes, &self.addresses, 0..) |*slot, *address, index| {
                slot.* = try allocator.create(Node);
                node_module.create_in_place(slot.*);
                self.started = index + 1;
                const router: [1]node_module.Router = .{.{
                    .host = "127.0.0.1",
                    .port = if (index == 0) 1 else self.addresses[0].getPort(),
                }};
                const status = try slot.*.start(self.io(), .{
                    .address_ip4 = .{ .ip4 = .loopback(0) },
                    .routers = if (index == 0) &.{} else &router,
                    .read_only = read_only_index == index,
                    .settings = permissive,
                });
                address.* = status.ip4.bound_address orelse return error.MissingListenerAddress;
                if (index != 0 and read_only_index != index) {
                    writable_joined += 1;
                    try self.wait_router_verified(writable_joined);
                }
            }
        }

        fn wait_router_verified(self: *Self, verified_min: u64) !void {
            for (0..600) |_| {
                const status = try self.nodes[0].snapshot(self.io());
                if (status.ip4.traffic.routing.verified >= verified_min) return;
                try self.io().sleep(.fromMilliseconds(poll_ms), .awake);
            }
            return error.DhtRoutesNotConverged;
        }

        pub fn io(self: *Self) Io {
            return self.runtime.io();
        }

        fn close_nodes(self: *Self) void {
            for (self.nodes[0..self.started]) |node| {
                node.close(self.io());
                std.testing.allocator.destroy(node);
            }
            self.started = 0;
        }

        pub fn deinit(self: *Self) void {
            self.close_nodes();
            self.runtime.deinit();
            std.testing.allocator.destroy(self.runtime);
        }

        pub fn wait_routes(self: *Self, routes_min: u32) !void {
            for (0..600) |_| {
                var ready = true;
                for (self.nodes) |node| {
                    const status = try node.snapshot(self.io());
                    if (status.routing_nodes() < routes_min) ready = false;
                }
                if (ready) return;
                try self.io().sleep(.fromMilliseconds(poll_ms), .awake);
            }
            return error.DhtRoutesNotConverged;
        }
    };
}
