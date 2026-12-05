# zigtorrent SDK checkpoint 2026-12-05b

**Tarball:** `zigtorrent-sdk-20261205b-01cf004-cb5c372.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `cb5c37268995cfe3376cd93b583258ac7f9c90082580977466624a2ba2329731`
- **Commit:** `01cf004` on `stabilize/sdk-baseline`, tag `sdk-20261205b-01cf004`.
  Built in a clean detached worktree at that commit: `git describe --tags --dirty` gives
  `sdk-20261205b-01cf004` before and after the build (no generated-file drift).
- **darwin-arm64 native SHA-256:**
  `7b37f2dd72235fadb1cbe36839fa2f870afd6abaaaa8903cb899ebcf6837e0c7` (6.8 MB). It is also
  copied over the legacy `native/zigtorrent.node`.
- **Optimize mode:** all 6 `.node` files are **ReleaseSafe**, built with
  `zig build sdk-cross -Doptimize=ReleaseSafe`, then `bun pm pack` in `sdk/`.
- **Includes:** checkpoint `sdk-20261205-56041e1` (seed-check progress, and the InvalidPort fix
  from 20261204) plus the 4 DHT commits below.
- **Toolchain:** Zig 0.17.0, Bun 1.4.6, Node v24.4.0.

## Bug fixed: the DHT never sends anything

**Symptom (Tofu, SDK from 512c076):** after 18 min with DHT on, `session_stats` reports
`dht.dht_nodes=0`, `dht.dht_messages_out=0`, `dht.dht_bytes_out=0`, `dht.dht_messages_in=38`.
A torrent whose only tracker is unreachable (Debian 13.8.0 netinst; `bttracker.debian.org:6969`
times out) stays "Waiting for peers" forever.

Portmap and UDP alerts (`NatPmpGatewayRefused`, `GatewayRefused`, `Timeout`,
`RtcTrackerAddressRequired`) play no part. Four separate defects were found with real sessions
on the public DHT.

### 1. Root cause for Tofu: KRPC replies with unsorted keys were dropped (`36ca2e0`)

Tofu creates the engine with `network_autostart: false` and calls
`dht_start({ listen_address: "0.0.0.0:0", bootstrap: "dht.libtorrent.org:25401" })`, which is
libtorrent's default and only router. The reply was captured with a UDP relay:

```
d2:ip6:....1:rd2:id20:....e1:t8:....1:y1:r1:v4:LT..e
```

libtorrent's `dht-bootstrap` server writes `y` before `v`. `message.envelope` parsed every
incoming KRPC packet with the strict canonical bencode parser, which fails with `UnsortedKeys`.
Every reply from the only router was therefore counted as `protocol_dropped`, and the node never
learned a contact. That explains `dht_messages_in=38` with 0 nodes.

**Fix:** `bencode.ParseOptions.key_order = .unordered`, an opt-in mode that accepts any key
order and still rejects repeated keys (`DuplicateKey`) by scanning the dict's earlier keys. Only
KRPC envelopes use it. Torrent metainfo stays canonical.

### 2. `dht_messages_out` / `dht_bytes_out` did not count queries (in `b25e335`)

These counters summed only *replies* to incoming queries. Bootstrap, refresh and `get_peers`
queries go to `routing_sent`, which was not included. A node that only sends queries reported
0 out even while working. They now include `routing_sent` and `routing_sent_bytes`, as
libtorrent does.

### 3. Auto-started DHT had no resolver; explicit `dht_start` could not replace it (`b25e335`)

This doesn't affect Tofu (`network_autostart: false`), but it affects any SDK user on the
default settings.

- With `network_autostart` (the default), `listen_tcp` starts the DHT on its own, with the
  default router *hostnames* and **no resolver**. `RouterState.refresh` failed every lookup
  with `DhtResolverRequired` and counted it silently. Measured: `routing_sent=0`, 0 nodes.
  An explicit `dht_start` without `public_bootstrap` hit the same problem.
- An explicit `dht_start` after that failed with `DhtListenerAlreadyRunning`. The caller's
  `listen_address`, port and `bootstrap` were ignored, and the broken node kept running.

**Fix:**

- Without a proxy, router names use the system resolver. The new
  `InitOptions.dht_system_resolver` defaults to on outside tests, so unit tests don't send
  DNS to the internet. Behind a proxy, names stay refused, as before.
- An explicit `dht_start` now **replaces** a listener the engine auto-started. It keeps the
  saved routing state, and restores the auto-started node if the explicit start fails.
- A second explicit `dht_start` still fails with `DhtListenerAlreadyRunning`.

### 4. Bootstrap stopped after the first good node (`4598579`)

Routers were queried only while the table had **zero** good nodes. One reachable node ended
bootstrap for good.

`dht.libtorrent.org` returns only 3 nodes per `find_node` (measured 2026-12-05). When those
didn't answer, a real session stayed at 1 node with no peers for the whole run.

Routers are now re-queried, still at most once per router every 60 s, while the table holds
fewer than 64 good nodes (`bootstrap.good_nodes_min`).

## Real-network results (public DHT, macOS arm64, ReleaseSafe)

| setup | before | this checkpoint |
|---|---|---|
| Tofu-exact: `network_autostart: false`, `dht_start` with `dht.libtorrent.org:25401` | 0 nodes; 2–4 router replies, all `protocol_dropped` | 14 nodes at 10 s, 73 at 80 s; 50 at 20 s from the packaged tarball |
| Same, without `bootstrap` (engine's 4 default routers) | (not measured) | 47 nodes at 20 s |
| Default `network_autostart`, no explicit `dht_start` | 0 nodes, `routing_sent=0` | 49–52 nodes at 20 s |
| `dht_messages_out` | 0 while querying | grows with traffic (for example 283 out / 206 in at 80 s) |
| **DHT-only Debian 13.8.0 netinst** (announce and `url-list` removed from the .torrent), Tofu's flow (`start` with `defer_storage`, `dynamic_selection`, `keep_discovering`, `resume_existing`, `seed_after_download`, then `admit_storage`) | 0 peers forever | **complete: 794,820,608 / 794,820,608 bytes**, then seeding; 10–18 MB/s; `dht_nodes` 121 at 300 s |

In that Debian run, the single router returned no reachable nodes for the first 60 s. Before
fix 4, that state lasted forever. Here the 60 s re-query recovered it, and the download took
about 90 s from there.

In a second run, all peers disconnected at 94 %. The next DHT search for the torrent was not due
for 15 min (the same as libtorrent's `dht_announce_interval`), so it stayed at 94 %. This is the
swarm-liveness limit already described in the 20261204 HANDOFF, not a DHT defect.

## Advice for Tofu

- **Recommended without a proxy:** drop the explicit `bootstrap: "dht.libtorrent.org:25401"`
  so the engine uses its 4 default routers. A single router that returns 3 nodes makes the
  first minute depend on those 3 nodes answering. `bootstrap` takes one `host:port`, not a
  list. Use the `dht_bootstrap_nodes` session setting for a list.
- `dht.dht_messages_out` now counts queries, so it is no longer comparable with values from
  earlier SDKs.

## Commits since 56041e1

| commit | message |
|---|---|
| 36ca2e0 | fix(dht): accept KRPC messages whose dictionary keys are unsorted |
| 4598579 | fix(dht): keep querying routers until the table holds 64 good nodes |
| b25e335 | fix(engine): resolve DHT router names and let dht_start replace the auto-started node |
| 99aff18 | docs(release): hand off SDK checkpoint 20261205 (other session) |
| 01cf004 | test(engine): keep the DHT stats wait failure out of the SDK error table |

## Public API

No change to JS, `dist/*`, the type declarations, `README.md` or the error codes: these files
are byte-identical to checkpoint 20261205. Only the 6 `.node` files and `zigtorrent.wasm`
differ. Same 109 files. Behaviour changes are the ones listed above: an explicit `dht_start`
replaces an auto-started listener, and `dht_messages_out`/`dht_bytes_out` include queries.

## Regression tests

- `bencode: unordered key mode accepts any order and still rejects repeated keys`
- `DHT routing wire: libtorrent bootstrap replies with unsorted keys decode`: uses the
  captured libtorrent reply shape.
- `DHT bootstrap continues until the table holds enough good nodes`
- `engine autostart: the auto-started DHT resolves router names and yields to dht_start`:
  - checks that the auto-started node has the system resolver;
  - checks that an explicit `dht_start` replaces it on the shared uTP port and queries a local
    router;
  - checks that a second explicit start is refused;
  - checks that `dht_messages_out` > 0.

  **Red/green:** without the engine fix, the test fails at its resolver assertion
  (`expected true, found false`). With the fix, it passes.

## Gates

- **Passed:** `zig fmt --check build.zig src`, `zig build`, and
  `zig build sdk-cross -Doptimize=ReleaseSafe`.
- **Targeted:** 325 DHT, bencode, engine-autostart and shared-DHT tests pass
  (`zig test src/root.zig --test-filter ...`).
- **Full suite** (`zig build test --summary all`, clean worktree). Zig re-runs only failed steps,
  so the runs build on each other:

  | run | commit | load average | result |
  |---|---|---|---|
  | 1 (fresh cache) | b25e335 | 40–54 | 7111/7250, 130 failed, 67 min: all timeouts/deadlines (CLI child processes, TLS, certificates, v2 seed) |
  | 2 (failed steps) | b25e335 | high | 87 failed, a different set of timeouts |
  | 3 (failed steps) | b25e335 | about 3–9 | **25/25 steps succeeded** |
  | 4 | 01cf004 (test-only change) | 13–16 | 7238/7249: 2 failed, both load timing |

  The 2 failures in run 4:
  - `integration CLI: missing command returns usage and explicit error`: a 5 s child timeout.
    The CLI prints its usage in 0.5–1.3 s, the same as at `56041e1`, which was built and timed
    side by side.
  - `engine check: full seed check maps corrupted pieces read-only and keeps a pause`: a known
    flake under load.

  Every in-process DHT test passed in every run.
- **Smoke test:** from the extracted tarball, `create_engine` (32 and 4096), `listen_tcp` and
  `close` succeed under Bun 1.4.6 and Node v24.4.0.
- **uTP fuzzing:** not run. No uTP source changed.

## Not run / known limits

- The Tofu suite (Tofu was not touched).
- A single fully green fresh-cache full-suite run. The machine was shared with other
  projects (load up to 54, disk 95–97 % full).
- **Windows:** the system resolver comes from `/etc/resolv.conf`. Windows has no such file, so
  router *hostnames* still don't resolve there unless `public_bootstrap.resolver` is given or the
  bootstrap is an IP literal. This is the same limitation as the rest of the engine's DNS client.
- libtorrent interop, `test-webtorrent-engine`, `test-native-rtc-webtorrent`, and other explicit
  network steps.
- `bun run check`: pre-existing TS and biome errors.
- The Linux, Windows and darwin-x64 binaries were compiled only.
