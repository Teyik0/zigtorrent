# zigtorrent SDK checkpoint 2026-12-06n

**Tarball:** `zigtorrent-sdk-20261206n-ff27bfa-63bb626.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `63bb626dd9da04def0c6c0a021d45d450531d58c2968de5551f46158aa2dfac1`
- **Commit:** `ff27bfa` on `stabilize/sdk-baseline`, tag `sdk-20261206n-ff27bfa`.
  Built in a clean detached worktree; `git describe --tags --dirty` gives
  `sdk-20261206n-ff27bfa` before and after the build.
- **Build:** gates first, then `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied
  over `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6.
- **Includes:** checkpoint 20261206m plus the fixes below.
- **Changed package files:** only `native/*/zigtorrent.node` and `native/zigtorrent.wasm`.
  No TypeScript or public API change.

  | platform | SHA-256 |
  |---|---|
  | win32-x64 | `0d2818aa879cca9b1f98dc387feac318bd7c3e62a50e8351faa9e7c11f7263be` |
  | linux-x64 | `86a44d3fda032f07af4f47a4006942e451a95c1175b79ff76833f59563d89ed1` |
  | linux-arm64 | `14901cfa7404b0377b3ed820d69c120a3d110af2b95cf42dcce75b479013f818` |
  | darwin-arm64 | `67c6eac74aa3fdfbd8d17aa8fc6e19db8419ac70f5a6a6446258c7ad3ac2edf6` |
  | darwin-x64 | `8588ede925f8d2497cdba701207859c167e42d5203bf3a04a96d5338652ccd4c` |

- **Windows symbols:** `zigtorrent-sdk-20261206n-ff27bfa-win32-x64.pdb`.
  - SHA-256 `7032f137bda3dc2b50f224a865c6f9de3cb65ef7103cb726dc2c597b3dd86bcc`.
  - CodeView GUID `{06F49C9A-54FF-227E-4C4C-44205044422E}`, age 1. It matches the win32 addon.

## Windows: web seeds failed at add time with StagePlatformUnsupported

**Symptom:**

- Tofu `network.test.ts:200`, "http proxy protects tracker, magnet xs redirects and webseed
  requests" and the socks5 variant, failed on Windows only.
- Adding a magnet with `xs=` and `ws=` returned HTTP 500 with `StagePlatformUnsupported`.

**Root cause:**

- `src/storage/piece_stage.zig` stages each piece in an anonymous file. It creates the file in
  a private directory under `/tmp`, then deletes the name while keeping the handle.
- That function returned `StagePlatformUnsupported` on every OS except macOS and Linux.
- Every web seed source opens a stage, so a torrent with a `ws=` URL failed on Windows before
  any request.
- The same stage serves v1 pieces larger than 1 MiB over TCP and v2 pieces. Two more gates
  refused them on Windows up front: `tcp.layout_for` and `v2.validate_native`.

**Fix (`257b540`):**

- On Windows the stage root is the user temp directory from `GetTempPathW`. It is converted to
  WTF-8 in a fixed stack buffer, with no allocation.
- The rest is unchanged. Zig 0.17 opens Windows files with delete sharing and deletes them with
  POSIX semantics, so the name disappears while the handle stays usable, as on POSIX.
- The two large-piece gates are removed.
- WASI still returns `StagePlatformUnsupported`.

## Audit of the other `*PlatformUnsupported` gates

A grep of `src` for `PlatformUnsupported` and for macOS-and-Linux-only checks found four gates
that fail on Windows. All four are handled now:

| gate | before | now |
|---|---|---|
| `piece_stage.anonymous_file` | `StagePlatformUnsupported` | Windows temp root |
| `tcp.layout_for` (v1 pieces > 1 MiB) | `StagePlatformUnsupported` | removed |
| `v2.validate_native` (v2 pieces > 1 MiB) | `StagePlatformUnsupported` | removed |
| `routing_store.Store.open` | `DhtCachePlatformUnsupported` | Windows branch (`ff27bfa`) |

- **DHT routing cache:**
  - The SDK never opens it. Only the CLI and the DHT listener's `cache_directory` do, so it
    could not have affected Tofu.
  - On Windows the store now skips the POSIX mode-bit check, because Windows has no mode bits
    and the directory inherits the ACL of its parent.
  - It also skips the directory fsync, because Windows refuses a flush on a read-only
    directory handle and NTFS journals the rename.
- **Other OS checks are fallbacks, not failures:**
  - `socket_options` is a no-op off POSIX;
  - `tcp_listener` uses Zig's listener;
  - `tcp_deadline` and `write_deadline` race `operateTimeout`;
  - LSD has its own Windows interface enumeration.

## Tests

- **New:** "piece stage: temporary root is an absolute directory that opens".
- "v2 storage: native large geometry keeps portable rejection and packed payload offsets" no
  longer skips off macOS and Linux.
- **Windows type check:**
  - The addon and the CLI were type-checked for `x86_64-windows-gnu`.
  - A planted type error in the new Windows branch was caught, so the check really analyzes
    that branch.
  - The win32 addon imports `GetTempPathW`.
- **Not run:** anything on Windows. Tofu's `network.test.ts:200` on windows-2025 is the check.

## Super-seeding timeout on Windows (`network.test.ts:516`)

- This is probably not the same bug. That test uses 16 KiB pieces, so it never opens a stage.
- On macOS, `sdk/tests/super_seed_swarm_network.ts` passes on this package: one super seed, two
  leeches that also connect to each other.
- If it still fails on n, please send the Windows log. I can add a two-leech super-seed pair
  script in the style of `utp_pair_network.ts` for `diag/utp-windows`.

## Gates

- `zig fmt --check build.zig src`: passed.
- Full `zig build test --summary all`, clean worktree: 25/25 steps, 7287/7296 tests passed,
  9 skipped.
- `zig build test-sdk-unit`: 13/13 steps, 365 Bun tests and 8 Node tests passed.
- `zig build sdk-cross -Doptimize=ReleaseSafe`: passed. darwin-arm64 is the 6.8 MB ReleaseSafe
  build.
- Smoke tests from the extracted tarball's darwin-arm64 addon, macOS arm64, all passed:
  - `webseed_network.ts`, every variant;
  - `large_v2_seed_network.ts`: 16 MiB hybrid, 64 MiB pure and 64 MiB hybrid;
  - `super_seed_swarm_network.ts`;
  - `utp_pair_network.ts`, through the package's own `src/index.ts`.
- **Not run:**
  - anything on Windows;
  - Tofu's suite;
  - the uTP fuzz gate (no uTP code changed);
  - the full `zig build test-sdk`.

## Pre-existing failure found: `zig build test-large-piece-network`

- It fails on Bun and Node with `Timeout`. It fails the same way on checkpoints m, j and e, so
  n did not cause it.
- **Cause:** the test's mock peer, `sdk/tests/large_piece_peer.ts`, no longer matches the
  engine.
  - The mock treats any connection with the extension bit as metadata-only and never sends it a
    bitfield.
  - Since `2dd12e2` (checkpoint e), download workers set that bit to serve BEP 9.
  - Before that, at checkpoint d, the mock already rejected the engine's encrypted handshake.
- Real engine-to-engine large-piece transfers pass (`large_v2_seed_network.ts` above).
- The mock needs to be updated: plaintext policy, plus a bitfield on extension connections.
  It is not fixed in n.

## Commits since d2482b9 (checkpoint m HANDOFF)

| commit | message |
|---|---|
| 257b540 | fix(storage): stage pieces on Windows in the user temp directory |
| ff27bfa | fix(dht): open the routing cache on Windows |
