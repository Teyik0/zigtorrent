# zigtorrent SDK checkpoint 2026-12-05j

**Tarball:** `zigtorrent-sdk-20261205j-cbc0eef-84b3571.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `84b35719fb1536ac46ff16da6e97e4bd521da4f7604122bf82d623b26e02f9f8`
- **Commit:** `cbc0eef` on `stabilize/sdk-baseline`, tag `sdk-20261205j-cbc0eef`.
  Built in a clean detached worktree; `git describe --tags --dirty` gives
  `sdk-20261205j-cbc0eef` before and after the build.
- **Build:** `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied over
  `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6.
- **Includes:** checkpoint 20261205i (with its Bun slow-command report) plus the two fixes below.
- **Changed package files:** only `native/*/zigtorrent.node` and `native/zigtorrent.wasm`.
  No TypeScript or public API change.

  | platform | SHA-256 |
  |---|---|
  | win32-x64 | `90211a89e7512e22e6418234cdd3c57ab543e87a14dd8e1ee7c31939cdda206d` |
  | linux-x64 | `b7d5be6e15dd20e545a195035fb056314ccccd3a69a9c64b650c154a3b51b33e` |
  | linux-arm64 | `a08b4f16804077dc55291e8821bd2f64cd3cf3d87afcb405290023c0b3025ccc` |
  | darwin-arm64 | `78c572c492a31c45bcd33d9dfa18f72e7ce6f269abe374e096e95e33ecc20fee` |

## 1. `dht_stop` never returns after a refused SOCKS5 DHT association (macOS CI)

**Symptom:**

- Test: Tofu `network-discovery.test.ts`, "a lost DHT SOCKS association never rebuilds the
  network with a direct UDP route". It failed in 2 of about 8 macOS CI runs.
- The app printed `zigtorrent: native operation 20 still running after 10000 ms`
  (operation 20 is `dht_stop`). Every later command then queued behind it, so HTTP and
  shutdown stalled too.

**Root cause (`src/session/dht_relay.zig`):**

- While the proxy refuses UDP associations, the relay supervisor's `maintain` task loops:
  sleep, `reopen()`, `associate()`.
- `dht_stop` calls `Service.stop()`, which cancels that task and waits for it.
- Zig 0.17 delivers a cancel request only once, at the next cancellation point.
- When the cancel landed during the SOCKS connect or handshake, `reopen()` caught
  `error.Canceled`, treated it as one more failed attempt, and returned false.
- `maintain` kept looping and never saw the cancel again, so `stop()` waited forever.
- The window is the length of one handshake, which is why the hang was rare and depended on
  timing.
- `swarm_utp_relay.zig` already re-arms the cancel with `io.recancel()`. Only the DHT relay
  lacked it.

**Fix (`3431564`):**

- `reopen()` now returns `error.Canceled` instead of recording it, and `maintain` returns with
  it.
- `start()` stops the service if its own first attempt is canceled.

**Regression test:** `DHT relay: stop cancels a re-association blocked on a silent proxy`.

- A listener accepts the supervisor's reconnect and never answers, which holds it inside the
  handshake. `stop()` must then return within 2 s.
- **Before the fix:** the test binary hung there and was killed after 30 s.
- **After the fix:** it passes.

**Reproduction attempts:** Tofu's test was not reproduced locally. 22 runs under ten CPU-bound
loops all passed; the deterministic test above reproduces the mechanism.

## 2. Windows: zigtorrent-to-zigtorrent µTP never connects

**Symptom:**

- Failing tests, all with TCP refused:
  - Tofu `utp.test.ts`;
  - `SOCKS5 carries real µTP file transfer` (IPv4 and IPv6).
- Both peer lists stay empty: no connection at all.
- On the same Windows run, incoming µTP from a libtorrent leecher works, and Linux and macOS
  pass all three tests.

**Root cause:**

- On Windows, an ICMP port-unreachable reply to an earlier datagram makes the next receive on
  an unconnected UDP socket fail. Zig 0.17 (`netReceiveOneWindows`) maps that status to
  `error.PortUnreachable`. POSIX reports nothing, or at most `ConnectionRefused`.
- The µTP multiplexer's receive loop (`network_failure`) and the DHT server (`peer_failure`)
  accepted `ConnectionRefused` but treated `PortUnreachable` as fatal.
- So one datagram to a closed port stopped the multiplexer, and no outgoing µTP connection
  could complete. Examples of such a datagram:
  - a DHT bootstrap or router that isn't listening;
  - the relay keepalive to `127.0.0.1:9`.

**Fix (`cbc0eef`):** every transient or per-peer failure list that accepts `ConnectionRefused`
now also accepts `PortUnreachable`:

- the µTP multiplexer;
- the DHT server, lookup, announcer and query driver;
- `peer_failure` and `transport_retryable`;
- the WebRTC socket driver;
- dial control;
- seed.

**Tests:**

- The classifier tests for the multiplexer and the DHT server check that `PortUnreachable` and
  `ConnectionRefused` are transient, and that `Canceled` and `Unexpected` are not.
- macOS never produces `PortUnreachable`, so the end-to-end check is Tofu's Windows CI.
- The red run of the classifier tests was not executed: before the fix the lists had no
  `PortUnreachable` entry, so the assertions fail by construction.

**Single-request receives:** DNS, UDP trackers, NAT-PMP, PCP and SSDP still return
`PortUnreachable` to their caller as a failed request, the same as `ConnectionRefused`. None of
them is a long-lived receive loop.

## Gates

- `zig fmt --check build.zig src`: passed.
- Full `zig build test --summary all`, clean worktree:
  - at `3431564`: 25/25 steps, 7273/7282 passed, 9 skipped, 631 s;
  - at `cbc0eef`: 25/25 steps, 7276/7285 passed, 9 skipped, 600 s.
- uTP fuzz gate, `python3 bench/utp/fuzz.py multiplexer --iterations 20K`:
  - `passed: true`, complete report;
  - 21,954 executions;
  - no failure lines, inputs unchanged.
- `zig build sdk-cross -Doptimize=ReleaseSafe`: passed.
- Smoke tests from the extracted tarball, macOS arm64:
  - the checking-files verify repro (30/30);
  - an 8 MiB seed→leech transfer (SHA-256 checked);
  - the BEP 9 idle-peer repro;
  - `restart_network.ts` on Bun and Node;
  - `bun_slow_command.test.ts`.
- **Not run:**
  - anything on Windows;
  - Tofu's own suite against j;
  - the full `zig build test-sdk` (the SDK TypeScript is unchanged since i, where
    `test-sdk-unit` passed).

## Follow-up

- The cancel-swallowing pattern: 42 `catch … continue` sites have no explicit `Canceled` check.
  The ones on the DHT, bootstrap and seed accept paths filter it correctly. The rest have not
  been audited.

## Commits since f06dc3f (checkpoint i HANDOFF)

| commit | message |
|---|---|
| 3431564 | fix(dht): let dht_stop cancel a SOCKS5 re-association in progress |
| cbc0eef | fix(net): treat a Windows UDP PortUnreachable like ConnectionRefused |
