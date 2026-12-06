# zigtorrent SDK checkpoint 2026-12-06m

**Tarball:** `zigtorrent-sdk-20261206m-0fb2652-9f2bf02.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `9f2bf0281a096aaddf4c3f8bd01a95c50bf33a587de590c623cf03185cc9124a`
- **Commit:** `0fb2652` on `stabilize/sdk-baseline`, tag `sdk-20261206m-0fb2652`.
  Built in a clean detached worktree; `git describe --tags --dirty` gives
  `sdk-20261206m-0fb2652` before and after the build.
- **Build:** gates first, then `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied
  over `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6.
- **Includes:** checkpoint 20261206l plus the fix below.
- **Changed package files:** only `native/*/zigtorrent.node` and `native/zigtorrent.wasm`.
  No TypeScript or public API change.

  | platform | SHA-256 |
  |---|---|
  | win32-x64 | `8c5b390b81f7f94e3295c550cbaa2fe5afb245fa6ff1ab1a0b8ee220d7bbdcfe` |
  | linux-x64 | `04e0c1b53b5f1afacbcca202a1012790b10e6bae251477f0c66e9c21a8b2652e` |
  | linux-arm64 | `e19bc668d7f42321aa683269d08e2147f178a102d9fa78a5ea087b4444767a7c` |
  | darwin-arm64 | `3fca7068d1a9f14676589761e6ce213e4d53518a9f27125f2f30815271022686` |
  | darwin-x64 | `398c346c75396eb521794bc849bd91caf10d8c7dc8632c3d4894cc0e614c5ebf` |

- **Windows symbols:** `zigtorrent-sdk-20261206m-0fb2652-win32-x64.pdb`.
  - SHA-256 `f3c9ddb8fadf34db7dc06098a8f52c53e84e2e5508456f8ac76d13bbd33e6c1f`.
  - CodeView GUID `{BB7BC4F3-4BA3-E271-4C4C-44205044422E}`, age 1. It matches the win32 addon.

## Windows: WebRTC between two zigtorrent engines never started

**Symptom:**

- Tofu `webrtc.test.ts` failed on Windows only: empty peer lists on both sides.
- `sdk/tests/rtc_pair_network.ts` on Tofu's windows-2025 runner, SDK l:
  - `rtc_snapshot.last_failure: "WebSocketWritePlatformUnsupported"`;
  - `sessions_started` and `sessions_failed` rose together, by about 2 per second;
  - `sessions_connected` stayed 0;
  - the tracker saw 0 announces.

**Root cause:**

- `src/net/websocket/write_deadline.zig` writes WebSocket bytes, both plain `ws` and the `wss`
  TLS transport, against a deadline.
- It had only a POSIX `sendmsg` + `poll` path, and returned `WebSocketWritePlatformUnsupported` on
  every other OS.
- On Windows, every tracker connection therefore failed at its first write, before any announce.
  No offer, ICE or DTLS ever ran.

**Fix (`0fb2652`):**

- On every OS except macOS and Linux, the writer now loops `io.operateTimeout(.net_write)` against
  the same deadline.
- That is the deadline-bounded TCP write `tcp.zig` and the µTP ingress relay already use on
  Windows, through the engine runtime's raced network deadlines.
- The macOS and Linux path is unchanged.
- **Rejected alternative:** a Windows-specific non-blocking send plus a readiness wait. It would be
  new platform code that can't be tested off Windows, for no gain over a mechanism already proven
  there.

**Tests:**

- "WebSocket: operation writer delivers every byte to a reading peer": 64 KiB over a loopback TCP
  pair, byte-exact.
- "WebSocket: operation writer refuses an expired deadline before writing".
- Both run the new path on macOS. The Windows failure cannot run off Windows, so there was no red
  run.
- A scan of the WebRTC, ICE, DTLS, SCTP, STUN and WebSocket code found no other
  macOS-and-Linux-only gate.
- **Not covered:** a write stalled by a peer that never reads. Such a test could block on macOS.

**Also since l:** `sdk/tests/rtc_pair_network.ts` (`e51a08e`).

- It is a two-process WebRTC pair with a local ws tracker and no STUN, set up the way Tofu does it.
- It prints alerts, `rtc_snapshot()`, the tracker counters and the relayed ICE candidates.
- It is part of the SDK network suite.
- `rtc_ws_tracker_fixture.ts` now keeps up to 32 relayed `a=candidate` lines.

## Gates

- `zig fmt --check build.zig src`: passed.
- Full `zig build test --summary all`, clean worktree: 25/25 steps, 7285/7294 tests passed,
  9 skipped.
- `zig build test-sdk-unit`: 13/13 steps, 365 Bun tests and 8 Node tests passed.
- `zig build sdk-cross -Doptimize=ReleaseSafe`: passed.
  - darwin-arm64 is the 6.8 MB ReleaseSafe build.
  - The win32 PDB contains `write_operations`.
- Smoke tests from the extracted tarball, macOS arm64:
  - `rtc_pair_network.ts` on Bun (through the package's own `src/index.ts`) and on Node;
  - `rtc_transfer_network.ts` on Bun (all variants);
  - `utp_pair_network.ts` on Bun;
  - `restart_network.ts` on Bun and Node;
  - `connect_peer_network.ts` on Bun;
  - `bun_inline_busy.test.ts` and `bun_slow_command.test.ts`.
- **Not run:**
  - anything on Windows (Tofu's `diag/utp-windows` workflow with `rtc_pair_network.ts` is the
    check);
  - Tofu's suite;
  - the uTP fuzz gate (no uTP code changed);
  - the full `zig build test-sdk`.
- **Pre-existing:** Biome reports 12 style errors in `sdk/tests/rtc_ws_tracker_fixture.ts`, with the
  same count before and after this change.

## Commits since 9038122 (checkpoint l HANDOFF)

| commit | message |
|---|---|
| e51a08e | test(sdk): run a two-process WebRTC pair the way Tofu does and print its signaling |
| 0fb2652 | fix(net): write WebSocket frames with a deadline on Windows |
