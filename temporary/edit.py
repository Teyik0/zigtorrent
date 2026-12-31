import sys
name = sys.argv[1]
def change(path, old, new):
    text = open(path, encoding="utf-8", newline="").read()
    assert text.count(old) == 1, (path, text.count(old), old)
    open(path, "w", encoding="utf-8", newline="").write(text.replace(old, new))
swarm = "src/session/swarm.zig"
stream = "src/net/utp/stream.zig"
if name == "late_end":
    change(swarm, """    fn run(shared: *Shared, index: u8, address: Io.net.IpAddress) Result {
        defer shared.drop_budget(index);
        defer shared.release(index);
        download(shared""", """    fn run(shared: *Shared, index: u8, address: Io.net.IpAddress) Result {
        defer shared.io.sleep(.fromMilliseconds(40), .awake) catch {};
        defer shared.drop_budget(index);
        defer shared.release(index);
        download(shared""")
    change("src/session/incoming_swarm_test.zig", """    try fixture.download(.{
        .peers = &.{server.socket.address},
        .peers_max = 1,
        .peer_timeout_ms = 1500,
    });""", """    fixture.download(.{
        .peers = &.{server.socket.address},
        .peers_max = 1,
        .peer_timeout_ms = 1500,
    }) catch |err| {
        std.debug.print("SEED refused {} served {d}\\n", .{ seed.refused, seed.served_blocks });
        return err;
    };""")
elif name == "no_end_mark":
    change(swarm, "        self.leaving.set(worker);\n", "")
elif name == "no_start_mark":
    change(swarm, """    shared.mark_connecting(worker);
    start_worker(select, shared, worker, entry.address""", """    start_worker(select, shared, worker, entry.address""")
elif name == "no_limit":
    change(swarm, "    if (now_ms(shared.io) < parked.expires_ms) {", "    if (parked.expires_ms != 0) {")
elif name == "keep_parked":
    change(swarm, "    if (shared.parked) |parked| shared.refuse_inbound(parked.accepted);\n", "")
elif name == "no_evict_rule":
    change(swarm, "if (self.leaving.isSet(worker) or self.evict[worker].load(.acquire)) return true;", "if (self.leaving.isSet(worker)) return true;")
elif name == "victim_first":
    change(swarm, "        if (self.place_opening(limit)) return true;\n", "")
    change(swarm, "            .peers_max = @intCast(limit),\n        }) orelse return false;", "            .peers_max = @intCast(limit),\n        }) orelse return self.place_opening(limit);")
elif name == "no_reset":
    change(swarm, """) !bool {
    shared.evict[worker].store(false, .release);
""", """) !bool {
""")
elif name == "left_keeps_flag":
    change(swarm, """        self.leaving.unset(worker);
        self.evict[worker].store(false, .release);
""", """        self.leaving.unset(worker);
""")
elif name == "any_place":
    change(swarm, "return (self.leaving.findFirstSet() orelse limit) < limit;", "return self.leaving.count() != 0;")
elif name == "never_left":
    change(swarm, """        self.connecting_since_ms[worker] = null;
        self.leaving.unset(worker);
""", """        self.connecting_since_ms[worker] = null;
""")
elif name == "print_fin":
    change(stream, "            self.fins += 1;\n", """            self.fins += 1;
            std.debug.print("FIN {d} ack {d} peer {d}\\n", .{ self.fins, message.ack_nr, self.remote_fin });
""")
elif name == "no_drain":
    change(stream, """        while (batches < receive_batch_max) : (batches += 1) {
            const wake_us = try self.operation_time(finish_us);
            if (try self.receive_batch(wake_us) == 0) return;""", """        while (batches < receive_batch_max) : (batches += 1) {
            const wake_us = try self.operation_time(finish_us);
            if (@import("builtin").os.tag == .windows) return;
            if (try self.receive_batch(wake_us) == 0) return;""")
elif name == "say_failure":
    change("src/session/engine.zig", """        self.run_job(io) catch |err| {
            self.host().abandon(io);""", """        self.run_job(io) catch |err| {
            std.debug.print("WHY {s} mode {s}\\n", .{ @errorName(err), @tagName(self.mode) });
            if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
            self.host().abandon(io);""")
    change("src/session/engine.zig", """            const failure = self.expired_failure(err);
            self.failure = failure;
""", """            const failure = self.expired_failure(err);
            std.debug.print("ENDED {s} mode {s}\\n", .{ @errorName(failure), @tagName(self.mode) });
            self.failure = failure;
""")
elif name == "say_drops":
    listener = "src/session/incoming_listener.zig"
    change(listener, """            if (err == error.Canceled) return err;
            self.reject();
            return;
        };
        errdefer prefixed.clear();""", """            std.debug.print("DROP prefix {s}\\n", .{@errorName(err)});
            if (err == error.Canceled) return err;
            self.reject();
            return;
        };
        errdefer prefixed.clear();""")
    change(listener, """            prefixed.clear();
            if (err == error.Canceled) return err;
            self.reject();""", """            prefixed.clear();
            std.debug.print("DROP dispatch {s}\\n", .{@errorName(err)});
            if (err == error.Canceled) return err;
            self.reject();""")
    change(listener, """        transferred = true;
    }

    fn reject(""", """        transferred = true;
        std.debug.print("PASSED listener\\n", .{});
    }

    fn reject(""")
    change(swarm, """        download_incoming(shared, index, address, accepted) catch |err| {
            return""", """        std.debug.print("INCOMING worker {d}\\n", .{index});
        download_incoming(shared, index, address, accepted) catch |err| {
            std.debug.print("INCOMING {s}\\n", .{@errorName(err)});
            if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
            return""")
    change("src/session/seed_core.zig", "                if (monitor) |value| try value.peer_failed(session.io);", """                std.debug.print("SEED PEER {s}\\n", .{@errorName(err)});
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                if (monitor) |value| try value.peer_failed(session.io);""")
else:
    raise SystemExit(name)
