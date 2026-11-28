# Bounded rarest-first selection

Native get/magnet downloads and SDK start now choose the least widely advertised
eligible piece outside an active streaming window. This is a local policy for
the existing two data peers, not knowledge of the entire swarm. The BitTorrent
piece-selection discussion describes rarity among connected peers in the
[original economics paper](https://www.bittorrent.org/bittorrentecon.pdf);
[libtorrent documents rarity with priorities](https://www.libtorrent.org/features-ref.html).
No implementation source was copied, and full protocol compliance is not claimed.

## Selection and network state

Each data worker keeps its existing private remote-availability bitmap. A new
shared inventory owns separate copies of both peers' advertised bits and a flat
0–2 count for each piece. Validated bitfield/HAVE messages update that inventory
under the same mutex used for selection and leases. Negotiated incoming
[DontHave withdrawals](dont-have.md) remove only the sender's contribution and
release an affected unfinished lease. Observation happens before
an interested peer receives its unchoke acknowledgement. Merely knowing a DHT,
tracker or PEX endpoint does not contribute availability.

Duplicate HAVE and bitfield data do not inflate counts. Worker teardown removes
all of that peer's contribution before the slot is reused. Invalid lengths,
padding, indices or counter state fail before mutation. Counter-generation
exhaustion is explicit rather than wrapping. Choked peers remain part of the
observed inventory, but work is requested only from an unchoked owning peer.
Announcements are not evidence of valid content; full-piece hashing is unchanged.

The order is:

1. Keep exclusive piece leases until completion, peer failure or piece withdrawal.
2. Select the earliest eligible piece in the active streaming window.
3. Otherwise choose the minimum positive count among eligible pieces.
4. Break equal-count ties with the existing per-worker rotating cursor.

Verified pieces, missing remote pieces and leases owned by either worker cannot
be chosen. HAVE can change future order, but does not cancel an in-flight piece.
The existing range priority retains its 16 MiB lookahead. It takes precedence
over rarity, including a more common requested piece ahead of a rarer background
piece. Download data still requires SHA-1 verification and sync-before-complete.
Direct single-peer fetch retains its sequential picker; the concurrent swarm is
where observed rarity affects ordering. No SDK method or binary ABI changes.

## Fixed state and cached proofs

A naive implementation validated/scanned the entire count vector before every
claim. The measured complete tiny-piece loop showed a severe cost regression,
so the native path does not use that validation mode for every decision.

The inventory validates all network updates before publishing generation and
summary counters. It maintains owned counts for each worker and their overlap.
Those summaries prove in O(1) when all pieces available from a worker have one
uniform rarity, allowing the exact sequential tie-breaking path.

For a mixed class, a search can prove that the global minimum eligible count is
two. That per-worker proof is cached with the inventory generation. A bitfield,
HAVE or removal that changes availability advances the generation and invalidates
old proofs. Releasing an unfinished lease invalidates both workers' cached floors:
a previously reserved rare piece may have become eligible again. Committing a
piece only removes eligible work, so it cannot invalidate a proven minimum.
Priority selection does not assert a new global minimum without searching it.

The strict public Scheduler.claim_rarest interface still validates a supplied
raw count vector fully before mutation. Scheduler.claim_observed is the native
fast path: callers must supply coherent inventory-derived generation/uniform
proofs, held stable for the call. It validates shape, bitmaps and every consumed
count. An arbitrary raw vector must use the strict interface; count bytes alone
are not a trustworthy uniformity/version proof. The native caller supplies these
values under its inventory/scheduler mutex; peers cannot supply the proof fields.

| Resource | macOS aarch64 / Zig 0.17.0 bound |
| --- | --- |
| Observed data peers | 2 per transfer |
| Pieces / counts | 65,536 / one byte per piece |
| Copied peer bitmaps | Two arrays of 8192 bytes |
| Inventory workspace, including generation/summaries | 81,952 bytes |
| Scheduler control state, within the existing transfer stack | 88 bytes |
| Swarm workspace | 4,515,864 bytes |
| Magnet workspace per slot | 10,087,376 bytes |
| Entire Engine structure | 29,764,800 bytes |

Engine reservation grows by 163,904 bytes over upload-while-downloading. No new
worker, heap fallback, connection or request queue is added. HAVE updates are
constant work; bitfield replacement/removal scans bounded bitmaps/counts. A mixed
search or cache invalidation can still require a linear piece scan. Frequent
availability changes can therefore cost more than the static microbenchmark.
These are structure capacities, not process RSS or browser/JS memory limits.

## Reproducible measurements and tests

Run zig build bench-rarest -Doptimize=ReleaseSafe -j1. The
[retained benchmark](../bench/rarest/README.md) contains raw and optimized results,
source hashes, fixed baseline source, commands and a chart. It measures only
claim/commit elapsed time with identical available and initially empty verified
bitmaps, three repetitions, 4096/16,384 pieces and uniform/mixed counts. Inventory
updates, mutexes, network, disk, hashing, runtime startup and JS are excluded.
This is not a WebTorrent/libtorrent comparison, process CPU/RSS measurement or a
transfer-speed improvement claim. Residual selection overhead and the initial
regression are retained rather than omitted.

Four independent process fixtures prove exact wire request order for IPv4/IPv6,
changed HAVE availability and invalid-padding isolation. Protocol acknowledgements,
not arbitrary sleeps, establish which inventories have been processed before
claims. Actual Bun/Node runners additionally verify priority before rarity and
resume without re-requesting the already verified piece. Final bytes and written
counters are checked, not just internal return values.

The inventory has an independent per-peer model and seeded mutation/overflow
fuzzing. Strict and observed selectors are compared under changing availability,
generations, priorities, commits and released leases. Run the separate targets
with --fuzz=10000: test-availability, test-rarest-scheduler and
test-observed-scheduler. The normal graph reaches all production tests.

Remaining limits include two connected data peers, deterministic tie-breaking
rather than randomization, no global peer-availability database, endgame duplicate
requests/cancellation, dynamic file selection, persistent download-to-seed, v2/hybrid,
uTP/WebRTC and browser transfer. Full Tofu integration and comparative engine
benchmarks remain open. Tofu and its retained reference implementations were not
modified; Bun FFI/backend dispatch remain owned by the external SDK author.

The retained selection microbenchmark predates the optional wanted-piece mask
added by file selection. Its source hashes and timings describe that earlier
revision; the new branch and 88-byte Scheduler have not been timed by those
retained results. They establish no performance claim for the later revision.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
