const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const Io = std.Io;

pub const Conduct = enum { locks_ours, creates_first };
pub const foreign_bytes = "theirs";

const readers_max = 8;
var conduct: Conduct = .locks_ours;
var readers: [readers_max]?Io.File = @splat(null);
pub var met: std.atomic.Value(usize) = .init(0);

pub fn attach(vtable: *Io.VTable, chosen: Conduct) void {
    conduct = chosen;
    readers = @splat(null);
    met.store(0, .release);
    vtable.dirCreateFile = create;
}

pub fn leave() void {
    for (&readers) |*reader| {
        if (reader.*) |file| file.close(testing_io);
        reader.* = null;
    }
}

fn create(
    userdata: ?*anyopaque,
    dir: Io.Dir,
    name: []const u8,
    options: Io.Dir.CreateFileOptions,
) Io.File.OpenError!Io.File {
    if (conduct == .creates_first) try create_foreign(dir, name);
    var unlocked = options;
    unlocked.lock = .none;
    const file = try testing_io.vtable.dirCreateFile(userdata, dir, name, unlocked);
    errdefer file.close(testing_io);
    if (name[0] != '.') try hold(dir, name);
    if (options.lock == .none) return file;
    if (!(file.tryLock(testing_io, options.lock) catch return error.Unexpected))
        return error.WouldBlock;
    return file;
}

fn create_foreign(dir: Io.Dir, name: []const u8) Io.File.OpenError!void {
    const file = try dir.createFile(testing_io, name, .{ .exclusive = true });
    defer file.close(testing_io);
    file.writePositionalAll(testing_io, foreign_bytes, 0) catch return error.Unexpected;
}

fn hold(dir: Io.Dir, name: []const u8) Io.File.OpenError!void {
    const index = met.load(.acquire);
    if (index == readers.len) return error.SystemResources;
    readers[index] = try dir.openFile(testing_io, name, .{
        .mode = .read_only,
        .lock = .shared,
        .lock_nonblocking = true,
    });
    met.store(index + 1, .release);
}
