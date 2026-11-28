# zigtorrent SDK checkpoint 2026-11-25f

**Tarball:** `zigtorrent-sdk-20261125f-ced3ae5-dirty-6c76ac7.tgz` (read-only; earlier checkpoints are kept).

- **SHA-256:** `6c76ac78bfb3e39cd9bab81976b46b1b3b72a329d61b27008909985d35fb8b08`
- **Content:** 20261125e plus the two fixes and the bug fix below. 5 ReleaseSafe native builds. Linux, Windows and darwin-x64 are compiled only.

**ABI and SDK API:** same exported symbols (darwin-arm64), same file list, no signature change. One error name, `JobCapacityExceeded`, is appended at the end of the error table (value 2504); nothing raises it.

## 1. Download memory kept while auto-seeding: hypothesis confirmed

The download ran and then seeded inside the same call, so its 73.6 MB download arena and workspace stayed committed for the whole seed. Reproduced: about 18 MB kept per torrent after 60 s of idle seeding. Now the seed is described, the download returns completely, then the seed starts from that description. The download workspace is given back when seeding starts. Parts still used by handed-over leechers (uTP, encryption) and the open multi-file storage are kept, then released when the last such leecher leaves. This applies to v1, v2 and hybrid static downloads.

**Release after 16 minutes:** not proven. In an isolated run, the same pages moved from dirty to compressed within 60 s with no engine action, which looks like a release in a "dirty" column. The 16 minutes were not replayed.

## 2. Threads per active seed

- **Trackers:** one shared scheduler runs each torrent's announce step on a worker only when due or woken. Each torrent has its own step, so a hanging tracker delays only itself. In-flight steps are bounded by a 512-entry table; above it, a torrent falls back to its own thread.
- **Seed wait:** a seed on the shared TCP listener parks with no thread while it has no peer, and resumes on an incoming peer, a new address, pause, remove or close.
- The scheduler thread exists only while a seed runs.

**Not covered:** a seed with its own listener (no shared TCP listener) still uses two threads. A downloading torrent, a dynamic-selection torrent after completion, and an explicit per-torrent DHT bootstrap keep their own threads (trackers of the second are shared).

## Bug found and fixed

With the shared listener, every seed past the 16th failed with `InvalidIncomingRoute`, although capacity allowed 32. `src/session/incoming_tcp.zig` compared with the default table size.

## Before and after, darwin-arm64, same machine, capacity 32/64/128/4096 (footprint MB / threads)

| case | 20261125e | this |
|---|---|---|
| idle engine | 30 / 20 | 30 / 20 |
| idle engine + shared listener | 36 / 24 | 36 / 25 |
| 5 idle seeds, shared listener, trackers | 52 / 34 | 51 / 27 |
| 32 idle seeds, same | fails after 16 | 124 / 28 |
| 200 seeds, 32 running, same | not run (fails after 16) | 167 / 27 |
| 200 seeds, 32 running, own listeners | 161 / 83 | 163 / 84 |
| 200 paused downloads | 90 / 21 | 92 / 22 |
| 5 x 200 MiB downloaded, 60 s idle seeding | 129 / 33 | 57 / 24 |
| same, dirty + compressed in large regions | 87 | 10 |
| 404 sockets | 141 / 442 | 138 / 430 |

The 10 MB left is about 2 MB of live seed state per torrent. One run each; the 404-socket thread count varies between runs.

Throughput, 384 MiB loopback from 3 seeders, 6 interleaved runs: TCP 345-519 (mean 446) before, 395-530 (mean 447) now; uTP 23 and 23 in every run, so this uTP measurement is limited by something other than the change and says little.

With 24 hanging trackers, a new torrent announced in 21 ms and reannounced in about 1 s (existing manual-reannounce delay).

## New permanent tests

- `sdk/tests/seed_idle_network.ts` (`zig build test-seed-idle-sdk`, macOS, Bun): threads for 5 and 32 seeds, stop event on pause, remove and close, slow trackers, memory after download-to-seed.
- Zig: job pool, kept-range discard, parked seed admitting later peers.

## Gates

- Passed: fmt, `bun run check`, `sdk-cross`, `test-native-abi`, `test-integration`, `test-webseed-sdk`, `test-rtc-transfer`, `test-utp-swarm-network`, `test-tracker-network`, `test-command-bridge-sdk`, `test-seed-idle-sdk`, `test-unit`. After them, only one never-reached error name changed in `job_pool.zig`; fmt, check, `sdk-cross` and the SDK suites were run after it.
- `bun run check` first failed on a new error name missing from the table; fixed, then passed.
- Earlier `test-unit` runs failed and led to fixes: a scheduler that outlived the last torrent, and a real lost wake-up for a second peer reaching a parked seed.
- The run before the last failed once on `seed handoff v2: a leecher stays connected across auto-seed`, already intermittent before (2 in 40, see 20261125c).
- Packaged binary, Bun: capacity, scale, session_controls, session_engine, tofu_swarm, tofu_transport, utp_only, v2_seed_lifecycle, seed_tracker_replace, reannounce, dynamic_seed. Node: capacity, scale.
- Failed, and failing the same way on 20261125e: `auto_seed` (the fixture expects plaintext), `v2_auto_seed` (`Timeout` instead of `InvalidFileIndex`).
- Failed: `shared_tcp` (needs a C++ reference binary that was not supplied).

**Not run:** `test-webtorrent-engine`, `test-native-rtc-webtorrent`, libtorrent interop, uTP fuzzing, Tofu's own tests, v2 and hybrid memory through the SDK, WebRTC, proxy or webseed during the transition in a dedicated test.

## Known limits

- A uTP leecher dialing the shared listener timed out in my harness on 20261125e too; cause not investigated. A TCP leecher connected after completion finished normally.
- `engine.snapshot` returned `InvalidEngineSnapshot` once on both versions, in a uTP run; not investigated.
- A process running the leecher test held about 60 MB more on both versions, outside the download, seed and engine-entry regions; not attributed.
- A connected peer still uses one thread.

**Smoke test, darwin-arm64:** the tarball installs, an Engine opens and closes under Bun 1.4.5 and Node v24.4.0.
