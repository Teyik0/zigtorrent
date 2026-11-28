# ZigTorrent Engine Completion Register

Audited 2026-11-19 against the current working tree. Every status was re-derived from source and
`build.zig` wiring. Commands run for this audit:

- `python3 -I tools/test_reachability.py` (source scan; exit 0, no unreachable test file);
- every libtorrent reference step, each passing on 2026-11-19
  ([interop-libtorrent.md](interop-libtorrent.md)).

`zig build test` ran once on 2026-11-19: 7016 of 7026 tests passed, 9 skipped, and 1 failed:
`proxy_test` "SOCKS5 UDP associate: engine DHT re-associates after a refusal and stays closed
meanwhile", a test of the DHT re-association work another agent had in flight. `test-sdk` was not run as a whole. Another agent was editing Engine
code at the time (proxy remainders), so Engine code is cited by function or test name, and that
in-flight work is not counted as done.

This register lists what remains for in-scope BEP coverage and libtorrent 2.x parity. Related
documents:

- Per-BEP status and the scope decision: [BEP matrix](bep-matrix.md).
- Feature and settings comparison, plus the prioritized work list:
  [libtorrent parity](libtorrent-parity.md).
- Capacities: [capacity](capacity.md). Settings: [settings coverage](settings-coverage.md).
  Alerts: [alerts coverage](alerts-coverage.md). App guide:
  [SDK session guide](sdk-session-guide.md).
- Thread ownership and history: [coordination](development-coordination.md) and
  [progress](progress.md).

## Qualification boundary

- `docs/` records no global qualification run newer than the terminal, non-qualified 1020-file
  TCP SDK attempt of 2026-11-07 (timeout, exit 124).
- `.github/workflows/ci.yaml` runs `zig fmt --check`, `zig build`, `test-unit`,
  `test-integration`, `test-simulation` and `test-sdk` on `ubuntu-latest`. `docs/` records no
  result for it.
- "complete" here means implemented and reachable, with tests. It does not mean that a frozen
  full-suite run passed.
- `zig build test` covers:
  - `test-unit`: every test reachable from `src/root.zig` and `src/main.zig`, including the
    Engine test files imported at the end of `engine.zig` and the test files that `swarm.zig`,
    `v2_download.zig`, `port_mapping.zig` and `seed.zig` import;
  - `test-integration` (`tests/integration.zig`);
  - the uTP swarm network test;
  - `test-simulation`;
  - `test-rtc-transfer`.
- These steps are separate from `zig build test`:
  - the SDK steps;
  - the browser steps;
  - `test-native-rtc-webtorrent`;
  - the libtorrent reference steps. They build their own C++ driver (`add_libtorrent_interop_steps`
    and `add_reference_command` in `build.zig`), skip with `SKIPPED` when libtorrent 2.1.2 or
    `clang++` is missing, and all passed on 2026-11-19: `test-libtorrent-{mse,ip-filter,
    holepunch,resume,settings,ssl}`, `test-v2-utp-sdk-reference`, `test-utp-seed-sdk-reference`,
    `test-utp-sdk-reference`, `test-partial-seed-sdk-reference`,
    `test-dynamic-seed-sdk-reference`, `test-seed-outgoing-sdk`, `test-shared-tcp-sdk` and
    `test-transport-fallback-sdk`. `test-utp-network` and `test-utp-concurrent-reference` also
    passed, with `-Dutp-reference` given by hand.
- Native SDK artifacts are built for darwin-arm64, darwin-x64, linux-x64, linux-arm64 and
  win32-x64, plus wasm (`sdk/native/`). Only darwin-arm64 has recorded execution.

## Status counts

| Register | complete | partial | codec-only / no caller | absent | n/a |
| --- | --- | --- | --- | --- | --- |
| BEPs (57 rows) | 37 | 8 | 3 (25 has no caller; 26 and 50 are codec-only) | 1 (45) | 8 |
| BEPs in scope (36) | 33 | 2 (46, 53) | – | – | 1 (30) |
| libtorrent areas (22) | 4 | 18 | – | 0 | – |
| libtorrent feature rows (144) | 97 | 28 | – | 17 | 2 |
| settings_pack names (228) | 80 supported | 62 | – | 70 gap | 16 N/A |
| Alert kinds (libtorrent types) | 65 kinds; 65 types supported | – | – | 21 gap | 16 n/a |

Out of scope and not counted as remaining work: BEP 8, 18, 22, 25, 26, 28, 35, 36, 37, 39, 45,
49 and 50.

The 2026-11-18 counts were:

- BEPs: 33 complete and 12 partial; in scope, 30 complete and 6 partial (17, 40, 46, 47, 52,
  53). Rows 17 and 40 already said complete and were miscounted.
- Areas: 4 complete and 18 partial (Encryption was marked complete with two partial rows; SSL
  torrents is now complete instead).
- Feature rows: 139, with 86 complete, 31 partial and 20 absent.
- Settings: 62 supported, 23 partial and 132 gap in this register; 142 names were already
  covered in `settings-coverage.md`.

## Verified landed since 2026-11-18

Each item was checked in code. The "Limit found" column is the remaining work.

| Feature | Where (tests → step) | Limit found |
| --- | --- | --- |
| Download peers up to 255 on v1, v2 and hybrid | `session/download_peers.zig`, `torrent/scheduler.zig` (`swarm_peers_max`), Engine `validate_init` (`engine_capacity_test.zig` "download peers size one startup arena per active workspace", "32 active x 64 peers and 8 active x 255 peers open within the OS" → `test-unit`) | 32 pieces in flight, 8 uTP transports, 32 handed-off peers |
| Capacity thread budget | `io/thread_budget.zig`, `InitOptions.workers` (`engine_capacity_test.zig` "workers fit the OS thread budget and keep the documented maxima" → `test-unit`) | – |
| LSD, SSL, RTC and `peer_info` capacities sized at startup | `lsd/service.zig` `Memory.init`, `ssl_torrents.zig` `Memory.init_torrents`, Engine `rtc_slot_count`, `engine_memory.peer_records_capacity` | 2 RTC slots per torrent |
| `enable_lsd` starts LSD | Engine `autostart_lsd` from `apply_settings` and `load_state` | Not started at Engine open |
| BEP 47 attributes on the Engine v1 path | `magnet.zig` → `download.complete` (`download.zig` "completion syncs storage and applies BEP 47 attributes" → `test-unit`) | – |
| SOCKS5 uTP seeding; associate retry | `session/seed_utp_relay.zig`, `session/swarm_utp_relay.zig` (`engine_relay_seed_test.zig` → `test-unit`) | In flight: auto-seed after a proxied download, seed re-association |
| uTP RESET | `net/utp/stream.zig` `close_packet(.reset)` (stream tests → `test-unit`) | – |
| RTC DTLS close | `net/webrtc/peer.zig` `close` → `socket_driver.send_close`, `net/dtls/connection.zig` `close` | – |
| v2/hybrid seeds release their workspace when paused or queued; full read-only check | `storage/full_check.zig`, Engine "engine v2 check: …" → `test-unit`; `sdk/tests/v2_seed_lifecycle_network.ts` | – |
| Idle seed rotation | Engine `manage_queue` (`engine_scale_test.zig` "idle auto-managed seeds rotate their workspaces to queued seeds" → `test-unit`) | Idle seeds are paused, not parked |
| Loopback exempt from the one-connection-per-IP rule | `peer_candidates.loopback`, used by `swarm.zig` and `v2_swarm.zig` | – |
| DHT on a wildcard or port-0 address shares the listener socket; hostname bootstrap | Engine `share_dht_socket`, `shares_udp_port`, `DhtListen.bootstrap_host` | Start address still required |
| Webseed DNS at dial time; magnet `xs=` | `webseed/dial.zig`, `webseed/exact_source.zig` (`webseed_engine_test.zig`, `exact_source_test.zig` → `test-unit`) | `xs=` only on `btih` magnets |
| uTP-only listener | Engine `listen_utp_only` (`sdk/tests/utp_only_network.ts`) | – |
| Manual peer redial; `NoPeers` is not fatal | `session/manual_peers.zig`, `session/peer_wait.zig` | 16 endpoints, fixed 3 s base |
| Native tick, O(1) handle index, `post_torrent_updates` | Engine `tick`, `handle_indexed`; `state_update` alerts (`sdk/tests/session_engine_network.ts`) | – |
| Stable error codes | `bindings/errors.zig` | – |
| Bans on resume, trackers, PEX, DHT, LSD, `connect_peer`, incoming TCP, holepunch, RTC and seeds | `seed.refuse_banned` (`seed.zig`, `v2_seed.zig`), `rtc_swarm.refuse_banned`, `resume_controls.zig` | Not on incoming uTP to a seed (`seed.zig` `serve_utp`) |
| 142 of 228 settings | `session/*_settings.zig` (`engine_settings_test.zig` → `test-unit`; `test-libtorrent-settings` passed 2026-11-19) | 70 gap names |
| 65 alert kinds; 42 session counters | `session/alerts.zig` `Kind`, Engine `SessionStats` | 21 gap alerts; several kinds derived |
| Multi-platform native artifacts | `sdk/native/{darwin-arm64,darwin-x64,linux-x64,linux-arm64,win32-x64}` | Only darwin-arm64 executed |
| Every reference step builds its own driver | `build.zig` `add_reference_command`, `tests/reference/reference_command.py`, `tests/reference/download_libtorrent.cc` | `test-utp-network` still takes `-Dutp-reference` |

## Open work by area

Priorities:

- **P0** blocks basic libtorrent-class use. No P0 item remains.
- **P1** is a visible parity gap.
- **P2** is completeness.

Sizes: S is one day or less, M a few days, L 1–2 weeks. The ordered list is in
[libtorrent parity](libtorrent-parity.md#prioritized-remaining-work).

| Pri | Area | Remaining | Files | Size |
| --- | --- | --- | --- | --- |
| P1 | Download scale (BEP 52 priority) | 32 pieces in flight, 8 uTP transports per download, 32 handed-off peers; no test with more than eight live v2 data peers | `torrent/scheduler.zig`, `session/v2_download.zig`, `session/seed_handoff.zig`, `session/v2_swarm_test.zig` | M |
| P1 | Defaults | LSD not started at open; port mapping off by default; DHT needs a start address | `session/network_settings.zig`, Engine `autostart_lsd`, `autostart_dht` | M |
| P1 | Proxies | SOCKS5 BIND, `anonymous_mode`, a real proxy step. In flight: auto-seed after a proxied download, seed and DHT re-association, `x.pe` redial | `net/proxy/*`, `session/seed_utp_relay.zig`, `build.zig` | M |
| P1 | Interop / platforms | MSE over uTP and preferred policy; holepunch initiator; WebTorrent through the Engine; public DHT; Linux and Windows execution | `tests/reference/*`, `src/*_probe.zig`, CI | M |
| P1 | Alerts | 21 gap alerts; `state_changed`, `torrent_finished`, `metadata_received` derived; disk and uTP counters | `session/alerts.zig`, Engine | M |
| P1 | Resume | Bans on incoming uTP seed connections; block-level `trees`; libtorrent file indices with implicit pad files | `session/seed.zig`, `session/resume_session.zig` | M |
| P2 | Settings | 70 gap names; session-wide `unchoke_slots_limit` | `session/network_settings.zig` | L |
| P2 | Fixed caps | uTP bridges 16, RTC 2 slots per torrent, manual peers 16 (deadlines are startup-sized, up to 4,096) | `session/utp_ingress.zig`, `torrent/block_picker.zig`, `session/rtc_swarm.zig`, `session/manual_peers.zig` | M |
| P2 | WebTorrent | `turns:`/TCP TURN, hostname URLs, proxy, private torrents | `session/rtc_swarm.zig`, `session/rtc_turn.zig` | M |
| P2 | BEP 46 | Automatic swap of a running download to the changed torrent (publish API done) | `session/engine.zig`, `sdk/src/mutable_torrent.ts` | S |
| P2 | Storage | Virtual pad files under a v1 selection | `storage/files.zig` | S |
| P2 | Magnets | `xs=` fetched alongside peer metadata exchange; browser `.torrent` file selection | `webseed/exact_source.zig`, `bindings/browser.zig` | S |
| P2 | API | Runtime per-torrent `set_max_connections`/`set_max_uploads` | Engine, bindings, SDK | S |
| P2 | Peer classes | Custom classes and filters; enforce factors and priorities | `session/peer_classes.zig` | M |
| P2 | I2P | `.i2p` trackers over SAM, automatic I2P peers, real router | `tracker/announce_network.zig`, `session/i2p_peers.zig` | M |
| P2 | Peer protocol / picker | `suggest_mode`, `predictive_piece_announce`, `close_redundant_connections`, picker tunables, parole, `mixed_mode_algorithm`, `add_extension` | `session/swarm.zig`, `peer/*`, `net/utp/*` | L |
| P2 | DHT API | `dht_direct_request`, `dht_live_nodes`, raw `dht_get_peers`; six DHT tuning keys | `dht/node.zig`, `session/dht_operations.zig` | S |
| P2 | BEP 40 | Timer-driven eviction on v2 swarms | `session/v2_swarm.zig` | S |

## Test-wiring gaps

- `tools/test_reachability.py` reported every `src/**/*.zig` file with tests as reachable on
  2026-11-19. `src/src` is a symlink to `src`; the tool resolves paths, so it does not count
  files twice.
- `src/proxy_test.zig` runs in `test-unit`, but only against in-process fake relays.
  `tools/proxy_gate.py` is not a build step.
- Some network tests count failure outcomes as passes:
  - DHT scrape (`DhtScrapeUnavailable`) and DHT sample (`Timeout`) in
    `sdk/tests/dht_operations_network.ts`;
  - every libtorrent reference step, which passes as `SKIPPED` when libtorrent is missing.
- `test-utp-network` and `test-utp-concurrent-reference` take the uTP driver as a build option
  and do not build it.
- `test-native-rtc-webtorrent` exercises a probe, not the Engine.
- Platform-specific tests skip outside their OS (for example the real Windows adapter query in
  `lsd/interfaces.zig`). On the recorded macOS runs, the Linux and Windows parsers run only
  against captured bytes.

## Rules for updating this register

- Re-derive status from code and build wiring, not from handoff messages or claims.
- Name the build step that runs each cited test, and mark hand-run evidence as such.
- Do not mark a BEP or feature complete while a format (v1/v2/hybrid) or path it applies to is
  unwired. Record the gap instead.
- Do not count in-flight work as done.
- Keep out-of-scope BEPs (see the [BEP matrix](bep-matrix.md#scope)) out of remaining-work
  lists and totals.
