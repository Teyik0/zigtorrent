# zigtorrent SDK checkpoint 2026-12-05f

**Tarball:** `zigtorrent-sdk-20261205f-68ad1bd-dd1a36c.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `dd1a36cd996d01d237998021fe5baae69cc4635df6e51241062c73728d1d8df8`
- **Commit:** `68ad1bd` on `stabilize/sdk-baseline`, tag `sdk-20261205f-68ad1bd`.
  Built in a clean detached worktree at that commit. `git describe --tags --dirty` gives
  `sdk-20261205f-68ad1bd` before and after the build.
- **Build:** `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied over
  `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6.
- **Includes:** checkpoint 20261205e (the BEP 9 metadata fix) plus the Windows fix below.
- **Changed package files:** only the native binaries. No TypeScript or public API change.

  | platform | SHA-256 | vs 20261205e |
  |---|---|---|
  | win32-x64 | `d7dd1baca2185bf53ef54f70e51261eefca56d78fa9fc084324bbbf956c875fd` | changed (the fix) |
  | linux-x64 | `88c784017d9c52b34b53811d9a8392011f07ff4b43cf46821b07b54efefbbbaf` | identical |
  | linux-arm64 | `aa8b1d07466a83e40fd9d0e205684dd95c2f65a610c8944034654ade8c944a60` | identical |
  | darwin-arm64 | `90ceae62b18971868e4d826b67a48486cc77aec052d2276fedcc962be85a832a` | rebuilt |

## Bug fixed: every timed socket operation fails with `ConcurrencyUnavailable` on Windows

**Symptom (Tofu, first Windows run, windows-2025, 20261205d):**

- During startup, the optional UDP listeners (uTP, DHT, UDP trackers) logged
  `ConcurrencyUnavailable` (`operation: "optional-udp"`).
- Torrents stayed at `downloaded: 0`, with `error: "Error: ConcurrencyUnavailable"`.

**Root cause:** a gap in Zig 0.17's `std.Io.Threaded` on Windows.

- `Io.operateTimeout` runs any operation that has a timeout through
  `batchAwaitConcurrent`.
- On Windows, `batchDrainSubmittedWindows(…, concurrency = true)` returns
  `error.ConcurrencyUnavailable` for `net_receive`, `net_send`, `net_read` and `net_write`
  (`// TODO integrate with overlapped I/O or equivalent to avoid this error`).
- The engine uses `operateTimeout` for every timed socket operation. That covers UDP receive and
  send (uTP, DHT, DNS, trackers, LSD, NAT-PMP) and TCP peer reads and writes (`net/tcp.zig`,
  MSE, the incoming listener). So on Windows none of them could run.
- The thread pool and CPU count were not the cause.

**Fix (`68ad1bd`):**

- **New module `src/io/operation_deadline.zig`.** It handles a batch that holds a single network
  operation:
  - sends run directly as a blocking `operate`, since UDP sends do not block;
  - reads and receives run as one cancelable task, while the caller waits on its deadline with
    `Io.Event.waitTimeout`. When the deadline expires, the task is cancelled; Zig cancels the
    pending AFD request with `NtCancelIoFileEx`.
  - If the operation's result arrives during that cancellation, it is returned instead of
    `Timeout`, so a received datagram or TCP read is not lost.
- **Runtime (`src/io/runtime.zig`):** on Windows, the runtime replaces `batchAwaitConcurrent`
  in its vtable. Batches that are not a single network operation still use the Zig
  implementation.
- **Capacity:** a worker blocked in a timed read now holds one helper task. On Windows,
  `io_pool.tasks_per_worker` is therefore 2, which doubles the task slots, the pool capacity and
  the Threaded `async_limit`/`concurrent_limit` per worker.
  - The worker ceiling is unchanged (`workers_capacity_max` 3968, Tofu's 2400 fit).
  - Pool storage for 2400 workers on Windows is 4864 × 4 KiB, about 19 MiB.
- macOS and Linux keep Zig's native path. Both Linux `.node` files are byte-identical to
  20261205e.

**Tests:**

- `operation deadline: an idle receive expires and a queued datagram is delivered`
- `operation deadline: a single network batch completes in place of the default path`
- `operation deadline: sends and non-network batches keep their default paths`
- `I/O runtime: timed network operations complete through runtime workers`
- The four worker-saturation tests now fill `runtime.tasks_max` (`workers_max × tasks_per_worker`)
  instead of `workers_max`:
  - LSD service;
  - DHT listener;
  - I/O runtime;
  - `engine: direct v2 metadata enables streaming…`.

**Windows path checked on macOS:** I built with `tasks_per_worker = 2` and the override forced on,
then reverted that before committing. With that build:

- the engine, swarm, uTP, DHT, LSD and I/O tests ran: **1111 passed, 1 skipped, 0 failed**. That
  includes 32 concurrent uTP streams on one port;
- an 8 MiB seed→leech transfer passed, with SHA-256 checked;
- the BEP 9 idle-peer repro passed.

The Windows test binary (`-target x86_64-windows-gnu`) compiles.

## Gates

- **Passed:**
  - `zig fmt --check build.zig src`;
  - `zig build sdk-cross -Doptimize=ReleaseSafe` (includes `zig build`);
  - full `zig build test --summary all` in the clean worktree at `68ad1bd`, on the first run:
    **25/25 steps, 7254/7263 passed, 9 skipped**.
- **Smoke test, macOS arm64, from the extracted tarball:** an 8 MiB seed→leech transfer (209 ms,
  SHA-256 checked) and the BEP 9 idle-peer repro.
- **uTP fuzzing:** not run. No uTP source changed, but uTP socket waits on Windows now go through
  the new path.

## Not run / known limits

- **No Windows binary was run here.** Tofu's windows-2025 CI is the check. The macOS runs above
  exercise the same logic. The Windows cancellation of a pending AFD receive is Zig's own code
  and was not run here.
- **Windows throughput:** each timed receive is handed to a helper thread, so uTP and DHT
  throughput on Windows is lower than on Linux and macOS.
  - Follow-up: wait for readiness with `IOCTL_AFD_POLL`, which needs no helper thread, or adopt
    Zig's overlapped I/O once it lands upstream.
- **Thread count:** under full load, Windows can run up to twice as many threads as before, one
  1 MiB stack each.
- `bun run check`: pre-existing TS and biome errors.

## Commits since ea1d50a

| commit | message |
|---|---|
| 8e07dc4 | docs(release): hand off SDK checkpoint 20261205e from tag sdk-20261205e-ea1d50a |
| 68ad1bd | fix(io): give timed socket operations a deadline path on Windows |
