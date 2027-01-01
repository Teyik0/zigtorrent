const std = @import("std");
const Io = std.Io;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Identity = [Sha256.digest_length]u8;

const words_count = Sha256.digest_length / @sizeOf(u64);
const Words = [words_count]u64;

fn file_words(index: usize, stat: Io.File.Stat) Words {
    const record = [_]i128{
        @intCast(index),
        stat.inode,
        stat.size,
        stat.mtime.nanoseconds,
        stat.ctime.nanoseconds,
    };
    var digest: Identity = undefined;
    Sha256.hash(std.mem.asBytes(&record), &digest, .{});
    return @bitCast(digest);
}

pub const Records = struct {
    words: [words_count]std.atomic.Value(u64) = @splat(.init(0)),

    pub fn add(self: *Records, index: usize, stat: Io.File.Stat) void {
        for (&self.words, file_words(index, stat)) |*word, value|
            _ = word.fetchAdd(value, .acq_rel);
    }

    pub fn set(self: *Records, known: ?Identity) void {
        const values: Words = if (known) |bytes| @bitCast(bytes) else @splat(0);
        for (&self.words, values) |*word, value| word.store(value, .release);
    }

    pub fn identity(self: *const Records) ?Identity {
        var values: Words = undefined;
        for (&values, &self.words) |*value, *word| value.* = word.load(.acquire);
        if (std.mem.allEqual(u64, &values, 0)) return null;
        return @bitCast(values);
    }
};

fn test_stat(inode: Io.File.INode, size_bytes: u64) Io.File.Stat {
    var stat: Io.File.Stat = undefined;
    stat.inode = inode;
    stat.size = size_bytes;
    stat.mtime = .fromNanoseconds(5);
    stat.ctime = .fromNanoseconds(6);
    return stat;
}

test "file records: the order in which files finish does not matter" {
    var forward: Records = .{};
    try std.testing.expectEqual(null, forward.identity());
    forward.add(0, test_stat(7, 1));
    const first = forward.identity().?;
    forward.add(1, test_stat(8, 2));
    var backward: Records = .{};
    backward.add(1, test_stat(8, 2));
    backward.add(0, test_stat(7, 1));
    try std.testing.expectEqual(forward.identity(), backward.identity());
    backward.set(first);
    try std.testing.expectEqual(first, backward.identity().?);
    backward.set(null);
    try std.testing.expectEqual(null, backward.identity());
}

test "file records: every value and the place of a file count" {
    const stat = test_stat(7, 1);
    var changed = [_]Io.File.Stat{ stat, stat, stat, stat };
    changed[0].inode += 1;
    changed[1].size += 1;
    changed[2].mtime = .fromNanoseconds(stat.mtime.nanoseconds + 1);
    changed[3].ctime = .fromNanoseconds(stat.ctime.nanoseconds + 1);
    const before = file_words(0, stat);
    try std.testing.expect(!std.meta.eql(before, file_words(1, stat)));
    for (changed) |other| try std.testing.expect(!std.meta.eql(before, file_words(0, other)));
}
