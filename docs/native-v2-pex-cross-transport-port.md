# TCP listen endpoints learned over uTP

A peer connected over uTP can announce a separate TCP listener in the BEP10 `p`
field. The outgoing-PEX registry previously discarded that field for every
incoming uTP connection. The later overlay now publishes the explicitly
announced TCP endpoint with flag0, while still omitting an unannounced UDP source
port. Verified outgoing uTP connections retain their actual endpoint and flag0x14.

This follows [BEP10](https://www.bittorrent.org/beps/bep_0010.html), which defines
`p` as a TCP listen port, and avoids inferring UDP reachability from that field.
It adds no reservation, allocation, dependency or worker.

Evidence: `docs/verification/v2-pex-cross-transport-port/`.

- A unit RED observes the missing contact. A real uTP RED times out waiting for
  the omitted contact. Both failures are preserved.
- After the correction,18 targeted tests pass. Four real native network cases
  cover v2/hybrid and IPv4/IPv6. Two distinct peers handshake over uTP; the first
  advertises a separately bound TCP listener and the second learns it under
  remote PEX ID9 with flag0. A real TCP connect/accept completes at that endpoint.
- Omission and zero still suppress incoming contacts. The UDP source is never
  substituted; an independently verified outgoing uTP endpoint still uses0x14.

The949-file overlay with the finite test fixture passes format/build,
native23/23 (2307 passes/five skips), the I/O audit, and21/21 targeted SDK build
steps:56 incoming PEX cases,16 useful outgoing cases and ten wire cases. Four
additional authorized-private-tracker cases pass. Both source archives and all
three native/WASM artifacts were read back and checked against their hashes.
It is not in the948-file outgoing-PEX checkpoint whose complete SDK graph is
qualified independently with complete SDK107/107 on its protected retry. Native IPv6 loopback tests do not establish
C++ IPv6 interoperation, automatic family fallback or a dual listener in Tofu.


## Teardown failure remains separate

The initial full native overlay run hangs during the new hybrid IPv4 fixture's
teardown. A live stack sample shows its Future.cancel waiting while the seed
awaits its completion queue. The diagnostic executable, initial949-file source,
logs and stack sample are retained. The exact owned test process was terminated;
its native qualification is a failure, not a passing result. LLDB attach did not
complete and the owned diagnostic processes were stopped.

The port fixture now has a finite two-connection lifetime, matching the two peers
used by the port test. This changes tests only. The18 focused tests pass again.
It does not resolve or establish the cause of the observed idle-cancellation
hang. The native global retry has a600-second process-group guard and retains
its own source manifest/test-only overlay and command outputs.

A separate runtime stress derives from the unchanged frozen staged-transfer
fixture and waits for active_connections==0 before eight source pause/resume
cycles per format/runtime. It uses real SDK Engine runtimes rather than
std.testing.io and has a bounded external guard. Its outcomes are recorded in
`idle-runtime-*-status.json`; they must not be generalized into a resolution of
the captured test-executor hang.


The corrected949-file fixture source now passes its native global graph,
audit and all86 targeted SDK cases. This is a passing result for the revised
port-test scenario, not a conversion of the initial cancellation hang into a
success. Separate32-cycle seeder pause/resume campaigns pass under Bun/Node on
each of the948-file and949-file addons; cohorts remain separate. The current
949-file addon SHA256 is
`5102249ab0607870946d18b082c027078593dc72e73a6f84fd9a1c4f291d1437`.
`result.json` records the exact manifests, statuses and archive readback hashes.


A later [cancellation diagnosis](native-idle-seed-cancellation.md) identifies
cancellation consumed during standard Zig0.17 macOS debug-allocator stack
unwinding under contention. The fixture now uses the existing production bounded
I/O Runtime, removes the finite-connection workaround and explicitly checks
cancellation of the infinite listener. Its400 repeated v2/hybrid IPv4/IPv6 cases
pass on a separately archived frozen test executable. Complete native validation
is tracked separately in verification/idle-seed-cancellation/runtime-result.json;
this does not rewrite the initial hang or qualify every SDK cancellation race.
