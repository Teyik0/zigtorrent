# NAT-PMP Engine integration

2026-11-09 source delta, not compiled or qualified. The active SDK qualification
uses the earlier immutable Node phase-wait candidate and excludes this delta.

The native Engine owns one NAT-PMP service alongside its DHT, LSD and incoming
listener services. Explicit `natpmp_start(Config)`, `natpmp_snapshot()` and
`natpmp_stop()` use the existing startup-allocated runtime. Closing the Engine
stops mappings before releasing transfer sockets or the runtime. Gateway cleanup
failure remains observable in the service snapshot and is returned by Engine
close. Access after close is rejected and a new Engine initialization resets the
service. No automatic gateway discovery or mapping activation was added.

Service stop first cancels and joins renewal work, then atomically withdraws
both published leases and the external address. Gateway deletion follows that
withdrawal. Attempted mappings remain recorded until cleanup, so removing their
publication does not lose the owned deletion requests or cleanup diagnostics.
The lifecycle mutex prevents a concurrent restart from taking ownership during
cleanup. Gateway response correlation and boot-time lease expiry retain the
existing client and lease rules.

Three new tests are written: a UDP gateway observes publication at each deletion,
Engine lifecycle guards reject closed access, and a real local gateway sees both
owned deletions during Engine close. The latter uses the existing independent
literal-wire test gateway. This is a local gateway fixture, not Internet/router
interoperability or cryptographic proof of the external address. The fixture's
visibility-only exports permit reuse by the Engine test.

`zig fmt --check src/session/engine.zig src/natpmp` passed. Compilation, these
tests and all required global gates remain pending. Source hashes and the small
overlay archive are recorded under `verification/natpmp-engine-source/`.

SDK/ABI exposure, binding session checks, Bun/Node lifecycle tests, publication
into DHT and trackers, and mapping arbitration with UPnP/PCP remain open. A gateway
result alone must not authorize DHT public identity: core admission must retain
the explicit configured gateway, local endpoint, owner generation, active lease
and publication policy. Address changes, expiry, stop and gateway reboot must
withdraw any downstream proof. No new capability flag or SDK method is exposed
by this source delta.

Two newly added test loops initially exceeded100 columns by one character.
The v2 source overlay splits them into blocks; `source-only-v2.json` and
`red-manifest-v2.json` / `green-manifest-v2.json` identify the corrected candidates.
The original uncompiled overlay remains retained. A global format check also
passes for v2; no compilation or test result is implied by preparing these roots.

## Focused execution, 2026-11-09

The v2 test source reproduces the old stop defect with `expected 0, found 2`:
both gateway deletion requests observe publication still present. That original
test exit1 is retained. The corrected candidate passes21 tests: nine NAT-PMP
service behaviors, two Engine lifecycle behaviors and ten import sentinels.
Both captures are complete with no signal or timeout; both candidates' source
hashes remain unchanged. `focused-evidence.json` records verified archive readback
of source, logs, verifiers and both executables. Transparent binary compression
preserves bytes/mode/mtime; only the journaled regenerated objects were removed.

The complete native graph is now running against this green candidate with the
independent C++ uTP/IPv6 reference. It has no terminal verdict yet. SDK/ABI exposure
and downstream publication remain unimplemented, and the successful181-step SDK
checkpoint belongs to the earlier Node phase-wait source closure.

## Native gates completed, 2026-11-09

The green v2 Engine checkpoint subsequently passes the complete native graph:
23/23 steps,2636 tests passed and one skipped, in299.37 seconds. Frozen format,
default build and audit I/O also pass. Source and C++ reference hashes remain
unchanged. Audit measures Engine90176256 bytes and binding State94417152 bytes,
with64 balanced pool acquisitions/releases, zero used slots and zero denials.
These structural/pool observations are not whole-process RSS or a universal
post-start allocation trace. `native-gates-evidence.json` and
`retained-native-terminal.json` record archive readback and retained artifacts.

The first capture-wrapper preparation refused an already-existing format-log
prefix before spawning Zig. That exit1 and its diagnosis remain recorded; the
successful checks use distinct `frozen-*` prefixes. The failure was not relabeled
as a passing format command.

A later [ABI/SDK integration](native-natpmp-sdk.md) has separate targeted tests
and a newer addon. This Engine checkpoint does not qualify those later files.
