# libtorrent reference interop steps

Updated 2026-11-20. These `zig build` steps run ZigTorrent (Zig probes or the SDK under Bun and
Node) against independent libtorrent-rasterbar 2.1.2 C++ drivers. None of them is part of
`zig build test`, because they need a local libtorrent installation. Every driver is now built
by the step itself; no step needs a hand-built `--reference` binary any more.

## Runners

Two runners compile a driver with `clang++` against libtorrent, or skip:

- `tests/reference/libtorrent_interop.py SUITE` (`build.zig` `add_libtorrent_interop_steps`)
  builds a Zig probe and the driver, runs the matrix and gates on a JSON verdict. It writes
  the report to `WORK/verdict.json`; `-Dlibtorrent-interop-evidence=DIR` copies it to
  `DIR/<suite>.json`.
- `tests/reference/reference_command.py` (`build.zig` `add_reference_command`) wraps an SDK
  test command. It compiles the driver once into `.zig-cache/zt-reference/`, keyed by the
  source SHA-256 and the libtorrent version, and appends `--reference=<driver>` to the
  command. An explicit `-D…-reference=PATH` option still overrides the built driver.

Both share `compile_reference`:

1. `pkg-config --modversion libtorrent-rasterbar` must report `2.1.2`, and `clang++` must
   exist. Otherwise the runner prints `SKIPPED <step>: <reason>`, emits a `skipped` verdict
   and exits 0.
2. `clang++ -std=c++17 -O1 [-I/opt/homebrew/include] $(pkg-config --cflags) SOURCE -o BIN
   $(pkg-config --libs)`. The Boost include is added only when that directory exists.
3. A compile error fails the step. It does not skip.

## Steps and drivers

| Step | ZigTorrent side | Driver source | Override option |
| --- | --- | --- | --- |
| `test-libtorrent-mse` | `src/mse_probe.zig` | `tests/reference/mse_libtorrent.cc` | – |
| `test-libtorrent-ip-filter` | `src/ip_filter_probe.zig` | `tests/reference/ip_filter_libtorrent.cc` | – |
| `test-libtorrent-holepunch` | `src/holepunch_probe.zig` | `tests/reference/holepunch_libtorrent.cc` | – |
| `test-libtorrent-resume` | `src/resume_probe.zig` | `tests/reference/resume_libtorrent.cc` | – |
| `test-libtorrent-settings` | `src/settings_probe.zig` | `tests/reference/settings_libtorrent.cc` | – |
| `test-libtorrent-ssl` | `src/ssl_probe.zig` | `tests/reference/ssl_libtorrent.cc` | – |
| `test-libtorrent-v2` | `tests/reference/v2_seed_interop.ts` (CLI and SDK, Bun and Node) | `tests/reference/v2_libtorrent.cc` | – |
| `test-v2-utp-sdk-reference` | `sdk/tests/v2_utp_reference.ts` | `tests/integration/utp_reference.cc` | `-Dutp-reference` |
| `test-utp-seed-sdk-reference` | `sdk/tests/utp_seed_network.ts --case=reference` | `tests/integration/utp_reference.cc` | `-Dutp-reference` |
| `test-utp-sdk-reference` | `sdk/tests/utp_engine_network.ts --case=reference` | `tests/integration/utp_reference.cc` | `-Dutp-reference` |
| `test-transport-fallback-sdk` (interop part) | `sdk/tests/v2_transport_reference.ts --generic` | `tests/integration/utp_reference.cc` | `-Dutp-reference` |
| `test-seed-outgoing-sdk` | `sdk/tests/seed_outgoing_network.ts` | `tests/reference/download_libtorrent.cc` (listen mode) | `-Dseed-outgoing-reference` |
| `test-shared-tcp-sdk` | `sdk/tests/shared_tcp_network.ts` | `tests/reference/download_libtorrent.cc` (dial mode) | `-Dshared-tcp-reference` |
| `test-partial-seed-sdk-reference`, `test-dynamic-seed-sdk-reference` | `sdk/tests/partial_seed_reference.ts` | `tests/reference/partial_seed_libtorrent.cc` | `-Dpartial-seed-reference` |

`tests/reference/download_libtorrent.cc` is new. It has two modes:

- `TORRENT OUTPUT PORT`: a TCP-only libtorrent session dials `127.0.0.1:PORT`, downloads,
  flushes, and `fsync`s every non-pad file.
- `TORRENT OUTPUT tcp|utp ipv4|ipv6`: an incoming-only session (both `enable_outgoing_*` off)
  waits until the torrent can accept peers, prints `listening: ADDRESS`, then downloads from
  whoever connects and reports `"outgoing_tcp":false,"outgoing_utp":false`.

It merges the archived drivers in `docs/verification/seed-outgoing/cpp-ready-reference/` and
`bench/v1/libtorrent.cc`, with the pad-file exclusion from the final `fsync`.
`tests/integration/utp_reference.cc` is the uTP-only driver (`seed`, `seed6`, `download`,
`download6`). It is the same program that earlier runs built by hand.

Membership in `test-sdk` is unchanged. `test-transport-fallback-sdk` was already part of
`test-sdk`, and it now builds its driver instead of receiving an empty `--reference=`.
`test-shared-tcp-sdk` and `test-seed-outgoing-sdk` join `test-sdk` only when their override
option is given. The `*-sdk-reference` steps are standalone.

## Results (2026-11-20)

These are the new legs and steps. They ran on the shared working tree through the build lock.

| Step | Verdict | Evidence |
| --- | --- | --- |
| `test-libtorrent-mse` | **passed** | 8/8 rows. The 4 TCP rows are unchanged. The 4 new uTP rows cover Zig dial (`connect_secure_utp`) and accept (`accept_incoming_utp`), each as seed and as download. libtorrent runs with uTP only and `pe_forced`, and reports `rc4_encrypted` on a `utp_socket` peer. 40,000 bytes have identical SHA-256 |
| `test-libtorrent-holepunch` | **passed** | The relay and uTP-target legs still pass. In the two new `libtorrent_initiator` legs, an Engine uTP seed (`holepunch-probe engine-relay`) is the relay. A libtorrent initiator learns the target from the seed's PEX. Its direct uTP SYN fails, so it sends `rendezvous` to the Engine, which relays `connect` to both sides. The `zig-target` leg uses a solicited-only multiplexer that drops unsolicited SYNs; the target dials back through the holepunch driver and completes a BitTorrent handshake that libtorrent sees on the target's port. In the `lt-target` leg, the target is libtorrent with incoming uTP off and PEX off. It reports a uTP peer with `peer_info::holepunched` at the initiator's port |
| `test-libtorrent-v2` (new) | **passed** | 10 runs: pure v2, hybrid, hybrid-v1 (through `v1_only_proxy.ts`), hybrid-btih and selected-file, on both Bun and Node. Each run includes CLI and SDK seeding to libtorrent and CLI and SDK downloads from libtorrent |
| `test-webtorrent-engine` (new) | **passed** | `-Drtc-webtorrent-modules=/Users/teyik0/Documents/Tofu/node_modules` (webrtc-polyfill, node-datachannel and bittorrent-tracker; the WebTorrent 3.0.21 bundle is the vendored `webtorrent.min.js`). An SDK Engine seed sent 512 KiB to a WebTorrent leecher, and an SDK Engine download fetched 384 KiB + 77 bytes from a WebTorrent seed. Both runs had byte-identical content and `connection_type: "rtc"` peers. Bun only |
| `test-public-dht` (new, optional) | **passed** with `-Dpublic-network=true` | Without the option the step prints a `skipped` verdict. Example run: bootstrap from the public routers in 8.4 s to 12 routing nodes. BEP 51 `sample_infohashes` returned 387 infohashes (64 nodes queried, 20 responded). get_peers (scrape) on sampled infohash `240fa28b…` got 4 responders. No content was downloaded. Of 8 runs after the bootstrap fix, 5 passed, 2 failed and 1 ended without a verdict. The 2 failures ended with 0 and 2 routing nodes inside the window, because router.bittorrent.com and router.utorrent.com do not answer from this network |

Engine bugs found and fixed:

- **Magnet downloaders without metadata (`peer/state.zig`).** A fast-extension peer that sent an extended message other than the handshake before its bitfield, such as a BEP 9 `ut_metadata` request, was dropped with `MissingInitialAvailability`. libtorrent 2.1.2 does this when it joins from a magnet: it cannot send a bitfield before it has the metadata. All extended messages are now allowed before initial availability. Non-extended messages still require it. The CLI `seed-v2` and SDK seeds failed every magnet-style libtorrent download because of this.
- **WebTorrent torrents (`session/discovery.zig`).** A torrent whose only trackers were `ws://` or `wss://` was rejected with `UnsupportedTrackerScheme`. WebTorrent-created torrents always look like this. Such catalogues are now admitted, and peer discovery is left to the session's WebRTC trackers. A catalogue with any other unsupported scheme is still rejected.
- **MSE over the WebRTC bridge (`session/swarm.zig`, `session/peer_stats.zig`).** v1 downloads opened their loopback connection to a WebRTC bridge with an MSE handshake. WebTorrent has no MSE and dropped the data channel. Each retry used a new bridge port, so the PE cache never learned this. The connection is already DTLS-encrypted, so dials to a registered RTC bridge loopback now use plaintext. The v2 download path was not changed and has not been run against WebTorrent.
- **Public DHT bootstrap (`dht/bootstrap.zig`, `dht/routing_session.zig`).** `public_bootstrap` resolved one router per 60 s and skipped `dht.libtorrent.org`. A routing reply whose node ID failed BEP 42 was discarded, which included replies from the public routers. The engine now cycles through all four libtorrent default routers (with their ports) before it waits the retry interval. An address-only bootstrap candidate whose ID is not BEP 42 compliant is not admitted to the routing table, but its `find_node` referrals now seed the traversal.

Test-only fixes:

- `tests/reference/v2_libtorrent.cc` used C++20 `ends_with`. It now uses `compare`, so it builds with the shared `-std=c++17`.
- `tests/reference/v2_seed_interop.ts` takes `--reference=`, `--cli=` and `--addon=`. Under Bun it loads `sdk/src/bun`, and under Node it loads `sdk/dist/node.js`.
- In hybrid-v1 mode, each Zig client now makes an MSE retry after the v1-only proxy refuses its plaintext v2 handshake, as libtorrent does with `pe_enabled`. The proxy now counts those retries (`refused_encrypted`), and the expected totals are 2 accepted, 4 refused (2 encrypted) and 6 attempts.

## Results (2026-11-19)

Run on the shared working tree, serialized through the build lock, with `-j1`. Every step ran
on both Bun 1.4.4 and Node v24.4.0 where it has an SDK side.

| Step | Verdict | Evidence |
| --- | --- | --- |
| `test-libtorrent-mse` | **passed** | 4/4 rows (Zig dial/accept × seed/download), forced RC4 observed by libtorrent, 40,000 bytes with identical SHA-256 |
| `test-libtorrent-ip-filter` | **passed** | 16/16 decisions agree with `ip_filter::access` |
| `test-libtorrent-holepunch` | **passed** | libtorrent relays the three rendezvous frames. The uTP-target leg (libtorrent as the uTP connect target) also passed, the first recorded verdict for it |
| `test-libtorrent-resume` | **passed** | 0 differences in either codec direction. Engine-written hybrid and v2-only resume files are read by libtorrent, with `trees` present |
| `test-libtorrent-settings` | **passed** | 228 libtorrent names; 154 Zig keys, of which 142 are shared and 12 are ZigTorrent-only; 0 differences in any of the four round trips; libtorrent writes no key Zig does not know |
| `test-libtorrent-ssl` | **passed** | 6/6 rows: v1, v2 and hybrid; Zig dial and accept; RSA PKCS#1/PKCS#8 and P-256 SEC1/PKCS#8 keys. A Zig certificate from a foreign root is refused. First recorded verdict |
| `test-v2-utp-sdk-reference` | **passed** | pure v2 and hybrid on both runtimes. libtorrent seeds over uTP to SDK downloads (`btmh`, dual and `btih` routes), and libtorrent downloads from an SDK uTP seed (`utp_only`, `utp_drained`) |
| `test-utp-seed-sdk-reference` | **passed** | persistent SDK uTP seed to the libtorrent uTP-only downloader on both runtimes |
| `test-utp-sdk-reference` | **passed** | SDK magnet metadata and data from the libtorrent uTP-only seed on both runtimes |
| `test-transport-fallback-sdk` | **passed** | 20 generic cases per runtime, plus 8 interop rows per runtime: SDK TCP→uTP automatic fallback from a libtorrent uTP-only seed (generic and direct v2; v2 and hybrid; IPv4 and IPv6), 4,177,921 bytes each, then an offline restart with 0 writes |
| `test-seed-outgoing-sdk` | **passed** | 24 cases per runtime (v1, v2 and hybrid; TCP and uTP; IPv4 and IPv6; `seed` and `auto` mode). The incoming-only libtorrent downloader received every file from SDK outgoing seed connections |
| `test-shared-tcp-sdk` | **passed** after a test fix | 38 libtorrent downloads per runtime through the shared TCP listener, including pause, resume, rejection of unknown hashes, v2, hybrid and cached starts |
| `test-partial-seed-sdk-reference` | **passed** | 8 cases per runtime: TCP and uTP; v1, v2, hybrid-v1 and hybrid-v2 |
| `test-dynamic-seed-sdk-reference` | **passed** | 8 cases per runtime, same matrix with dynamic selection |
| `test-utp-network`, `test-utp-concurrent-reference` | **passed** (option given) | 23/23 Zig tests with `-Dutp-reference=` set to the driver built from `tests/integration/utp_reference.cc` |

Fixes made to get there. None was an engine interop bug:

- `sdk/tests/shared_tcp_network.ts` expected a second `listen_tcp` to fail with `EngineBusy`.
  The Engine now rebinds on a second `listen_tcp` and moves every seed to the new port, as
  `sdk/tests/session_engine_network.ts` asserts. The test now checks that the rebind gives a
  new running endpoint, and runs its 38 downloads against it.
- `tests/reference/partial_seed_libtorrent.cc` used C++20 `starts_with`/`ends_with`, so it
  did not compile under the shared `-std=c++17`. Both calls now use `compare`.

## Environment

- macOS 26.3.1, arm64; Zig 0.17.0; Apple clang 17.0.0 (clang-1700.6.3.2); Python 3.15.2;
  Bun 1.4.4; Node v24.4.0.
- Homebrew libtorrent-rasterbar 2.1.2_2. pkg-config reports `2.1.2`, and the runtime reports
  `2.1.2.0`. Boost comes from `/opt/homebrew/include`.

## Not covered

- `test-utp-network` and `test-utp-concurrent-reference` are Zig integration tests that take
  the driver path as a build option. They still need `-Dutp-reference=PATH` and do not build
  it themselves.
- The LSD C++ peer (`-Dlsd-reference`, archived as
  `docs/verification/lsd-service/cpp-transfer.cc`) stays optional. `test-lsd-sdk-network`
  passes without it.
- MSE: plaintext and preferred-policy negotiation, proxy composition and multi-peer transfers.
- Holepunch: real NAT. The NAT is emulated by a solicited-only multiplexer or by libtorrent
  with incoming uTP off. The Engine as a holepunch *target* is untested: the Zig target leg
  uses the holepunch driver and multiplexer directly, because an Engine download with a
  shared multiplexer accepts the initiator's direct SYN.
- WebTorrent through the Engine: Node, and v2 or hybrid torrents.
- Public DHT: bootstrap time depends on which public routers answer. The step is optional
  and not part of any aggregate step.
- IP filter: rule sets beyond the 4 fixed ranges, port filters and live sessions.
- Resume: resume files from a live libtorrent session with `verified` masks.
- None of these steps runs on Linux or Windows.

## History

- 2026-11-11: `mse`, `ip-filter`, `holepunch` (relay leg) and `resume` passed. The first MSE
  attempt failed to compile the probe because of another agent's in-progress edit; after the
  owner fixed the file, the shared tree passed unmodified. The earlier ip-filter differential
  (`docs/verification/ip-filter-differential-20261109`) had 12/16 agreements, with 4
  differences on IPv4-mapped IPv6. The current `src/net/ip_filter.zig` agrees on all 16, so
  the step requires full agreement.
- Before 2026-11-19, `test-seed-outgoing-sdk` failed with `IncomingOnlyReferenceRequired`,
  `test-shared-tcp-sdk` failed with `MissingSharedTcpCppReference`, and the uTP reference
  steps received an empty `--reference=` unless a hand-built driver was passed.
