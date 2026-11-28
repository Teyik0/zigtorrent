# Bounded native endgame

The two native download workers now duplicate a piece only when at most two
wanted pieces remain and the requesting worker has no ordinary unleased piece
available. Normal streaming-window and observed rarity claims run first. The
endgame fallback considers the streaming window before other eligible leases.
Selection masks, peer availability and verified bits still constrain every claim.
No request window, peer count, piece buffer or queue is enlarged.

Both copies pass the existing piece SHA1 verification. A per-transfer commit mutex
serializes the final storage writes: the winner writes first, then publishes its
verified bit, live-read state and progress counters under the scheduler mutex.
A verified losing copy causes no second write or counter increment. Its stale
lease is released before it can claim another piece; a regression test covers
this race with another incomplete piece remaining. Disk errors and final worker
join errors still prevent successful completion. Final completion remains after
the existing disk flush.

At each read poll and before dispatching a received message, a worker checks
whether its current piece was completed elsewhere. It cancels pending requests,
discards its assembler and releases the lease. Late unrequested blocks remain
ignored. Final cancellation cleanup is protected against task cancellation but
has a deadline clipped to both the global deadline and25ms from cleanup start.
Cancellation packets are best effort, not acknowledged delivery guarantees.

Three independent real-process scenarios cover a stalled peer receiving two
CANCEL messages while another completes, simultaneous duplicate responses, and
corrupt losing data. Unit tests cover threshold/selection/availability bounds,
lease release, hostile input, a single physical write and counter publication,
late blocks and fixed deterministic/fuzz scheduler campaigns. The older stalled
fixture now validates exact CANCEL blocks instead of requiring the old timeout.

The scheduler still reserves 88 bytes. The current swarm workspace reserves
4515864 bytes on macOS/aarch64, including later native v1 large-piece state.
Endgame itself did not enlarge the milestone workspace. The additional commit mutex is
part of transient Shared state. Serializing storage writes may reduce throughput
on some storage; duplicate traffic also costs bandwidth. No performance gain or
absence of regression has been measured or claimed for this change.

Progress written_bytes counts unique verified writes. Native magnet and tracker-download
announcements now use a separate received-payload counter, incremented before
peer acceptance for each decoded piece frame, including duplicate/corrupt/late
blocks. This excludes wire headers, metadata, control messages and incomplete or
malformed frames. The SDK exposes received_bytes as bigint for ZTS6 native snapshots and null
for historical snapshots without that information. Per-block waste classification
remains absent. Low-level tracker Service callers without a supplied receive
counter retain the written-byte fallback. Block-level endgame across more than
two connections is not implemented.
