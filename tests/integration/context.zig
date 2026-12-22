const std = @import("std");
const process = @import("process.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");
const executable = @import("integration_options").executable;

pub const Context = struct {
    directory: std.testing.TmpDir,
    data: fixture.Fixture,
    executable_buffer: [std.fs.max_path_bytes]u8,
    executable_len: usize,
    stdout: [4096]u8 = undefined,
    stderr: [32768]u8 = undefined,

    pub fn init(self: *Context) !void {
        self.directory = std.testing.tmpDir(.{});
        errdefer self.directory.cleanup();
        self.data = fixture.Fixture.init();
        self.executable_len = try std.Io.Dir.cwd().realPathFile(
            std.testing.io,
            executable,
            &self.executable_buffer,
        );
        try self.write("data.torrent", self.data.torrent[0..self.data.torrent_len]);
    }

    pub fn deinit(self: *Context) void {
        self.directory.cleanup();
    }

    pub fn binary(self: *Context) []const u8 {
        return self.executable_buffer[0..self.executable_len];
    }

    pub fn write(self: *Context, path: []const u8, bytes: []const u8) !void {
        try self.directory.dir.writeFile(std.testing.io, .{ .sub_path = path, .data = bytes });
    }

    pub fn invoke(self: *Context, args: []const []const u8) !process.Result {
        var argv: [16][]const u8 = undefined;
        if (args.len >= argv.len) return error.TooManyArguments;
        argv[0] = self.binary();
        @memcpy(argv[1..][0..args.len], args);
        return process.run(std.testing.io, .{
            .argv = argv[0 .. args.len + 1],
            .cwd = .{ .dir = self.directory.dir },
            .timeout_ms = 10000,
        }, &self.stdout, &self.stderr);
    }

    pub fn spawn(self: *Context, args: []const []const u8) !std.process.Child {
        var argv: [16][]const u8 = undefined;
        if (args.len >= argv.len) return error.TooManyArguments;
        argv[0] = self.binary();
        @memcpy(argv[1..][0..args.len], args);
        return std.process.spawn(std.testing.io, .{
            .argv = argv[0 .. args.len + 1],
            .cwd = .{ .dir = self.directory.dir },
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .pipe,
        });
    }

    pub fn expect_file(self: *Context, path: []const u8, expected: []const u8) !void {
        var bytes: [fixture.data_len + 128]u8 = undefined;
        const actual = try self.directory.dir.readFile(std.testing.io, path, &bytes);
        try std.testing.expectEqualSlices(u8, expected, actual);
    }
};

pub fn expect_result(result: process.Result, expected: ?[]const u8) !void {
    switch (result.term) {
        .exited => |code| if ((code == 0) != (expected == null)) {
            std.debug.print("exit code {d}, stderr: {s}\n", .{ code, result.stderr });
            return error.TestUnexpectedResult;
        },
        else => return error.UnexpectedTermination,
    }
    if (expected) |text| {
        if (std.mem.indexOf(u8, result.stderr, text) == null) {
            std.debug.print("expected {s} in stderr: {s}\n", .{ text, result.stderr });
            return error.TestUnexpectedResult;
        }
    }
}

pub const transfer_ms = if (@import("builtin").os.tag == .windows) "9000" else "3000";

const ready_ms_max = 15000;

pub fn ready(child: *std.process.Child, buffer: []u8) !std.Io.net.IpAddress {
    var length: usize = 0;
    const arguments = .{ child.stdout.?, buffer, &length };
    try network.bounded(std.testing.io, read_line, arguments, ready_ms_max);
    const line = buffer[0..length];
    if (!std.mem.startsWith(u8, line, "listening: ")) return error.NotReady;
    return std.Io.net.IpAddress.parseLiteral(line[11..]);
}

fn read_line(file: std.Io.File, buffer: []u8, length: *usize) !void {
    while (length.* < buffer.len) {
        const count = try file.readStreaming(std.testing.io, &.{buffer[length.*..][0..1]});
        if (count == 0) return error.EndOfStream;
        if (buffer[length.*] == '\n') return;
        length.* += count;
    }
    return error.OutputTooLarge;
}
