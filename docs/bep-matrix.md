# BitTorrent BEP Matrix

Re-audited 2026-11-19 against the current working tree. This audit replaces the 2026-11-18
audit. Every status was re-derived from source and `build.zig` wiring. The commands run for it
were `python3 -I tools/test_reachability.py` (a source scan; exit 0, no unreachable test file)
and every libtorrent reference step, each of which passed on 2026-11-19
([interop-libtorrent.md](interop-libtorrent.md)). `zig build test` ran once on 2026-11-19: 7016 of 7026 tests passed, 9 skipped, and 1 failed:
`proxy_test` "SOCKS5 UDP associate: engine DHT re-associates after a refusal and stays closed
meanwhile", a test of the DHT re-association work another agent had in flight. Older per-feature evidence is in the dedicated `docs/*.md` reports and
`docs/progress.md`. Codec detail for draft and deferred BEPs is in
[the addendum](bep-matrix-addendum.md).

Another agent was editing Engine code during the audit (proxy remainders), so Engine code is
cited by function or test name. That in-flight work is not counted.

Companion registers: [engine completion](engine-completion.md) lists what remains, by area.
[libtorrent parity](libtorrent-parity.md) compares features and settings and holds the
prioritized work list.

## Scope

Out of scope for this client (decided 2026-11-18): BEP 8, 18, 22, 25, 26, 28, 35, 36, 37, 39,
45, 49 and 50. These BEPs are Deferred, not indexed in BEP 0, or Drafts without a mainstream
client implementation (45 has no implementation at all). Most describe tracker, feed-producer,
search or research roles rather than client functions. Their existing code and runtime wiring
stay as they are, without regression. They get no new work, tests or interop, and they are not
counted as remaining work.

In scope:

- the 13 Accepted BEPs: 5, 6, 9, 10, 11, 12, 14, 15, 19, 23, 27, 29, 55;
- the Drafts libtorrent implements: 7, 16, 17, 21, 24, 30, 31, 32, 33, 34, 38, 40, 41, 42, 43,
  44, 46, 47, 48, 51, 52, 53, 54.

BEP 52 (v2 and hybrid torrents) is the priority.

## Sources and method

- [Official BEP 0 index](https://www.bittorrent.org/beps/bep_0000.html), fetched
  2026-11-11:
  - Final/Active Process: 0, 1, 2, 3, 4, 20, 1000;
  - Accepted: 5, 6, 9, 10, 11, 12, 14, 15, 19, 23, 27, 29, 55;
  - Draft: 7, 16, 17, 21, 24, 30–36, 38–54;
  - Deferred: 8, 18, 22, 26, 28;
  - Withdrawn and Rejected are empty.
- BEP 25 and BEP 37 exist in the official repository but are not listed in BEP 0 ("not
  indexed"). BEP 13 is a reserved number with no text.
- Each status was re-derived from source: the module, its caller in `src/session/engine.zig`,
  `src/bindings/engine.zig` or `sdk/src`, and the build step that reaches its tests.

### Status vocabulary

| Status | Meaning |
| --- | --- |
| complete | The behaviour the BEP requires is implemented in a runtime path reachable from the Engine or CLI, with tests. The row states thin interop. "(opt-in)" means a setting must enable it. |
| partial | Some runtime behaviour exists, but a format (v1/v2/hybrid), transport, platform or required rule is missing. |
| partial (runtime module, no Engine caller) | The runtime behaviour exists and is tested, but no Engine, CLI or SDK path invokes it. |
| partial (codec only) | Only the wire or data codec exists. The runtime was deliberately not built; the row gives the reason. |
| absent | No implementation. |
| n/a | A process or reserved BEP, or a BEP that does not describe libtorrent-like client behaviour. |

### Test reachability (applies to every row)

- `zig build test` depends on these steps (`build.zig` `test_step.dependOn`):
  - `test-unit`: every `test` block reachable from `src/root.zig` and `src/main.zig`;
  - `test-integration` (`tests/integration.zig`);
  - the uTP swarm network run;
  - `test-simulation`;
  - `test-rtc-transfer`.
- Engine test files are imported from the test block at the end of `src/session/engine.zig`:
  `engine_network_test`, `engine_settings_test`, `engine_dht_test`, `engine_parity_test`,
  `engine_storage_test`, `engine_pieces_test`, `engine_rtc_test`, `engine_tracker_test`,
  `engine_capacity_test` and `engine_scale_test`.
- Other test files are imported by their module:
  - `incoming_swarm_test` by `swarm.zig`;
  - `v2_swarm_test` by `v2_download.zig`;
  - `port_mapping_test` by `port_mapping.zig`;
  - `peer_security_test` by `seed.zig`;
  - `seed_handoff_test`, `mse_test`, `proxy_test`, `pcp_test`, `upnp_test` and the other
    top-level `src/*_test.zig` files by `src/root.zig`.
- All of these run in `test-unit`. On 2026-11-18, `tools/test_reachability.py` (roots
  `src/root.zig`, `src/main.zig`, `src/rtc_transfer_test.zig`) reported every `src/**/*.zig`
  file with tests as reachable.
- Not in `zig build test`:
  - `test-sdk` and the SDK `*-sdk` and `*_network` steps;
  - the browser steps;
  - `test-native-rtc-webtorrent`;
  - the libtorrent reference steps: `test-libtorrent-{mse,ip-filter,holepunch,resume,settings,ssl}`
    (`build.zig` `add_libtorrent_interop_steps`), and the SDK reference steps
    `test-v2-utp-sdk-reference`, `test-utp-seed-sdk-reference`, `test-utp-sdk-reference`,
    `test-partial-seed-sdk-reference`, `test-dynamic-seed-sdk-reference`,
    `test-seed-outgoing-sdk`, `test-shared-tcp-sdk` and the interop part of
    `test-transport-fallback-sdk` (`build.zig` `add_reference_command`).

  Each reference step compiles its libtorrent 2.1.2 driver itself, and prints `SKIPPED` and
  passes when libtorrent-rasterbar 2.1.2 or `clang++` is missing. All of them passed on
  2026-11-19; the verdicts are in [interop-libtorrent.md](interop-libtorrent.md).
  `test-utp-network` and `test-utp-concurrent-reference` still need `-Dutp-reference=PATH`.

## Matrix

"Interop" names an independent implementation that exchanged real traffic with ZigTorrent.
"Self" means Zig-to-Zig traffic or in-repo fakes only.

| BEP | Title | Official status | ZigTorrent status | Code | Tests (file → step) | Interop | Remaining gaps |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0 | Index | Active process | n/a | – | – | – | – |
| 1 | BEP process | Active process | n/a | – | – | – | – |
| 2 | Template | Active process | n/a | – | – | – | – |
| 3 | Protocol v1 | Final | complete | `bencode.zig`, `torrent/metainfo.zig`, `peer/{handshake,message,state}.zig`, `net/tcp*.zig`, `session/{swarm,seed,magnet,incoming_routes,incoming_tcp,seed_handoff,engine}.zig`, `storage/files.zig`. Inbound peers of a downloading torrent join the v1/v2 download swarm. Peers stay connected when a download becomes a seed (`seed_handoff.zig`). `.torrent` import is sized by `max_metadata_size` (`engine_memory.torrent_capacity`, up to 32 MiB). | `incoming_swarm_test.zig` ("swarm inbound: …", "swarm inbound engine: … uTP seed relayed by uTP ingress"), `engine.zig` "engine inbound peers: …" (v1, v2, static, dynamic, late listener), `seed_handoff_test.zig` (v1 TCP/uTP, super seed, Engine, v2), `engine_storage_test.zig` (2000-file v1), `engine_capacity_test.zig` (seed serves 40 leechers), `engine_scale_test.zig` (600 seeds) → `test-unit`; `tests/integration/*` → `test-integration` | libtorrent 2.1.2 (`test-shared-tcp-sdk`, `test-seed-outgoing-sdk`, partial/dynamic seed references, `test-libtorrent-mse`) | – |
| 4 | Number allocations | Active process | n/a | reserved bits in `peer/handshake.zig` | – | – | – |
| 5 | DHT | Accepted | complete | `dht/node.zig` (shared node, `add_torrent`/`update_torrent`/`announce_torrent`, `save_state`), `dht/{torrents,torrent_search,server*,routing_*}.zig`; Engine `dht_start`, `dht_start_listen`, `sync_dht`, `register_dht` and `autostart_dht` (started at open when `InitOptions.dht_autostart` gives an address and `enable_dht` is set); `session/dht_settings.zig` (libtorrent bootstrap list, `enable_dht`, `dht_read_only`); `apply_filter_to_dht` | `dht/node_test.zig` (20-node loopback network, state round trip, IPv6 table, rate limit, token binding, BEP 42 id) → `test-unit`; `engine_dht_test.zig` (trackerless v1 transfer through the shared node; `save_state` restores the node id; IP filter drops blocked nodes) → `test-unit`; `engine_pieces_test.zig` "dht autostart starts the shared node at init when enabled" → `test-unit`; `engine_parity_test.zig` (v2/hybrid seeds attach to a node started later) → `test-unit`; `test-dht-*-network` | Self only | No recorded run against the public DHT or another implementation. The node still needs a start address (`InitOptions.dht_autostart` or `dht_start_listen`); libtorrent derives it from `listen_interfaces`. A port-0 or wildcard address follows the uTP listener port and shares its socket (`share_dht_socket`, `shares_udp_port`), and the bootstrap router may be a hostname. `dht_direct_request` absent |
| 6 | Fast extension | Accepted | complete | `peer/fast.zig`, `session/{swarm,seed,v2_seed}.zig`, `peer/state.zig` | `peer_fast_test.zig`, `fast_session_test.zig` → `test-unit` | Negotiated in every libtorrent reference step (all passed 2026-11-19); no Fast-specific run | No dedicated libtorrent run for reject, allowed-fast and suggest edge cases |
| 7 | IPv6 tracker | Draft | complete | `tracker/http_response.zig` (`peers6`), `tracker/announce_network.zig` (`ipv4=`/`ipv6=`), per-family announce records in `download_lifecycle.zig`; the `announce_ip` setting reaches `Tracker.address_parameters()` (`network_settings.zig`) | `download_lifecycle_test.zig`, `announce_network.zig` unit → `test-unit`; `engine_capacity_test.zig` "seed announces carry the configured announce_ip" → `test-unit` | Self | `announce_ip` carries one family, so a multihomed host cannot send both `ipv4=` and `ipv6=` |
| 8 | Tracker peer obfuscation | Deferred | partial | `tracker/obfuscation.zig`, `session/obfuscated_trackers.zig`, `tracker/http_client.zig`, `session/discovery.zig` | unit tests with BEP 8 vectors → `test-unit` | Self | Out of scope |
| 9 | Metadata exchange | Accepted | complete | `peer/metadata*.zig`, `session/{metadata,magnet,v2_magnet,hybrid_magnet}.zig`; startup `metadata_bytes_max` (default 4 MiB, max 32 MiB, `peer/extension.zig:6-8`; setting `max_metadata_size`) | `test-metadata*`, `test-magnet*`; `engine_capacity_test.zig` "an Engine magnet fetches info metadata larger than one MiB" → `test-unit` | libtorrent 2.1.2 (uTP SDK reference, v2 references); WebTorrent 3.0.21 (`test-webtorrent-magnet-network`) | The default `max_metadata_size` is 4 MiB; libtorrent's is 30 MiB (32 MiB is configurable here) |
| 10 | Extension protocol | Accepted | complete | `peer/extension.zig` | `test-extension` | libtorrent, WebTorrent (indirect) | No public custom-extension API (libtorrent `add_extension`) |
| 11 | PEX | Accepted | complete | `peer/{pex,pex_publish}.zig` (flags including 0x08 holepunch), `session/{v2_pex,v2_pex_publish}.zig`; v2 and hybrid swarm workers publish added and dropped peers; libtorrent rate (at most 50 added and 50 dropped per message, one message per minute) | `tests/integration/pex*.zig` → `test-integration`; `v2_pex.zig` (fifty-peer message, minute boundary), `v2_download.zig` "swarm workers publish ut_pex added and dropped peers" → `test-unit`; `test-v2-pex*-sdk` | libtorrent through the v2 PEX SDK steps | – |
| 12 | Multitracker | Accepted | complete | `tracker/tiers.zig` (`from_magnet_tiered`, `Walk`, promotion, `shuffle` within tiers), `tracker/download_lifecycle.zig` (`fanout`). Download catalogs are shuffled on every path: `magnet.zig` (v1), `v2_magnet.download_catalog`, `direct_v2_discovery.zig`, `discovery.zig`; the seed announcer also shuffles (`tracker/announcer.zig`). Engine `trackers`, `add_tracker`, `replace_trackers`; `announce_to_all_tiers`/`announce_to_all_trackers` settings | `magnet.zig` "catalogs shuffle only within their tiers", `v2_magnet.zig` "download trackers shuffle within tiers", `discovery.zig` "BEP 12 shuffle permutes trackers only within their tier", `engine_tracker_test.zig` (tier failover, warning, tracker id, scrape, runtime add over HTTP; UDP and replaced tiers), `engine_capacity_test.zig` (replaced trackers persist through resume) → `test-unit` | Self | – |
| 13 | (reserved: encryption) | Reserved | n/a | MSE/PE in `src/net/mse/*`; see [parity](libtorrent-parity.md#encryption) | – | – | – |
| 14 | Local service discovery | Accepted | complete | `lsd/{service,policy,socket,message,interfaces}.zig`; Engine `lsd_start`, `subscribe_lsd`, `Slot.lsd_feed` (announces the v1 hash, the truncated v2 hash, and both for hybrids); interface enumeration on macOS (`sysctl` interface list), Linux (netlink) and Windows (`GetAdaptersAddresses`) in `lsd/interfaces.zig` | `lsd/interfaces.zig` (Linux netlink and Windows adapter parsers; real queries skip on other OSes), `engine.zig` "engine LSD: …" (LSD-only download, private seed silent, loopback listener not advertised) → `test-unit`; `test-lsd-sdk-network`, `test-lsd-auto-sdk-network` | libtorrent only with an external `-Dlsd-reference` peer (optional, not run 2026-11-19) | LSD starts when `enable_lsd` is set (Engine `autostart_lsd`) or through `lsd_start`, but not at Engine open, although the default is true. Transfers are sized to the loaded count (`lsd_service.Memory.init`). The Linux and Windows enumeration has not been run on those OSes |
| 15 | UDP tracker | Accepted | complete | `tracker/{udp,udp_client}.zig` | `test-tracker-udp`, `tests/integration/tracker_udp.zig` → `test-integration`; `engine_tracker_test.zig` (UDP) → `test-unit` | Self | No recorded opentracker run |
| 16 | Superseeding | Draft | complete | `session/super_seed.zig` (`seed.zig`, `v2_seed.zig`, `stream.zig`), Engine `set_super_seeding` | unit; `engine.zig` "engine super seed mode: …"; `seed_handoff_test.zig` "a super-seed adopts the leecher" → `test-unit` | libtorrent two-client runs on an earlier tree ([live control](native-super-seed-live.md)) | Interop not re-run on the current tree |
| 17 | HTTP seeding (Hoffman) | Draft | complete | `webseed/{hoffman,hoffman_client,adapter}.zig`, `webseed/root.zig` (`download_http_seed_v1`, `download_http_seed_v2`); metainfo `httpseeds` added automatically (Engine `attach_webseeds`) | `webseed_test.zig` (incl. "webseed BEP 17 http seed serves hybrid v2 pieces by v1 hash with zero padding") → `test-unit`; `test-webseed-sdk` | Self (`tests/webseed/https.py`) | v2 and hybrid: hybrid requests use the v1 info hash and the padded v1 piece length, and trailing pad bytes must be zero; pure v2 uses the truncated v2 hash, which BEP 17 does not define. No libtorrent http seed interop |
| 18 | Search engine (OpenSearch) | Deferred | n/a | `feed/btsearch.zig` (codec kept) | unit → `test-unit` | – | Out of scope |
| 19 | HTTP/FTP seeding (GetRight) | Accepted | complete | `webseed/*`, `session/webseed_sources.zig`; automatic metainfo `url-list` and magnet `ws=`; runtime `add_web_seed`, `remove_web_seed`, `web_seeds`; hostnames resolved through the tracker DNS server; ban, backoff and `Retry-After` (`webseed/adapter.zig`, `hoffman.zig`, `catalog.zig`) | `engine_storage_test.zig` "url seeds come from metainfo and change at runtime", `webseed_engine_test.zig`, `webseed_scheduler_test.zig` → `test-unit`; `test-webseed-sdk` | Self (Python HTTPS fixture) | FTP absent (libtorrent has none either). Hostnames resolve when the seed is dialed (`webseed/dial.zig`), locally or through proxy DNS. Runtime add and remove work only in download mode after metadata |
| 20 | Peer ID conventions | Active process | complete | `peer/peer_id.zig` (`generate`, `parse`); `session/peer_stats.zig` `format_client` (extension `v` first, then the peer id) feeds `peer_info` | `peer_stats.zig`, `peer_hooks_test.zig` → `test-unit` | – | – |
| 21 | Partial seeds (upload_only) | Draft | complete | `peer/extension.zig`, `session/{seed,swarm}.zig`; upload mode on v1 and v2 (`set_upload_mode`, resume `upload_mode`) | unit; `engine.zig` "engine v2 controls: upload mode from resume data requests nothing from a full seed" → `test-unit`; `test-partial-seed-sdk` | libtorrent 2.1.2 (`test-partial-seed-sdk-reference`, `test-dynamic-seed-sdk-reference`) | – |
| 22 | Local tracker discovery | Deferred | complete (opt-in) | `tracker/local_tracker.zig`, `tracker/local_discovery.zig`, `net/dns_srv.zig`; Engine `sync_local_trackers`/`apply_local_trackers`; settings `zt_local_tracker_discovery`, `zt_local_tracker_dns` | `local_tracker.zig` → `test-unit`; `engine_capacity_test.zig` "local tracker discovery adds the ISP tracker to public torrents" → `test-unit` | – | Out of scope |
| 23 | Compact peer lists | Accepted | complete | `tracker/http.zig`, `http_response.zig`, `tracker/udp.zig` | unit → `test-unit`; integration → `test-integration` | Self | – |
| 24 | Tracker external IP | Draft | complete | `tracker/http_response.zig`, `tracker/external_address.zig` (votes from trackers and port mappings); the vote leader feeds the DHT node id (Engine `publish_dht_external`), BEP 40 priority and local tracker discovery | `dht/node_test.zig`, `external_address.zig` unit → `test-unit` | Self | No Engine test from a tracker vote to the DHT node id |
| 25 | Alternative cache discovery | Draft (not indexed) | partial (runtime module, no Engine caller) | `tracker/local_tracker.zig` (`method = .address`) | unit → `test-unit` | – | Out of scope |
| 26 | Zeroconf | Deferred | partial (codec only) | `lsd/zeroconf.zig` | unit → `test-unit` | – | Out of scope |
| 27 | Private torrents | Accepted | complete | `session/discovery.zig`, `magnet.zig`, `swarm.zig`; LSD, DHT, PEX, RTC and local-tracker refusal for private torrents (`local_discovery.zig`) | unit; `engine.zig` "engine LSD: known private seed neither announces nor accepts multicast contacts", `v2_pex.zig` "private admission is forbidden" → `test-unit`; private-tracker SDK checks | Self | Peers arriving through SSL and I2P relays are not separately audited |
| 28 | Tracker exchange (lt_tex) | Deferred | complete | `peer/tracker_exchange.zig`, `session/{swarm,magnet,download}.zig`; v2 and hybrid in `v2_download.zig` (`publish_tex`, `receive_tex`) | `discovery.zig`, `v2_download.zig` "lt_tex merges received trackers and shares contacted ones" → `test-unit` | – | Out of scope |
| 29 | uTP | Accepted | complete | `net/utp/*`, `session/{utp_download,utp_seed,utp_ingress,swarm_utp_relay}.zig`. The Engine-shared multiplexer has 128 endpoints (`utp_ingress.engine_capacity`). The relayed multiplexer carries outgoing uTP over SOCKS5 UDP, and a uTP seed opens its own associate (`seed_utp_relay.zig`); the associate is re-opened with backoff. Streams send and honor RESET (`net/utp/stream.zig`). With TCP off, `listen_tcp` binds only the uTP multiplexer | `test-utp`, `test-utp-multiplexer`; uTP integration → `test-integration`; `engine_network_test.zig` "engine uTP listener: startup region admits more than four concurrent inbound peers", "SOCKS5 UDP associate carries magnet uTP dials through the relay" → `test-unit`; fuzz through `bench/utp/fuzz.py` | libtorrent 2.1.2 uTP-only peers (`test-utp-network`, `test-utp-*-reference`, `test-v2-utp-sdk-reference`, `test-transport-fallback-sdk`, uTP rows of the partial/dynamic seed references; all passed 2026-11-19) | 16 incoming uTP bridges per Engine (`utp_ingress.engine_bridges_max`) and 8 uTP transports per v2 download (`v2_download.utp_transports_max`). Seed re-association and auto-seed after a proxied download are in flight. No WAN qualification. `mixed_mode_algorithm` absent |
| 30 | Merkle (old) | Draft | n/a (superseded) | `torrent/merkle_v1.zig` (codec kept) | unit → `test-unit` | – | Superseded by BEP 52; libtorrent 2.x dropped it; `metainfo.parse` rejects it |
| 31 | Tracker failure retry | Draft | complete | `tracker/http_response.zig`, `announcer.zig`, `download_lifecycle.zig` | unit → `test-unit` | Self | – |
| 32 | IPv6 DHT | Draft | complete | `dht/node.zig` (separate IPv4 and IPv6 listeners and routing tables), `dht/message.zig` (`nodes6`, `want`) | `dht/node_test.zig` (IPv6 table, `nodes6` state kept separately) → `test-unit` | Self | No dual-stack interop run |
| 33 | DHT scrape | Draft | complete | `dht/{scrape_bloom,scrape_lookup}.zig`, `server_protocol.zig`; announces send `seed=1` (`dht/torrent_search.zig`, set by `sync_dht`); SDK `dht_scrape` | unit → `test-unit`; `test-session-features-sdk` | Self | The SDK network test accepts `DhtScrapeUnavailable` as a pass (`sdk/tests/dht_operations_network.ts`) |
| 34 | DNS tracker preferences | Draft | complete (opt-in) | `tracker/{dns_preferences,dns_policy}.zig`, Engine tracker options | unit; `engine.zig` "engine tracker options: scrape fanout and opt-in DNS policy validate before admission" → `test-unit` | Self | Requires `dns_policy` and an explicit server |
| 35 | Torrent signing | Draft | partial | `torrent/signing.zig`, used by `torrent/feed_update.zig`, `bindings/feeds.zig` | unit → `test-unit` | – | Out of scope |
| 36 | Torrent RSS feeds | Draft | partial | `feed/{xml,rss}.zig`, SDK `parse_rss_feed` | unit; SDK codec tests | – | Out of scope |
| 37 | Anonymous/proxy privacy | Draft (not indexed) | partial | `net/proxy/*`, `net/proxy/route.zig` (`exposure`), `net/proxy/udp_relay.zig` | unit; `src/proxy_test.zig` → `test-unit` | No real proxy server run | Out of scope |
| 38 | Local data hints | Draft | complete | `torrent/metainfo.zig` (`similar`, `collections`), `torrent_hints/local_data.zig`; Engine `similar_torrents`, binding and SDK `similar_torrents` | `engine_tracker_test.zig` "BEP 38 similar torrents match listed info hashes in both directions" → `test-unit` | – | Matching only, like libtorrent `similar_torrents()`/`collections()`; candidate files are not reused for data |
| 39 | Update via feed URL | Draft | partial | `torrent/feed_update.zig`, SDK `torrent_update_url`, `evaluate_torrent_update` | unit; SDK feed tests | – | Out of scope |
| 40 | Canonical peer priority | Draft | complete | `peer/peer_priority.zig`, `session/peer_candidates.zig` (`prioritize`, `peek`, `eviction_target`, `external_address`), called by `swarm.zig` (`learn_external`, `consider_eviction`) and `v2_swarm.zig` (`learn_external_locked`, `consider_eviction_locked`, driven from the v2 extension handshake and PEX in `v2_download.zig`); direct v2 starts get a priority address (`direct_v2_discovery.zig`, Engine `run_direct_v2`) | `peer_candidates.zig` "BEP 40 …", `v2_swarm_test.zig` "v2 swarm BEP 40: yourip ranks candidates and evicts the lowest priority peer" → `test-unit` | – | v2 eviction runs on PEX arrivals and the extension handshake, not on a timer; peers queued from trackers while every v2 slot is busy wait for a free slot |
| 41 | UDP tracker extensions | Draft | complete | `tracker/udp_options.zig`, `udp_client.zig` | unit → `test-unit` | Self | – |
| 42 | DHT security | Draft | complete | `dht/{identity,public_identity}.zig`; node id regenerated from external-address votes (`dht/node.zig`, Engine `publish_dht_external`) | official vectors; `dht/node_test.zig` → `test-unit` | Self | – |
| 43 | Read-only DHT | Draft | complete | `dht/message.zig`, node `read_only`, setting `dht_read_only` | unit → `test-unit`; `test-readonly-dht-sdk` | Self | – |
| 44 | DHT arbitrary data | Draft | complete | `dht/{item_store,item_message,item_lookup,mutable_item}.zig`, `session/dht_operations.zig` on the shared node, SDK `dht_get_item`/`dht_put_item` | `item_lookup.zig`, `mutable_item.zig` vectors, `engine.zig` "engine DHT operations: loopback BEP44 put and get use the listening node identity", `dht_operations.zig` (mutable resolve and poll) → `test-unit`; `test-session-features-sdk` | Self | No libtorrent mutable-item run |
| 45 | Multi-address DHT | Draft | absent | – | – | – | Out of scope |
| 46 | Mutable torrents | Draft | complete | `torrent/mutable_torrent.zig`, `dht_operations.zig` (`publish_mutable_torrent`: the Engine derives the ed25519 key from the app's 32-byte seed, signs the BEP 46 value, takes the next `seq` from the DHT with CAS on the stored `seq`, or an explicit `seq`/`cas`; the seed is zeroed after the job), SDK `dht_publish_mutable_torrent`, `publish_mutable_torrent` (publisher with `update(info_hash)` = `seq + 1` with CAS, `republish()` and a timer that re-puts the current signed item, default every 30 min), `dht_resolve_mutable_torrent`, `watch_mutable_torrent` (reports `changed`, `republished` or `unchanged`) | `dht_operations.zig` "loopback BEP46 publish signs, increments, republishes and resolves", `engine.zig` "engine DHT operations: BEP46 publish stores, updates and resolves an owned torrent", `bindings/dht_listener.zig` publish codec → `test-unit`; SDK codec and publisher tests (`test-sdk-unit`); `sdk/tests/dht_operations_network.ts` publish, update, CAS conflict and timer republish against CLI DHT nodes (`test-session-features-sdk`) | – (libtorrent has no BEP 46 API) | Switching a running download to the changed torrent is application-driven: `watch_mutable_torrent` reports `changed` and the app calls `add_magnet`; the Engine does not swap it in |
| 47 | Padding & attributes | Draft | complete | `torrent/file_attributes.zig`; the v1 creator writes `attr` and pad files (`torrent/create.zig`); `storage/files.zig` keeps v1 pad files virtual (zeros, no file on disk) under every selection; `apply_attributes`, applied at completion on every Engine path: v1 through `magnet.zig` → `download.complete`, v2 and hybrid through `v2_policy.zig`/`v2_download.zig`, and in the CLI | `download.zig` "completion syncs storage and applies BEP 47 attributes", `v2_download.zig` "completion syncs then applies executable bits and symlinks", `create.zig`, `create_files.zig`, `files.zig`, `storage/v2.zig`, `storage/padding_test.zig`, `session/engine_padding_test.zig` → `test-unit`; `fuzz-storage-padding` | libtorrent hybrids (padding) | `h` is counted but not applied (libtorrent does not apply it on POSIX either) |
| 48 | Tracker scrape | Draft | complete | `tracker/http_scrape.zig`, `tracker/udp.zig`, `download_lifecycle.zig`; Engine `scrape_tracker`, `auto_scrape_interval` setting (default 1800 s); per-tracker scrape fields in `trackers()` | `engine_tracker_test.zig` (HTTP and UDP) → `test-unit` | Self | – |
| 49 | Distributed feeds | Draft | partial | `feed/distributed.zig`; SDK subscriptions (`bindings/feed_subscriptions.zig`) | `feed_subscriptions.zig` → `test-unit` | – | Out of scope |
| 50 | Publish/subscribe | Draft | partial (codec only) | `feed/pubsub.zig` | unit → `test-unit` | – | Out of scope |
| 51 | DHT infohash indexing | Draft | complete | `dht/{sample_infohashes,sample_crawl}.zig`, SDK `dht_sample_infohashes` | unit → `test-unit`; `test-session-features-sdk` | Self (the network test accepts `Timeout`) | No real network evidence |
| 52 | Protocol v2 / hybrid | Draft | complete | `torrent/{merkle,metainfo_v2,hybrid,create_v2,create_files}.zig`, `peer/hash*.zig`, `session/{v2_download,v2_swarm,v2_seed,v2_magnet,hybrid_magnet,direct_v2_discovery,auto_seed_v2}.zig`, `storage/v2*.zig`. Present on v2 and hybrid: inbound data peers, ut_pex, lt_tex, holepunch, smart ban by Merkle leaves, class limits, share mode, upload mode, piece priorities, sequential download and deadlines, unfinished blocks at resume, SSL, WebRTC, LSD, the DHT (both hashes) and seed handoff. Hybrid downloads, seeds and auto-seeds announce the v1 and the truncated v2 hash to trackers (`v2_magnet.mirror_info_hash`; `v2_seed.zig` `announce_hashes`, `legacy_target`), and the standalone seed DHT announcer does the same; Engine tracker status lists the v1 and the v2 announce of each tracker (`info_hash_version`). Full read-only checks verify v2 pieces against the Merkle piece layers (and SHA-1 on hybrid pieces); paused and queued v2/hybrid automatic seeds release their workspace and reopen storage on resume or read; `disable_pex` applies to v2 and hybrid seeds. BEP 40 ranking and eviction, per-torrent `SwarmTuning` (peers, choking, request queue, redundant have, PEX, holepunch, share mode) on v2 magnets and `StartV2.swarm`, and BEP 17 http seeds. Metadata up to 65,536 files. Creation of v1, v2 and hybrid torrents through the Engine and SDK (`bindings/creation.zig`, `sdk/src/creation_codec.ts`) | `v2_swarm_test.zig` (eight data peers on v2 and hybrid; "v2 swarm inbound: routed v2 and v1 hash peers that dial us complete a hybrid download"; "v2 swarm hybrid: separate v1 and v2 tracker announces each feed one download swarm"; "v2 swarm BEP 40: …"; `v2_seed.zig` "v2 seed: hybrid seed announces the truncated v2 and the v1 swarm to trackers"; smart ban; classes; share mode; live pieces; resume unfinished), `engine.zig` "engine inbound peers: static v2 …", "engine v2 controls: …" (incl. "per-torrent swarm tuning applies to a direct v2 start"), `engine_storage_test.zig` (6000-file v2 and hybrid), `engine_rtc_test.zig` (v2 and hybrid), `seed_handoff_test.zig` "seed handoff v2: …", `session/creation.zig` "v2 and hybrid versions produce v2 metadata" → `test-unit`; `tests/integration/v2_*.zig`, `hybrid.zig` → `test-integration`; many `test-v2-*` steps | libtorrent 2.1.2 (`v2_libtorrent.cc`, `test-v2-utp-sdk-reference`, `test-transport-fallback-sdk`, v2/hybrid rows of `test-libtorrent-ssl`, `test-libtorrent-resume`, `test-seed-outgoing-sdk`, `test-shared-tcp-sdk`, partial/dynamic seed references; all passed 2026-11-19) | Capacity, not protocol: v2 and hybrid downloads now take up to `download_peers_max` peers (startup, at most 255, `v2_peers_max` default 8), but keep 32 pieces in flight (`v2_swarm.piece_slots_max`), 8 uTP transports, and hand at most 32 peers to the seed (`seed_handoff.peers_max`). No test drives more than eight live v2 data peers. `xs=` on `btmh` and hybrid magnets is fetched before peer metadata exchange (not alongside it) and verified against the v2 hash and, for hybrid, the v1 hash (`webseed/exact_source.zig` `adopt_v2`, `v2_magnet.adopt_exact_source`) |
| 53 | Magnet `so=` | Draft | complete | `torrent/selection.zig`, v2 selection; browser build: `bindings/browser.zig` admits `so=` and `session/browser_download.zig` fetches only pieces that overlap the selected files (up to the browser's 64 files) | `test-selection-uri`, `test-v2-selection`; `engine_capacity_test.zig` (5000-file magnet `so=` past 64), `engine_storage_test.zig` "v2 and hybrid magnets honor wide add-time and so selections", `browser_download.zig` "magnet so= selection fetches only pieces of selected files", `bindings/browser.zig` "magnet so= selections are admitted…" → `test-unit`; `sdk/tests/browser_magnet.test.ts` (`test-sdk-unit`) | libtorrent 2.1.2 (`selection_libtorrent.cc`) | A magnet re-added for a running torrent does not merge its `so=`; libtorrent 2.1 does the same (`session_impl::add_torrent_impl` returns the existing torrent unchanged). The browser `.torrent` path still has no file selection API (`file_selection: false`) |
| 54 | lt_donthave | Draft | complete | `session/swarm.zig`, `super_seed.zig` | `tests/integration/donthave.zig` → `test-integration` | Self | – |
| 55 | Holepunch | Accepted | complete | `peer/holepunch/*`, `session/holepunch_hub.zig` (v1 and v2 download swarms), `session/seed_relay.zig` (seed relay in `seed.zig` and `v2_seed.zig`); PEX 0x08 published (`pex_publish.zig`) | `holepunch_test.zig` "BEP55 end to end: …" (v1 and v2 through a Zig relay), `seed_relay.zig`, `engine.zig` "engine holepunch: …" → `test-unit` | libtorrent 2.1.2 relay and uTP target (`test-libtorrent-holepunch`, both legs passed 2026-11-19) | libtorrent as initiator is untested. No real-NAT run. Self endpoints come from local binds |
| 1000 | Pending standards | Active process | n/a | – | – | – | – |

## Counts

The matrix has 57 rows: BEP 0–55 (including reserved 13 and the non-indexed 25 and 37) plus
1000. Recomputed 2026-11-20 from the status column.

| Status | Count | BEPs |
| --- | --- | --- |
| complete (2 of them opt-in: 22, 34) | 39 | 3, 5, 6, 7, 9, 10, 11, 12, 14, 15, 16, 17, 19, 20, 21, 22, 23, 24, 27, 28, 29, 31, 32, 33, 34, 38, 40, 41, 42, 43, 44, 46, 47, 48, 51, 52, 53, 54, 55 |
| partial | 6 | 8, 35, 36, 37, 39, 49 |
| partial (runtime module, no Engine caller) | 1 | 25 |
| partial (codec only) | 2 | 26, 50 |
| absent | 1 | 45 |
| n/a (process/reserved) | 6 | 0, 1, 2, 4, 13, 1000 |
| n/a (not applicable / superseded) | 2 | 18, 30 |

Of these, 13 rows are out of scope (8, 18, 22, 25, 26, 28, 35, 36, 37, 39, 45, 49, 50). They
break down as 2 complete, 6 partial, 1 runtime module without a caller, 2 codec-only, 1 absent
and 1 n/a.

In scope are the 36 BEPs listed in [Scope](#scope) (13 Accepted and 23 Drafts):

- 35 complete;
- 1 n/a: 30 (superseded by BEP 52).

BEP 3 and BEP 20 (Final/Active) are also complete.

Changes since 2026-11-19:

- 46 is complete: owned mutable torrents have an Engine publish operation and an SDK publisher
  (update with `seq + 1` and CAS, periodic republish). Swapping a running download to the new
  torrent stays application-driven.
- 53 is complete: the browser build accepts `so=` and downloads only the selected files'
  pieces. Re-adding a magnet does not merge `so=` into a running torrent, as in libtorrent.

The 2026-11-19 counts were 37 complete and 8 partial overall, and 33 complete and 2 partial in
scope.

Changes since 2026-11-18:

- 17 and 40 are counted complete. Their rows already said complete; the 2026-11-18 counts
  listed them as partial by mistake. For 17, pure v2 http seeds use the truncated v2 hash,
  which BEP 17 does not define. For 40, v2 eviction is event-driven rather than timed, which
  is tuning, not a missing rule.
- 47 is complete: the Engine v1 path now applies attributes at completion
  (`magnet.zig` → `download.complete`), as the v2 and hybrid paths already did.
- 52 is complete: the 32-peer cap on v2 and hybrid downloads is gone (`download_peers_max`, up
  to 255). What remains is capacity shared with v1 (32 pieces in flight, 8 uTP transports, 32
  handed-off peers) and test depth, listed in the row.
- 14 stays complete. `enable_lsd` now starts LSD, and transfers are no longer capped at 16; LSD
  still does not start at Engine open.
- 55 gained its first libtorrent uTP-target verdict.

The 2026-11-18 counts were 33 complete and 12 partial overall, and 30 complete and 6 partial in
scope.

By official class:

- Accepted (13): all 13 complete.
- Final/Active (7): 2 complete (3, 20) and 5 n/a.
- Draft (31: the 29 indexed plus 25 and 37):
  - 22 complete;
  - 5 partial (35, 36, 37, 39, 49);
  - 1 runtime module without a caller (25);
  - 1 codec-only (50);
  - 1 n/a (30);
  - 1 absent (45).
- Deferred (5): 2 complete (22, 28), 1 partial (8), 1 codec-only (26) and 1 n/a (18).
- Reserved 13: n/a.

## Specification errata found

- BEP 8: the hex values in the text are missing digits. The info hash
  `aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d` is SHA-1("hello"); its `sha_ih` is
  `6b4f89a54e2d27ecd7e8da05b4ab8fd9d1d8b119`. The tests follow the reference Python
  (`sha(infohash + iv)`), which gives the binary key
  `b7cc54a50f7f1ab96c8b54308cace49cb20dd9ea`. The codec uses 32-bit big-endian `i`/`n` words,
  as the prose says.
- BEP 36: the eztv example puts a bare `&` inside `magneturi`. The reader keeps the `&`
  literally instead of rejecting the feed. `ttl` is exposed in seconds (`ttl_sec`), as BEP 36
  says, not in RSS 2.0 minutes.
