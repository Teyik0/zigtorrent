def r(p, a, b):
    t = open(p).read(); assert t.count(a) == 1, (p, t.count(a)); open(p, 'w').write(t.replace(a, b))
r('src/net/utp/multiplexer.zig', """        self.closed = true;
        self.router.clear();
        self.wake(io);
        if (self.failure) |err| return err;""", """        self.closed = true;
        std.debug.print("mux queue_full={d} pool_full={d}\\n", .{
            self.router.counters.queue_full, self.router.counters.pool_full,
        });
        self.router.clear();
        self.wake(io);
        if (self.failure) |err| return err;""")
r('tests/integration/utp_v2_cli.zig', """    if (result.term != .exited or result.term.exited != 0)
        std.debug.print("uTP v2 CLI child""", """    if (result.stderr.len != 0)
        std.debug.print("uTP v2 CLI child""")
