# Native v2 and hybrid dynamic selection

The native Bun FFI and Node-API matrix passes 34 cases: 17 per runtime, covering
TCP/uTP, pure v2 and hybrid direct/BTMH/BTIH/dual routes, legacy admission and an
initially empty target resolved through a tracker. Seven coordinator scenarios
and 18 tracker lifecycle scenarios pass in both Debug and ReleaseSafe. Full units
pass 1220/1220 in each mode. The SDK graph passes 69/69 steps with 169 Bun and six
Node unit tests. Final all-Zig plus independent-reference checks pass 40/40 steps,
1609/1610 test executions, including 381 integration cases; one cross-IP case
is skipped because this host cannot bind 127.0.0.2 (EADDRNOTAVAIL).

Executed on macOS arm64 with Zig 0.17.0, Bun 1.4.4 and Node v24.4.0. Linux
x86_64-musl CLI/addon cross-build passes 7/7 steps, without Linux execution.
The two instrumented policy-model campaigns execute 10028 and 10013 inputs
without failure. Their binary-wide coverage reports are not module coverage or
protocol conformance. Exact source/config and artifact hashes are in
[the checkpoint](progress.md#november-2-native-v2-and-hybrid-dynamic-file-selection).
This does not declare Tofu readiness.

`start_v2` accepts `dynamic_selection: true`, as does `start` for BTMH,
BTIH-hybrid and dual magnets. The existing `set_file_priorities` and `file_policy`
methods use requested, applied and completed generations. Automatic seeding with
this mode remains an explicit admission error.

For a complete metainfo source, a caller can start without selecting data and
then promote the first real file. Error handling remains the ordinary SDK result
contract:

```ts
const started = await engine.start_v2({
    dynamic_selection: true,
    output_path,
    peer_address,
    selected_files: [],
    torrent,
});
if (started.error !== null) throw started.error;
const handle = started.data;
const metadata = await engine.metadata(handle);
if (metadata.error !== null) throw metadata.error;
const update = await engine.set_file_priorities(
    handle,
    metadata.data.files.map((_, index) => index === 0 ? 7 : 0),
    { first_last: true },
);
if (update.error !== null) throw update.error;
const generation = update.data.requested_generation;
```

Poll `file_policy(handle)` with a bounded application deadline until
`completed_generation === generation`, checking both the method error and the
snapshot's transaction error. Acceptance alone does not imply completion. Always
remove the handle or close the engine when finished.

The vector indexes the native catalogue's real files, including empty files.
Hybrid virtual padding is excluded. An initial BTIH `so` is translated once from
its v1 indices; subsequent SDK vectors always use the native catalogue indices.
Each priority is 0..7. Zero excludes a file, and an all-zero vector is valid.
First/last boosts and the existing single streaming window precede ordinary file
priorities. This is not the independent reservation API required by Tofu.

One v2 data worker has at most eight block requests. An update cancels and joins
that worker before changing disk routing. Subsequent work reconnects. TCP closes
the connection; uTP additionally attempts bounded CANCEL/FIN cleanup. Reads and
routing changes serialize through the live-storage mutex.

V2 file pieces are aligned, so activation requires no v1 boundary sidecar copy.
The transaction opens new destinations privately, authenticates materialized
pieces, syncs, and only then publishes routes. It retains descriptors for files
that are later excluded, with a maximum of 64 file descriptors per storage.
Existing excluded files are reopened on resume without creating missing files.
Failed activation preserves the applied vector and routing, closes unpublished
descriptors, reports created files, and publishes invalidated verified bits.
It does not delete created files or directories.

Selected counters describe the current vector. Separate global progress counts
all verified real-file bytes, including data retained after exclusion. Tracker
`left` uses those global counters; completion of a partial or empty selection
must not announce completion of the entire torrent. Completion requires disk
sync and the same requested/applied generation after the sync.

After selected completion the coordinator waits cancelably for another policy.
A complete local resume verifies and flushes before completion without opening a
peer or tracker session. A tracker session already active during transfer should
remain maintained until pause or shutdown. Tracker activation also covers a
metadata resolution that used an explicit peer first. An idle policy uses fresh
queries bounded by the tracker timeout; a positive expired work deadline remains
suspended. Deterministic tests cover the schedule, cancellation and global left;
the complete 34-case runtime/transport matrix now passes. Confirmed global
completion is emitted
on refresh after flush, with retry on a lost/rejected response and no duplicate
on stop after acknowledgement.

The new workspace reserves an 8192-byte wanted bitmap and 65536-byte priority
table per v2 workspace. The existing verified bitmap, bounded piece staging and
proof workspace are reused. Per-priority cursors bound an epoch's ordinary
scheduling scans to eight passes over at most 65536 pieces. This is a fixed
reservation, not a measured RSS or performance advantage. Binding, JS and
transport budgets remain separate.

TCP uses an independent fixture peer for requests, uploads and lower Merkle
proofs. uTP uses the persistent native SDK seeder in the same engine
(two distinct handles) through a bounded relay. It proves cancellation/reconnect
and slot isolation, not independent uTP interoperability. The metadata request
observer matches the exact canonical BEP9 request; it does not independently
decode the negotiated extension map. Successful authenticated resolution also
requires the native seeder to accept the negotiated identifier.

The native memory audit records a 128-byte Engine reservation increase; see
[the separate budgets](io-memory-audit.md). No throughput, CPU or peak-RSS gain
is claimed. Independent streaming reservations, selected-only seeding,
browser API parity, Linux execution and full Tofu integration remain outstanding.
