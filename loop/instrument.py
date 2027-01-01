import sys
def r(p, a, b):
    t = open(p).read(); assert t.count(a) == 1, (p, t.count(a)); open(p, 'w').write(t.replace(a, b))
p = 'src/net/utp/multiplexer.zig'
r(p, "        self.closed = true;\n        self.router.clear();\n        self.wake(io);\n        if (self.failure) |err| return err;", """        self.closed = true;
        std.debug.print("mux queue_full={d} replaced={d}\\n", .{ self.router.counters.queue_full, self.router.counters.pool_full });
        self.router.clear();
        self.wake(io);
        if (self.failure) |err| return err;""")
if sys.argv[1] == 'fixed':
    r(p, "            self.datagrams[entry.tail].set(bytes);\n", "            self.datagrams[entry.tail].set(bytes);\n            self.counters.pool_full +|= 1;\n")
