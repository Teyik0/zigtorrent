# Browser verified reads

create_wasm_verified_reader(binary, { torrent, storage, timeout_ms, signal }) exposes
metadata, read(offset_bytes, destination) and idempotent close(). Storage implements
BrowserSeedStorage.read(offset_bytes, destination): Promise<void>.

The reader accepts public v1 metainfo, including multi-file concatenated storage.
It parses metadata before reading storage, opens no network resources and needs
no startup scan. Each read loads and SHA-1-verifies every intersecting complete
piece in Zig before copying any bytes from that piece into the caller's destination.
Repeated reads rehash storage, including corruption introduced after a prior success.
It can read verified ranges from a partially populated store when all intersecting
pieces are available. This is a separate factory, not an Engine or torrent-handle
read method and not proof of Tofu integration.

Ranges use bigint offsets and caller-owned unshared Uint8Array destinations, at
most 1 MiB per call. Cross-piece ranges work; zero-length reads through end-of-file
are accepted. At most one operation is active. Concurrent reads return EngineBusy.
Invalid ranges are rejected before storage. The store must fill the complete
borrowed destination before settling and must not retain it afterward.

A successful Result means all requested bytes were verified. On failure of a later
piece, the destination may already contain earlier verified pieces; the read is not
atomic. No corrupt piece is copied. Do not consume the destination until success.
Storage exceptions retain their original cause. A hash failure poisons the core;
close and recreate the reader to retry after repairing storage.

Timeout applies to the whole range operation (1..60000 ms, default30000), including
storage. A timeout or AbortSignal/close settles the caller promptly even if a store
never resolves. Pending storage keeps its borrowed buffer unchanged; it is never
reused and its eventual result cannot copy into the caller's destination. Timer
scheduling is subject to browser delays; core time checks also enforce deadlines.
Close does not cancel application storage I/O. The caller owns that lifecycle.

Each reader owns one fixed16MiB WASM instance and reuses the seed piece workspace;
no additional Zig heap or per-read allocation is introduced. JavaScript, WASM
compilation, browser internals and application storage allocations remain outside
that guarantee. Applications must bound the number of reader instances.

Evidence in verification/browser-reader includes seven SDK/WASM regressions and a
real Chromium scenario, plus the original thirteen real RTC transfer scenarios.
The first browser run executed the new scenario but failed the harness's obsolete
13-event count; its log is retained. The corrected harness requires14events.
Full validation statuses are recorded separately; intermediate type/lint failures
are not passes. TURN-positive, durable resume and selection are not implemented by
this reader and remain open.

Final checkpoint:27targeted SDK tests pass against the new WASM; the real browser
suite passes14scenarios and independent WebTorrent seed transfer passes. SDK
check passes451+71files; full lint passes239files. Focused browser-seed Zig tests
and fmt pass. Default Zig build passes on retry after ENOSPC. Full zig build test
exits1: the unit graph reports1421passes/1failure in the pre-existing uTP partial
ACK timeout test, and integration tests also encounter NoSpaceLeft. The raw log
itself was truncated while the disk was full; no full-graph success is claimed.
Only this work's inactive test_zcu.o temporary was removed (hash recorded); the
linked test executable is preserved and also archived with verified hash and mode.
