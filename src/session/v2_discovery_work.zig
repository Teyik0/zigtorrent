const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const accounting = @import("../tracker/download_accounting.zig");
const discovery = @import("discovery.zig");
const lifecycle = @import("../tracker/download_lifecycle.zig");
const tracker_monitor = @import("../tracker/monitor.zig");
const tiers = @import("../tracker/tiers.zig");
const peer_inbox = @import("peer_inbox.zig");

fn forward_replayed(io: Io, inbox: *peer_inbox.Inbox, peers: []const Io.net.IpAddress) !void {
    for (peers) |peer| inbox.push(io, peer) catch |err| switch (err) {
        error.TooManyPeers => return,
        else => return err,
    };
}

pub const MirrorBuffers = struct {
    sources: *discovery.Workspace,
    tracking: *lifecycle.Workspace,
};

pub const Swarm = struct {
    source: discovery.Source = undefined,
    tracking: lifecycle.Service = undefined,
    monitor: tracker_monitor.Monitor = .{},
    context: discovery.Context = undefined,
    peer_cursor: usize = 0,
    future: ?Io.Future(void) = null,
    active: bool = false,

    pub fn mirror(
        self: *Swarm,
        primary: *const discovery.Source,
        context: discovery.Context,
        buffers: MirrorBuffers,
    ) !void {
        std.debug.assert(!self.active);
        if (primary.trackers_len == 0) return;
        const service = primary.tracking orelse return error.InvalidDiscoveryState;
        const catalog = try primary_catalog(primary);
        in_place.assign_defaults(lifecycle.Workspace, buffers.tracking);
        self.monitor = .{};
        self.source = try discovery.Source.init_catalog(
            catalog,
            buffers.sources,
            primary.tls_root_der,
        );
        try self.source.set_network(primary.network);
        self.source.peer_inbox = primary.peer_inbox;
        self.source.private_torrent = primary.private_torrent;
        self.source.tracker_exchange = primary.tracker_exchange;
        self.tracking = service.*;
        self.tracking.workspace = buffers.tracking;
        self.tracking.info_hash = context.info_hash;
        self.tracking.monitor = &self.monitor;
        self.tracking.alert_sink = null;
        self.source.tracking = &self.tracking;
        self.context = context;
        self.peer_cursor = 0;
        self.future = null;
        self.active = true;
    }

    pub fn leave_to_seed(
        self: *Swarm,
        io: Io,
        seed: accounting.Seed,
        completion: *accounting.Completion,
    ) void {
        if (!self.active) return;
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.tracking.leave_to_seed(seed, completion);
        self.source.deinit(io);
        self.active = false;
    }

    pub fn stop(self: *Swarm, io: Io) void {
        if (!self.active) return;
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.tracking.stop();
        self.source.deinit(io);
        self.active = false;
    }

    fn start_tracking(self: *Swarm) !void {
        if (self.future != null) return;
        self.future = try self.tracking.start();
    }

    fn take_address(self: *Swarm) ?Io.net.IpAddress {
        const peers = self.source.peers();
        if (self.peer_cursor >= peers.len) return null;
        const address = peers[self.peer_cursor];
        self.peer_cursor += 1;
        return address;
    }

    fn replay(self: *Swarm, io: Io, deadline_ms: i64) !void {
        const pending = try pending_trackers(
            self.source.trackers_len,
            self.source.queried_trackers,
            0,
        );
        if (pending != 0) {
            var context = self.context;
            context.deadline_ms = deadline_ms;
            const previous_len = self.source.peers_len;
            try self.source.replay_trackers(io, context, pending);
            if (self.source.peer_inbox) |inbox| {
                try forward_replayed(io, inbox, self.source.peers()[previous_len..]);
            }
        }
        try self.start_tracking();
    }
};

fn primary_catalog(primary: *const discovery.Source) !tiers.Catalog {
    var catalog: tiers.Catalog = .{};
    for (0..primary.trackers_len) |index| {
        const url = primary.tracker_url_at(index) orelse return error.InvalidDiscoveryState;
        const tier = primary.tracker_tier_at(index) orelse return error.InvalidDiscoveryState;
        if (!try catalog.append_new_fitting(url, tier)) break;
    }
    return catalog;
}

pub const Next = union(enum) { address: Io.net.IpAddress, waiting, exhausted };

pub const Work = struct {
    source: *discovery.Source,
    context: discovery.Context,
    tracker_mask: discovery.TrackerMask,
    replay_required: bool,
    announce_initial: bool = false,
    started: bool = false,
    future: ?Io.Future(void) = null,
    preparation: ?Io.Future(anyerror!void) = null,
    preparation_ended: std.atomic.Value(bool) = .init(false),
    known_len: usize = 0,
    peer_cursor: usize = 0,
    preferred: ?Io.net.IpAddress = null,
    policy: ?*@import("file_policy.zig").Controller = null,
    mirrored: ?*Swarm = null,

    pub fn pending_addresses(self: *const Work) []const Io.net.IpAddress {
        const peers = self.available_peers();
        return peers[@min(self.peer_cursor, peers.len)..];
    }

    fn available_peers(self: *const Work) []const Io.net.IpAddress {
        if (self.preparation == null) return self.source.peers();
        return self.source.workspace.peers[0..self.known_len];
    }

    pub fn start(self: *Work, io: Io, deadline_ms: i64) !void {
        if (self.preparing()) return;
        try self.join_preparation(io);
        if (self.started) return;
        self.source.admit_literals();
        self.known_len = self.source.peers_len;
        self.context.announce_only = self.source.peer_inbox != null;
        self.preparation_ended.store(false, .release);
        self.preparation = try io.concurrent(prepare_cached, .{ self, io, deadline_ms });
    }

    fn preparing(self: *const Work) bool {
        return self.preparation != null and !self.preparation_ended.load(.acquire);
    }

    fn prepare_cached(self: *Work, io: Io, deadline_ms: i64) anyerror!void {
        defer self.preparation_ended.store(true, .release);
        self.prepare_inner(io, deadline_ms) catch |err| {
            if (err != error.Canceled and discovery.scope(err) == .transfer) {
                if (self.policy) |policy| policy.report_external_failure(io, err);
            }
            return err;
        };
    }

    pub fn finish_cached(self: *Work, io: Io, result: anyerror!void) !void {
        const primary: ?anyerror = if (result) |_| null else |err| err;
        var background: ?anyerror = null;
        if (self.preparation) |*task| {
            const prepared = task.cancel(io);
            self.preparation = null;
            if (prepared) |_| {} else |err| background = err;
        }
        if (primary) |err| if (err != error.Canceled) return err;
        if (background) |err| {
            if (err != error.Canceled and discovery.scope(err) == .transfer) return err;
        }
        if (primary) |err| return err;
    }

    fn join_preparation(self: *Work, io: Io) !void {
        if (self.preparation) |*task| {
            const result = task.await(io);
            self.preparation = null;
            result catch |err| if (discovery.scope(err) == .transfer) return err;
        }
    }

    pub fn next_address(self: *Work, io: Io, deadline_ms: i64) !Next {
        if (self.preparing()) return self.next_known() orelse .waiting;
        try self.join_preparation(io);
        var context = self.context;
        context.announce_only = false;
        context.deadline_ms = deadline_ms;
        while (true) {
            if (self.next_known()) |known| return known;
            if (self.mirrored) |other| if (other.take_address()) |address|
                return .{ .address = address };
            if (try self.next_batch(io, context)) |batch| {
                self.peer_cursor = batch.start;
                continue;
            }
            if (self.source.waits_for_peers()) return .waiting;
            const other = self.mirrored orelse return .exhausted;
            var mirrored_context = other.context;
            mirrored_context.announce_only = false;
            mirrored_context.deadline_ms = deadline_ms;
            _ = try other.source.adopt_exchanged(io);
            const found = other.source.next_available_batch(io, mirrored_context) catch |err| {
                if (err == error.Canceled or discovery.scope(err) == .transfer) return err;
                return .exhausted;
            };
            const batch = found orelse return .exhausted;
            other.peer_cursor = batch.start;
        }
    }

    fn next_known(self: *Work) ?Next {
        const pending = self.pending_addresses();
        if (pending.len == 0) return null;
        self.peer_cursor += 1;
        return .{ .address = pending[0] };
    }

    fn next_batch(self: *Work, io: Io, context: discovery.Context) !?discovery.Batch {
        _ = try self.source.adopt_exchanged(io);
        return self.source.poll_batch(io, context);
    }

    pub fn maintain(self: *Work) !void {
        if (self.preparation != null) return;
        if (self.started) return;
        if (self.announce_initial) {
            const service = self.source.tracking orelse return;
            const now_ms = Io.Clock.awake.now(service.io).toMilliseconds();
            const deadline_ms = try @import("transfer_deadline.zig").finish_ms(.{
                .now_ms = now_ms,
                .timeout_ms = self.context.operation_timeout_ms,
            });
            return self.start(service.io, deadline_ms);
        }
        if (self.source.tracking) |tracking| self.future = try tracking.start();
        if (self.mirrored) |other| try other.start_tracking();
        self.started = self.future != null;
    }

    pub fn prepare(self: *Work, io: Io, deadline_ms: i64) !void {
        try self.join_preparation(io);
        return self.prepare_inner(io, deadline_ms);
    }

    fn prepare_inner(self: *Work, io: Io, deadline_ms: i64) !void {
        if (self.started) return;
        try self.source.start_peer_refresh(
            io,
            self.context,
            if (self.policy) |policy| &policy.deadline_ms else null,
        );
        const replay = if (self.replay_required) self.tracker_mask else 0;
        const pending = try pending_trackers(
            self.source.trackers_len,
            self.source.queried_trackers,
            replay,
        );
        if (pending != 0) {
            var context = self.context;
            context.deadline_ms = deadline_ms;
            const previous_len = self.source.peers_len;
            try self.source.replay_trackers(io, context, pending);
            if (self.source.peer_inbox) |inbox| {
                try forward_replayed(io, inbox, self.source.peers()[previous_len..]);
            }
        }
        if (self.source.tracking) |tracking| self.future = try tracking.start();
        if (self.mirrored) |other| try other.replay(io, deadline_ms);
        self.started = true;
    }

    pub fn stop(self: *Work, io: Io) void {
        if (self.preparation) |*task| _ = task.cancel(io) catch {};
        self.preparation = null;
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.source.stop_peer_refresh(io);
        if (self.mirrored) |other| {
            if (other.future) |*future| future.cancel(io);
            other.future = null;
        }
    }
};

fn pending_trackers(
    count: usize,
    queried: discovery.TrackerMask,
    replay: discovery.TrackerMask,
) !discovery.TrackerMask {
    if (count > discovery.trackers_max) return error.InvalidDiscoveryState;
    const allowed = discovery.trackers_below(count);
    if ((queried | replay) & ~allowed != 0) return error.InvalidDiscoveryState;
    return replay | (allowed & ~queried);
}

test "v2 discovery work: explicit peer still activates trackers without replaying active records" {
    try std.testing.expectEqual(@as(discovery.TrackerMask, 7), try pending_trackers(3, 0, 0));
    try std.testing.expectEqual(@as(discovery.TrackerMask, 6), try pending_trackers(3, 1, 0));
    try std.testing.expectEqual(@as(discovery.TrackerMask, 0), try pending_trackers(3, 7, 0));
    try std.testing.expectEqual(@as(discovery.TrackerMask, 2), try pending_trackers(3, 7, 2));
    try std.testing.expectEqual(@as(discovery.TrackerMask, 0), try pending_trackers(0, 0, 0));
    const count = discovery.trackers_max;
    const queried = discovery.trackers_below(count - 1);
    const last = discovery.trackers_below(count) & ~queried;
    try std.testing.expectEqual(last, try pending_trackers(count, queried, 0));
    try std.testing.expectError(error.InvalidDiscoveryState, pending_trackers(count + 1, 0, 0));
    try std.testing.expectError(error.InvalidDiscoveryState, pending_trackers(0, 1, 0));
    try std.testing.expectError(error.InvalidDiscoveryState, pending_trackers(1, 0, 2));
}

test "v2 discovery work: a hybrid mirror keeps the first trackers within the URL budget" {
    const url_bytes_max = @import("../tracker/url.zig").url_bytes_max;
    const workspace = try std.testing.allocator.create(discovery.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const urls = try std.testing.allocator.create([20][url_bytes_max]u8);
    defer std.testing.allocator.destroy(urls);
    for (urls, 0..) |*url, index| {
        @memset(url, 'a');
        url[0] = 'a' + @as(u8, @intCast(index));
        workspace.tracker_urls[index] = url;
        workspace.tracker_tiers[index] = @intCast(index);
    }
    const primary: discovery.Source = .{ .workspace = workspace, .trackers_len = urls.len };
    const catalog = try primary_catalog(&primary);
    try std.testing.expectEqual(tiers.urls_bytes_max / url_bytes_max, catalog.len);
    for (catalog.entries[0..catalog.len], 0..) |entry, index| {
        try std.testing.expectEqualStrings(&urls[index], entry.url);
        try std.testing.expectEqual(index, entry.tier);
    }
}

test "v2 discovery work: absent tracker service stays offline during local completion" {
    var source: discovery.Source = undefined;
    source.tracking = null;
    var work: Work = .{
        .source = &source,
        .context = undefined,
        .tracker_mask = 0,
        .replay_required = true,
    };
    try work.maintain();
    try std.testing.expect(!work.started);
    try std.testing.expect(work.future == null);
}

test "v2 discovery work: cached catalogue with unqueried trackers starts no task" {
    const monitor_module = @import("../tracker/monitor.zig");
    const progress_module = @import("progress.zig");
    const workspace = try std.testing.allocator.create(lifecycle.Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var service: lifecycle.Service = .{
        .io = testing_io,
        .workspace = workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 0,
        .timeout_ms = 1000,
    };
    var source: discovery.Source = undefined;
    source.tracking = &service;
    var work: Work = .{
        .source = &source,
        .context = undefined,
        .tracker_mask = 1,
        .replay_required = true,
    };
    try work.maintain();
    try std.testing.expect(!work.started);
    try std.testing.expect(work.future == null);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().announces);
}

test "v2 discovery work: cached data candidates are consumed once without requiring metadata" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(discovery.Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.peers[0] = .{ .ip4 = .loopback(1234) };
    workspace.peers[1] = .{ .ip4 = .loopback(1235) };
    var source: discovery.Source = .{ .workspace = workspace, .peers_len = 2 };
    var work: Work = .{
        .source = &source,
        .tracker_mask = 0,
        .replay_required = true,
        .context = .{
            .info_hash = @splat(1),
            .peer_id = @splat(2),
            .key = 3,
            .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 1000,
            .operation_timeout_ms = 1000,
        },
    };
    const first = (try work.next_address(io, work.context.deadline_ms)).address;
    try std.testing.expectEqual(@as(u16, 1234), first.getPort());
    const second = (try work.next_address(io, work.context.deadline_ms)).address;
    try std.testing.expectEqual(@as(u16, 1235), second.getPort());
    try std.testing.expectEqual(.exhausted, try work.next_address(io, work.context.deadline_ms));
    try std.testing.expectEqual(@as(usize, 2), work.peer_cursor);
}

const FailedPreparation = struct {
    entered: Io.Event = .unset,

    fn run(self: *FailedPreparation, io: Io) anyerror!void {
        self.entered.set(io);
        return error.NoSpaceLeft;
    }
};

test "v2 discovery work: cached preparation joins and preserves fatal error precedence" {
    const io = testing_io;
    for ([_]?anyerror{ null, error.Canceled, error.HashMismatch }, 0..) |primary, index| {
        var failure: FailedPreparation = .{};
        var work: Work = .{
            .source = undefined,
            .context = undefined,
            .tracker_mask = 0,
            .replay_required = true,
        };
        work.preparation = try io.concurrent(FailedPreparation.run, .{ &failure, io });
        try failure.entered.wait(io);
        const result: anyerror!void = if (primary) |err| err else {};
        try std.testing.expectError(if (index == 2)
            error.HashMismatch
        else
            error.NoSpaceLeft, work.finish_cached(io, result));
        try std.testing.expect(work.preparation == null);
    }
}

const EndlessPreparation = struct {
    entered: Io.Event = .unset,
    answered: Io.Event = .unset,

    fn run(self: *EndlessPreparation, io: Io) anyerror!void {
        self.entered.set(io);
        try self.answered.wait(io);
    }
};

test "v2 discovery work: a cancel that comes while the trackers are awaited is returned" {
    const io = testing_io;
    var endless: EndlessPreparation = .{};
    var work: Work = .{
        .source = undefined,
        .context = undefined,
        .tracker_mask = 0,
        .replay_required = true,
    };
    work.preparation = try io.concurrent(EndlessPreparation.run, .{ &endless, io });
    var joining = try io.concurrent(Work.join_preparation, .{ &work, io });
    defer joining.cancel(io) catch {};
    try endless.entered.wait(io);
    try std.testing.expectError(error.Canceled, joining.cancel(io));
    try std.testing.expect(work.preparation == null);
}

test "v2 discovery work: pending addresses exclude consumed peers and active preparation" {
    const workspace = try std.testing.allocator.create(discovery.Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.peers[0] = .{ .ip4 = .loopback(1) };
    workspace.peers[1] = .{ .ip6 = .loopback(2) };
    var source: discovery.Source = .{ .workspace = workspace, .peers_len = 2 };
    var work: Work = .{
        .source = &source,
        .context = undefined,
        .tracker_mask = 0,
        .replay_required = false,
        .peer_cursor = 1,
    };
    try std.testing.expectEqual(@as(usize, 1), work.pending_addresses().len);
    try std.testing.expect(work.pending_addresses()[0].eql(&workspace.peers[1]));
    work.preparation = .{ .any_future = null, .result = {} };
    try std.testing.expectEqual(@as(usize, 0), work.pending_addresses().len);
    work.preparation = null;
    work.peer_cursor = 5;
    try std.testing.expectEqual(@as(usize, 0), work.pending_addresses().len);
}
