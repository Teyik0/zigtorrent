# Shared TCP routes for dynamic and automatic download seeding

The native Engine now supplies its configured TCP listener to download jobs with
`seed_after_download`, including dynamic file selection. Before metadata and
storage preparation, the incoming manager reports the actual shared endpoint but
does not register an unknown identity. Prepared v1/v2 handlers then acquire a
generation-checked route. Hybrid torrents register both validated identities.

Stopping an epoch joins its workers and retires only its route. Restart attaches
the same prepared storage/metadata to a fresh ticket without moving its server
cell or reopening the global socket. Worker/publication admission failure releases
the route so a later retry can proceed. Fatal listener errors propagate their
original cause through transfer snapshots and completion. The existing per-job
TCP/uTP behavior remains available when no shared listener is configured.

The frozen source is in verification/shared-session-listener/downloads. Its24
focused native tests pass, including actual verified partial-piece reads, pause/
resume, unknown or retired identity rejection, failed launch rollback, conflicting
identity isolation and takeover after retirement. Engine coverage combines another
v1 seed with cached automatic/dynamic v2 and hybrid transfers on one endpoint.
Source TypeScript checking and the extended SDK test's lint check pass.

The first focused capture failed compilation because a nested conditional needed
braces. The next passed22 of23 tests: its generic seed-read helper incorrectly
waited for phase `seeding` on a dynamic transfer, whose real complete/listening
phase is `complete`. A separate readiness helper now checks that contract; all23
then passed. The final source adds failed-launch/duplicate-owner coverage and
passes24. Each failure and its source archive remains separate.

Full format/build/native/audit/SDK qualification is queued after the preceding
public-listener SDK graph. The new C++ gate is extended to cached automatic/dynamic
v1/v2/hybrid jobs, with exact bytes, independent C++ verification/flush, zero new
writes during rehash and another torrent available throughout pause. These new
C++ cases are not yet qualified. A46-group installed-default-package matrix is
prepared, including the shared listener and LSD APIs, but has not executed.

Inactive compiler intermediates were reclaimed with a hash journal. Three
inactive functional test executables were archived, readback verified and
transparently compressed with unchanged bytes, paths, permissions and timestamps.
The benchmark artifacts and sources were preserved.

This is incoming seeding during/after a download. Receiving requested download
payloads through an incoming peer is a separate unimplemented requirement. Shared
uTP/DHT ownership, simultaneous dual-family listeners, WebRTC/browser work and
production Tofu migration remain open. A fresh read of Tofu's native.ts/service.ts
still finds the libtorrent production adapter. No new benchmark or causal repair
of the original duplicate-peer-id/EndOfStream race is claimed.

The preceding standalone public-listener source now passes SDK175/175 and is
sealed separately in328 members with archive SHA256
55cc281500ec498e3f8b63fdb03dad8084d9f584120648443c62b418f8b6fdb7.

The first shared-download global attempt is invalidated as mixed source. Two
column-limit edits were accidentally copied into its snapshot after its queued
format/build started. Its38 exact C++ downloads per runtime remain diagnostic
observations, not a qualified checkpoint. The native capture was explicitly
interrupted and its supervisor retained the failed status and source/verifier
changes. The pending package waiter was stopped before staging anything. Both
source revisions, logs and fixtures are retained. A fresh style snapshot with its
own manifest, archive and output prefixes repeats all gates; it has no source
mutation planned during qualification.

The replacement immutable style snapshot now passes format/build and the expanded
C++ gate:38 exact downloads per runtime,76 total, including all cached automatic/
dynamic v1/v2/hybrid cases and zero rehash writes. Full native collection is running;
audit and the complete SDK graph follow. The46-group default installed-package
matrix is queued strictly after their success. These results do not rehabilitate
the mixed-source attempt. See downloads/style-state.json and style-*-status.json.
