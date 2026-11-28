# zigtorrent SDK checkpoint 2026-11-26b

**Tarball:** `zigtorrent-sdk-20261126b-ced3ae5-dirty-30ec246.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `30ec2466fa19920e0ee82f4d185f5c414e5727594ddbb9f471980d697e20e3a3`
- **darwin-arm64 native SHA-256:** `85df170d8c17d7c8d1d669241d43dd5cb67b157712c244c09d2d5c8ee6a2c920`
- **Content:** 20261126 plus the fix below. 5 ReleaseSafe native builds (`sdk-cross`); Linux, Windows and darwin-x64 compiled only.
- **ABI / SDK API:** unchanged. Same file list as 20261126; `src`, `types`, `dist` are byte-identical. No Tofu change needed.

## Regression fixed: SOCKS5 uTP seed stuck at the dynamic handover

Tofu test `network-discovery.test.ts` "a SOCKS5 seed advertises its relay port and accepts a real tracker-discovered µTP peer" failed about 1 in 5 runs on 20261126.

**Root cause: a lost cancellation in the SOCKS5 relay watcher.** The relayed seed listener has a watcher task (`seed_utp_relay.watch`) that polls the SOCKS5 control stream. Two spots swallowed `error.Canceled`:
- `udp_relay.control_lost` returned `false` on `error.Canceled`;
- `send_keepalive(...) catch {}` in the watcher.

In Zig, a cancellation is delivered only once. Once swallowed, the next `io.sleep` is no longer interrupted, so the loop sleeps forever and `cancel` waits forever.

**Why 20261126 exposed it:** the new handover closes the incoming listener (`incoming_seed.Manager.retire` → `Server.stop` → `Listener.close` → cancel the watcher) right after it was opened. For a torrent that is already complete (Tofu `startSeeding`), that close happens before the watcher's first `sleep`. The cancel then lands in `control_lost`, and `retire` hangs.

**Effect:**
- The old association stays open and announced. Its uTP multiplexer still accepts peers (seed `utpIncoming`, leecher `utpOutgoing`, flags "Cc").
- The seed service is already stopped, so 0 bytes are served.
- The state stays `finished` (never `seeding`) and `close` hangs.

Reproduced outside Tofu with my own SDK harness (dynamic + `seed_after_download` + SOCKS5 UDP associate + UDP tracker + direct uTP leecher). Stack sample of the stuck process: `magnet.retire_incoming → seed_server.Server.stop → Threaded.cancel` waiting, with a watcher thread in `nanosleep`.

**Fix (3 lines, no API change):**
- `src/net/proxy/udp_relay.zig` `control_lost`: on `error.Canceled`, call `io.recancel()` (re-arms the cancel for the next cancel point).
- `src/session/seed_utp_relay.zig` `watch`: `send_keepalive` now propagates `error.Canceled`.
- `src/session/swarm_utp_relay.zig` `reopen`: re-arms a cancellation swallowed by a failed re-association. This is the same pattern as the `Service.stop` hang waiting on `maintain` noted in the 20261126 handoff (`engine relayed seed: a downloader behind a late SOCKS5 proxy`). That test now passed 5/5 in isolation.

## New permanent tests (reached by `zig build test`)

- `UDP relay: a cancel seen while polling the control stream reaches the next cancel point` (`udp_relay.zig`). Deterministic. Without the fix it fails (`expected error.Canceled, found void`).
- `engine relayed seed: a listener closed as soon as it starts stops its watcher`. Opens a relayed listener and closes it right away, 8 times. Without the fix: 3/3 runs hang. With the fix: passes.
- `engine relayed seed: a whole dynamic torrent hands over behind SOCKS5 to a tracker peer`. 6 rounds, the Tofu scenario: a dynamic download that is already whole, `seed_after_download`, uTP-only behind SOCKS5, then a direct uTP leecher discovered through the tracker downloads after the handover. It checks that the listening address equals the announced one. Note: it does not reproduce the race in a Debug build on the old code (24 rounds passed). The test above is the one that catches it.
- The test UDP tracker in `engine_relay_seed_test.zig` no longer lists peers that announced `stopped`.

## Gates

- **Tofu**, `node_modules/@zigtorrent/sdk` swapped temporarily:
  - the target test: **25/25 passes**;
  - `tests/torrents/network-discovery.test.ts` in full: 7/7.
  - The 20261126 SDK was then restored identically: all 110 file hashes match, native `490d5e56…`.
- **Before/after, my SDK harness:**
  - old 20261126 native: 4 runs stuck out of about 15;
  - new native: 10/10.
- **Passed:** `zig fmt --check`, `zig build`, `sdk-cross` (ReleaseSafe), `test-native-abi`, `test-seed-idle-sdk`, `test-dynamic-seed-sdk`, `test-utp-swarm-network`, `test-file-policy-sdk-network`, `test-stream-reservations-sdk`.
- **Isolated, 5 runs:** the 86 `engine relayed seed` / `dynamic handover` / `swarm uTP relay` / `UDP relay` tests: 5/5.
- **20261126 gains kept** (`test-seed-idle-sdk`, footprint MB / threads, idle):

| case | 20261126 | this |
|---|---|---|
| dynamic, single file | 60 / 25 | 61 / 27 |
| dynamic, 4 files | 59 / 26 | 60 / 26 |
| dynamic, 4 files, partial | 82 / 40 | 86 / 40 |
| idle engine | 37 / 25 | 36 / 24 |

- **`zig build test`:** 7153/7164 passed, 9 skipped, 2 failed. The 2 failures are the same test, run in both test binaries: `torrent envelope: pending tracker cannot delay local flush incoming listener or pause` (`listening` false right after completion).
  - **Pre-existing in 20261126, not caused by this fix.** Isolated and interleaved on the same machine: 20261126 code 4 failures in 60, this code 6 in 60.
  - Probable cause: for a dynamic torrent, `completion()` goes by `file_policy`, which can report complete before `incoming.publish_bound()` (`swarm.zig` ~2463). Not fixed here.
- **`bun run check`:** 2 TS errors in `sdk/tests/browser_native_ice.ts` (implicit `any`). That file has not changed since Nov 4; probably caused by Bun 1.4.6 (canary). The SDK typecheck itself is clean.
- **Not run:** uTP fuzzing (uTP is not touched), `test-integration`, `test-webtorrent-engine`, libtorrent interop.
- Bun 1.4.6, Node v24.4.0.

## Notes

- Behind SOCKS5, right after the handover, `snapshot().network.bound_address` shows the old relay endpoint for a moment (deliberate republication by `retire` so that `listening` stays true). The seed then announces its new association. Read the port from the tracker announce, as Tofu does, not from the first snapshot.
- Disk: the project `.zig-cache` was deleted twice (about 3 GB; the volume was down to 0.8 to 1 GB free).
