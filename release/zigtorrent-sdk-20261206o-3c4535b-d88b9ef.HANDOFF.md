# zigtorrent SDK checkpoint 2026-12-06o

**Tarball:** `zigtorrent-sdk-20261206o-3c4535b-d88b9ef.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `d88b9ef725e96cdda4a8741d9fbbd296cb2d8301f4edc173317b1a9a912ea872`
- **Commit:** `3c4535b` on `stabilize/sdk-baseline`, tag `sdk-20261206o-3c4535b`.
  Built in a clean detached worktree; `git describe --tags --dirty` gives
  `sdk-20261206o-3c4535b` before and after the build.
- **Build:** gates first, then `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied
  over `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6.
- **Includes:** checkpoint 20261206n plus the fix below.
- **Changed package files:** the win32, darwin and wasm binaries. The Linux addons are
  byte-identical to n, because the new code only runs on Windows. No TypeScript or public API
  change.

  | platform | SHA-256 |
  |---|---|
  | win32-x64 | `fadfcfea45f457685b273dbab9ee97146566f1488116c590d83948c8a769bb66` |
  | linux-x64 | `86a44d3fda032f07af4f47a4006942e451a95c1175b79ff76833f59563d89ed1` (= n) |
  | linux-arm64 | `14901cfa7404b0377b3ed820d69c120a3d110af2b95cf42dcce75b479013f818` (= n) |
  | darwin-arm64 | `68bc60fb3b80a4db5ef4308dca959acff477bce8d25dc71b5aec7796ece266ff` |
  | darwin-x64 | `04e77af43d35b11d78b7f45df25d17f5a044b86d5f5f3036d9128a36e82242d8` |

- **Windows symbols:** `zigtorrent-sdk-20261206o-3c4535b-win32-x64.pdb`.
  - SHA-256 `3c7ac409cc02e5fa8538c73c00d4f69332fe62851111afedfb341e6bc26bfb93`.
  - CodeView GUID `{D1B361F2-2D81-3937-4C4C-44205044422E}`, age 1. It matches the win32 addon.

## Windows: transfers stalled mid-way with peers still connected

**Symptom (Tofu, SDK n, windows-2025 only):** one stall per run, across three runs:

- super-seeding (`network.test.ts:516`) at 376832 and at 212992 of 524288 bytes;
- WebRTC (`webrtc.test.ts`) at 114688 of 524288 bytes.

In each case the peers stayed connected with no throughput. macOS and Linux never stalled.

**Root cause:**

- On Windows, every socket read with a deadline goes through the engine runtime
  (`src/io/operation_deadline.zig`). It runs the read as a task and cancels it at the deadline.
- That includes:
  - peer-wire reads, in the download worker (`swarm.zig`) and the seed receiver
    (`seed_receive.zig`);
  - the loopback relay that carries µTP, WebRTC and I2P peers (`peer_relay.zig`).
- These loops poll with short deadlines and treat `Timeout` as idle, so reads are cancelled all
  the time.
- Zig 0.17's Windows `deviceIoControl` calls `NtCancelIoFileEx`, waits, then returns `Canceled`
  without looking at the result. A receive that completed during the cancellation loses its
  bytes.
- On loopback, one read often returns exactly one message, so the stream usually stays aligned
  and the protocol carries on without the lost message:
  - a lost HAVE hides a piece forever, and super seeding also waits for HAVEs to see a piece
    spread;
  - a lost REQUEST or PIECE leaves a block pending forever.
- That matches "connected, idle, stuck at a block boundary".

**Fix (`fde3ec9`):**

- With a deadline, `operate(.net_read)` now waits for readiness first: it races a one-byte AFD
  receive with `TDI_RECEIVE_PEEK` against the deadline.
- Cancelling a peek consumes nothing. Once the peek completes, the real read runs without a
  deadline and returns at once, with data, end of stream or an error.
- A peek that fails is mapped directly to a read error:
  - `IO_TIMEOUT` → `ConnectionTimedOut`;
  - `INSUFFICIENT_RESOURCES` → `SystemResources`;
  - anything else, including LOCAL_DISCONNECT → `ConnectionResetByPeer`.
- As a side effect, these reads no longer print `error.Unexpected NTSTATUS=0xc000013b` traces.
- **Rejected alternative:** a persistent outstanding read per socket, kept across polls. It
  would need per-connection state in every caller, for the same effect.
- **Not changed:**
  - UDP receives (µTP, DHT, trackers): a lost datagram is retransmitted by those protocols.
  - Writes: no caller retries a write that timed out; the connection is dropped instead.

## LOCAL_DISCONNECT and super-seed offers (Tofu's question)

- The `NTSTATUS=0xc000013b` traces are reads that were still pending when our own side shut
  the socket. `peer_relay` calls `shutdown(.both)` during teardown. They are a consequence of a
  close, not a cause.
- A disconnect does not strand an offer:
  - `super_seed.Controller.unregister` clears the peer's `offered` and `uploaded`, so `next()`
    offers the piece again to another peer;
  - a reconnecting peer sends a full bitfield.
- A lost HAVE, however, was never recovered: after an upload, `next()` waits until
  `propagated()` sees another peer announce the piece. The fix above removes that loss.

## Diagnostic: `sdk/tests/super_seed_pair_network.ts` (`3c4535b`)

- What it does:
  - one super-seeding owner and two leech processes, all on 127.0.0.1, with Tofu's capacity
    and TCP+µTP settings;
  - a 512 KiB payload with 16 KiB pieces;
  - each leech is given `connect_peer` to the other leech and to the seed.
- It prints alerts and, every second, each side's peers (pieces, choke and interest, bytes up
  and down).
- `--rounds=N` (default 3) repeats the transfer to catch intermittent stalls.
- Each round passes when both leeches complete within 30 s and the seed uploads less than
  1.5× the payload.
- Run it with `bun super_seed_pair_network.ts bun --sdk=@zigtorrent/sdk --rounds=10`.
- For the WebRTC path, run `rtc_pair_network.ts` in a shell loop. It needs
  `rtc_ws_tracker_fixture.ts` next to it.
- It is part of the SDK network suite in `build.zig`.

## Tests

- **New:**
  - "operation deadline: reads expiring every millisecond lose no byte of a paced stream": a
    36000-byte stream in 9-byte writes, read with 1 ms deadlines;
  - "operation deadline: an idle read expires and a closed peer reads as end of stream".
- `operation_deadline.zig` tests were never reached from `src/root.zig`; they run now.
- On macOS these tests use a `MSG_PEEK` probe through the same race. The Windows AFD probe
  itself cannot run off Windows.
- **Windows type check:** `AfdPeek` is analyzed for `x86_64-windows-gnu` (a planted field
  error was caught there and not on macOS).
- **Windows runtime paths forced on macOS** (temporary edit in `runtime.zig` and `pool.zig`,
  reverted): `super_seed_pair_network.ts` passed 3/3 rounds. `super_seed_swarm_network.ts`,
  `webseed_network.ts`, `utp_pair_network.ts` and `rtc_pair_network.ts` passed.
- **No red run:** the data loss happens only in Zig's Windows cancellation. On Windows, the
  check is Tofu's `diag/utp-windows` runs of the scripts above and Tofu's suite.

## Gates

- `zig fmt --check build.zig src`: passed.
- Full `zig build test --summary all`, clean worktree: 25/25 steps, 7291/7300 tests passed,
  9 skipped.
- `zig build test-sdk-unit`: 13/13 steps, 365 Bun tests and 8 Node tests passed.
- `zig build sdk-cross -Doptimize=ReleaseSafe`: passed. darwin-arm64 is the 6.8 MB ReleaseSafe
  build.
- Biome on the new script: clean.
- Smoke tests from the extracted tarball, macOS arm64:
  - `super_seed_pair_network.ts` on Bun (3/3, through the package's own `src/index.ts`) and on
    Node;
  - `rtc_pair_network.ts` and `utp_pair_network.ts` on Bun, through the package;
  - `webseed_network.ts` and `super_seed_swarm_network.ts`.
- **Not run:**
  - anything on Windows;
  - Tofu's suite;
  - the uTP fuzz gate (no uTP code changed; µTP datagrams do not use this path);
  - the full `zig build test-sdk`.
- **Still pre-existing:** `zig build test-large-piece-network` (stale mock peer, see the n
  HANDOFF).

## Commits since bd54daf (checkpoint n HANDOFF)

| commit | message |
|---|---|
| fde3ec9 | fix(io): wait for readable data before a deadline-bounded Windows read |
| 3c4535b | test(sdk): run a super seed with two leeches the way Tofu does and print the swarm |
