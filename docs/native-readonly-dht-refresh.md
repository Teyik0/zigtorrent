# Native read-only DHT refresh

Status: qualified native code checkpoint. The policy-idle correction passes
format/build, native21/21 (1970 tests/one host skip), focused SDK13/13, audit and
the complete SDK101/101 graph (895.00 seconds). The addon hash is unchanged
before/after that graph. The70-file native package is sealed and its default Bun/Node loading and
controls pass. Production Tofu, browser and final
performance qualification remain separate requirements.

Engine.reannounce now accepts an active read-only DHT discovery worker as well
as the existing tracker lifecycle or DHT publisher. The command still queues
work rather than waiting for a network reply. A publisher consumes its existing
request; read-only discovery has a separate coalesced request and wake event.
No announce_peer is sent by the read-only worker.

The worker starts alongside magnet discovery, including imported metadata. It
uses the existing lookup workspace and serializes access with the initial
foreground lookup. Returned peers enter the bounded live inbox, including
updates for known endpoints. It never mutates Source.peers concurrently with
the transfer. A one-second minimum bounds repeated lookup attempts. Normal
initial discovery remains unchanged; periodic read-only retries are not added.

Source teardown and transfer work cancellation join the worker before borrowed
memory is released. Pause/resume creates a fresh worker and preserves existing
live contacts. The absolute transfer deadline remains authoritative; policy
deadline extensions are read from the existing atomic deadline. An unset policy
deadline uses the original transfer deadline. Private torrents retain their
existing rejection rules. Sources with a publisher keep the publisher path.

The task uses the existing prewarmed I/O pool. It adds no allocator, growing
container or production dependency. The new monitor fields, per-source future
and lookup mutex require a fresh structure/pool audit; the previous checkpoint's
memory totals do not qualify these additions.

## Evidence and boundaries

The previous qualified managed-discovery package reproduces InvalidTrackerStatus
on the new real SDK scenario. Its addon and the new checkpoint are kept separate.
Thirty-four targeted Zig tests pass before the additional startup/absolute-expiry
test is added. The UDP test checks read-only queries, two manual rounds, repeated
contact forwarding, coalescing, throttling and cancellation. A separate test
cancels while the lookup workspace is borrowed.

Both Bun and Node pass all six exact-transfer scenarios individually: v1, v2
and hybrid over TCP and uTP. Each requests an empty lookup while the initial
endpoint is silent, pauses, checks rejection while paused, resumes and requests
a lookup that supplies a working native seed. Every output is compared byte for
byte and no DHT announces are accepted. The build target
`zig build test-readonly-dht-sdk` includes both runtimes and joins the full SDK
graph. A fresh target replay and complete native graph are still running.

That target replay then passes13/13 and the initial complete native graph
passes21/21 with1969 tests and one host-alias skip. Its pool audit reports
64 balanced acquisitions/releases, peak24 and zero denied/in-use slots. Engine
is31554432 bytes and Live13720 bytes. This is a structure/synthetic pool audit,
not a whole-transfer heap trace.

Review finds that the one-second throttle was calculated before taking the
workspace mutex. Holding that mutex1100ms makes a new UDP regression fail: two
subsequent requests can start less than one second apart. The corrected code
sets the next permitted time after acquiring the workspace, and all12 targeted
DHT refresh/reannounce tests pass. The initial full graph does not qualify this
later production correction. See corrected-validation-status.json for its new
sequential format/build/focused-SDK/native/audit checks. Those corrected checks then
pass: native21/21,1969 tests/one host skip, focused SDK13/13 and audit. Their
binaries are archived as native-artifacts-throttle.tar.gz with exact hashes.

A separate test then reproduces premature worker shutdown after a dynamic
policy becomes idle and the original deadline passes. The worker now remains
cancellable between policy epochs, retaining queued manual requests until a
new active deadline permits lookup. The new UDP test expires the original
deadline, queues a request while idle, rearms the policy and receives the peer.
It also verifies that no lookup is sent during the expired idle period. Static
expiry still stops the worker. Policy polling is bounded to25ms, including
deadline changes during the one-second throttle wait.

This later source is frozen separately at /tmp/zt-readonly-dht-policy-snapshot;
its complete838-file archive,12 passing focused tests and sequential qualification
are under [verification/readonly-dht-policy](verification/readonly-dht-policy/).
It does not reuse the preceding native green result. An attempted shared-tree
probe encounters a concurrent DTLS parameter-shadowing compile error; that
failure is retained and the reproduction is rerun against the isolated source.

The first focused native compile fails on a shadowed helper name. The next UDP
fixture omits the required token field and fails; its corrected response passes.
The first SDK target passes TCP v1/v2, then expires on hybrid: two intentionally
silent five-second handshakes exceed the test's eight-second completion poll.
The retained diagnostic shows successful DHT lookup and an active handshake.
The fixture now bounds each silent attempt to1.5 seconds, with unchanged output,
pause/recovery and completion assertions. Both runtimes pass on the unchanged
production addon after that fixture correction. None of these failed attempts
is counted as a successful gate.

Sources are frozen at /tmp/zt-readonly-dht-snapshot. Reconstruct the source
archive and ordered supplements in
[verification/readonly-dht-refresh](verification/readonly-dht-refresh/).
The base is the qualified managed-discovery checkpoint; later shared WebRTC and
uTP changes are excluded. Sources, manifests, commands, statuses and separate
stdout/stderr captures are retained. The initial frozen build helper's extra
blank line also produces a retained format failure before its formatting fix.

This does not establish outgoing seed connections, peer recycling, automatic
transport/family fallback, dual-swarm operation, final pause-race elimination or
production Tofu integration. The native/reference performance cohort uses the
preceding immutable managed-discovery checkpoint and does not measure this
worker or the full SDK Engine.


The policy checkpoint's complete SDK graph finishes101/101. Its addon SHA-256
is e4506e02f94772e4d26087585c3e99a6a76d9f58a1d4d65120bfe95bc73921dc before and
after the graph. The final native result is1970 passes/one host-alias skip;
all21 steps and the pool audit pass. The native package is sealed at
/tmp/zt-readonly-dht-sdk, with archive and per-file hash verification. Consult readonly-dht-policy/frozen-sdk.json's qualified
field and package-state.json before using it: code qualification alone does not
prove default packaged factory resolution. Later standalone Engine benchmark
work and shared RTC/uTP changes are outside this frozen code checkpoint.
