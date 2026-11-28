# Independent native streaming reservations

This native milestone is verified on macOS arm64 through Bun FFI and Node-API.
It does not establish readiness to replace Tofu's engine. The earlier dynamic
file-selection checkpoint remains separately recorded in
[its verification report](native-v2-dynamic-selection.md).

The native SDK now exposes six asynchronous methods through the common command
actor, with Bun FFI and Node-API using the same protocol:

- `reserve_range(handle, {file_index, offset_bytes, length_bytes,
  lookahead_bytes?, ttl_ms?})` admits a bounded, independent reader reservation.
- `reservation_snapshot(handle, token)` observes its state.
- `release_range(handle, token)` releases only that reader, idempotently.
- `request_read_fence(handle, token)` issues an independent physical-flush ticket.
- `read_fence(handle, ticket)` observes that ticket.
- `read_reserved(handle, {reservation, fence, offset_bytes, length_bytes})` reads
  authenticated bytes after the ticket is ready.

Byte offsets, reservation lengths, tokens and tickets are `bigint`. Individual
read results remain limited to 65,536 bytes. A reservation may cover more than
one read chunk. All methods return `Promise<Result<T>>`; callers must handle
admission errors and terminal reservation or fence failures.
`expires_ms` belongs to the native awake monotonic clock; it is not a Unix
timestamp and must not be compared to `Date.now()`.

The caller must start the native transfer with `dynamic_selection: true`. File
indices follow the published native metadata catalogue. A reservation may target
an ignored file without changing the persistent 0..7 file-priority vector or its
generation. Required pieces precede anticipation pieces, which precede ordinary
file priorities. Anticipation defaults to 16 MiB, is clamped to the same file, and
may be disabled with `lookahead_bytes: 0`.

These are local scheduling controls, not an advertised peer priority extension.
The wire requests and transport congestion rules remain unchanged. Releasing a
reader removes its temporary wanted pieces while retaining pieces needed by the
persistent file selection and bytes already verified on disk.

There are 16 reservation slots and 64 flush-ticket slots per torrent. Admission
fails explicitly when either pool is full. The default reservation lifetime is
30 seconds and the maximum is 300 seconds. Releasing or expiring a reservation
cancels and recycles its tickets. Reused slots advance their generations so that
an older token cannot access a later reader. Pause and resume revoke reader
tokens; callers must reserve again. Tokens are not durable session identifiers.

These are native core limits. SDK snapshots and returned bytes are owned JavaScript
values and allocate in the runtime; a caller can retain arbitrarily many old
results. Native bridge reservations, I/O workers and transport buffers are audited
separately from JS heap usage. No bound on Bun/Node RSS or browser-internal
allocations follows from the reservation counts.

A flush captures only the eligible tickets present at its barrier. A ticket
arriving during that flush needs a subsequent flush. Releasing reader A must not
acknowledge or cancel reader B. An acknowledged required prefix can be read while
its anticipation remains blocked. Read authorization covers the required byte
range, not the anticipation range. Every returned range is authenticated again
against the torrent's piece hashes.

Storage invalidation cancels existing tickets, including already-ready tickets,
while retaining their reservation owners. The caller must request a new ticket
after repair. Reauthentication alone does not prove that repaired bytes have
been flushed. A dirty-state serial also prevents global completion between the
last verified write and its flush, even when no reader requested a ticket and
the persistent selection was already empty or complete.

Ignored v1 bytes remain in the authenticated sidecar and are read through the
SDK. The original ignored file need not exist. Integrations must therefore use
`read_reserved` rather than assume that a successful ticket materializes a normal
filesystem path. Native v2 uses retained physical file descriptors and targeted
activation; moving a reservation must not rehash an entire previously opened file.

## Verification checkpoint

The implementation is split by responsibility in `src/session/stream_ranges.zig`,
`stream_reservations.zig`, `stream_fences.zig`, `stream_control.zig` and
`stream_plan.zig`. The existing v1 swarm and v2 policy/download coordinators apply
the plans only after worker joins. `src/bindings/engine.zig` exposes private SDK
operations23..28; `sdk/src/stream_reservation_codec.ts` and the common engine
facade decode owned results through both native backends.

The first network test against the rebuilt addon failed with `StreamNotReady`
before the v2 coordinator was connected. This was a real command accepted by the
new ABI, not an unknown-opcode failure against a stale addon.

The v1 TCP process scenario has passed separately through Bun FFI and Node-API.
It proves an exact 257-byte authenticated read from an ignored, absent file;
prefix readiness before blocked anticipation; two independent reader owners;
release isolation; unchanged persistent file priorities and selected counters;
and expiry of an active blocked reservation without polling its reservation
status to drive expiry. It also fills all 16 reservations and 64 tickets through
the real native bridge, checks the exact saturation errors, and verifies slot
recycling without accepting a stale reservation token.

Pure-v2 and hybrid TCP scenarios now also pass through both runtimes against an
independent JavaScript peer: an ignored file is read exactly after its prefix
flush while anticipation remains blocked; ordinary `read` still rejects the
ignored file; release returns to idle completion; pause cancels the reader's
ticket and resume rejects its revoked token. The first run exposed an incorrect
`Canceled` error when inspecting intentionally paused readers; the Engine query
now propagates transfer failure only for an actually failed slot.

The v2/hybrid scenarios also pass over uTP using a persistent Zig SDK seeder in
the same Engine's second slot and a bounded relay. This checks actual native
transport and control integration, not independent uTP interoperability for these
reservations. V1 reservations have a TCP process proof; the new v1 reservation
path has not yet received its own uTP process scenario. The existing v1 dynamic
file-vector matrix still passes over both transports.

The first full SDK graph exposed a brittle observer waiting for exactly eight
requests. A piece can be requested again when a control barrier replaces its
connection. The observer now accepts at least eight requests, still verifies every
observed piece index and exact authenticated returned bytes, and surfaces Engine
failure immediately. Normal reader fixtures use the default30-second lifetime;
the separate80ms expiry scenario remains unchanged. The full SDK rerun passes.

Validation on Zig0.17.0, Bun1.4.4, Node24.4.0, Darwin arm64:

- `zig fmt --check build.zig src bench/io_runtime/main.zig`: pass.
- `zig build`:4/4 steps.
- Debug and ReleaseSafe unit graphs:1,313/1,313 each, including1,267 module tests,
  8CLI tests and38native ABI tests.
- Full SDK:73/73 steps,177Bun unit tests and6Node unit tests, including the new
  reservation codec, facade, immutable replies and hostile scalar checks.
- Reservation process matrix: v1 TCP and v2/hybrid TCP/uTP under both runtimes,
  ten format/runtime/transport scenarios. It runs through
  `zig build test-stream-reservations-sdk -j1` and is also part of `test-sdk`.
- Final Zig/reference graph:48/48 steps; integration381/382, swarm6 and simulation2.
  The sole integration skip needs127.0.0.2; a separate bind returns
  `EADDRNOTAVAIL`. Unit/simulation steps already passed for these same sources and
  are cached in that final graph. Independent frozen libtorrent2.1.2.0 uTP
  download/seeding references and IPv6 checks pass.
- Dedicated pure reservation/fence/plan targets:9/9 steps,46/46 tests.
  Separately attributed model fuzz campaigns, on unchanged component sources:
  reservations10,199runs/199unique, fences9,304/304 and plan9,250/250. These are
  component model results, not complete Engine or BEP conformance coverage.
- SDK native TypeScript checks:415source files and69declaration-check files;
  lint203files passes.
- Linux x86_64-musl CLI/addon cross-build:7/7 steps, not executed on Linux.
- I/O audit:3/3 steps. Exact native reservations and their44,928-byte Engine
  increase are recorded in [the memory report](io-memory-audit.md).

Source/config482files are pinned by
`verification/2026-11-02-stream-reservations-source.sha256`, manifest SHA256
`41082d84a01f5a8d7af701f9f8aa8c74bbb64ff695c860d7ae6dbcdcdfd611a6`.
Native, JS, WASM, cross-build and frozen reference hashes are in
`verification/2026-11-02-stream-reservations-artifacts.json`. WASM bytes remain
unchanged; the browser JS bundle changes with the shared error catalogue, but no
browser RTC network runner was repeated for this native milestone. Browser unit
checks pass as part of the full SDK graph.

No browser or native WebRTC reservation API, Tofu migration, throughput improvement
or final benchmark result is claimed here. Incoming partial seeding, native
WebRTC, event history, broader browser parity and complete Tofu integration remain
open. The existing outgoing download connections can upload verified blocks;
that does not provide the missing incoming partial seeding listener.
