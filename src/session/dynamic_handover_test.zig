const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const bencode = @import("../bencode.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const engine_module = @import("engine.zig");
const file_policy = @import("file_policy.zig");
const files_module = @import("../storage/files.zig");

const piece_bytes_len = 16384;
const pieces_count = 4;
const content_bytes_len = 3 * piece_bytes_len + 1000;
const first_file_bytes_len = piece_bytes_len + 500;
const second_file_bytes_len = content_bytes_len - first_file_bytes_len;
const poll_rounds_max = 15000;
const Slot = @typeInfo(@FieldType(engine_module.Engine, "slots")).pointer.child;

const Setup = struct {
    content: [content_bytes_len]u8 = undefined,
    metainfo: [768]u8 = undefined,
    metainfo_len: usize = 0,
    envelope: [768]u8 = undefined,
    envelope_len: usize = 0,
    uri: [96]u8 = undefined,
    uri_len: usize = 0,
    nodes: [64]bencode.Node = undefined,
    files: [2]torrent_module.File = undefined,
    paths: [2]bencode.Span = undefined,

    fn encode(self: *Setup) !void {
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index * 37 + 11);
        var info_bytes: [512]u8 = undefined;
        var writer: Io.Writer = .fixed(&info_bytes);
        try writer.print("d5:filesld6:lengthi{d}e4:pathl1:aeed6:lengthi{d}e4:pathl1:beee", .{
            first_file_bytes_len, second_file_bytes_len,
        });
        try writer.print("4:name1:m12:piece lengthi{d}e6:pieces{d}:", .{
            piece_bytes_len, pieces_count * 20,
        });
        var offset: usize = 0;
        while (offset < content_bytes_len) : (offset += piece_bytes_len) {
            var hash: [20]u8 = undefined;
            const end = @min(content_bytes_len, offset + piece_bytes_len);
            std.crypto.hash.Sha1.hash(self.content[offset..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("e");
        const info = writer.buffered();
        const torrent = try torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
        const envelope = try @import("torrent_envelope.zig").encode(torrent, .{}, &self.envelope);
        self.envelope_len = envelope.len;
        self.metainfo_len = (try std.fmt.bufPrint(&self.metainfo, "d4:info{s}e", .{info})).len;
        self.uri_len = (try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(torrent.info_hash, .lower),
        })).len;
    }
};

const Swarm = struct {
    setup: Setup = .{},
    temporary: std.testing.TmpDir = undefined,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,
    leecher: *engine_module.Engine = undefined,
    seeder: *engine_module.Engine = undefined,
    listening: Io.net.IpAddress = undefined,
    handle: u32 = 0,
    seed_handle: u32 = 0,
    resume_existing: bool = false,

    fn init(self: *Swarm, priorities: []const u8) !void {
        return self.init_beside(priorities, null);
    }

    fn init_beside(self: *Swarm, priorities: []const u8, foreign: ?[]const u8) !void {
        const io = testing_io;
        try self.setup.encode();
        self.temporary = std.testing.tmpDir(.{});
        try self.temporary.dir.createDirPath(io, "source");
        try self.temporary.dir.writeFile(io, .{
            .sub_path = "source/a",
            .data = self.setup.content[0..first_file_bytes_len],
        });
        try self.temporary.dir.writeFile(io, .{
            .sub_path = "source/b",
            .data = self.setup.content[first_file_bytes_len..],
        });
        if (foreign) |bytes| {
            self.resume_existing = true;
            try self.temporary.dir.createDirPath(io, "output");
            try self.temporary.dir.writeFile(io, .{ .sub_path = "output/a", .data = bytes });
        }
        self.root_len = try self.temporary.dir.realPath(io, &self.root);
        self.leecher = try open_engine();
        self.listening = (try self.leecher.listen_tcp(.{ .ip4 = .loopback(0) })).address.?;
        try self.start(priorities, &.{});
        self.seeder = try open_engine();
        var source: [engine_module.path_bytes_max]u8 = undefined;
        self.seed_handle = try self.seeder.start_seed(.{
            .torrent = self.setup.metainfo[0..self.setup.metainfo_len],
            .source_path = try self.path("source", &source),
            .announce_trackers = false,
        });
        _ = try self.seeder.connect_peer(self.seed_handle, self.listening);
    }

    fn start(self: *Swarm, priorities: []const u8, resume_data: []const u8) !void {
        var output: [engine_module.path_bytes_max]u8 = undefined;
        self.handle = try self.leecher.start(.{
            .magnet = self.setup.uri[0..self.setup.uri_len],
            .torrent = self.setup.envelope[0..self.setup.envelope_len],
            .output_path = try self.path("output", &output),
            .keep_discovering = true,
            .dynamic_selection = true,
            .file_priorities = priorities,
            .seed_after_download = .{},
            .timeout_ms = 30000,
            .resume_data = resume_data,
            .resume_existing = self.resume_existing,
        });
    }

    fn wait_wanted(self: *Swarm, total_bytes: u64, done_bytes: u64) !void {
        for (0..poll_rounds_max) |_| {
            const status = try self.leecher.torrent_status(self.handle);
            if (status.total_wanted_bytes == total_bytes and
                status.total_wanted_done_bytes == done_bytes and
                status.finished == (total_bytes == done_bytes))
                return std.testing.expectEqual(
                    done_bytes * 1_000_000 / total_bytes,
                    status.progress_ppm,
                );
            try testing_io.sleep(.fromMilliseconds(2), .awake);
        }
        return error.Timeout;
    }

    fn select_offline(self: *Swarm, priorities: []const u8) !void {
        _ = try self.seeder.pause(self.seed_handle);
        _ = try self.leecher.set_file_priorities(self.handle, priorities, false);
    }

    fn deinit(self: *Swarm) void {
        self.leecher.remove(self.handle) catch {};
        self.seeder.remove(self.seed_handle) catch {};
        close_engine(self.seeder);
        close_engine(self.leecher);
        self.temporary.cleanup();
    }

    fn path(self: *Swarm, name: []const u8, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.root[0..self.root_len], name });
    }

    fn slot(self: *Swarm) !*Slot {
        for (self.leecher.slots) |*candidate| {
            if (candidate.state != .empty and candidate.handle == self.handle) return candidate;
        }
        return error.TestUnexpectedResult;
    }

    fn wait_selection_complete(self: *Swarm) !void {
        for (0..poll_rounds_max) |_| {
            if (self.leecher.completion(self.handle)) |_| return else |err| {
                if (err != error.TransferNotFinished) return err;
            }
            try testing_io.sleep(.fromMilliseconds(2), .awake);
        }
        return error.Timeout;
    }

    fn wait_handed_over(self: *Swarm) !void {
        for (0..poll_rounds_max) |_| {
            _ = try self.leecher.snapshot(self.handle);
            if ((try self.slot()).host_entry != null) return;
            try testing_io.sleep(.fromMilliseconds(2), .awake);
        }
        return error.Timeout;
    }

    fn expect_reserved_read(self: *Swarm, file_index: u32, expected: []const u8) !void {
        const reservation = try self.leecher.reserve_range(self.handle, .{
            .file_index = file_index,
            .offset_bytes = 0,
            .length_bytes = expected.len,
        });
        const fence = try self.wait_fence(reservation.token);
        var output: [content_bytes_len]u8 = undefined;
        try std.testing.expectEqualSlices(u8, expected, try self.leecher.read_reserved(
            self.handle,
            .{
                .reservation = reservation.token,
                .fence = fence,
                .offset_bytes = 0,
                .length_bytes = expected.len,
            },
            &output,
        ));
        _ = try self.leecher.release_range(self.handle, reservation.token);
    }

    fn wait_fence(self: *Swarm, token: u64) !u64 {
        for (0..poll_rounds_max) |_| {
            const fence = self.leecher.request_read_fence(self.handle, token) catch |err| {
                if (err != error.StreamNotReady) return err;
                try testing_io.sleep(.fromMilliseconds(2), .awake);
                continue;
            };
            for (0..poll_rounds_max) |_| {
                const state = try self.leecher.read_fence(self.handle, fence.ticket);
                if (state.status == .ready) return fence.ticket;
                try testing_io.sleep(.fromMilliseconds(2), .awake);
            }
            return error.Timeout;
        }
        return error.Timeout;
    }
};

fn open_engine() !*engine_module.Engine {
    const engine = try std.testing.allocator.create(engine_module.Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    return engine;
}

fn close_engine(engine: *engine_module.Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

fn expect_settled(engine: *engine_module.Engine, handle: u32) !void {
    const policy = try engine.file_policy(handle);
    try std.testing.expect(file_policy.is_complete(policy));
    try engine.completion(handle);
    try std.testing.expectEqual(engine_module.State.complete, (try engine.snapshot(handle)).state);
}

fn expect_download_released(swarm: *Swarm) !void {
    const slot = (try swarm.slot());
    try std.testing.expect(slot.done_after_flush.load(.acquire));
    try std.testing.expect(slot.incoming.future == null);
    try std.testing.expect(slot.incoming.server == null);
    try std.testing.expect(slot.incoming.prepared == .none);
}

fn wait_peer_memory_discarded(swarm: *Swarm) !void {
    const arena = ((try swarm.slot()).active orelse return error.TestUnexpectedResult).head.download_arena orelse
        return error.TestUnexpectedResult;
    const page = std.heap.pageSize();
    for (0..poll_rounds_max) |_| {
        if (std.mem.allEqual(u8, arena.bytes[0..page], 0)) return;
        try testing_io.sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

fn download_from_handed_over_seed(swarm: *Swarm) !void {
    const receiver = try open_engine();
    defer close_engine(receiver);
    var output: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try receiver.start(.{
        .magnet = swarm.setup.uri[0..swarm.setup.uri_len],
        .torrent = swarm.setup.envelope[0..swarm.setup.envelope_len],
        .output_path = try swarm.path("receiver", &output),
        .keep_discovering = true,
        .timeout_ms = 30000,
    });
    defer receiver.remove(handle) catch {};
    _ = try receiver.connect_peer(handle, swarm.listening);
    for (0..poll_rounds_max) |_| {
        if (receiver.completion(handle)) |_| break else |err| {
            if (err != error.TransferNotFinished) return err;
        }
        try testing_io.sleep(.fromMilliseconds(2), .awake);
    } else return error.Timeout;
    var bytes: [second_file_bytes_len]u8 = undefined;
    try std.testing.expectEqualSlices(u8, swarm.setup.content[first_file_bytes_len..], try receiver.read(
        handle,
        .{ .file_index = 1, .offset_bytes = 0, .length_bytes = second_file_bytes_len },
        &bytes,
    ));
}

test "dynamic handover: a whole torrent leaves the download loop for a parked shared seed" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 1 });
    defer swarm.deinit();
    try swarm.wait_selection_complete();
    try swarm.wait_handed_over();
    try expect_download_released(swarm);
    try expect_settled(swarm.leecher, swarm.handle);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 7, 0 }, false);
    try expect_settled(swarm.leecher, swarm.handle);
    try std.testing.expect((try swarm.slot()).host_entry != null);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 4, 4 }, true);
    try expect_settled(swarm.leecher, swarm.handle);
    try swarm.expect_reserved_read(1, swarm.setup.content[first_file_bytes_len..]);
    try swarm.expect_reserved_read(0, swarm.setup.content[0..first_file_bytes_len]);
    try download_from_handed_over_seed(swarm);
    _ = try swarm.leecher.pause(swarm.handle);
    _ = try swarm.leecher.resume_transfer(swarm.handle);
    try swarm.wait_selection_complete();
    try swarm.wait_handed_over();
    try expect_download_released(swarm);
    try expect_settled(swarm.leecher, swarm.handle);
    try swarm.expect_reserved_read(1, swarm.setup.content[first_file_bytes_len..]);
}

test "dynamic handover: a partial selection releases peer memory and hands over once whole" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 0 });
    defer swarm.deinit();
    try swarm.wait_selection_complete();
    try wait_peer_memory_discarded(swarm);
    try std.testing.expect((try swarm.slot()).host_entry == null);
    try std.testing.expect(!(try swarm.slot()).done_after_flush.load(.acquire));
    try swarm.expect_reserved_read(0, swarm.setup.content[0..first_file_bytes_len]);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 1, 1 }, false);
    for (0..poll_rounds_max) |_| {
        if ((try swarm.slot()).host_entry != null) break;
        _ = swarm.seeder.connect_peer(swarm.seed_handle, swarm.listening) catch {};
        try testing_io.sleep(.fromMilliseconds(20), .awake);
    } else return error.Timeout;
    try expect_download_released(swarm);
    try expect_settled(swarm.leecher, swarm.handle);
    try swarm.expect_reserved_read(1, swarm.setup.content[first_file_bytes_len..]);
}

fn expect_output_file(swarm: *Swarm, name: []const u8, expected: []const u8) !void {
    var path: [16]u8 = undefined;
    const sub_path = try std.fmt.bufPrint(&path, "output/{s}", .{name});
    var bytes: [content_bytes_len + 1]u8 = undefined;
    const written = try swarm.temporary.dir.readFile(testing_io, sub_path, &bytes);
    try std.testing.expectEqualSlices(u8, expected, written);
}

fn expect_parts_file_gone(swarm: *Swarm) !void {
    const sub_path = "output/" ++ files_module.sidecar_name;
    try std.testing.expectError(
        error.FileNotFound,
        swarm.temporary.dir.statFile(testing_io, sub_path, .{}),
    );
}

fn fetch_ignored_file(swarm: *Swarm, file_index: u32, length_bytes: u64) !void {
    const reservation = try swarm.leecher.reserve_range(swarm.handle, .{
        .file_index = file_index,
        .offset_bytes = 0,
        .length_bytes = length_bytes,
    });
    for (0..poll_rounds_max) |_| {
        if ((try swarm.slot()).host_entry != null) break;
        _ = swarm.seeder.connect_peer(swarm.seed_handle, swarm.listening) catch {};
        try testing_io.sleep(.fromMilliseconds(20), .awake);
    } else return error.Timeout;
    _ = try swarm.leecher.release_range(swarm.handle, reservation.token);
}

test "dynamic handover: widening a handed over selection imports part file data into files" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 0 });
    defer swarm.deinit();
    const second = swarm.setup.content[first_file_bytes_len..];
    try swarm.wait_selection_complete();
    try fetch_ignored_file(swarm, 1, second.len);
    try expect_download_released(swarm);
    try expect_settled(swarm.leecher, swarm.handle);
    try swarm.expect_reserved_read(1, second);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 1, 1 }, false);
    try expect_settled(swarm.leecher, swarm.handle);
    try expect_output_file(swarm, "a", swarm.setup.content[0..first_file_bytes_len]);
    try expect_output_file(swarm, "b", second);
    try expect_parts_file_gone(swarm);
    try download_from_handed_over_seed(swarm);
    _ = try swarm.leecher.pause(swarm.handle);
    _ = try swarm.leecher.resume_transfer(swarm.handle);
    try swarm.wait_selection_complete();
    try swarm.wait_handed_over();
    try expect_settled(swarm.leecher, swarm.handle);
    try swarm.expect_reserved_read(1, second);
    try expect_output_file(swarm, "b", second);
    try expect_parts_file_gone(swarm);
}

test "dynamic handover: the wanted size of a v1 download is the selection from the start" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 0 });
    defer swarm.deinit();
    for (0..poll_rounds_max) |_| {
        const status = try swarm.leecher.torrent_status(swarm.handle);
        try std.testing.expectEqual(first_file_bytes_len, status.total_wanted_bytes);
        try std.testing.expect(status.total_wanted_done_bytes <= first_file_bytes_len);
        if (status.finished) break;
        try testing_io.sleep(.fromMilliseconds(2), .awake);
    } else return error.Timeout;
    try swarm.wait_wanted(first_file_bytes_len, first_file_bytes_len);
    const snapshot = try swarm.leecher.snapshot(swarm.handle);
    try std.testing.expectEqual(content_bytes_len, snapshot.progress.total_bytes);
}

test "dynamic handover: the wanted size of a v1 download follows a changed selection" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 0 });
    defer swarm.deinit();
    const shared_bytes_len = 2 * piece_bytes_len - first_file_bytes_len;
    try swarm.wait_wanted(first_file_bytes_len, first_file_bytes_len);
    try swarm.select_offline(&.{ 0, 1 });
    try swarm.wait_wanted(second_file_bytes_len, shared_bytes_len);
    try swarm.select_offline(&.{ 1, 1 });
    try swarm.wait_wanted(content_bytes_len, 2 * piece_bytes_len);
    try swarm.select_offline(&.{ 1, 0 });
    try swarm.wait_wanted(first_file_bytes_len, first_file_bytes_len);
    _ = try swarm.seeder.resume_transfer(swarm.seed_handle);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 1, 1 }, false);
    for (0..poll_rounds_max) |_| {
        if ((try swarm.slot()).host_entry != null) break;
        _ = swarm.seeder.connect_peer(swarm.seed_handle, swarm.listening) catch {};
        try testing_io.sleep(.fromMilliseconds(20), .awake);
    } else return error.Timeout;
    try swarm.wait_wanted(content_bytes_len, content_bytes_len);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 0, 1 }, false);
    try swarm.wait_wanted(second_file_bytes_len, second_file_bytes_len);
}

test "dynamic handover: resume data restores the wanted size of a v1 download" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 0 });
    defer swarm.deinit();
    const shared_bytes_len = 2 * piece_bytes_len - first_file_bytes_len;
    try swarm.wait_wanted(first_file_bytes_len, first_file_bytes_len);
    try swarm.select_offline(&.{ 0, 1 });
    try swarm.wait_wanted(second_file_bytes_len, shared_bytes_len);
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const saved = try swarm.leecher.save_resume_data(swarm.handle, output);
    try swarm.leecher.remove(swarm.handle);
    try swarm.start(&.{}, saved);
    try swarm.wait_wanted(second_file_bytes_len, shared_bytes_len);
}

const shared_offset = piece_bytes_len;
const foreign_bytes: [first_file_bytes_len]u8 = @splat(0xa7);

fn clear_first_file(swarm: *Swarm) !void {
    try swarm.init(&.{ 1, 1 });
    errdefer swarm.deinit();
    try swarm.wait_selection_complete();
    try swarm.wait_handed_over();
    _ = try swarm.seeder.pause(swarm.seed_handle);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 0, 1 }, false);
    try expect_settled(swarm.leecher, swarm.handle);
}

fn expect_only_shared_bytes_stored(swarm: *Swarm) !void {
    var bytes: [files_module.sidecar_header_bytes + content_bytes_len]u8 = undefined;
    const path = "output/" ++ files_module.sidecar_name;
    const stored = try swarm.temporary.dir.readFile(testing_io, path, &bytes);
    const end = files_module.sidecar_header_bytes + first_file_bytes_len;
    try std.testing.expectEqual(@as(usize, end), stored.len);
    const start = files_module.sidecar_header_bytes + shared_offset;
    const untouched = stored[files_module.sidecar_header_bytes..start];
    try std.testing.expect(std.mem.allEqual(u8, untouched, 0));
    const shared = swarm.setup.content[shared_offset..first_file_bytes_len];
    try std.testing.expectEqualSlices(u8, shared, stored[start..end]);
}

fn restart(swarm: *Swarm, priorities: []const u8) !void {
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const saved = try swarm.leecher.save_resume_data(swarm.handle, output);
    try swarm.leecher.remove(swarm.handle);
    try swarm.start(priorities, saved);
}

fn expect_second_file_whole(swarm: *Swarm) !void {
    const second = swarm.setup.content[first_file_bytes_len..];
    try swarm.wait_wanted(second_file_bytes_len, second_file_bytes_len);
    try swarm.expect_reserved_read(1, second);
    try expect_output_file(swarm, "b", second);
    try std.testing.expect((try swarm.leecher.snapshot(swarm.handle)).state != .failed);
}

fn select_all_from_disk(swarm: *Swarm) !void {
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 1, 1 }, false);
    try swarm.wait_wanted(content_bytes_len, content_bytes_len);
    try expect_output_file(swarm, "a", swarm.setup.content[0..first_file_bytes_len]);
    try swarm.wait_handed_over();
    try expect_settled(swarm.leecher, swarm.handle);
    try expect_parts_file_gone(swarm);
}

fn expect_first_piece_unclaimed(swarm: *Swarm) !void {
    try std.testing.expect(!try swarm.leecher.have_piece(swarm.handle, 0));
    try std.testing.expect(try swarm.leecher.have_piece(swarm.handle, 1));
}

fn serve_second_file(swarm: *Swarm) !void {
    try swarm.temporary.dir.deleteTree(testing_io, "receiver");
    const receiver = try open_engine();
    defer close_engine(receiver);
    var output: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try receiver.start(.{
        .magnet = swarm.setup.uri[0..swarm.setup.uri_len],
        .torrent = swarm.setup.envelope[0..swarm.setup.envelope_len],
        .output_path = try swarm.path("receiver", &output),
        .keep_discovering = true,
        .dynamic_selection = true,
        .file_priorities = &.{ 0, 1 },
        .timeout_ms = 30000,
    });
    defer receiver.remove(handle) catch {};
    for (0..poll_rounds_max) |_| {
        if (receiver.completion(handle)) |_| break else |err| {
            if (err != error.TransferNotFinished) return err;
        }
        _ = receiver.connect_peer(handle, swarm.listening) catch {};
        try testing_io.sleep(.fromMilliseconds(2), .awake);
    } else return error.Timeout;
    var bytes: [second_file_bytes_len + 1]u8 = undefined;
    const written = try swarm.temporary.dir.readFile(testing_io, "receiver/b", &bytes);
    try std.testing.expectEqualSlices(u8, swarm.setup.content[first_file_bytes_len..], written);
}

test "dynamic handover: clearing a file of a whole torrent copies only its shared piece" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try clear_first_file(swarm);
    defer swarm.deinit();
    try expect_only_shared_bytes_stored(swarm);
    try std.testing.expect((try swarm.slot()).host_entry != null);
    try swarm.expect_reserved_read(0, swarm.setup.content[0..first_file_bytes_len]);
    try download_from_handed_over_seed(swarm);
    try select_all_from_disk(swarm);
}

test "dynamic handover: a cleared file survives pause resume and restart without its bytes" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try clear_first_file(swarm);
    defer swarm.deinit();
    _ = try swarm.leecher.pause(swarm.handle);
    _ = try swarm.leecher.resume_transfer(swarm.handle);
    try expect_second_file_whole(swarm);
    try serve_second_file(swarm);
    try select_all_from_disk(swarm);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 0, 1 }, false);
    try restart(swarm, &.{ 0, 1 });
    try expect_second_file_whole(swarm);
    try expect_first_piece_unclaimed(swarm);
    try serve_second_file(swarm);
    try select_all_from_disk(swarm);
}

test "dynamic handover: a cleared file is restored from resume data alone" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try clear_first_file(swarm);
    defer swarm.deinit();
    try restart(swarm, &.{});
    try expect_second_file_whole(swarm);
    try expect_first_piece_unclaimed(swarm);
    try serve_second_file(swarm);
    try select_all_from_disk(swarm);
}

test "dynamic handover: a cleared file replaced or deleted by hand is left alone" {
    for ([_]bool{ true, false }) |replaced| {
        const swarm = try std.testing.allocator.create(Swarm);
        defer std.testing.allocator.destroy(swarm);
        in_place.assign_defaults(Swarm, swarm);
        try clear_first_file(swarm);
        defer swarm.deinit();
        const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
        defer std.testing.allocator.free(output);
        const saved = try swarm.leecher.save_resume_data(swarm.handle, output);
        try swarm.leecher.remove(swarm.handle);
        const directory = swarm.temporary.dir;
        if (replaced)
            try directory.writeFile(testing_io, .{ .sub_path = "output/a", .data = &foreign_bytes })
        else
            try directory.deleteFile(testing_io, "output/a");
        try swarm.start(&.{ 0, 1 }, saved);
        try expect_second_file_whole(swarm);
        try serve_second_file(swarm);
        if (replaced) try expect_output_file(swarm, "a", &foreign_bytes) else {
            const found = directory.statFile(testing_io, "output/a", .{});
            try std.testing.expectError(error.FileNotFound, found);
        }
    }
}

test "dynamic handover: a foreign file beside an unselected name is never written" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init_beside(&.{ 0, 1 }, &foreign_bytes);
    defer swarm.deinit();
    try expect_second_file_whole(swarm);
    try expect_output_file(swarm, "a", &foreign_bytes);
    _ = try swarm.seeder.pause(swarm.seed_handle);
    try restart(swarm, &.{ 0, 1 });
    try expect_second_file_whole(swarm);
    try serve_second_file(swarm);
    try expect_output_file(swarm, "a", &foreign_bytes);
}

test "dynamic handover: clearing one file while another comes back from the store" {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 0 });
    defer swarm.deinit();
    try swarm.wait_selection_complete();
    try fetch_ignored_file(swarm, 1, second_file_bytes_len);
    _ = try swarm.seeder.pause(swarm.seed_handle);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 0, 1 }, false);
    try expect_settled(swarm.leecher, swarm.handle);
    try expect_second_file_whole(swarm);
    try restart(swarm, &.{ 0, 1 });
    try expect_second_file_whole(swarm);
    try serve_second_file(swarm);
    try select_all_from_disk(swarm);
}

fn restart_changed(before: []const u8, after: []const u8) !void {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 1 });
    defer swarm.deinit();
    try swarm.wait_selection_complete();
    try swarm.wait_handed_over();
    _ = try swarm.seeder.pause(swarm.seed_handle);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, before, false);
    try expect_settled(swarm.leecher, swarm.handle);
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const saved = try swarm.leecher.save_resume_data(swarm.handle, output);
    try swarm.leecher.remove(swarm.handle);
    try swarm.start(after, saved);
    const first_bytes: u64 = if (after[0] != 0) first_file_bytes_len else 0;
    const second_bytes: u64 = if (after[1] != 0) second_file_bytes_len else 0;
    try swarm.wait_wanted(first_bytes + second_bytes, first_bytes + second_bytes);
    var applied: [2]u8 = undefined;
    var requested: [2]u8 = undefined;
    _ = try swarm.leecher.file_policy_tables(swarm.handle, &requested, &applied);
    try std.testing.expectEqualSlices(u8, after, &applied);
    const status = try swarm.leecher.torrent_status(swarm.handle);
    try std.testing.expectEqual(status.piece_count, status.pieces_verified);
    _ = try swarm.leecher.set_file_priorities(swarm.handle, &.{ 1, 1 }, false);
    try swarm.wait_wanted(content_bytes_len, content_bytes_len);
    try expect_output_file(swarm, "a", swarm.setup.content[0..first_file_bytes_len]);
    try expect_output_file(swarm, "b", swarm.setup.content[first_file_bytes_len..]);
}

test "dynamic handover: a start keeps its own selection and every finished piece" {
    try restart_changed(&.{ 1, 1 }, &.{ 0, 1 });
    try restart_changed(&.{ 1, 1 }, &.{ 7, 0 });
    try restart_changed(&.{ 0, 1 }, &.{ 1, 1 });
    try restart_changed(&.{ 0, 1 }, &.{ 1, 0 });
    try restart_changed(&.{ 1, 7 }, &.{ 7, 1 });
}
