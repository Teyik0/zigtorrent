const std = @import("std");
const keys = @import("keys.zig");
const client = @import("client.zig");
const server = @import("server.zig");
const identity_module = @import("identity.zig");

pub const Workspace = client.Workspace;
pub const Feed = client.Feed;
pub const Input = struct { bytes: []const u8, now_ms: u64 };
pub const State = enum { connecting, connected, closing, closed, failed };
pub const Options = union(enum) { client: client.Options, server: server.Options };

pub const Connection = union(enum) {
    client: client.Client,
    server: server.Server,

    pub fn init(storage: *Workspace, options: Options) !Connection {
        return switch (options) {
            .client => |value| .{ .client = try client.Client.init(storage, value) },
            .server => |value| .{ .server = try server.Server.init(storage, value) },
        };
    }

    pub fn state(self: *const Connection) State {
        return switch (self.*) {
            inline else => |*peer| switch (peer.state) {
                .connected => .connected,
                .closing => .closing,
                .closed => .closed,
                .failed => .failed,
                else => .connecting,
            },
        };
    }

    pub fn failure(self: *const Connection) ?anyerror {
        return switch (self.*) {
            inline else => |*peer| peer.failure,
        };
    }

    pub fn workspace(self: *const Connection) *const Workspace {
        return switch (self.*) {
            inline else => |*peer| peer.workspace,
        };
    }

    pub fn identity(self: *const Connection) *const identity_module.Identity {
        return switch (self.*) {
            inline else => |*peer| peer.local_identity,
        };
    }

    pub fn poll(self: *Connection, now_ms: u64, output: []u8) !?[]const u8 {
        try self.check_alias(output);
        return switch (self.*) {
            inline else => |*peer| peer.poll(now_ms, output),
        };
    }

    pub fn receive(self: *Connection, input: Input) !Feed {
        try self.check_alias(input.bytes);
        return switch (self.*) {
            inline else => |*peer| peer.receive(.{
                .bytes = input.bytes,
                .now_ms = input.now_ms,
            }),
        };
    }

    pub fn write_application(self: *Connection, input: Input, output: []u8) ![]const u8 {
        try self.check_alias(input.bytes);
        try self.check_alias(output);
        return switch (self.*) {
            inline else => |*peer| peer.write_application(.{
                .bytes = input.bytes,
                .now_ms = input.now_ms,
            }, output),
        };
    }

    pub fn release(self: *Connection) !void {
        return switch (self.*) {
            inline else => |*peer| peer.release(),
        };
    }

    pub fn close(self: *Connection, now_ms: u64, output: []u8) ![]const u8 {
        try self.check_alias(output);
        return switch (self.*) {
            inline else => |*peer| peer.close(now_ms, output),
        };
    }

    pub fn tick(self: *Connection, now_ms: u64) !void {
        return switch (self.*) {
            inline else => |*peer| peer.tick(now_ms),
        };
    }

    fn check_alias(self: *const Connection, bytes: []const u8) !void {
        if (self.failure()) |previous| return previous;
        if (self.state() == .closed) return error.DtlsClosed;
        if (keys.overlap(bytes, std.mem.asBytes(self))) return error.DtlsAliasedBuffer;
    }

    pub fn cancel(self: *Connection) void {
        switch (self.*) {
            inline else => |*peer| peer.cancel(),
        }
    }
};
