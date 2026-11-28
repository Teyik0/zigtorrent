# zigtorrent SDK checkpoint 2026-11-25d

**Tarball:** `zigtorrent-sdk-20261125d-ced3ae5-dirty-ac2b6e2.tgz` (read-only; earlier checkpoints are kept).

- **SHA-256:** `ac2b6e2e94792ec8a4d667b1a90dda8aa7d4b9324307df7ec51d5f968ce317d9`
- **Size:** 13.74 MB packed, 5 ReleaseSafe native builds. Linux, Windows and darwin-x64 are compiled only.
- **Smoke test on darwin-arm64:** opens and closes under Bun 1.4.5 and Node v24.4.0.

**ABI and SDK API:** no change since 20261125b.

## Changes since 20261125b

Memory per loaded torrent:

- **Shared TLS roots.** The system trust bundle (about 130 KB) was copied into every torrent. Up to 4 distinct bundles are now shared per engine, reference-counted and compared byte for byte; a fifth falls back to a private copy.
- **Compact slot.** Always-used fields are contiguous; webseed, tracker board and renamed-path headers no longer straddle extra pages; the webseed workspace is initialised on first use.
- **Parser scratch** is returned when a transfer is idle. Selection words and priorities share one allocation.

**Also in this build:** the FFI bridge wake-up fix (`src/io/event.zig`, `src/bindings/ffi_async.zig`, the DHT and tracker monitors), made by the thread "Corriger la réponse perdue du pont FFI". Its own gates were still running when this was sealed; take its verdict from that thread.

## Memory, capacity 32 / 64 / 128 / 4096 (footprint / threads)

| case | 20261125b | 20261125d |
|---|---|---|
| idle | 29 MB / 20 | 30 MB / 20 |
| 10 paused downloads | 39 / 22 | 40 / 22 |
| 200 paused downloads | 158 / 22 | 113 / 22 |
| 1000 paused downloads | 630 | 391 |
| 4000 paused downloads | 2461 / 25 | 1507 / 29 |
| 200 seeds, 32 running | 222 / 83 | 177 / 84 |
| 404 open peer sockets | 136 / 413 | 129 / 398 |

About 0.37 MB per paused torrent, down from 0.6 MB. The 0.2 MB estimate was not reached.

## Throughput, 512 MiB loopback, 3 builds interleaved

On the two quieter rounds: TCP 20261125 378-409 MiB/s, 20261125b 393-417, this build 333-414. uTP 98-102, 95-104, 95-97. With the machine busy, uTP stalled until its 120 s timeout once in each of the three builds, including 20261125, so it predates this work. Cause unknown.

## Gates

- Passed: fmt, `bun run check`, `test-native-abi`, `test-rtc-transfer`, `test-webseed-sdk`, `test-utp-swarm-network`, `test-tracker-network`, `test-integration`, `sdk-cross` (second attempt; the first failed on linux-x64 and its message was not kept).
- `test-unit`: one run stalled until its 100 min limit with no stack, on a machine shared with two other threads. It passed on the next run (9 min). 3 watched runs of 1528 session/io/bindings tests did not hang. Both used builds from before the FFI fix landed at 14:04.
- Failed once in those runs: `download scale: sixteen uTP seeds`. It fails 1 in 6 alone, with and without this change; it does not use the engine runtime.
- ReleaseSafe or Debug darwin-arm64 addon built from this tree, Bun: capacity, scale, session_controls, session_engine, tofu_swarm, tofu_parity, tofu_transport, utp_only, v2_seed_lifecycle, rtc_transfer, seed_tracker_replace, proxy_seed. Node: capacity, scale. Idle budget: passed, including 4000 torrents.
- New: trust store test.

**Not run:** `test-unit` on the combined tree after the FFI fix, `test-webtorrent-engine`, `test-native-rtc-webtorrent`, libtorrent interop, uTP fuzzing, the rest of the gate, Tofu's own tests.
