const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const quota = @import("server_quota.zig");
const routing = @import("routing_session.zig");
const message = @import("message.zig");
const cache_codec = @import("routing_cache.zig");
const routing_table = @import("routing_table.zig");
const torrent_search = @import("torrent_search.zig");

pub const contacts_max = 8;
const contact_empty: message.Contact = .{
    .id = @splat(0),
    .address = .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
};

pub const Snapshot = struct {
    received: u64 = 0,
    sent: u64 = 0,
    received_bytes: u64 = 0,
    sent_bytes: u64 = 0,
    truncated: u64 = 0,
    protocol_dropped: u64 = 0,
    amplification_dropped: u64 = 0,
    amplification_withheld: u64 = 0,
    network_errors: u64 = 0,
    quota: quota.Snapshot = .{},
    routing_nodes: u16 = 0,
    cache_replay_pending: bool = false,
    routing_sent: u64 = 0,
    routing_sent_bytes: u64 = 0,
    routing_responses: u64 = 0,
    routing_ignored: u64 = 0,
    routing: routing.Snapshot = .{},
    upload_limited: u64 = 0,
    upload_limited_bytes: u64 = 0,
    searches_active: u8 = 0,
    searches: torrent_search.Snapshot = .{},
    identity_changes: u32 = 0,
    filtered: u64 = 0,
    relay_rejected: u64 = 0,
};
pub const Phase = enum(u32) { stopped, starting, listening, stopping, failed };
pub const Status = struct {
    phase: Phase = .stopped,
    bound_address: ?Io.net.IpAddress = null,
    node_id: [20]u8 = @splat(0),
    traffic: Snapshot = .{},
    error_name: []const u8 = "",
    cache_enabled: bool = false,
    contacts: [contacts_max]message.Contact = @splat(contact_empty),
    contacts_len: u8 = 0,

    pub fn known_contacts(self: *const Status) []const message.Contact {
        return self.contacts[0..self.contacts_len];
    }
};
pub const Control = struct {
    mutex: Io.Mutex = .init,
    ready: Io.Event = .unset,
    stop_requested: std.atomic.Value(bool) = .init(false),
    status: Status = .{},
    external_address: ?Io.net.IpAddress = null,
    external_revision: u64 = 0,
    saved: [cache_codec.bytes_max]u8 = undefined,
    saved_len: usize = 0,

    pub fn set_external(self: *Control, io: Io, address: Io.net.IpAddress) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.external_address = address;
        self.external_revision +%= 1;
    }

    pub fn take_external(self: *Control, io: Io, revision: *u64) ?Io.net.IpAddress {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.external_revision == revision.*) return null;
        revision.* = self.external_revision;
        return self.external_address;
    }

    pub fn publish_table(
        self: *Control,
        io: Io,
        table: *const routing_table.Table,
        now_ms: u64,
    ) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.saved_len = 0;
        var encoder = try cache_codec.Encoder.init(&self.saved, .{
            .node_id = table.node_id,
            .ipv6 = table.ipv6,
        });
        for (table.used_entries()) |*entry| {
            if (entry.active and entry.health(now_ms) == .good) try encoder.append(entry.contact);
        }
        self.saved_len = (try encoder.finish()).len;
    }

    pub fn copy_table(self: *Control, io: Io, output: []u8) ![]const u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.saved_len == 0) return output[0..0];
        if (output.len < self.saved_len) return error.BufferTooSmall;
        @memcpy(output[0..self.saved_len], self.saved[0..self.saved_len]);
        return output[0..self.saved_len];
    }

    pub fn started(self: *Control, io: Io, address: Io.net.IpAddress, node_id: [20]u8) void {
        self.mutex.lockUncancelable(io);
        self.status.phase = .listening;
        self.status.bound_address = address;
        self.status.node_id = node_id;
        self.mutex.unlock(io);
        self.ready.set(io);
    }

    pub fn publish(self: *Control, io: Io, traffic: Snapshot) void {
        self.mutex.lockUncancelable(io);
        self.status.traffic = traffic;
        self.mutex.unlock(io);
    }

    pub fn publish_contacts(self: *Control, io: Io, contacts: []const message.Contact) void {
        std.debug.assert(contacts.len <= contacts_max);
        self.mutex.lockUncancelable(io);
        @memcpy(self.status.contacts[0..contacts.len], contacts);
        self.status.contacts_len = @intCast(contacts.len);
        self.mutex.unlock(io);
    }

    pub fn finish(self: *Control, io: Io, failure: ?anyerror) void {
        self.mutex.lockUncancelable(io);
        self.status.phase = if (failure == null) .stopped else .failed;
        self.status.error_name = if (failure) |err| @errorName(err) else "";
        self.mutex.unlock(io);
        self.ready.set(io);
    }

    pub fn stop(self: *Control, io: Io) void {
        self.stop_requested.store(true, .release);
        self.mutex.lockUncancelable(io);
        if (self.status.phase == .starting or self.status.phase == .listening)
            self.status.phase = .stopping;
        self.mutex.unlock(io);
    }

    pub fn snapshot(self: *Control, io: Io) Status {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.status;
    }
};

test "DHT listener state: failure and successful stop preserve coherent historical binding" {
    const io = testing_io;
    var control: Control = .{};
    control.status.cache_enabled = true;
    control.status.phase = .starting;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(3000) };
    control.started(io, address, @splat(2));
    control.publish(io, .{ .received = 7 });
    control.stop(io);
    try std.testing.expectEqual(Phase.stopping, control.snapshot(io).phase);
    control.finish(io, error.InputOutput);
    const failed = control.snapshot(io);
    try std.testing.expectEqual(Phase.failed, failed.phase);
    try std.testing.expectEqualStrings("InputOutput", failed.error_name);
    try std.testing.expectEqual(@as(u64, 7), failed.traffic.received);
    control.stop(io);
    try std.testing.expectEqual(Phase.failed, control.snapshot(io).phase);
    control.finish(io, null);
    const stopped = control.snapshot(io);
    try std.testing.expectEqual(Phase.stopped, stopped.phase);
    try std.testing.expectEqualStrings("", stopped.error_name);
    try std.testing.expect(stopped.bound_address.?.eql(&address));
    try std.testing.expect(stopped.cache_enabled);
}
