# Idle seed cancellation diagnosis

The new cross-transport PEX tests exposed a teardown hang in the standard Zig
0.17 macOS test runtime. The original executable still reproduces it. This work
changes the network test fixture to exercise the existing bounded production
runtime and restores an infinite listener with explicit cancellation assertions.
It adds no shipped runtime workaround, allocation, dependency or polling loop.

Evidence is in `verification/idle-seed-cancellation/`.

The exact archived test executable fails the bounded protocol repeat after three
successful cases. Two diagnostic-only executables also hang, after30 and63 cases
respectively; a finer concurrent-boundary run fails after45 cases. The failed
processes are terminated by their independent guard and remain failures.
The traces match the canceled Future to the worker and show its cancellation
changing to acknowledged during Group.concurrent, followed by continued awaits.

`allocator-cancel.zig` is an intentionally failing standalone diagnostic, outside
the project test graph. An isolated page-backed I/O runtime leaves cancellation
pending, then allocates through std.testing.allocator while the parent holds the
self-debug-info lock. The later checkCancel unexpectedly succeeds. The assertion
records `expected error.Canceled, found void`. Local standard-library source
shows debug allocation capturing a stack, MachO unwind acquiring the debug-info
mutex with cancelable I/O, and stack iteration falling back on an unwind error.
The exact toolchain/source hashes and negative result are retained. The paired
`pool-cancel.zig` uses the production fixed pool under the same held lock and
passes: the pending cancellation is preserved. An earlier
version of this diagnostic deadlocks on its own deferred free while holding the
lock; its termination is marked invalid diagnostic, not a product failure.

Production uses io/runtime.zig with the fixed io/pool.zig allocator and warmed
workers. UtpSeedFixture now owns that same Runtime, allocated and destroyed at
startup/teardown through std.testing.allocator. Its serving task and cancellation
use that runtime; client peers retain the standard test I/O. The finite
connections_limit workaround is removed. Each port test closes its two peers,
explicitly expects Canceled, checks listener/connection cleanup and verifies that
the UDP address can bind again.

The corrected frozen test binary passes100 rounds of all four v2/hybrid and
IPv4/IPv6 port tests:400 cases, no error logs or leaks, exit0, unchanged binary
hash. Only src/session/v2_seed.zig differs from the original949-file snapshot.
The complete source and corrected test executable archive is read back against
its manifest. Frozen format/build pass; the complete native graph passes23/23 steps with2307
passes and five skips. The I/O audit passes with64 balanced pool acquisitions/
releases, peak24, zero denial and zero remaining slots, recorded in
`runtime-result.json`. The working-tree version adds only tuple formatting to
keep lines within100 columns; its separate format/build checks also pass. No SDK graph or performance measurement is rerun
for this test-only change. The separate SDK seeder pause/resume cohorts and the
first failing complete SDK run are not reclassified by this result.
