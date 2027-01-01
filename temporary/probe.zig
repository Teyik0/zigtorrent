
fn probe_start(engine: *engine_module.Engine, swarm: *Swarm, name: []const u8, files: []const u8, saved: []const u8) !u32 {
    var output: [engine_module.path_bytes_max]u8 = undefined;
    return engine.start(.{
        .magnet = swarm.setup.uri[0..swarm.setup.uri_len],
        .torrent = swarm.setup.envelope[0..swarm.setup.envelope_len],
        .output_path = try swarm.path(name, &output),
        .keep_discovering = true,
        .dynamic_selection = true,
        .file_priorities = files,
        .seed_after_download = .{},
        .timeout_ms = 30000,
        .resume_data = saved,
    });
}

fn probe_show(label: []const u8, engine: *engine_module.Engine, handle: u32) !void {
    const s = try engine.torrent_status(handle);
    const t = try engine.session_stats();
    std.debug.print("PROBE   {s}: state {t} finished {} error '{s}' pieces {d}/{d} wanted {d}/{d} uploaded {d} downloaded {d} | pieces failed {d} banned {d}\n", .{
        label, s.state, s.finished, s.error_name, s.pieces_verified, s.piece_count, s.total_wanted_done_bytes, s.total_wanted_bytes,
        s.total_upload_bytes, s.total_download_bytes, t.num_piece_failed, t.num_banned_peers,
    });
}

fn probe_file(swarm: *Swarm, path: []const u8, expected: []const u8) void {
    var bytes: [content_bytes_len + 1]u8 = undefined;
    const found = swarm.temporary.dir.readFile(testing_io, path, &bytes) catch |err| {
        std.debug.print("PROBE   {s}: {t}\n", .{ path, err });
        return;
    };
    std.debug.print("PROBE   {s}: {d} bytes, right {}\n", .{ path, found.len, std.mem.eql(u8, expected, found) });
}

fn probe_case(files: []const u8, take: []const u8) !void {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    in_place.assign_defaults(Swarm, swarm);
    try swarm.init(&.{ 1, 1 });
    defer swarm.deinit();
    const a = swarm.setup.content[0..first_file_bytes_len];
    const b = swarm.setup.content[first_file_bytes_len..];
    try swarm.wait_selection_complete();
    try swarm.wait_handed_over();
    _ = try swarm.seeder.pause(swarm.seed_handle);
    const output = try std.testing.allocator.alloc(u8, engine_module.resume_bytes_max);
    defer std.testing.allocator.free(output);
    const saved = try swarm.leecher.save_resume_data(swarm.handle, output);
    try swarm.leecher.remove(swarm.handle);
    std.debug.print("PROBE saved with 1,1 then started with {any}, a peer takes {any}\n", .{ files, take });
    swarm.handle = try probe_start(swarm.leecher, swarm, "output", files, saved);
    try testing_io.sleep(.fromMilliseconds(2000), .awake);
    try probe_show("restarted", swarm.leecher, swarm.handle);
    const receiver = try open_engine();
    defer close_engine(receiver);
    const handle = try probe_start(receiver, swarm, "receiver", take, &.{});
    defer receiver.remove(handle) catch {};
    for (0..300) |_| {
        if ((try receiver.torrent_status(handle)).num_peers == 0)
            _ = receiver.connect_peer(handle, swarm.listening) catch {};
        try testing_io.sleep(.fromMilliseconds(20), .awake);
    }
    try probe_show("peer after 6 s", receiver, handle);
    try probe_show("we after 6 s", swarm.leecher, swarm.handle);
    probe_file(swarm, "receiver/a", a);
    probe_file(swarm, "receiver/b", b);
    probe_file(swarm, "output/a", a);
    probe_file(swarm, "output/b", b);
    _ = swarm.leecher.set_file_priorities(swarm.handle, &.{ 1, 1 }, false) catch |err|
        std.debug.print("PROBE   tick all: {t}\n", .{err});
    try testing_io.sleep(.fromMilliseconds(2000), .awake);
    try probe_show("all ticked, no source", swarm.leecher, swarm.handle);
    _ = try swarm.seeder.resume_transfer(swarm.seed_handle);
    for (0..200) |_| {
        _ = swarm.seeder.connect_peer(swarm.seed_handle, swarm.listening) catch {};
        try testing_io.sleep(.fromMilliseconds(20), .awake);
    }
    try probe_show("all ticked, with a source", swarm.leecher, swarm.handle);
    probe_file(swarm, "output/a", a);
    probe_file(swarm, "output/b", b);
}

test "probe selection narrowed at start" {
    try probe_case(&.{ 1, 1 }, &.{ 1, 1 });
    try probe_case(&.{ 0, 1 }, &.{ 0, 1 });
    try probe_case(&.{ 0, 1 }, &.{ 1, 1 });
    try probe_case(&.{ 1, 0 }, &.{ 1, 0 });
}
