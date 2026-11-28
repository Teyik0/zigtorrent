# Native metadata transport fallback foundation

Low-level metadata.fetch/fetch_v2 can explicitly enable transport_fallback while
retaining the existing strict transport defaults. Both attempts share the same
peer identity, expected info hash, caller buffers and original overall deadline.
This is native plumbing for generic magnet fallback; it is not yet wired to the
magnet, layer-hydration or v1 swarm paths or exposed by SDK start.

The first attempt gets at most half the remaining overall time and3000ms. The
alternate gets at most the remaining time and3000ms. An expired deadline fails
without opening a socket. Separate operation and connection/finish deadlines
leave a bounded25ms close grace inside the original total budget. TCP close
resets its channel timeout for that grace; uTP retains the total connection
ceiling while each operation remains limited to its attempt budget.

Fallback only handles the shared connectivity-error classification. Identity,
metadata authentication, resource and input-validation errors remain final for
that endpoint. The caller must provide an existing, nonoverlapping uTP workspace
before either connection; no new workspace, allocation or worker is introduced
by the retry. Traversal/metadata decoding stays bounded in the existing buffers.

Evidence: verification/metadata-transport-fallback/.

- The old implementation fails a real TCP-to-uTP metadata case with
  ConnectionRefused. The source, binary and negative result are retained.
-18 focused tests pass, including real v1, hybrid-upgrade, full-v2 and IPv4/IPv6
  metadata, rejection of corrupt bytes, and unchanged data-fallback tests.
- A stalled TCP peer reads the initial handshake, waits for EOF and acknowledges
  close. The subsequent uTP peer asserts that EOF was observed and records the
  same peer ID. Both families pass under the bounded production I/O runtime.
- Pure deadline tests cover reserved alternate time, the per-attempt cap,
  exhausted budgets and arithmetic overflow. Missing/aliased buffers and invalid
  or expired deadlines fail before network access.
- A test used the unavailable Zig0.17 Timestamp.fromMilliseconds constructor;
  that compilation failure is preserved. The test now uses nanoseconds.

The tests still allocate startup buffers through std.testing.allocator for leak
checks. Their serving tasks use the existing production runtime/pool to avoid
the separately reproduced debug-allocator cancellation problem. The classifier
was moved from v2_download into net/peer_failure rather than duplicated.

The frozen954-source format/build/native and targeted SDK qualification now passes on retry.
The independently qualified953-source direct-auto package remains immutable and
does not contain this foundation. These checks do not establish automatic family
switching, full generic auto transport, all cancellation races, Tofu production
integration, WebRTC or a new native/C++ benchmark.


The954-file qualification snapshot also captures concurrent uTP stream, close-test
and README changes. They were copied unchanged; concurrent-inputs.json records
both hashes and the differences from the953 baseline. The complete native/SDK
regression applies to this combined checkpoint, not an isolated metadata-only
runtime delta. The existing953 direct-auto package is a distinct artifact.


The first full954-file qualification fails19/23 native steps on NoSpaceLeft
while writing the unit-test executable. Its executed groups pass450 tests with
one skip; the I/O audit and SDK target do not run. The negative status, complete
output and guard record remain in failed-qualification.json. This is not a
passing full result; recovery must retain separate names and verify all inputs.


The retry completes native23/23, I/O audit and targeted SDK19/19 steps with all
954 source hashes unchanged. Native executed groups report2264 passes/one skip;
other unit groups are cached. Counts from cached groups are not re-counted as
new executions. The SDK checks cover existing explicit v1/v2 uTP paths, not a
new generic SDK auto option. result.json preserves initial_attempt alongside
successful retry steps, archive readback verification and artifact SHA256s.
The full SDK graph was not run for this954-source checkpoint; no package was
produced. Later working-tree swarm/layer fallback and shared budget extraction
are separate, not covered by this frozen result.
