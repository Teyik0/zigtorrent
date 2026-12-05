# zigtorrent SDK checkpoint 2026-12-05h

**Tarball:** `zigtorrent-sdk-20261205h-78a4eaf-12cdb85.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `12cdb8574cd11437535e5c507fe2a206e3655243756d9a350d4d5403d1255a9b`
- **Commit:** `78a4eaf` on `stabilize/sdk-baseline`, tag `sdk-20261205h-78a4eaf`.
  Built in a clean detached worktree at that commit. `git describe --tags --dirty` gives
  `sdk-20261205h-78a4eaf` before and after the build.
- **Build:** `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied over
  `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6.
- **Includes:** checkpoint 20261205g plus the three fixes below.
- **Changed package files:** only `native/*/zigtorrent.node` and `native/zigtorrent.wasm`.
  No TypeScript or public API change.

  | platform | SHA-256 |
  |---|---|
  | win32-x64 | `76d6eac92af8be681e3a9b25218af9b2b3b336d6e14d97ece50882c1a488fe40` |
  | linux-x64 | `17ad6a2fd944e037b02c669412a5596e37e7b73a393da2760c07a391ee945f92` |
  | linux-arm64 | `e273c2d10a9c831f72107f5e4c9ee97cd68bff152678a616e164aec109ed7ad4` |
  | darwin-arm64 | `5873d800ab8847b2590ec73a584b17ae181315b3729c58fabc6c8775ee115975` |

## 1. A verification paused during its check stays in `checking_files` forever

**Symptom (Tofu `tests/torrents/reuse.test.ts -t "repair separates"`, macOS, 10–20 % of runs):**
after a verify of a hard-linked, half-truncated file, `torrent_status` keeps returning
`checking_files` and no further alert arrives.

**Root cause:**

- Tofu verifies hard-linked data with `start_seed({ check_mode: "full" })`, then calls
  `pause` at once.
- When that pause landed during the full check, `pause` cancelled the seed worker in the middle
  of the scan:
  - the slot became paused;
  - the check was dropped, with 0 pieces verified;
  - the progress phase stayed `verifying`.
- `torrent_state` mapped any `verifying` phase to `checking_files`, so the state never changed.
- In the passing runs, the pause landed before the scan started.

**Fix (`d1104d1`, `e7ee330`, `9be5b04`):**

- The SDK's pause and resume now call the new `Engine.request_pause` and
  `Engine.request_resume`.
  - A pause requested while a check runs sets `check_then_pause`. This includes a seed's startup
    full check, which is adopted into the check queue as a running check.
  - The torrent then pauses when the check ends, with its verified progress, through the existing
    check-queue path.
  - The `torrent_paused` alert is posted when the pause is requested.
  - A resume during that check cancels the pending pause.
- Internal and direct `Engine.pause` calls are unchanged, so engine tests keep their immediate
  pause.
- A `verifying` phase is now stale only for a paused slot whose check is no longer queued. Such
  a slot no longer reports `checking_files`. All other states keep the old mapping.

**Also fixed (`78a4eaf`):** `status_of` and the alert observer read a seed's partial flag twice,
once for `finished` and once for the state. A full check that ended between the two reads gave a
status with `downloading` and `finished = true` at the same time. Both now come from one read.

- The existing test `engine check: full seed check maps corrupted pieces read-only and keeps a
  pause` caught this under full-suite load.

**Regression tests (`src/session/engine_pieces_test.zig`, 40 rounds each where marked):**

- `check_then_pause on a truncated file publishes the paused end of the check` (40 rounds): the
  download path, `start` → `pause` → `admit_storage`.
- `a pause requested during a full seed check applies after the check` (40 rounds).
  - Before the fix (with a plain `pause`), it timed out with state `checking_files`, phase
    `verifying`, the slot paused, no check queued and 0 pieces verified.
- `a resume requested during a full seed check keeps the seed running`.
- `a seed check cut by an immediate pause never stays checking` (40 rounds). It fails without the
  `torrent_state` change.
- `check queue: an adopted check is already running and ignores the active limit`.

**SDK repro (`bun verify.ts`):**

- Setup: Tofu's capacities, a 4 MiB file truncated to half, then `start_seed` with
  `check_mode: "full"`, followed at once by `pause`.
- Each round passes when the torrent is paused, its state is no longer `checking_files`, and 128
  of 256 pieces are verified.
- **20261205g:** stuck on round 0.
- **20261205h:** 30 rounds out of 30 pass.

## 2. Windows: `error.Unexpected NTSTATUS=0xc000013b (LOCAL_DISCONNECT)` failed whole torrents

**Root cause:**

- In Zig 0.17's Windows AFD read and send paths (`netReadWindows`, `netWriteWindows`), only
  `CONNECTION_RESET` and `REMOTE_DISCONNECT` are mapped.
- Any other status goes through `unexpectedStatus` and becomes `error.Unexpected`, and the status
  itself is discarded.
- The engine's retry lists treat `Unexpected` as fatal on purpose, because it can also come from
  storage I/O. So one aborted peer socket failed the torrent.

**Fix (`49753c4`), new `src/io/socket_failure.zig`:**

- On Windows, the runtime wraps the Io vtable's `operate`, `netConnectIp` and `netAccept`.
- An `Unexpected` TCP read or write result (`net_read`, `net_write`) becomes
  `ConnectionResetByPeer`.
- An `Unexpected` connect becomes `ConnectionResetByPeer`.
- An `Unexpected` accept becomes `ConnectionAborted`.
- These are per-connection errors that the engine already retries by dropping that peer.
- Datagram results (`net_receive`, `net_send`) are unchanged.
- The addon still prints the NTSTATUS on stderr through `unexpected_error_tracing`.

**Checks:**

- **Unit tests:** two tests on the mapping.
- **Overrides forced on, on macOS:** the engine, swarm, uTP, metadata and TCP tests ran with the
  three overrides forced on. 996/997 passed. The one failure was a test-timing issue, fixed in
  `e7ee330`.

## 3. Windows: `create_engine → OutOfMemory` with several engines

**Measurement:**

- How: on macOS, each startup allocation that Windows commits was recorded with its size and
  stack.
- Settings: Tofu's capacities: 4096 transfers, 32 active, 128 seed peers, 64 download peers.

| | committed on Windows by a fresh engine |
|---|---|
| 20261205g | about 12.1 GiB, plus the 71 MiB `Engine` struct |
| 20261205h | about 0.68 GiB, plus the 71 MiB `Engine` struct |

- Of the 12.1 GiB, 11.4 GiB were the peer arenas of the 32 active entries:
  - seed: 288 MiB each;
  - download: 77 MiB each.
- `lazy_memory.alloc` maps through `page_allocator`, which uses MEM_COMMIT on Windows. Four
  engines therefore needed about 48 GiB of commit.

**Fix (`329c67f`):**

- The arenas are now reserved, like the active entries since checkpoint c.
- They are committed together with their entry the first time it is claimed
  (`active_pool.free_index`).
- Commit now grows with the number of torrents that have been active at once, about 365 MiB
  each, not with `active_transfers_max`.
- Other platforms are unchanged.

**Remaining idle commit on Windows, not fixed:** about 0.68 GiB:

| table | commit |
|---|---|
| SSL torrent tables (`ssl_torrents.Memory`) | about 0.4 GiB |
| uTP ingress | 134 MiB |
| rtc slots | 93 MiB |
| smaller tables | rest |

- Getting this down to a few MB needs table changes. For example, the SSL entry table is
  scanned across its whole capacity, so it cannot simply be reserved. This is a follow-up.

## Gates

- **Passed:**
  - `zig fmt --check build.zig src`;
  - `zig build sdk-cross -Doptimize=ReleaseSafe` (includes `zig build`).
- **Full `zig build test --summary all` in the clean worktree at `78a4eaf`:** 661 s, no hang.
  - 7268/7279 passed, 9 skipped, 2 failed. Neither failure touches changed code:
    - `integration DHT cache: live owner excludes a second process…`: a 1 s UDP receive
      timeout;
    - `engine network: I2P session follows settings…`: `TransferNotRunning` where
      `I2pMixedPeerDenied` was expected.
  - **Rerun of the failed steps:** 25/25 steps succeeded (3604/3611 run, 7 skipped).
- **Smoke test, macOS arm64, from the extracted tarball:**
  - the verify repro above;
  - an 8 MiB seed→leech transfer (217 ms, SHA-256 checked);
  - the BEP 9 idle-peer repro.
- **Windows compile:** the win32-x64 addon and the `socket_failure` test binary build.
- **uTP fuzzing:** not run. No uTP source changed.

## Not run / known limits

- **No Windows binary was run here.** Tofu's windows-2025 CI is the check for fixes 2 and 3.
- **Test flakes found while running four full unit binaries at once.** These are pre-existing and
  were not investigated:
  - `hoffman client: configured socks5 proxy tunnels the seed request…` hung once;
  - `LSD socket: blocked receive is canceled and joined before close` failed once.
- **Earlier full runs at `d1104d1`** were stopped at their time limits. The hung test was not
  identified, and the run at `78a4eaf` finished in 661 s.
- `bun run check`: pre-existing TS and biome errors.

## Commits since 5441846

| commit | message |
|---|---|
| 6473422 | docs(release): hand off SDK checkpoint 20261205g from tag sdk-20261205g-5441846 |
| d1104d1 | fix(engine): apply a pause requested during a check when the check ends |
| e7ee330 | test(engine): wait for the expected pause after a published check |
| 49753c4 | fix(io): contain unmapped Windows socket statuses to their connection |
| 329c67f | fix(engine): commit peer arenas on Windows only when their active entry is claimed |
| 9be5b04 | fix(engine): treat a verifying phase as stale only for a paused slot without a queued check |
| 78a4eaf | fix(engine): read a seed's partial flag once per status |
