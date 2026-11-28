# Browser v1 resume

Implemented and exercised against actual Chromium DataChannels and independent
WebTorrent3.0.21. This does not complete browser Engine parity or native WebRTC.

All three browser download factories accept resume_existing (default false).
Enabling it requires BrowserStorage.read_existing(offset_bytes, destination),
returning a Promise<boolean>. Return true only after filling the complete borrowed
piece destination from existing storage. Return false when the complete piece is
not present. Storage exceptions fail the operation, preserving the original cause.

The Zig core checks each piece once before requesting any of its blocks. A correct
SHA-1 hash skips downloading and rewriting that piece. A missing or corrupt piece
is downloaded and verified normally. No persisted bitfield, caller claim or resume
snapshot is trusted. HAVE is emitted only after hash verification. The initial
bitfield remains empty; pieces become available through HAVE as they are verified.
This remains a one-peer public v1 downloader, not a native Engine replacement.

A resumed factory creates a fresh WASM instance and peer session. It can reuse
an application-owned durable store after cancellation or process restart. The SDK
still does not provide default durable storage or a pause API. Tofu admission and
storage paths remain the application's responsibility. For magnets, authenticated
metadata admission and create_storage complete before any resume read.

Snapshots expose checking while storage reads are pending and resumed_bytes for
hash-verified bytes reused from storage. verified_bytes and written_bytes include
those bytes, while received_bytes counts only network payload. Completion still
waits for final flush, including when all pieces were already present. A callback
must not retain or use a borrowed view after its Promise settles. Cancellation or
timeout settles the download without reusing a still-borrowed mutable destination.
Storage I/O is not forcibly canceled by the SDK.

The executed tests cover all-present, mixed valid/corrupt/missing pieces, read
exceptions, invalid callback returns, cancellation and timeout while borrowed,
exact network requests/counters and an interrupted transfer resumed from OPFS
using a second WASM instance. OPFS availability and durability depend on the browser;
its commits do not establish a universal fsync or eviction guarantee.

The core adds flags/counters and reuses its existing piece buffer. No new Zig
runtime allocation, worker, pointer graph or unbounded traversal is introduced.
Browser objects, network internals and application storage allocations remain
outside that guarantee. Each transfer still owns a fixed16MiB WASM instance.

## Evidence and reproducible commands

verification/browser-resume retains source snapshots, the isolated WASM and browser
bundle, raw logs and hashes. The browser suite passes21scenarios, including seven
resume cases and a real OPFS-backed interruption/restart. Independent WebTorrent
transfers from torrent and BEP9 magnet both pass with exactly65536network payload
bytes out of99019total; the remainder is rehashed local data.

The targeted SDK suite passes33tests against the pinned WASM. A probe reproduced
that this Bun test runner strips custom CLI flags from process.argv and Bun.argv.
The first unit run consequently selected the old installed WASM and failed; its
log is retained. Tests now also accept ZIGTORRENT_WASM. run_sdk_tests.ts transfers
explicit --wasm/--addon arguments into environment variables and prints artifact
hashes before spawning bun test, propagating its exit status. build.zig preserves
the generated immutable addon copy and now passes the immutable emitted WASM path.
The earlier reader unit artefact audit confirms its default installed WASM and
archived reader WASM have identical hashes; those earlier reader results remain
valid. No installed addon was rebuilt by this work.

The portable browser download graph passes31tests, including the new resume tests
and the existing bounded mutation corpus. Normal root graph validation initially
failed on concurrently edited native Timestamp.fromMilliseconds code; isolated
portable tests do not import that unrelated native path. Broader native graph
results remain separate and cannot be counted green while native admission work
is in progress. Types/lint and final mandatory Zig checks are recorded in the
validation manifest, including all failures rather than only retries.
