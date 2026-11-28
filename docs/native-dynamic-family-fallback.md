# Dynamic data-candidate fallback

The frozen962 addon still fails when a healthy other-family endpoint is injected
only after the first TCP peer completes its handshake and receives data requests.
The imported pure-v2 transfer has2500ms globally and5000ms per peer. It fails
Timeout with authenticated metadata,72770 total bytes and zero received/written/
verified bytes. A second negative test receives a valid PEX replacement during
the data wait and also fails with962. These logs remain in
verification/dynamic-family-fallback with their original failing verdicts.

The working correction drains the live inbox while the v2 data peer waits,
through the existing25ms bounded receiver polling. PEX updates immediately
reserve initial time for their eligible queued replacement. A shared transactional
inbox admission helper commits the cursor only when all contacts fit. Connection
and fallback copies retain the consumed revision. Counting honors strict uTP and
ignores active/done endpoints. Repeated announcements can only shorten the same
initial ceiling; they cannot push it out. The global uTP lifetime stays unchanged.
Requested useful progress or a local rate wait releases this initial ceiling and
prevents it from being rearmed. All state is bounded, with no new worker,
workspace, runtime allocation or production dependency.

Focused native coverage passes52 tests, including inbox updates during data wait,
duplicate update bounds, initial inactivity, requested progress, quotas, unlimited
idle compatibility, strict transport filtering and transactional pool exhaustion.
Bun passes four dynamic injection scenarios and Node passes four dynamic PEX
scenarios, with pure/hybrid imports, both family directions and a healthy uTP
source reached through auto transport. Independent Bun/Node C++ uTP tests pass eight
late-injection cases with exact72770 destination and uploaded bytes. Final SDK
format/typecheck and global qualification are recorded separately; preliminary
transfers do not qualify a later build or a complete SDK graph.

The earlier962 static-known-family checkpoint is separate. Its full SDK graph is
still running when this correction is prepared; the962 targeted and native
qualification cannot qualify these new sources. No new package, Tofu product
migration, browser/WebRTC result or performance measurement is claimed here.

Remaining cases include replacements arriving during an already blocked
handshake, broader post-progress replacement stress,
WAN/TLS trackers, simultaneous hybrid dual-swarm and actual product capacity/API
requirements. The global goal remains open.

The broad962 SDK graph exposes a compatibility regression in magnet_drip under
Bun and Node: peer_timeout_ms100 is a byte-idle interval, while useful block
progress deliberately has a3000ms floor. The first implementation also used100ms
as an absolute initial-block deadline. The refinement budgets initial useful
progress with that existing floor while preserving the original100ms byte-idle
policy. Candidate sharing and the global deadline remain bounded. Native focused
coverage now passes53 tests; the whole v2 engine SDK test is being rechecked.
The first963 source archive is retained but its queued qualification was stopped
before validation, since it predates this refinement. A new immutable snapshot
will be qualified independently. No failing962 result is promoted to green.

The post-progress diagnostic is now reproduced and corrected separately: the
first peer supplies a verified32768-byte piece before the other-family C++ source
is injected. A renewable inactivity/useful-block budget now reserves time for
new eligible candidates and shortens outstanding request deadlines. Requested
blocks refresh useful-work time; control traffic, duplicate candidate updates
and unrelated progress cannot extend an old missing request. The first absolute
ceiling remains released. Local quota waiting and explicitly unlimited idle
remain exempt as before. The fixed global lifetime is unchanged.

The expanded focused set passes64 native tests. Node passes four real PEX prefix
cases and Bun/Node pass eight independent C++ late-prefix cases, preserving32768
verified bytes and requesting only40002 from the replacement. The original failed
post-prefix run and failed native regression remain in
verification/dynamic-prefix-fallback. The initial-only963 and drip-compatible963
archives remain intact; their queued global runs were stopped before validation
so the combined source can be qualified once. All later final verdicts are
recorded in dynamic-prefix-fallback; no global success is implied by these
focused results. Blocked-handshake replacement, broader WAN/stress, final package,
product capacity/API migration and the dedicated browser/WebRTC work remain open.

The combined final963 snapshot now passes required format/build, complete native
23/23 with2354 passed tests and one skip, and the I/O audit. Every reported audit
field matches962: Engine35633984 bytes,64 balanced post-startup pool operations,
peak24 and zero in-use/denial. The963 source manifest remains unchanged. These
results are pinned in dynamic-prefix-fallback/native-audit-result.json. SDK auto,
expanded family and full graph still run sequentially; no new package is yet
qualified. The local package preparation script requires a passing complete SDK
graph and does not alter Tofu or previous qualified packages.

The combined963 SDK auto target now passes17/17 and its expanded family target
passes53/53 with172 real transfers across Bun/Node. All963 source hashes and
source/binary archive readbacks verify; addon
b35d97fc98a70a769ad06ef1046ea2feb724f562ed7e1933942ae388a0fe07d9.
The complete SDK graph is now running. This snapshot still has the separately
reproduced blocked-handshake late-contact failure; its correction is a later
source. The SDK full graph and later handshake change are not qualified by the
172 data/tracker/metadata cases. No new package is yet qualified.
