# Generic native and SDK automatic transport

Generic Engine.start and SDK start now accept transport auto. This prefers TCP
and can retry uTP through metadata, v2 proof hydration, v1 swarm data and v2 data.
Both full-v2 magnets and legacy btih hybrid upgrades propagate the same setting.
Imported metadata, DHT/TLS start envelopes, auto-seeding configuration and
pause/resume retain it. Default/explicit transports remain strict. The download
preference does not add a second seed listener: auto-seeding listens on TCP.

The new ABI bit64 is accepted only on download starts and conflicts with the
forced-uTP bit2. Direct-v2 retains its existing bit128 layout. Seed/control
requests remain strict. Public/source declarations and consumer type assertions
are updated together; codec and native ABI tests cover flags and conflicts.

The v1 data retry now also reserves first-attempt time when peer timeout exceeds
the remaining global deadline. Its effective timeout survives piece/request
refresh and staged idle refresh. No worker, workspace or production allocation
is added. Existing verified prefix and lease/availability release are preserved.
The original total deadline still caps every operation and cleanup.

Evidence: verification/generic-transport-fallback/.

-48 codec tests and40 focused native ABI/envelope/deadline tests pass.
- Bun/Node each pass20 generic exact-byte transfers over IPv4/IPv6, combining
  v1, pure v2, hybrid btmh/dual/btih routes and imported/nonimported starts. Each
  then exports metadata and reimports/resumes offline with zero writes. Active
  auto-seed services additionally pause/resume; completed non-seeding transfers
  retain their existing complete state and cannot be resumed as paused.
- Each runtime also passes eight independent C++ uTP-only4MiB-class transfers:
  direct and generic, pure/hybrid, IPv4/IPv6. Each compares every output byte,
  verifies C++ incoming-uTP/upload accounting and reimports offline with zero
  writes. These functional checks are not a benchmark.
- The short-global-deadline v1 regression fails before with8/9 integration cases
  passing. A connect-only budget fix still fails after a piece refresh. Keeping
  its effective timeout across refresh gives9/9 passing cases, preserving exact
  prefix accounting and completion after flush.
- Missing-addon preparation, old-addon InvalidEngineRequest, codec rejection,
  initial TransferNotPaused test assumption, typecheck/lint preparation failures
  and both budget negatives are retained under separate evidence names.

The addon used by the initial focused SDK transfers predates the latest v1
budget adjustment and is archived separately. The final958-source format/build,
native23/23, audit and expanded SDK17/17 now pass, including that adjustment.
Sources and final binaries are archived and read back by SHA256 in
verification/generic-transport-fallback/native-target-result.json. The final
addon is933a86712ebbca04ac9296347b8e7944ec85e44ee2510b8e8f1b62b0ca2d269b.
The956-source foundation remains independently qualified. The complete958 SDK
graph now passes113/113. The75-file local package /tmp/zt-generic-auto-sdk also passes eight separate
package-name/default-factory Bun/Node groups, including generic and C++ transfers.
See verification/generic-transport-fallback/PACKAGE.md and package.json. This
package excludes the later960 family-fallback work.

Automatic family switching, simultaneous hybrid dual-swarm, production Tofu,
capacity/API gaps and final browser/native WebRTC validation remain open. Reserved
uTP/WASM/WebRTC files and Tofu product code were not changed here. Existing
benchmark results and prior immutable SDK packages remain separate.


Frozen958 format/build and native23/23 now pass, with2332 tests passed/one skip.
The I/O audit also passes. Engine structure is35633984 bytes, identical to the
956-source foundation. All reported static sizes and worker/task/workspace
capacities are unchanged.
This is a static budget/pool audit, not a whole-process allocation trace. The
expanded SDK auto target passes17/17. The complete SDK graph also passes113/113 with unchanged sources and verified
artifact archives. All eight package consumer groups now pass separately.
