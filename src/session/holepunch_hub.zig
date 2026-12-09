const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const pex = @import("../peer/pex.zig");
const holepunch = @import("../peer/holepunch/root.zig");

const driver_module = holepunch.driver;
const Driver = driver_module.Driver;

pub const Action = driver_module.Action;
pub const local_id: u8 = 4;
pub const sends_per_flush_max = 4;

pub const Dial = struct {
    address: Io.net.IpAddress,
    deadline_ms: u64,
    role: driver_module.Role,
};

pub const Hub = struct {
    mutex: Io.Mutex = .init,
    enabled: bool = false,
    driver: Driver = .{},
    queue: [driver_module.actions_max]Action = undefined,
    queue_len: usize = 0,
    dials: [driver_module.attempts_max]?Dial = @splat(null),

    pub fn reset(self: *Hub, enabled: bool, options: driver_module.Options) void {
        self.mutex = .init;
        self.enabled = enabled;
        self.queue_len = 0;
        self.dials = @splat(null);
        if (enabled) self.driver.init(options);
    }

    pub fn connected(self: *Hub, io: Io, worker: u8, address: Io.net.IpAddress) void {
        if (!self.enabled) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_peer_disconnected(worker);
        self.driver.on_peer_connected(worker, address) catch {};
    }

    pub fn handshake(self: *Hub, io: Io, worker: u8, extension_id: u8) void {
        if (!self.enabled) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_extension_handshake(worker, extension_id) catch {};
    }

    pub fn exchange(self: *Hub, io: Io, worker: u8, exchanged: pex.Message) void {
        if (!self.enabled) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (exchanged.added) |contacts| for (0..contacts.count()) |index| {
            const peer = contacts.get(index) catch continue;
            self.driver.on_pex_peer(worker, peer.address, peer.flags) catch {};
        };
        for (exchanged.dropped) |contacts| for (0..contacts.count()) |index| {
            const peer = contacts.get(index) catch continue;
            self.driver.on_pex_dropped(worker, peer.address);
        };
    }

    pub fn message(self: *Hub, io: Io, worker: u8, payload: []const u8) void {
        if (!self.enabled) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_extension_message(worker, payload, now_ms(io)) catch {};
        self.drain(io);
    }

    pub fn connect_failed(self: *Hub, io: Io, address: Io.net.IpAddress) void {
        if (!self.enabled) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        _ = self.driver.on_connect_failed(address, now_ms(io)) catch {};
    }

    pub fn dial_finished(self: *Hub, io: Io, address: Io.net.IpAddress) void {
        if (!self.enabled) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_dial_finished(address);
    }

    pub fn disconnected(self: *Hub, io: Io, worker: u8) void {
        if (!self.enabled) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_peer_disconnected(worker);
        var kept: usize = 0;
        for (self.queue[0..self.queue_len]) |action| {
            if (action.send.peer_id == worker) continue;
            self.queue[kept] = action;
            kept += 1;
        }
        self.queue_len = kept;
    }

    pub fn take_sends(self: *Hub, io: Io, worker: u8, output: []Action) []Action {
        if (!self.enabled) return output[0..0];
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.drain(io);
        var count: usize = 0;
        var kept: usize = 0;
        for (self.queue[0..self.queue_len]) |action| {
            if (action.send.peer_id == worker and count < output.len) {
                output[count] = action;
                count += 1;
                continue;
            }
            self.queue[kept] = action;
            kept += 1;
        }
        self.queue_len = kept;
        return output[0..count];
    }

    pub fn take_dial(self: *Hub, io: Io) ?Dial {
        if (!self.enabled) return null;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.drain(io);
        for (&self.dials) |*slot| {
            const dial = slot.* orelse continue;
            slot.* = null;
            return dial;
        }
        return null;
    }

    fn drain(self: *Hub, io: Io) void {
        self.driver.tick(now_ms(io));
        var actions: [driver_module.actions_max]Action = undefined;
        for (self.driver.poll(&actions)) |action| switch (action) {
            .send => self.queue_send(action),
            .dial => |dial| self.queue_dial(dial),
            .failed => {},
        };
    }

    fn queue_send(self: *Hub, action: Action) void {
        if (self.queue_len == self.queue.len) return;
        self.queue[self.queue_len] = action;
        self.queue_len += 1;
    }

    fn queue_dial(self: *Hub, dial: Action.Dial) void {
        for (&self.dials) |*slot| {
            if (slot.* != null) continue;
            slot.* = .{
                .address = dial.endpoint,
                .deadline_ms = dial.deadline_ms,
                .role = dial.role,
            };
            return;
        }
        self.driver.on_dial_finished(dial.endpoint);
    }
};

fn now_ms(io: Io) u64 {
    return @intCast(@max(Io.Clock.awake.now(io).toMilliseconds(), 0));
}

test "holepunch hub: relay connect message becomes a dial and stale sends drop on disconnect" {
    const io = testing_io;
    const hub = try std.testing.allocator.create(Hub);
    defer std.testing.allocator.destroy(hub);
    @import("../io/in_place.zig").assign_defaults(Hub, hub);
    hub.reset(true, .{ .accept_unsolicited_connect = true });
    const relay: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 6881 } };
    const target: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 2 }, .port = 6882 } };
    hub.connected(io, 3, relay);
    hub.handshake(io, 3, 9);
    var added = [_]pex.Peer{.{ .address = target, .flags = 0x0c }};
    var payload: [64]u8 = undefined;
    var nodes: [32]@import("../bencode.zig").Node = undefined;
    const encoded = try pex.encode(.{ .added = &added }, &payload);
    hub.exchange(io, 3, try pex.decode(encoded, &nodes, .{}));
    hub.connect_failed(io, target);
    var output: [sends_per_flush_max]Action = undefined;
    const sends = hub.take_sends(io, 3, &output);
    try std.testing.expectEqual(@as(usize, 1), sends.len);
    try std.testing.expectEqual(@as(u8, 9), sends[0].send.extension_id);
    try std.testing.expectEqual(holepunch.message.Kind.rendezvous, sends[0].send.message.kind);
    var reply: [holepunch.message.payload_bytes_max]u8 = undefined;
    const connect: holepunch.message.Message = .{ .kind = .connect, .endpoint = target };
    hub.message(io, 3, try holepunch.message.encode(connect, &reply));
    const dial = hub.take_dial(io) orelse return error.TestUnexpectedResult;
    try std.testing.expect(dial.address.eql(&target));
    try std.testing.expectEqual(driver_module.Role.initiator, dial.role);
    try std.testing.expect(hub.take_dial(io) == null);
    hub.disconnected(io, 3);
    try std.testing.expectEqual(@as(usize, 0), hub.take_sends(io, 3, &output).len);
}
