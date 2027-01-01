const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;

pub const Mode = enum { shared, exclusive };

const byte_locks_mandatory = builtin.os.tag == .windows;
pub const convertible = !byte_locks_mandatory;
const claim_offset_bytes: u64 = 1 << 62;
const claim_length_bytes: u64 = 1;

fn open_options(options: Io.Dir.OpenFileOptions, mode: Mode) Io.Dir.OpenFileOptions {
    var result = options;
    result.lock = if (byte_locks_mandatory) .none else lock_of(mode);
    result.lock_nonblocking = true;
    return result;
}

pub const Created = struct { file: Io.File, granted: bool };

pub fn open(
    io: Io,
    dir: Io.Dir,
    name: []const u8,
    options: Io.Dir.OpenFileOptions,
    mode: Mode,
) !Io.File {
    const file = try dir.openFile(io, name, open_options(options, mode));
    errdefer file.close(io);
    try claim(file, mode);
    return file;
}

pub fn create(
    io: Io,
    dir: Io.Dir,
    name: []const u8,
    options: Io.Dir.CreateFileOptions,
) !Io.File {
    const created = try create_contended(io, dir, name, options);
    if (created.granted) return created.file;
    created.file.close(io);
    return error.WouldBlock;
}

pub fn create_contended(
    io: Io,
    dir: Io.Dir,
    name: []const u8,
    options: Io.Dir.CreateFileOptions,
) !Created {
    const file = try dir.createFile(io, name, options);
    errdefer file.close(io);
    try claim(file, .exclusive);
    return .{ .file = file, .granted = !convertible or try file.tryLock(io, .exclusive) };
}

pub fn convert(io: Io, file: Io.File, mode: Mode) !void {
    if (!convertible) return;
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    if (!try file.tryLock(io, lock_of(mode))) return error.WouldBlock;
}

pub fn release(io: Io, file: Io.File) void {
    if (convertible) file.unlock(io);
}

fn lock_of(mode: Mode) Io.File.Lock {
    return switch (mode) {
        .shared => .shared,
        .exclusive => .exclusive,
    };
}

fn claim(file: Io.File, mode: Mode) !void {
    if (!byte_locks_mandatory) return;
    const windows = std.os.windows;
    var status_block: windows.IO_STATUS_BLOCK = undefined;
    const offset: windows.LARGE_INTEGER = @intCast(claim_offset_bytes);
    const length: windows.LARGE_INTEGER = @intCast(claim_length_bytes);
    const status = windows.ntdll.NtLockFile(
        file.handle,
        null,
        null,
        null,
        &status_block,
        &offset,
        &length,
        null,
        .fromBool(true),
        .fromBool(mode == .exclusive),
    );
    return switch (status) {
        .SUCCESS => {},
        .LOCK_NOT_GRANTED, .FILE_LOCK_CONFLICT => error.WouldBlock,
        .INSUFFICIENT_RESOURCES => error.SystemResources,
        .ACCESS_DENIED => error.AccessDenied,
        .NOT_SUPPORTED, .INVALID_DEVICE_REQUEST => error.FileLocksUnsupported,
        else => error.LockViolation,
    };
}

test "file lock: an exclusive claim refuses a second claim and leaves the data readable" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const owner = try create(io, temporary.dir, "data", .{ .read = true });
    defer owner.close(io);
    try owner.writePositionalAll(io, "payload", 0);
    try std.testing.expectError(
        error.WouldBlock,
        open(io, temporary.dir, "data", .{ .mode = .read_write }, .exclusive),
    );
    try std.testing.expectError(
        error.WouldBlock,
        open(io, temporary.dir, "data", .{ .mode = .read_only }, .shared),
    );
    const reader = try temporary.dir.openFile(io, "data", .{ .mode = .read_only });
    defer reader.close(io);
    var bytes: [7]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 7), try reader.readPositionalAll(io, &bytes, 0));
    try std.testing.expectEqualStrings("payload", &bytes);
}

test "file lock: shared claims coexist and the claim ends with its handle" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const created = try create(io, temporary.dir, "data", .{});
    created.close(io);
    const first = try open(io, temporary.dir, "data", .{ .mode = .read_only }, .shared);
    const second = try open(io, temporary.dir, "data", .{ .mode = .read_only }, .shared);
    second.close(io);
    first.close(io);
    const writer = try open(io, temporary.dir, "data", .{ .mode = .read_write }, .exclusive);
    writer.close(io);
}

test "file lock: a claim converts in place and a held file refuses the exclusive claim" {
    if (!convertible) return error.SkipZigTest;
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const owner = try create(io, temporary.dir, "data", .{ .read = true });
    defer owner.close(io);
    try convert(io, owner, .shared);
    const reader = try open(io, temporary.dir, "data", .{ .mode = .read_only }, .shared);
    try std.testing.expectError(error.WouldBlock, convert(io, owner, .exclusive));
    reader.close(io);
    try convert(io, owner, .exclusive);
    try std.testing.expectError(
        error.WouldBlock,
        open(io, temporary.dir, "data", .{ .mode = .read_only }, .shared),
    );
    release(io, owner);
    const taker = try open(io, temporary.dir, "data", .{ .mode = .read_write }, .exclusive);
    taker.close(io);
}
