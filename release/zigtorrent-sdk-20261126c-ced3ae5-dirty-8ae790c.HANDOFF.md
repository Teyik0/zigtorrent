# zigtorrent SDK checkpoint 2026-11-26c

**Tarball:** `zigtorrent-sdk-20261126c-ced3ae5-dirty-8ae790c.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `8ae790c6a0d1828c0d2ab7ec3ff9248c4c7a23f1b034ce1eb2eb10d0d542dc6e`
- **darwin-arm64 native SHA-256:** `fbc147a8a5b21a5dede3f29419d64eb00f3d5def6874a90a2d8736b497c65ee2`
- **Content:** 20261126b plus the fix below. 5 ReleaseSafe native builds (`sdk-cross`); Linux, Windows and darwin-x64 compiled only.
- **ABI / SDK API:** unchanged. Same file list and order as 20261126b; `src`, `types`, `dist`, `package.json` and `native/zigtorrent.wasm` are byte-identical (the WASM build is browser-only and contains none of the changed code). Only the 6 `.node` files differ. No Tofu change needed.
- All 20261126b fixes kept (dynamic handover, memory/threads, SOCKS5 relay cancel fix).

## Race fixed: completion visible while `listening` is false

Test `torrent envelope: pending tracker cannot delay local flush incoming listener or pause` failed 4-6 in 60 runs on 20261126/b. Under 6-way parallel load I measured 16-17 failures in 60.

**Root cause (instrumented with stack traces).** The handoff's guess (`swarm.zig` ~2463) was only part of it. For a dynamic v1 torrent with `seed_after_download`:
1. `run_controlled_loop` publishes the listener (`publish_bound`), then `finish()` marks the file policy complete. From here, `completion()` succeeds.
2. On return, `run_controlled` called `incoming.stop_epoch()`, which set `listening = false`.
3. Then `magnet` called `retire()`, which called `stop_epoch()` again, stopped the server, and only then republished `listening = true`.

Between step 2 and the end of step 3, `completion()` was true and `snapshot().network.listening` was false. Tofu could briefly see a complete torrent that was not listening.

**Fix (no API change).**
- `incoming_seed.zig`: new `hold_epoch()`. It stops the epoch (tracker, seed task, shared server) like `stop_epoch()`, but keeps the published listening state. `stop_epoch()` = `hold_epoch()` work + `stop_listening()`.
- `swarm.zig` `run_controlled`: after a successful whole return (the handover path), it calls `hold_epoch()`. On error it still calls `stop_epoch()`.
- `incoming_seed.zig` `retire`: it no longer drops `listening` while it closes the old server. When it was listening, the flag stays true the whole time and the same endpoint stays published. When it was not listening, it is cleared as before. On error, an `errdefer` clears it.
- `magnet.zig`: `errdefer` clears `listening` if the transfer fails after a whole return and before the seed takes over.
- `swarm.zig`: the listener is published before `finish()` on every complete path. Before, this was only done for a whole return. A partial dynamic selection (`finish()` then `start_seeding_epoch`) had the same small window.

**Ordering guarantee (now true for v1 and v2).** For a torrent with an incoming listener and `seed_after_download`, once `completion()` succeeds, `snapshot().network.listening` is true. It stays true through the handover to the seed. It goes false only on pause, remove, or failure. v2 already started the listener before `finish()`, so v2 needed no change.

Note: behind SOCKS5 during the handover, `bound_address` still shows the old relay endpoint for a moment (same as 20261126b). Read the port from the tracker announce.

## Tests

- **Target test:** **0 failures in 300 runs** under 6-way parallel load. The old code failed 16 and 17 times in two batches of 60 under the same load.
- **New deterministic regression test:** `incoming seed: a whole handover keeps the published listener until retire returns` (`incoming_seed.zig`, reached by `zig build test`). It goes through publish → `hold_epoch` → `retire` and checks that `listening` stays true and the endpoint is unchanged.
- **Isolated, 5 runs:** the 133 `engine relayed seed` / `dynamic handover` / `swarm uTP relay` / `UDP relay` / `incoming seed` / `torrent envelope` tests: 5/5.

## Gates

- **Passed:** `zig fmt --check build.zig src`, `zig build`, `sdk-cross` (ReleaseSafe).
- **`zig build test`:**
  - run 1: 7156/7166, 9 skipped, 1 failure. The failure was `DHT shared node: save_state round trip restores identity and routes after restart` (`DhtRoutesNotConverged`). The DHT is not touched by this fix, and that test passes 20/20 in isolation.
  - run 2: **all passed** (exit 0). The target test passed in both test binaries both times.
- **Passed (Debug addon):** `test-native-abi`, `test-dynamic-seed-sdk`, `test-utp-swarm-network`, `test-file-policy-sdk-network`, `test-stream-reservations-sdk`.
- **`test-seed-idle-sdk` must run with `-Doptimize=ReleaseSafe`.** With the default Debug addon, the `--partial` case retains about 180 MB and fails. The 20261126b code behaves the same in Debug, so this is not a regression. With ReleaseSafe:
  - `--dynamic --files=4 --partial`: 85 MB footprint, 43 MB large dirty. The 20261126b native gives 89 / 43. Passes.
  - `--dynamic`: the `threads <= 32` check is noisy on this machine right now. The 20261126b native also failed it twice (37 and 39 threads). The new native gave 29 (pass) and 36 (fail).
  - footprint MB / threads, idle:

| case | 20261126b | this |
|---|---|---|
| idle engine | 36 / 24 | 37 / 24 |
| dynamic, single file | 61 / 27 | 60-66 / 24-36 |
| dynamic, 4 files, partial | 86 / 40 | 85 / 39 |

- **Not run:**
  - the Tofu suite (I did not touch `/Users/teyik0/Documents/Tofu`; please re-run it, including the SOCKS5 test);
  - uTP fuzzing (uTP is not touched);
  - `test-integration`, `test-webtorrent-engine`, libtorrent interop;
  - `bun run check` (no TS change).
- Only my own scratch build caches were cleaned. The project `.zig-cache` was kept (about 0.7 GB). Free disk space was about 3.8 GB at the end.
