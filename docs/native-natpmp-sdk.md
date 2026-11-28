# Native NAT-PMP SDK integration

2026-11-09. Native Engine ownership and the stop-publication fix have their own
qualified checkpoint in [native-natpmp-engine.md](native-natpmp-engine.md).
The newer ABI/SDK checkpoint described here has targeted validation only.
It is not covered by that earlier complete native graph or by the181-step SDK
checkpoint preceding NAT-PMP.

The native Bun/Node Engine now exposes `natpmp_start(options)`,
`natpmp_snapshot()` and `natpmp_stop()`. Start requires an explicit numeric IPv4
gateway endpoint and at least one owned TCP/UDP internal port. Optional local
IPv4 binding and lease lifetime are bounded. The default lifetime is7200 seconds.
Hostnames, IPv6 gateways, multicast/unspecified gateways and invalid lease/port
values are refused. Start admits background mapping work; callers observe its
phase and health through snapshots. It does not wait for a router grant.

Snapshots retain the external IPv4 observation, up to two active protocol
mappings, absolute boot-clock expiry in bigint milliseconds, exact u64 traffic
counters and restart count. Worker error, gateway refusal code, cleanup error
and cleanup gateway code remain distinct. Stopping withdraws publication before
network cleanup. A stopped snapshot can retain the preceding worker/cleanup
diagnostics; it does not claim remote deletion succeeded when cleanup failed.
Engine close returns a retained cleanup failure and still tears down its runtime.

ABI operations52/53/54 use a bounded40-byte command header and at most256 address
bytes. The snapshot has a128-byte fixed header and at most256 error-name bytes.
Reserved fields, payload lengths, address families, mapping fields and output
capacity are validated. Decoding owns parsed numeric addresses and borrows no
command strings for later worker use. Controls pass the existing Engine session
ownership guard before lifecycle work. New error codes are appended after407;
existing values retain their identity. The new module's tests are reachable from
the existing binding import in `zig build test`.

## Targeted evidence

- Three native ABI codec tests pass on a frozen1052-file source closure.
- Five pure SDK codec/facade tests pass, with199 assertions: bounds, hostile
  getters, malformed/aliased outputs, exact counters/expiry, session ownership
  and refusal of false stop acknowledgements.
- Source/public type checks, generated-error checks and focused lint pass.
- The new native addon builds from frozen source with no source changes.
- Real UDP fixtures pass under Bun and Node: mappings of both protocols,
  caller-option mutation, duplicate start, stop/restart/idempotence, Engine-close
  cleanup, gateway refusal and preservation of separate original/cleanup errors.
  Expected refusal is asserted, including the exact close error.

The first Bun fixture failed because its oracle expected a zero suggested
external port on creation. Existing service and wire code request the selected
internal port for a new mapping and zero for deletion. A corrected fixture in
a new frozen source copy asserts those exact fields. The native runtime was
not rebuilt or changed between failure and successful reruns. Both fixture
versions and outcomes remain retained.

The addon SHA256 is
`c5336b411960d021788a5da518823caccb368317d0d6225de76c1e1d557a6754`.
Detailed sources/manifests/logs live in `verification/natpmp-sdk-20261109/`.
The wire oracle is a local independent Node UDP server, not a hardware router
or public Internet NAT test. No throughput/CPU comparison is qualified here.

## Remaining gates

The default build and I/O audit now pass for this newer ABI/SDK source closure.
Complete native and SDK/package checks remain to run. The existing2636-pass native
and181-step SDK results belong to earlier, explicitly different checkpoints.
The dedicated target is `zig build test-natpmp-sdk`; the scenarios are also in
the complete SDK graph. The native ownership dispatch test now passes; see the follow-up below.

There is no automatic gateway discovery, DHT/tracker publication, UPnP/PCP
arbitration, browser NAT-PMP API or new capability flag. Caller-supplied gateway
observations are not cryptographic public-address proof. Downstream publication
must retain configured authority, owner generation and active lease validity,
and withdraw on stop, expiry, address change and reboot. Tofu remains on its
existing libtorrent adapter and older SDK dependency.

## Frozen build and audit follow-up, 2026-11-09

The v3 closure completes the default build (4/4 steps) and audit (3/3 steps),
with normal terminal captures and no source changes. Their executables and logs
have archive readback in `default-build-evidence.json` and `audit-evidence.json`
under the verification directory above. Both archives link the exact source
archive retained by `targeted-evidence.json`.

The audit reports Engine storage90176256 bytes, native binding storage94417152
bytes, Bun bridge22771072 bytes and Node bridge22771136 bytes. Its bounded pool
exercise acquires and releases64 slots after startup, ends with zero slots in
use and records zero denials. These are structural budgets and a pool exercise,
not universal process RSS measurements or an allocation trace of every transfer.

Full graphs, the current-package128-cycle reconnect stress and RTC still require
a separate admission with at least4GiB available; this follow-up grants no lane.

The targeted native dispatch check also passes on v3: one named behavior plus
ten import sentinels,11/11, complete natural terminal capture13.16 seconds and
unchanged sources. Foreign session commands52/53/54 are refused before service
access; owned snapshot/stop return the expected stopped state, and post-close
access fails. `dispatch-result.json` and `dispatch-evidence.json` retain the
terminal result, executable, logs and exact source-archive linkage. This does
not replace the complete native graph or package qualification.

## SDK renewal and expiry follow-up, 2026-11-09

The independent UDP fixture now grants two-second leases while the caller still
requests120 seconds. It checks that renewals suggest the gateway-assigned ports,
that both protocols obtain later absolute expiries, and that neither mapping
remains in SDK snapshots after unanswered renewals outlive those grants. Pending
retries report phase `mapping` without fabricating a worker error. Stop cancels
those retries, withdraws the external observation, and deletes both owned
mappings with successful cleanup. The original restart/refusal scenarios are
retained; mock-router lease state resets on deletion.

All three scenarios pass under Bun and Node, six runtime scenarios total, with
normal complete captures in4.48s and3.91s. The addon remains byte-identical to
the earlier targeted result; no native runtime was rebuilt. All1053 source inputs
and five generated bundles remain unchanged during the runs. Source typecheck
(522 files) and focused lint pass after fixture edits. Initial formatter/linter
preparation issues are recorded separately and did not run a network fixture.

Evidence lives in `verification/natpmp-sdk-renewal-20261109/`. Its readback-verified
overlay archive retains the new fixture, manifests, captures and verifier; the
unchanged complete source, generated bundles and addon are retained by the pinned
parent archive in `natpmp-sdk-20261109/targeted-evidence.json`. This composite
evidence does not imply new complete-native/full-SDK/package qualification,
hardware-router interoperability, DHT publication or a performance comparison.

After those frozen runs, one working-tree test assertion in bindings/engine.zig
was wrapped to respect100 columns, with exact one-replacement verification.
Global working-tree `zig fmt --check build.zig src` passes. That formatting-only
change is outside the frozen runtime closure; no new working-tree default build
or complete native test is claimed. The source and SHA transition are retained
in `natpmp-sdk-renewal-20261109/post-run-working-style.json`.
