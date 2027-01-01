const std = @import("std");
const Io = std.Io;
const job_pool = @import("../io/job_pool.zig");
const seed = @import("seed.zig");
const v2_seed = @import("v2_seed.zig");
const seed_server = @import("seed_server.zig");
const seed_handoff = @import("seed_handoff.zig");
const progress_module = @import("progress.zig");

pub const Reclaim = struct {
    context: *anyopaque,
    run: *const fn (context: *anyopaque, io: Io, stash: ?*seed_handoff.Stash) void,
};

const head_alignment = 64;

pub const Host = struct {
    phase: enum(u8) { empty, adopted, serving } align(head_alignment) = .empty,
    version: enum(u8) { v1, v2 } align(head_alignment) = .v1,
    v1: seed.Hosted = undefined,
    v2: v2_seed.Hosted = undefined,
    completing: ?*progress_module.Progress align(head_alignment) = null,
    reclaim: ?Reclaim align(head_alignment) = null,

    pub fn reset(self: *Host, reclaim: ?Reclaim) void {
        self.phase = .empty;
        self.completing = null;
        self.reclaim = reclaim;
    }

    pub fn adopt_v1(
        self: *Host,
        session: seed.Session,
        completing: ?*progress_module.Progress,
    ) void {
        std.debug.assert(self.phase == .empty);
        self.v1.session = session;
        self.version = .v1;
        self.completing = completing;
        self.phase = .adopted;
    }

    pub fn adopt_v2(
        self: *Host,
        session: v2_seed.Session,
        completing: ?*progress_module.Progress,
    ) void {
        std.debug.assert(self.phase == .empty);
        self.v2.session = session;
        self.version = .v2;
        self.completing = completing;
        self.phase = .adopted;
    }

    pub fn abandon(self: *Host, io: Io) void {
        if (self.phase != .adopted) return;
        switch (self.version) {
            .v1 => self.v1.abandon(),
            .v2 => self.v2.abandon(),
        }
        self.close_handoff(io);
        self.phase = .empty;
    }

    pub fn open(self: *Host, io: Io) !void {
        std.debug.assert(self.phase == .adopted);
        errdefer self.abandon(io);
        switch (self.version) {
            .v1 => try self.v1.open(),
            .v2 => try self.v2.open(),
        }
        self.phase = .serving;
    }

    pub fn step(self: *Host, entry: ?*job_pool.Entry) !seed_server.Served {
        std.debug.assert(self.phase == .serving);
        return switch (self.version) {
            .v1 => self.v1.step(entry),
            .v2 => self.v2.step(entry),
        };
    }

    pub fn close(self: *Host, io: Io, served: anyerror!void) anyerror!void {
        std.debug.assert(self.phase == .serving);
        self.phase = .empty;
        defer self.close_handoff(io);
        switch (self.version) {
            .v1 => try self.v1.close(served),
            .v2 => try self.v2.close(served),
        }
        if (self.completing) |progress| progress.completed();
    }

    pub fn handoff_stash(self: *Host) ?*seed_handoff.Stash {
        return switch (self.version) {
            .v1 => self.v1.session.handoff,
            .v2 => self.v2.session.handoff,
        };
    }

    fn close_handoff(self: *Host, io: Io) void {
        if (self.handoff_stash()) |stash| stash.close_stored(io);
    }

    pub fn reclaim_memory(self: *Host, io: Io) void {
        const reclaim = self.reclaim orelse return;
        reclaim.run(reclaim.context, io, self.handoff_stash());
    }
};
