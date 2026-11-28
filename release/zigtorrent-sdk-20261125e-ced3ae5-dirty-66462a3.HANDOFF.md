# zigtorrent SDK checkpoint 2026-11-25e

**Tarball:** `zigtorrent-sdk-20261125e-ced3ae5-dirty-66462a3.tgz` (read-only; earlier checkpoints are kept).

- **SHA-256:** `66462a3a17f9fad52b348bbd95e888b16d78af704c944bdfbe0c35e00bb03462`
- **Content:** 20261125d (memory step 1 and the FFI wake-up fix of 20261125c) plus memory step 2.
- 5 ReleaseSafe native builds. Linux, Windows and darwin-x64 are compiled only. Smoke test on darwin-arm64 under Bun 1.4.5 and Node v24.4.0.

**ABI and SDK API:** no change since 20261125b.

## Change since 20261125d

Data a torrent needs only while running or only when a feature is used no longer shares pages with data read every second: tracker board text, seen pieces, tracker DNS cache, PEX registry, obfuscated tracker text. These stay untouched until used. Resets no longer write them when clean. File priorities and start selection share one allocation. Values stay in the slot, so nothing moves on pause or resume.

This differs from the earlier proposal: the data was separated inside the slot instead of being moved to the active workspace, to avoid moving live pointers. A torrent that has used such a feature keeps those pages until it is removed.

## Memory, capacity 32 / 64 / 128 / 4096 (footprint / threads)

| case | 20261125b | 20261125d | 20261125e |
|---|---|---|---|
| idle | 29 MB / 20 | 30 / 20 | 30 / 20 |
| 200 paused downloads | 158 | 113 | 95 / 22 |
| 1000 paused downloads | 630 | 391 | 312 |
| 4000 paused downloads | 2461 | 1507 | 1171 / 22 |
| 200 seeds, 32 running | 222 | 177 | 162 / 83 |

About 0.29 MB per paused torrent on Apple Silicon (16 KB pages), for a tiny single-file torrent never run. The 60-80 KB proposal and the later 100-150 KB estimate were not reached. Systems with 4 KB pages were not measured.

## Throughput, 20261125b and this tree interleaved, loaded machine

TCP 129-346 and 159-374 MiB/s; uTP 82-91 and 73-95. No regression visible, high noise. Measured on the same darwin-arm64 binary.

## Gates

- Passed on the final tree: fmt, `test-unit`, `test-rtc-transfer`, `sdk-cross`.
- Passed on the same non-test sources: `bun run check`, `test-native-abi`, `test-webseed-sdk`, `test-command-bridge-sdk`, `test-utp-swarm-network`, `test-tracker-network`, `test-integration`, 12 SDK suites under Bun, 2 under Node, idle budget up to 4000 torrents.
- Two Watch unit tests had to be given a buffer; they crashed before that.
- `sdk-cross` failed on one attempt (Windows, darwin-x64) and passed unchanged on the next, with 2-3 GB free on disk; cause not captured.

**Not run:** `test-webtorrent-engine`, `test-native-rtc-webtorrent`, libtorrent interop, uTP fuzzing, the rest of the gate, Tofu's own tests.

## Known limits

- uTP stall on a busy machine (see 20261125d), predates this work.
- A connected peer still uses one thread.
