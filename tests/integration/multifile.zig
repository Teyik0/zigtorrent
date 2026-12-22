const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const tcp = @import("tcp_peer.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");
const seed = @import("seed.zig");
const File = struct { len: usize, path: []const []const u8 };
const files = [_]File{
    .{ .len = 5000, .path = &.{"a"} },
    .{ .len = 7000, .path = &.{ "nested", "b" } },
    .{ .len = 0, .path = &.{"empty"} },
    .{ .len = 28001, .path = &.{ "nested", "c" } },
};

fn torrent(state: *context.Context, layout: []const File) !void {
    var buffer: [8192]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    try writer.writeAll("d4:infod5:filesl");
    for (layout) |entry| {
        try writer.print("d6:lengthi{d}e4:pathl", .{entry.len});
        for (entry.path) |part| try writer.print("{d}:{s}", .{ part.len, part });
        try writer.writeAll("ee");
    }
    var total: usize = 0;
    for (layout) |entry| total += entry.len;
    const pieces = (total + fixture.piece_len - 1) / fixture.piece_len;
    try writer.print("e4:name6:bundle12:piece lengthi32768e6:pieces{d}:", .{pieces * 20});
    for (0..pieces) |piece| {
        var hash: [20]u8 = undefined;
        const start = piece * fixture.piece_len;
        std.crypto.hash.Sha1.hash(
            state.data.data[start..@min(total, start + fixture.piece_len)],
            &hash,
            .{},
        );
        try writer.writeAll(&hash);
    }
    try writer.writeAll("e");
    std.crypto.hash.Sha1.hash(writer.buffered()[7..], &state.data.info_hash, .{});
    try writer.writeAll("e");
    try state.write("data.torrent", writer.buffered());
}

fn init(state: *context.Context) !void {
    try state.init();
    errdefer state.deinit();
    try torrent(state, &files);
}

fn tree(state: *context.Context, root: []const u8, data: []const u8, verify: bool) !void {
    var offset: usize = 0;
    for (files) |entry| {
        var path_buffer: [128]u8 = undefined;
        var writer: Io.Writer = .fixed(&path_buffer);
        try writer.writeAll(root);
        for (entry.path) |part| try writer.print("/{s}", .{part});
        const path = writer.buffered();
        const bytes = data[@min(offset, data.len)..@min(offset + entry.len, data.len)];
        if (verify) {
            try state.expect_file(path, bytes);
        } else {
            if (std.fs.path.dirname(path)) |parent| {
                try state.directory.dir.createDirPath(testing_io, parent);
            }
            try state.write(path, bytes);
        }
        offset += entry.len;
    }
}

fn transfer(state: *context.Context, resume_existing: bool, mask: u8) !void {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    var record: tcp.Observations = .{};
    var worker = try io.concurrent(tcp.serve_observed, .{
        io, &listener, tcp.Mode.valid, &state.data, &record,
    });
    defer _ = worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{listener.socket.address});
    try context.expect_result(try state.invoke(&.{
        if (resume_existing) "resume" else "fetch",
        "data.torrent",
        text,
        "download",
        context.transfer_ms,
    }), null);
    try worker.await(io);
    try std.testing.expectEqual(mask, record.pieces);
    try tree(state, "download", &state.data.data, true);
    try std.testing.expectError(
        error.FileNotFound,
        state.directory.dir.openDir(io, "download/bundle", .{}),
    );
}

test "integration multifile: test_piece_crosses_three_files_and_an_empty_file" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    try transfer(&state, false, 3);
}
test "integration multifile: test_resume_skips_piece_spanning_file_boundaries" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    try tree(&state, "download", state.data.data[0..32768], false);
    try transfer(&state, true, 2);
}
test "integration multifile: test_resume_repairs_corruption_in_middle_file" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    var corrupt = state.data.data;
    corrupt[6000] ^= 1;
    try tree(&state, "download", &corrupt, false);
    try transfer(&state, true, 1);
}
test "integration multifile: test_resume_creates_missing_file_and_keeps_valid_later_piece" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    try tree(&state, "download", &state.data.data, false);
    try state.directory.dir.deleteFile(testing_io, "download/a");
    try transfer(&state, true, 1);
}
test "integration multifile: test_resume_rejects_oversized_component_without_truncating_it" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    try tree(&state, "download", &state.data.data, false);
    var bytes: [7008]u8 = undefined;
    @memcpy(bytes[0..7000], state.data.data[5000..12000]);
    @memcpy(bytes[7000..], "preserve");
    try state.write("download/nested/b", &bytes);
    try context.expect_result(try state.invoke(&.{
        "resume", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), "FileTooLarge");
    try state.expect_file("download/nested/b", &bytes);
    try state.expect_file("download/nested/c", state.data.data[12000..]);
}
test "integration multifile: test_complete_resume_needs_no_peer" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    try tree(&state, "download", &state.data.data, false);
    try context.expect_result(try state.invoke(&.{
        "resume", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), null);
    try tree(&state, "download", &state.data.data, true);
}
test "integration multifile: test_single_entry_multi_file_layout_still_uses_a_directory" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try torrent(&state, &.{.{ .len = 40001, .path = &.{ "nested", "only" } }});
    try state.directory.dir.createDirPath(testing_io, "download/nested");
    try state.write("download/nested/only", &state.data.data);
    try context.expect_result(try state.invoke(&.{
        "resume", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), null);
    try state.expect_file("download/nested/only", &state.data.data);
}

fn empty_layout(state: *context.Context, count: usize) !void {
    var names: [65][4]u8 = undefined;
    var paths: [65][1][]const u8 = undefined;
    var layout: [65]File = undefined;
    for (0..count) |index| {
        paths[index][0] = try std.fmt.bufPrint(&names[index], "{d}", .{index});
        layout[index] = .{ .len = 0, .path = &paths[index] };
    }
    try torrent(state, layout[0..count]);
}
test "integration multifile: test_all_empty_files_at_capacity_complete_without_a_peer" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try empty_layout(&state, 64);
    try context.expect_result(try state.invoke(&.{
        "fetch", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), null);
    var directory = try state.directory.dir.openDir(
        testing_io,
        "download",
        .{ .iterate = true },
    );
    defer directory.close(testing_io);
    var count: usize = 0;
    var buffer: [2048]u8 = undefined;
    var reader = directory.iterate();
    while (try reader.next(testing_io)) |entry| {
        try state.expect_file(try std.fmt.bufPrint(&buffer, "download/{s}", .{entry.name}), "");
        count += 1;
    }
    try std.testing.expectEqual(@as(usize, 64), count);
}
test "integration multifile: test_fresh_download_preserves_existing_root" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    try state.directory.dir.createDirPath(testing_io, "download");
    try state.write("download/preserve", "untouched");
    try context.expect_result(try state.invoke(&.{
        "fetch", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), "PathAlreadyExists");
    try state.expect_file("download/preserve", "untouched");
}
test "integration multifile: test_invalid_file_layouts_fail_before_output_creation" {
    const variants = [_][]const File{
        &.{ .{ .len = 1, .path = &.{"same"} }, .{ .len = 1, .path = &.{"same"} } },
        &.{ .{ .len = 1, .path = &.{"a"} }, .{ .len = 1, .path = &.{ "a", "b" } } },
        &.{.{ .len = 1, .path = &.{"../outside"} }},
        &.{.{ .len = 1, .path = &.{ "..", "outside" } }},
        &.{ .{ .len = 1, .path = &.{"UPPER"} }, .{ .len = 1, .path = &.{"upper"} } },
    };
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    for (0..6) |index| {
        if (index < variants.len) {
            try torrent(&state, variants[index]);
        } else try empty_layout(&state, 65);
        const result = try state.invoke(&.{ "fetch", "data.torrent", "127.0.0.1:1", "download" });
        switch (result.term) {
            .exited => |code| try std.testing.expect(code != 0),
            else => return error.UnexpectedTermination,
        }
        try std.testing.expectError(
            error.FileNotFound,
            state.directory.dir.openDir(testing_io, "download", .{}),
        );
    }
}

test "integration multifile: test_resume_refuses_symlink_components_and_never_writes_outside_root" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    for (0..3) |kind| {
        var state: context.Context = undefined;
        try init(&state);
        defer state.deinit();
        try tree(&state, "outside", &state.data.data, false);
        const dir = state.directory.dir;
        const io = testing_io;
        if (kind == 0) {
            try dir.symLink(io, "outside", "download", .{ .is_directory = true });
        } else {
            try dir.createDirPath(io, "download");
            if (kind == 1) {
                try dir.symLink(io, "../outside/nested", "download/nested", .{
                    .is_directory = true,
                });
            } else try dir.symLink(io, "../outside/a", "download/a", .{});
        }
        const result = try state.invoke(&.{ "resume", "data.torrent", "127.0.0.1:1", "download" });
        switch (result.term) {
            .exited => |code| try std.testing.expect(code != 0),
            else => return error.UnexpectedTermination,
        }
        try tree(&state, "outside", &state.data.data, true);
    }
}

fn start_seed(state: *context.Context) !seed.Seeder {
    try tree(state, "source", &state.data.data, false);
    return seed.Seeder.start(state, "3000");
}
test "integration multifile: test_seeder_serves_non_aligned_cross_file_ranges" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    var seeder = try start_seed(&state);
    defer seeder.child.kill(testing_io);
    const connection = try seed.connect(seeder.address, &state.data);
    {
        defer connection.stream.close(testing_io);
        const requests = [_][3]u32{ .{ 0, 4990, 30 }, .{ 0, 11990, 40 }, .{ 1, 0, 7233 } };
        var buffer: [16393]u8 = undefined;
        for (requests) |item| {
            const sent = seed.request(item[0], item[1], item[2]);
            try connection.write_all(&sent);
            const response = try connection.read_frame(&buffer);
            try std.testing.expectEqual(@as(u8, 7), response[0]);
            try std.testing.expectEqualSlices(u8, sent[5..13], response[1..9]);
            const start = item[0] * fixture.piece_len + item[1];
            try std.testing.expectEqualSlices(
                u8,
                state.data.data[start..][0..item[2]],
                response[9..],
            );
        }
    }
    try seeder.finish(&state, null);
    try tree(&state, "source", &state.data.data, true);
}
test "integration multifile: test_seed_to_fetch_between_zig_processes" {
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    var seeder = try start_seed(&state);
    defer seeder.child.kill(testing_io);
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{seeder.address});
    try context.expect_result(
        try state.invoke(&.{ "fetch", "data.torrent", text, "download", context.transfer_ms }),
        null,
    );
    try seeder.finish(&state, null);
    try tree(&state, "download", &state.data.data, true);
}
test "integration multifile: test_killed_transfer_resumes_after_cross_file_piece_write" {
    const io = testing_io;
    var state: context.Context = undefined;
    try init(&state);
    defer state.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    var record: tcp.Observations = .{};
    var worker = try io.concurrent(
        tcp.serve_observed,
        .{ io, &listener, tcp.Mode.crash, &state.data, &record },
    );
    defer _ = worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{listener.socket.address});
    var child = try state.spawn(&.{
        "fetch", "data.torrent", text, "download", context.transfer_ms,
    });
    defer child.kill(io);
    try record.ready.waitTimeout(io, network.deadline(io, 5000));
    child.kill(io);
    record.release.set(io);
    try worker.await(io);
    try tree(&state, "download", state.data.data[0..32768], true);
    try transfer(&state, true, 2);
}
