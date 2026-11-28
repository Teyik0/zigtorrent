# Native dynamic v1 file priorities

Native magnet downloads can opt into `dynamic_selection: true`. Bun FFI and
Node-API expose the same `set_file_priorities(handle, priorities, options?)` and
`file_policy(handle)` methods, returning `Promise<Result<FilePolicySnapshot>>`.
The default download contract and CLI commands still finish after their initial
selection is verified and flushed.

The vector contains exactly one integer0..7 per metadata file, including empty
files. Zero skips,4 is normal and7 is high; intermediate values are ordered too.
An all-zero vector selects nothing. An empty vector is invalid. `first_last: true`
raises the edge pieces of each selected nonempty file to7. Overlapping selected
files contribute their maximum priority. A streaming priority window is considered
before file priorities; rarity breaks ties within the same priority class.

Start with the magnet's initial `so` selection. After metadata is ready, submit a
full vector and keep the returned `requested_generation`. Acceptance does not mean
materialization or download completion. Poll `file_policy` for its
`applied_generation`, then `completed_generation`. `pending` includes both queued
and applying states. One transaction can be queued/applying; another returns
`FilePolicyBusy`. The independent SDK command queue can return `QueueFull` first.

Snapshots contain independent immutable requested/applied vectors, selected-file
masks, target/verified bytes and unique target/verified piece counts. These
selection counters do not reinterpret the historical full-torrent v1 counters.
The created-file mask and invalidated/recovered piece counts describe the latest
transaction. Its `error` retains a materialization failure; transfer-wide failures
also appear in the ordinary engine snapshot.

At the transaction barrier the coordinator stops granting leases, cancels and
joins its two workers, and reconnects peers for subsequent data. Each worker has
at most eight block requests. Responses from closed connections cannot validate
leases in the next generation. The scheduler and disk routing change only after
the workers have joined. Reads serialize with materialization through a storage
mutex and can wait for that bounded transaction.

Omitted boundary data lives in a bounded sidecar. Newly selected files receive
authenticated intersections from it; deselected files remain on disk. Large
pieces use the existing bounded disk stage. The target routes are published only
after copy and sync succeed. Failure keeps the old applied policy and routing,
closes unpublished descriptors and reports created file paths without deleting them.
Intermediate directories can remain and are not represented by the file mask.
Corrupt or truncated sources invalidate their verified bits even on failure.

After an empty or complete target, the coordinator remains cancelably idle with
catalogue and storage intact. An accepted update rearms the work budget when the
coordinator begins applying it. That budget includes materialization and flush;
filesystem calls cannot be forcibly preempted. A late sync reports timeout rather
than durable completion. Tracker tasks retain their identity while idle and maintain announcements with
fresh bounded query budgets. A positive expired work budget suspends queries
until it is rearmed. Selected-target completion is
never advertised as full-torrent tracker completion.

Pause/resume preserves the policy generations and authenticated v1 catalogue.
Resume invalidates the current completion claim, reopens and rehashes local data,
then flushes before publishing completion again. Already complete data can resume
without metadata or peer access. `completed_generation` describes the currently
validated completion, so it can return to0 during this verification. A new request
arriving during an older flush prevents that older intent from publishing either
durable completion or the completed progress phase.

Verification includes actual Bun/Node TCP and uTP downloads, wire-observed high
priority, TCP reads before completion, in-flight updates, skip-all/reactivation,
offline reuse, boundary/empty files, sidecar recovery, filesystem failure rollback
and pause/resume/remove. TCP uses an independent fixture peer; uTP uses the Zig
seeder through controlled relays and does not prove independent interoperability.
Unit tests instrument copy/sync failures, sync-time updates, deadline expiry,
lease joining and deterministic transaction models. They do not prove physical
disk durability or comparative performance. Final regression records are in
[progress](progress.md).

Dynamic v2/hybrid selection is now implemented and under
[verification](native-v2-dynamic-selection.md). Automatic seeding combined with
dynamic selection still returns an explicit unsupported error. Independent streaming reservations, streaming a skipped
file without changing persistent priorities, selected-only seeding, browser
dynamic selection and the complete Tofu migration remain required follow-up work.
Initial fixed v2/hybrid selection continues to use its existing API.

Separate fuzz targets are `test-file-policy-controller`, `test-file-policy-table`
and `test-file-policy-abi`; pass `--fuzz=10000` to exercise each callback explicitly.
