# Dynamic selection and streaming policy: implementation in progress

Read-only audit of current zigtorrent and Tofu sources on2026-11-02. This is
an implementation plan, not a Tofu readiness claim. Tofu remains
owned by its migration thread and is not modified here.

Tofu's service.ts:3968 sends a complete mutable file-priority vector;
native.ts:476 maps skip/normal/high to0/4/7. Policy is stored by canonical path
and reapplied after metadata(service.ts:3302). Streaming reservations are separate,
with16MiB anticipation, a file-tail range and30s expiry; they can request a skipped
file without changing its persistent priority(service.ts:4996). The current
libtorrent binding(binding.cc:542) uses maximum overlapping file priority for a
piece, ignores padding, and gives reservations maximum priority. Its JS15/20
values do not imply distinct network classes. Each HTTP reader needs its own
flush barrier after preceding reader cancellation(tests/torrents/streaming.test.ts).

Obstacles identified by the original audit; the opt-in v1 lot below now addresses
the v1 coordinator, storage and priority parts:

- torrent/scheduler.zig:31 rejects selection changes while leases exist. Two data
  workers may each have eight outstanding requests.
- session/swarm.zig and v2_download.zig capture selection and exit on its completion.
- storage/files.zig routes omitted boundary bytes through the sidecar; storage/v2.zig
  omits excluded files. Updating only Live's mask would leave disk routing wrong.
- stream.zig and v2_stream.zig reject ranges on excluded files and have one window.
- storage/resume.zig clears its bitmap and ignores deselected pieces on scanning.
- Automatic seeding rejects partial selection and seeders advertise a full bitfield.
  Removing that guard would make a false availability announcement.
- Existing v1/v2 progress fields have different selection semantics. Preserve their
  meanings and add explicit policy counters rather than silently reinterpreting them.

The next code milestone should implement a real mutable native v1 coordinator,
then extend it to v2/hybrid, independent range reservations and partial seeding:

1. Slot-owned64-entry0..7priority vector, requested/applied generations and a single
   bounded pending transaction. Reuse wanted bitmaps; a one-byte priority table for
   each of65536pieces would add65536data bytes, not a measured Engine-size claim.
2. Pause new leases at a bounded coordinator barrier, cancel or finish current
   requests, join workers and prevent late responses from validating a new lease.
   The first implementation may reconnect two workers at this barrier, explicitly
   tested and documented. Do not mutate live disk routing under active writes.
3. Separate desired files from materialized files. Preserve deselected files and
   verified data. Open newly selected paths with the existing confinement rules,
   copy verified sidecar intersections in fixed blocks, sync, then publish routing.
   Errors keep the prior applied policy; do not silently delete created paths.
4. Preserve finite CLI exit behavior, but let an Engine coordinator retain catalogue,
   storage and cumulative counters at completed/empty selection, waiting cancelably
   for a new policy. Reopening work must define deadline rearming explicitly.
5. Apply the same transaction model to file-aligned v2 and authenticated hybrid
   storage, preserving historical so-index translation and never materializing pads.
6. A fixed reservation pool with generational handles and idempotent release must
   permit streaming a skipped file independently of persistent priorities. The old
   prioritize window remains compatible; reservations need bounded expiry.
7. Partial seeding needs a real verified bitmap and matching v1/v2 namespaces;
   announcements must distinguish selected-target completion from full-torrent
   completion. Publish a generation's completion only after writes, materialization
   and flush, and invalidate obsolete targets before admitting new work.
8. Expose real Engine/ABI/typed SDK operations only with their executable core path.
   Opcodes21/22 carry the requested/applied policy and generation snapshots.
   The external Bun/dispatch/node_async owner has finished and explicitly released
   those files; the native Bun FFI path is verified alongside the asynchronous Node-API bridge.

Required process tests include normal→skip→high with requests in flight, empty
selection then activation, shared boundary pieces and empty files, observed wire
priority, two streaming reservations on a skipped file with independent release,
interrupted materialization/resume, v2/hybrid padding and large Stage pieces,
completed selection then new work, partial bitfields without false availability,
announcements, cancellation/exhaustion and delayed/failed flush blocking completion.
A method signature alone would not close this compatibility gap.

The first implementation is opt-in through `dynamic_selection: true` on v1
magnet downloads. The default finite transfer contract stays unchanged. The
controlled coordinator stays alive after an empty or completed target, and
rearm its work deadline on an accepted update. A full vector contains one0..7
priority per file; an all-zero vector selects nothing. An empty vector is invalid.
`set_file_priorities` accepts a bounded transaction and returns its generation;
`file_policy` reports requested, applied and durably completed generations.
One pending/applying transaction is allowed, with `FilePolicyBusy` backpressure.
The first lot explicitly rejects dynamic v2/hybrid and automatic seeding; those
remain required follow-up work, together with independent range reservations.

Current targeted evidence: policy/table/scheduler46/46 in Debug and ReleaseSafe;
storage reselection113/113 in both modes; SDK policy codec13/13 with599 assertions.
Storage tests include boundary pieces, empty files, corrupt sources, staged4/64MiB
pieces, copy/sync failures and unchanged routing after failure. These counts include
imported module tests and are not unique scenario totals. The coordinator, native
ABI and actual Bun/Node TCP/uTP process paths now pass together. The full SDK
regression passes67/67 steps, including166Bun/6Node unit tests and pinned uTP
references; the global Zig regression passes1563tests with5skips, and the native
ReleaseSafe unit graph passes1178/1178. See progress.md for exact scope and counts.

The next v2/hybrid audit confirms that complete admission already hydrates all
piece layers, including deselected files. Preserve that invariant rather than
introducing lazy incomplete catalogues. The new coordinator needs one data worker,
a two-event queue, join before storage mutation, retained materialized descriptors
and a distinct omitted-file transaction; v2 pieces do not cross real file edges.
SDK indices stay real-file indices. Initial BTIH `so` translation must not be
applied a second time to new priority vectors. Storage offsets and hybrid hashes
must retain their existing padding-aware layout and double authentication.

The pre-existing static v2/hybrid tracker defect identified by this audit is now
corrected: a separate global real-byte scope is configured before Service start
and replay, and unknown hydration cannot imply zero global left. The worker copies
Service by value. Forty-eight actual Bun/Node UDP/HTTP cases now validate partial,
empty, full and zero-total flows, cached replay and blocked hash-layer responses.
Progress keeps its selected-counter meaning. A dynamic coordinator retaining data
outside its current selection must also maintain global verified bytes rather
than reuse this conservative selected-byte projection. See tracker-selection.md.
No Tofu replacement readiness is claimed.

The November 3 checkpoint also verifies incoming seeding with mutable priorities
and range reservations. See [dynamic incoming seeding](native-dynamic-seeding.md)
for its source archive, tests and limits. DHT publication for mutable magnets is
being implemented after that frozen checkpoint.
