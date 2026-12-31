const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const files = @import("files.zig");
const reselection = @import("reselection.zig");
const stage_module = @import("piece_stage.zig");
const metainfo = @import("../torrent/metainfo.zig");
const file_selection = @import("../torrent/selection.zig");
const Span = @import("../bencode.zig").Span;

const files_max = 8;
const file_bytes_max = 40;
const total_bytes_max = files_max * file_bytes_max;
const piece_bytes_max = 32;
const names = "abcdefgh.padp";
const padding_folder: Span = .{ .start = 8, .end = 12 };
const padding_name: Span = .{ .start = 12, .end = 13 };
const hash_bytes_len = 20;
const reselections_max = 4;
const seeded_rounds = 400;
const rounds_seed = 0x9152;

const Choices = union(enum) {
    smith: *std.testing.Smith,
    random: std.Random,

    fn index(self: Choices, length: usize) usize {
        return switch (self) {
            .smith => |smith| smith.index(length),
            .random => |random| random.uintLessThan(usize, length),
        };
    }

    fn flag(self: Choices) bool {
        return self.index(2) == 1;
    }
};

const Buffers = struct {
    piece: [stage_module.range_bytes_max]u8 = undefined,
    stage: stage_module.Workspace = undefined,
};

const Model = struct {
    choices: Choices,
    dir: Io.Dir,
    path: [files.path_bytes_max]u8 = undefined,
    path_len: usize = 0,
    count: usize = 0,
    list: [files_max]metainfo.File = undefined,
    components: [files_max * 2]Span = undefined,
    offsets: [files_max]usize = undefined,
    content: [total_bytes_max]u8 = undefined,
    received: [total_bytes_max]u8 = undefined,
    source: [names.len + total_bytes_max * hash_bytes_len]u8 = undefined,
    piece_bytes: usize = 0,
    total_bytes: usize = 0,
    verified: [total_bytes_max / 8]u8 = @splat(0),
    selected: u64 = 0,
    created: u64 = 0,
    part_file: bool = false,
    memory: files.Memory,
    workspace: files.Workspace = .{},
    buffers: *Buffers,

    fn build(self: *Model) void {
        self.count = 1 + self.choices.index(files_max);
        self.piece_bytes = 1 + self.choices.index(piece_bytes_max);
        self.part_file = self.choices.flag();
        for (self.list[0..self.count], 0..) |*file, index| {
            const padding = self.choices.flag();
            const length = self.choices.index(file_bytes_max + 1);
            file.* = .{
                .length_bytes = length,
                .path_components_start = @intCast(index * 2),
                .path_components_count = if (padding) 2 else 1,
                .attributes = .{ .padding = padding },
            };
            const start: u32 = @intCast(index);
            self.components[index * 2] =
                if (padding) padding_folder else .{ .start = start, .end = start + 1 };
            self.components[index * 2 + 1] = padding_name;
            self.offsets[index] = self.total_bytes;
            for (0..length) |position| {
                const byte: u8 = @truncate(index *% 37 +% position + 1);
                self.content[self.total_bytes + position] = if (padding) 0 else byte;
                self.received[self.total_bytes + position] = byte;
            }
            self.total_bytes += length;
        }
    }

    fn piece_count(self: *const Model) usize {
        return std.math.divCeil(usize, self.total_bytes, self.piece_bytes) catch unreachable;
    }

    fn piece_range(self: *const Model, index: usize) struct { start: usize, end: usize } {
        const start = index * self.piece_bytes;
        return .{ .start = start, .end = @min(start + self.piece_bytes, self.total_bytes) };
    }

    fn torrent(self: *Model) metainfo.Torrent {
        @memcpy(self.source[0..names.len], names);
        const count = self.piece_count();
        for (0..count) |index| {
            const range = self.piece_range(index);
            const hash = self.source[names.len + index * hash_bytes_len ..][0..hash_bytes_len];
            std.crypto.hash.Sha1.hash(self.content[range.start..range.end], hash, .{});
        }
        const pieces_end = names.len + count * hash_bytes_len;
        return .{
            .source = self.source[0..pieces_end],
            .files = self.list[0..self.count],
            .path_components = self.components[0 .. self.count * 2],
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = names.len, .end = @intCast(pieces_end) },
            .length_bytes = self.total_bytes,
            .piece_length_bytes = self.piece_bytes,
            .info_hash = @splat(7),
            .multi_file = true,
        };
    }

    fn choose(self: *Model) void {
        var priorities: [files_max]u8 = undefined;
        for (priorities[0..self.count]) |*priority| priority.* = @intFromBool(self.choices.flag());
        file_selection.follow_padding(self.list[0..self.count], priorities[0..self.count]);
        self.selected = 0;
        for (priorities[0..self.count], 0..) |priority, index| {
            if (priority == 0) continue;
            self.selected |= @as(u64, 1) << @intCast(index);
        }
        self.created |= self.selected;
    }

    fn open(self: *Model, resume_existing: bool) !files.Storage {
        const tuning: files.Tuning = .{ .memory = self.memory, .use_part_file = self.part_file };
        return files.open(testing_io, self.torrent(), tuning.apply(true, .{
            .path = self.path[0..self.path_len],
            .selected_files = self.selected,
            .dynamic_selection = true,
            .resume_existing = resume_existing,
        }), &self.workspace);
    }

    fn write_pieces(self: *Model, storage: files.Storage) !void {
        for (0..self.piece_count()) |index| {
            if (self.has(index) or self.choices.flag()) continue;
            const range = self.piece_range(index);
            var start = range.start;
            while (start < range.end) {
                const end = start + 1 + self.choices.index(range.end - start);
                try storage.write(testing_io, self.received[start..end], start);
                start = end;
            }
            self.verified[index / 8] |= @as(u8, 0x80) >> @intCast(index % 8);
        }
    }

    fn has(self: *const Model, index: usize) bool {
        return self.verified[index / 8] & @as(u8, 0x80) >> @intCast(index % 8) != 0;
    }

    fn reselect(self: *Model, storage: files.Storage) !void {
        self.choose();
        const deadline_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + 60000;
        const wanted = self.selected;
        const report = try reselection.reselect(testing_io, storage, self.torrent(), wanted, .{
            .verified = self.verified[0 .. (self.piece_count() + 7) / 8],
            .piece = &self.buffers.piece,
            .stage = &self.buffers.stage,
        }, .{ .deadline_ms = deadline_ms });
        try std.testing.expectEqual(@as(u32, 0), report.invalidated_pieces);
    }

    fn check(self: *Model, storage: files.Storage) !void {
        for (0..self.piece_count()) |index| {
            if (!self.has(index)) continue;
            const range = self.piece_range(index);
            var bytes: [piece_bytes_max]u8 = undefined;
            const output = bytes[0 .. range.end - range.start];
            const length = try storage.read(testing_io, output, range.start);
            try std.testing.expectEqualSlices(u8, self.content[range.start..range.end], output);
            try std.testing.expectEqual(output.len, length);
        }
        for (self.list[0..self.count], self.offsets[0..self.count]) |file, offset| {
            if (!file.attributes.padding or file.length_bytes == 0) continue;
            var bytes: [file_bytes_max]u8 = @splat('x');
            const output = bytes[0..@intCast(file.length_bytes)];
            const length = try storage.read(testing_io, output, offset);
            try std.testing.expectEqual(output.len, length);
            try std.testing.expect(std.mem.allEqual(u8, output, 0));
        }
    }

    fn check_tree(self: *Model) !void {
        const root = try self.dir.openDir(testing_io, "output", .{});
        defer root.close(testing_io);
        try std.testing.expectError(error.FileNotFound, root.statFile(testing_io, ".pad", .{}));
        for (self.list[0..self.count], 0..) |file, index| {
            if (file.attributes.padding) continue;
            const created = self.created & @as(u64, 1) << @intCast(index) != 0;
            const stat = root.statFile(testing_io, names[index..][0..1], .{}) catch |err| {
                if (err != error.FileNotFound or created) return err;
                continue;
            };
            try std.testing.expect(created and stat.kind == .file);
            try std.testing.expect(stat.size <= file.length_bytes);
        }
    }

    fn run(self: *Model) !void {
        self.build();
        if (self.total_bytes == 0) return;
        self.choose();
        try self.run_downloads();
        try self.check_tree();
        const storage = try self.open(true);
        defer storage.close(testing_io);
        try self.check(storage);
        try self.check_tree();
    }

    fn run_downloads(self: *Model) !void {
        const storage = try self.open(false);
        defer storage.close(testing_io);
        try self.write_pieces(storage);
        try self.check(storage);
        for (0..self.choices.index(reselections_max)) |_| {
            try self.reselect(storage);
            try self.check(storage);
            try self.write_pieces(storage);
            try self.check(storage);
        }
    }
};

fn run_round(choices: Choices) !void {
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var memory = try files.Memory.init(allocator, .{
        .files_capacity = 64,
        .pieces_capacity = total_bytes_max,
    });
    defer memory.deinit(allocator);
    const buffers = try allocator.create(Buffers);
    defer allocator.destroy(buffers);
    in_place.assign_defaults(Buffers, buffers);
    const model = try allocator.create(Model);
    defer allocator.destroy(model);
    model.* = .{
        .choices = choices,
        .dir = temporary.dir,
        .memory = memory,
        .buffers = buffers,
    };
    var parent: [files.path_bytes_max]u8 = undefined;
    const parent_len = try temporary.dir.realPath(testing_io, &parent);
    const path = try std.fmt.bufPrint(&model.path, "{s}/output", .{parent[0..parent_len]});
    model.path_len = path.len;
    try model.run();
}

fn fuzz_mapping(_: void, smith: *std.testing.Smith) !void {
    try run_round(.{ .smith = smith });
}

test "storage padding: pieces map to real files and zeros under any selection" {
    var prng: std.Random.DefaultPrng = .init(rounds_seed);
    for (0..seeded_rounds) |round| {
        run_round(.{ .random = prng.random() }) catch |err| {
            std.debug.print("storage padding: round {d} {t}\n", .{ round, err });
            return err;
        };
    }
}

test "storage padding: piece to file mapping under changing selections fuzz" {
    try std.testing.fuzz({}, fuzz_mapping, .{});
}
