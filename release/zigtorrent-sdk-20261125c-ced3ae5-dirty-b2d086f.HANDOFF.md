# zigtorrent SDK checkpoint 2026-11-25c

**Tarball:** `zigtorrent-sdk-20261125c-ced3ae5-dirty-b2d086f.tgz` (read-only; earlier checkpoints are kept).

- **SHA-256:** `b2d086fead6ed85e1ba8b5a038e16000120244f7a8f06ec1cb087b16149ef8d0`
- **Content:** the sources of 20261125b plus the FFI wake-up fix, nothing else. 5 ReleaseSafe native builds. Linux, Windows and darwin-x64 are compiled only.
- **ABI and SDK API:** no change. Same exported symbols (darwin-arm64), same `dist` and `types` as 20261125b, same file list.
- **Relation to 20261125d:** 20261125d is this fix plus the memory work of another thread. The same reproduction passes on it (see below). Built in an isolated copy so that work in progress stayed out.

## Cause, confirmed

`Bridge.run` (Bun FFI) did `wake.reset()` then checked the slot. `Io.Event.reset` is a plain monotonic store. On ARM the slot check can be satisfied before the reset is visible, so the reset overwrites the `set()` of a concurrent `submit()` and the worker sleeps with a command ready. Nothing wakes it until the next `submit()`.

Evidence: in 8 of 8 hung processes of an instrumented build, `wake` was `waiting`, slot 4 was `ready`, tail 5, received 4. Changing only the three reset sites below removed the loss.
A minimal two-thread model of the pattern, outside the engine, did not reproduce it in 7.5 million iterations; the proof is the state dump and the A/B.
Why 20261125b hits it far more often than 20261125 was not investigated.

## Fix

`src/io/event.zig` adds `rearm`: an atomic exchange with acquire ordering. `set` is already an exchange with release ordering, so either the reset sees the set (and then the published slot), or the set comes after and wakes the worker. No timeout, no polling.

Audit of the other reset and wait sites:

| site | result |
|---|---|
| `src/bindings/ffi_async.zig` run / submit / `finish(cancel)` | real, fixed; the cancel path uses the same wait |
| `src/tracker/monitor.zig` `wait_until` | same pattern, fixed. A lost wake would have delayed a reannounce or tracker edit until the next announce deadline |
| `src/dht/monitor.zig` `wait_peer_refresh` | not guaranteed by the memory model (probably safe on ARM because of the following exchange), fixed |
| `src/dht/monitor.zig` and `src/tracker/monitor.zig` `take_reannounce` | not real: no wait follows without rechecking state, or requests coalesce |
| `src/session/file_policy.zig` (2) | not real: reset, check and notify are under the same mutex |
| `src/io/runtime.zig` gate, reaper, retirement | not real: futex wait on the state value itself, retirement under the pool mutex |
| `src/net/udp_share.zig`, `src/net/utp/multiplexer.zig` | not real: `Io.Condition` under a mutex |
| `src/bindings/node_async.zig` | not real: futex wait on the slot phase itself; completion uses a thread-safe function |

Only the tracker and DHT sites changed besides the bridge; no separate reproduction was attempted for them.

## Changed files

`src/io/event.zig` (new), `src/bindings/ffi_async.zig`, `src/tracker/monitor.zig`, `src/dht/monitor.zig`, `sdk/tests/command_wakeup_stress.ts` (new), `build.zig` (test wired into `test-command-bridge-sdk`, Bun and Node).

## Reproduction, 8 Bun processes x 240 s (stops at the first loss)

Same script as the report, with SDK torrent creation.

| build | idle machine | with 12 CPU burners on 8 cores |
|---|---|---|
| 20261125b | 8 of 8 lost, within 27-4361 calls | 8 of 8 lost, within 603-5444 calls (60 s run) |
| current tree, unfixed and instrumented (60 s run) | 8 of 8 lost, within 691-5113 calls | not run |
| 20261125c | 0 lost, 586 639 calls | 0 lost, 559 928 calls |
| 20261125d | 0 lost, 570 088 calls | 0 lost, 556 992 calls |

Regression test: fails 3 of 3 on 20261125b (after 490, 2711 and 2839 answers), passes on 20261125c and 20261125d under Bun and Node. It also runs 200 open/close cycles; those passed on 20261125b too.

## Memory, threads, throughput

Idle budget test passed on 20261125b and 20261125c, same machine, back to back (footprint MB / threads): idle 21/20 and 21/20; Tofu capacity 31/20 and 31/20; 200 seeds 223/83 and 223/83; 404 sockets 136/407 and 134/395; closed 40/17 and 41/17. 200 paused downloads 197/28 and 162/22.

512 MiB loopback, 8 interleaved runs each: TCP 241-445 (mean 377) for 20261125b, 329-432 (mean 381) here. uTP 82-102 (mean 92) and 83-101 (mean 95).
An earlier batch on a loaded machine was noisier, including slower TCP here in one round (121-201 against 169-195) and faster uTP (86-91 against 51-66). Discarded for load, not used above.

## Gates on this exact source

- Passed: fmt, `bun run check`, `sdk-cross` (5 targets), `test-native-abi`, `test-command-bridge-sdk`, `test-webseed-sdk`, `test-integration`, `test-unit`.
- `test-unit` was run twice. The first run had 14 failures: 7 or more `NoSpaceLeft` errors (disk filled by my own build copies, since deleted) and timing tests on a full, loaded machine. The second run, with free space, passed completely.
- `test-unit` was also run once on fix + memory work (20261125d sources): 1 failure, `seed handoff v2: a leecher stays connected across auto-seed`. It fails at a similar rate without the fix: 2 of 40 both ways alone, 4 of 30 with and 7 of 30 without under load.
- Packaged darwin-arm64 binary, Bun: capacity, scale, session_controls, session_engine, tofu_swarm, tofu_transport, utp_only, v2_seed_lifecycle, seed_tracker_replace, command_wakeup_stress. Node: capacity, scale, command_wakeup_stress.

**Not run:** `test-webtorrent-engine`, `test-native-rtc-webtorrent`, rtc_transfer, libtorrent interop, uTP fuzzing, the rest of the gate, Tofu's own tests, Linux / Windows / darwin-x64 execution.

## Known limits

- The exit 137 Tofu saw is still unexplained; open/close cycles did not reproduce it.
- One throughput process on 20261125b stayed at 100% CPU for 18 min and was killed (role and transport not recorded, not diagnosed). The memory thread also reports uTP transfers stalling under load on all its builds. Neither was investigated here.
- Limits of 20261125b are unchanged.
