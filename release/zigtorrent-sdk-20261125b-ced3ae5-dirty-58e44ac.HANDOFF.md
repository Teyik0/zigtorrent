# zigtorrent SDK checkpoint 2026-11-25b

**Tarball:** `zigtorrent-sdk-20261125b-ced3ae5-dirty-58e44ac.tgz` (read-only; earlier checkpoints are kept).

- **SHA-256:** `58e44ac247bea9f480e95299f11efdce808ac45693008f9abcebc83536e71870`
- **Size:** 13.74 MB packed, 5 ReleaseSafe native builds (darwin-arm64, darwin-x64, linux-x64, linux-arm64, win32-x64).
- **Smoke test on darwin-arm64:** the tarball installs, and an Engine opens and closes under Bun 1.4.5 and Node v24.4.0.
- **Not run:** Linux, Windows and darwin-x64 are compiled only.

**ABI and SDK API:** no change. One error name, `TransferEndedEarly`, is appended to the table; only a Zig test uses it.

## Behaviour changes

- **Capacity is a ceiling.** Slots and their buffers are committed when a torrent is added and returned when it is removed. Handles are unchanged. A failed commit returns `OutOfMemory` from the start call.
- **Workspaces are returned.** Removing or pausing a transfer returns its workspace pages to the OS. A transfer that completed or failed returns them after 3 ticks (about 3 s), except open multi-file storage, which stays readable.
- **I/O workers start on demand** up to the same ceiling as before and exit when more than 8 have been idle for 5 s. Windows workers start on demand but do not exit.
- **Thread budget.** The ceiling stays reserved process-wide, so a second Engine sees it as used. 64 threads stay reserved for the host. If the host takes more than that at the ceiling, a new peer task can get `ConcurrencyUnavailable`; before, the threads already existed.
- A running download without peers costs 4.5 MB of workspace instead of 34 MB.

## Idle engine, before and after (footprint / threads)

Bun alone: 13-16 MB, 12 threads. `network_autostart:false`, no torrent, 1.2 s after open, one run each. "Before" is Tofu's measurement.

| capacity | before | after |
|---|---|---|
| `{}` | 119 MB / 114 | 20 MB / 20 |
| transfers_max 64 | 231 MB / 114 | 24 MB / 20 |
| transfers_max 256 | 324 MB / 112 | 24 MB / 20 |
| transfers_max 512 | 448 MB / 112 | 24 MB / 20 |
| active 32, transfers_max 256 | 332 MB / 243 | 27 MB / 20 |
| download_peers_max 40, transfers_max 256 | 356 MB / 818 | 24 MB / 20 |
| active 32, download 40, seed 64, transfers_max 256 | 432 MB / 1586 | 27 MB / 20 |
| active 32, download 64, seed 128, transfers_max 4096 | 2369 MB / 1989 | 29 MB / 20 |

## With torrents, capacity 32 / 64 / 128 / 4096

| case | after | after removing all |
|---|---|---|
| 10 paused downloads | 39 MB / 22 | 33 MB / 22 |
| 200 paused downloads | 158 MB / 22 | 41 MB / 21 |
| 4000 paused downloads | 2461 MB / 25 | 109 MB / 26 |
| 10 running seeds | 67 MB / 40 | 39 MB / 14 |
| 200 seeds, 32 running | 222 MB / 83 | 46 MB / 20 |
| 404 open peer sockets, 4 seeds + 4 downloads | 136 MB / 413 | 55 MB / 19 |

After the 404-socket load ended, with everything paused: 63 MB, 14 threads. Engine close in that run: 3 ms. The old checkpoint measured 2.4-2.7 GB and about 1980 threads with 10 torrents, unchanged after removal.

## Throughput, loopback, 512 MiB v1, single runs

- TCP, 8 runs each: old 238-417 MiB/s (mean 349), new 217-420 (mean 351).
- uTP, 4 runs each: old 78-94 (mean 88), new 87-97 (mean 92). Measured on the build before the final rebuild; no I/O code changed in between.

## Recommended for Tofu

`active_transfers_max 32, download_peers_max 64, seed_peers_max 128, transfers_max 4096`. Capacity no longer costs memory, but loaded torrents do: about 0.6 MB each, so 4096 loaded torrents still cost about 2.5 GB. A few hundred is fine.

## Gates passed

- fmt, `bun run check`, `sdk-cross` for 5 targets
- `test-native-abi`, `test-rtc-transfer`, `test-webrtc`, `test-natpmp-sdk`, `test-utp-multiplexer`, `test-utp-concurrent-network`, `test-utp-swarm-network`, `test-utp-ipv6-network`, `test-webseed-sdk`, `test-command-bridge-sdk`, `test-integration`
- `test-unit` on the final tree. An earlier run on that tree failed once on `engine check: full seed check maps corrupted pieces`; the test then passed 40 of 40 alone. The engine publishes verified pieces before `seed_partial`, and the test reads between the two.
- Packaged darwin-arm64 binary, Bun: capacity, scale, session_controls, session_engine, tofu_swarm, tofu_transport, utp_only, v2_seed_lifecycle, rtc_transfer, dht_hostname_bootstrap, seed_tracker_replace. Node: capacity, scale, rtc_transfer.
- New: `sdk/tests/idle_budget_network.ts` (budget test, run by hand; not wired into `build.zig` or CI), runtime retirement tests, 4096-slot capacity test, uTP close with an active transfer under 64 busy threads (under 5 s, either side closed first).

**Not run:** `test-webtorrent-engine` (`webrtc-polyfill` is not installed), `test-native-rtc-webtorrent`, libtorrent interop, `audit-io`, uTP fuzzing, the rest of the 81-step gate, Tofu's own tests.

## Known limits

- A connected peer still uses one thread.
- The exit 137 Tofu saw was not reproduced and its cause is still unknown.
- Limits from 20261125 are unchanged.
