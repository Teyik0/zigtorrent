# zigtorrent SDK checkpoint 2026-11-26

**Tarball:** `zigtorrent-sdk-20261126-ced3ae5-dirty-727fa65.tgz` (read-only; earlier checkpoints are kept).

- **SHA-256:** `727fa65ddafd4f133effbe7776ad5790d4cf2b6cb75252ee5153ce0a10e8c4de`
- **Content:** 20261125f plus the dynamic-selection fix below. 5 ReleaseSafe native builds. Linux, Windows and darwin-x64 are compiled only.

**ABI and SDK API:** same exported symbols (darwin-arm64), same file list, same error table as 20261125f. No signature change. No Tofu change needed.

## 1. Dynamic selection, every file complete: now an ordinary seed

Before: a `dynamic_selection: true` torrent kept its download loop parked in `file_policy.Controller.wait_stream_change` after completion. That kept one thread, the download arena (73.6 MB per torrent, observed in Tofu) and a separate incoming seed service with its own thread.

Now, when every piece is verified and `seed_after_download` is set (v1), the download loop returns and the torrent takes the 20261125f static path:
- download workspace and arena returned;
- shared tracker scheduler;
- seed parked with no thread on the shared TCP listener;
- leechers handed over at completion are kept;
- with its own listener (no shared listener), the seed reopens on the same port.

After the handover, the slot stays a dynamic download from the API's point of view:
- `set_file_priorities` is accepted and settled at once. Nothing is missing, so the download does not restart: priorities and selection are recorded (`applied_generation` follows) and the seed keeps serving all pieces. Files are not touched (no deletion, no reselection).
- `reserve_range`, `request_read_fence`, `read_fence`, `read_reserved` and `release_range` (streaming) work with no thread: reservations become active and fences ready on the call itself, since every piece is verified and the storage was synced at completion.
- `torrent_status.state` becomes `seeding` (before: `finished`). `completion()` succeeds and `snapshot().network.listening` stays `true` through the transition.
- pause, then resume: back to an ordinary seed (existing data verified on resume, as for a static seed).

## 2. Dynamic selection, complete for the current selection only

The loop is still parked: the next selection reuses it, which keeps the restart simple and correct. While it waits, the peer arena and the piece buffer of the download are now given back (except what handed-over leechers still use). A later selection re-touches them and downloads normally; once the torrent is complete, it hands over as in point 1.

**Not given back:** the rest of the download workspace (loop state), about 8.6 MB per torrent, plus the parked thread and the incoming seed service. Going further would mean restarting the download on every selection change (a redesign), which was not done.

## Before / after, darwin-arm64, same machine, capacity 32/64/128/4096, shared TCP listener

5 × 96 MiB downloaded from 3 seeders, then 15 s idle (`sdk/tests/seed_idle_network.ts --only=auto --dynamic`). Settings as in Tofu: `dynamic_selection`, `defer_storage` + `admit_storage`, `keep_discovering`, `resume_existing`, `seed_after_download: {}`. Footprint MB / threads / dirty + compressed MB in large regions:

| case | 20261125f | this |
|---|---|---|
| dynamic, single file, idle | 111 / 52 / 67 (state `finished`) | 60 / 25 / 10 (state `seeding`) |
| dynamic, 4 files, idle | 112 / 40 / 71 | 59 / 26 / 10 |
| dynamic, 4 files, last at priority 0, idle | 109 / 40 / 69 | 82 / 40 / 43 |
| static (reference), idle | not re-measured (57 / 24 / 10 in the 20261125f table) | 66 / 24 / 10 |
| idle engine + shared listener | — | 37 / 25 |

In the "this" column the whole-torrent dynamic rows equal static seeding: ~2 MB of live seed state per torrent. One run per cell. The final packaged tarball reproduced 61/26/10 and 59/26/10.

**Throughput**, 480 MiB loopback from 3 seeders, 3 interleaved runs each, MiB/s:
- TCP static: 508, 368, 508 (mean 461) before; 319, 605, 433 (mean 452) now.
- TCP dynamic: 342, 573, 231 (mean 382) before; 602, 309, 767 (mean 559) now.
- uTP (96 MiB, 2 runs): 23 to 27 on both sides, static and dynamic.

The spread is large (one later gate run gave 179 to 655 MiB/s on the same code): comparable, not a measured gain.

## New permanent tests

- `src/session/dynamic_handover_test.zig` (reached by `zig build test`). Both fail when the fix is disabled.
  - Whole multi-file v1 torrent: handover to a parked seed; priority changes `7,0` then `4,4`; reserved reads with fences; a third engine downloads from the handed-over seed; pause/resume.
  - Partial selection: arena given back; reserved read; selection completed, download, then handover.
- `sdk/tests/seed_idle_network.ts`: options `--dynamic`, `--files=N` (multi-file) and `--partial` (last file at priority 0), selection change after completion, thread bound. `zig build test-seed-idle-sdk` also runs dynamic single-file, 4 files and 4 files partial.

## Gates

**Passed with the final code:**
- `zig fmt --check`, `bun run check`, `zig build`, `sdk-cross` (ReleaseSafe), `test-native-abi`.
- `test-rtc-transfer`, `test-utp-swarm-network`, `test-command-bridge-sdk`.
- `test-file-policy-sdk-network`, `test-stream-reservations-sdk`, `test-dynamic-seed-sdk`, `test-dynamic-seed-dht-sdk`, `test-partial-seed-sdk`, `test-seed-idle-sdk` (ReleaseSafe).
- `test-integration` (passed on rerun, see below).
- Smoke test: the tarball installs, an Engine opens and closes under Bun 1.4.5 and Node v24.4.0.

**Passed on an intermediate version, not re-run after the last changes:** `test-tracker-network`, `test-webseed-sdk`, `test-file-policy-controller`, `test-stream-reservations`. The last changes only touch the dynamic handover (listener kept, piece-buffer release, test error names).

**`zig build test`:**
- A full run passed (exit 0, 7157 tests) before the last three small changes.
- With the final code, everything passed except two tests:
  - `engine relayed seed: a downloader behind a late SOCKS5 proxy completes once it is up` hung. `swarm_utp_relay.Service.stop` waits forever for a `maintain` task that sleeps in `nanosleep` (looks like a lost cancel). It is a static uTP download through SOCKS5, a path this change does not touch. It also hung once in 4 isolated runs, but I could not run the old code, so "pre-existing" is not proven.
  - `seed handoff v2: a leecher stays connected across auto-seed` failed once. It was already intermittent (2 in 40, see 20261125c) and is on the static v2 path.

**One-off failures under load:**
- These passed 3 times out of 3 in isolation: trackerless DHT, `sixteen uTP seeds`, `deadline piece`, I2P session, `uTP hybrid peer publishes its TCP listener`.
- `integration swarm: corrupt lease is reclaimed` (timing assertion) failed once, then passed on rerun.
- `pending tracker cannot delay local flush incoming listener or pause` revealed a real window: `listening` was `false` right after a dynamic completion. Fixed, then 6 out of 6 isolated runs.

**Not run:** `test-webtorrent-engine`, `test-native-rtc-webtorrent`, libtorrent interop, uTP fuzzing, Tofu's own tests, a 16-minute replay.

## Known limits

- **v2 and hybrid not covered.** A direct v2 dynamic torrent (`direct_v2_discovery`) still parks its loop after completion. A magnet with btmh is rejected in dynamic mode.
- **Dynamic without `seed_after_download`** (e.g. Tofu behind a proxy without SOCKS5): no handover. The loop waits with the arena given back (point 2 behaviour).
- **Partial torrent:** `torrent_status.total_wanted_bytes` stays the full size when a file is at priority 0 from the start (seen in the partial test). Already present before; not investigated.
- **Transient state:** right after the last piece, the state can show `downloading` for a moment before `seeding`.
- **Disk:** to free space during this work, the project build cache `.zig-cache` and the `derived-cache-*` folders under `docs/verification/` (about 2.9 GB of archived build-cache objects) were deleted. The verification evidence itself is untouched.
