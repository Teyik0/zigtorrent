# libtorrent Parity Register

Re-audited 2026-11-19 against the current working tree; download scale, start-up defaults, uTP seed bans, per-torrent live limits and uTP bridge sizing updated 2026-11-20. This audit replaces the 2026-11-18
audit. Every status was re-derived from source and `build.zig` wiring. Every libtorrent
reference step was run and passed on 2026-11-19 ([interop-libtorrent.md](interop-libtorrent.md)).
`zig build test` ran once on 2026-11-19: 7016 of 7026 tests passed, 9 skipped, and 1 failed:
`proxy_test` "SOCKS5 UDP associate: engine DHT re-associates after a refusal and stays closed
meanwhile", a test of the DHT re-association work another agent had in flight. Another agent was editing Engine code (proxy
remainders) during the audit, so Engine code is cited by function or test name, and that
in-flight work is not counted.

The reference is libtorrent-rasterbar 2.x:
[settings_pack](https://www.libtorrent.org/reference-Settings.html), session,
torrent_handle, add_torrent_params and alerts. libtorrent 2.1.2 is the local interop oracle.
Parity means equivalent behaviour and configurability, not C++ ABI compatibility.

Related registers:

- BEP-level detail and the scope decision: [BEP matrix](bep-matrix.md).
- Open work by area: [engine completion](engine-completion.md).
- Capacity detail: [capacity](capacity.md).
- Per-key settings status: [settings coverage](settings-coverage.md).

Statuses:

- **complete**: equivalent behaviour reachable from the Engine/SDK, with tests.
- **partial**: some of the behaviour is there; the row says what is missing.
- **absent**: no implementation.
- **n/a**: libtorrent has no such feature, or ZigTorrent intentionally differs.

Engine tests run in `test-unit`, which `zig build test` includes. The libtorrent reference
steps (`test-libtorrent-*` and the SDK `*-reference`, `test-seed-outgoing-sdk`,
`test-shared-tcp-sdk` and `test-transport-fallback-sdk` interop) are separate. Each compiles its
own driver and passes as `SKIPPED` without libtorrent 2.1.2.

## Structural limits

These are startup capacities from the zero-runtime-allocation design, set by
`Engine.InitOptions` and the SDK `EngineCapacity`. A limit is a parity gap only where it
stays below libtorrent-scale use.

| Limit | ZigTorrent now | libtorrent default | Location |
| --- | --- | --- | --- |
| Loaded torrents per Engine | 2 default, up to 4,096 | unbounded | `session/engine_tables.zig:10`, `session/queue.zig:4` |
| Active transfer workspaces | `min(loaded, 16)` default, up to the loaded count; seeds and downloads queue for a workspace; a running download keeps its workspace, and idle auto-managed seeds hand theirs over | `active_limit=500` | `session/active_pool.zig`, Engine `active_releasable` |
| Files per torrent (storage) | 4,096 default, up to 65,536, v1 and v2; file pool of 40 handles (max 4,096) | unbounded | `storage/files.zig:10-14` |
| Torrent creation | v1, v2 and hybrid; 64 files inline, otherwise `files_capacity`; 4 concurrent jobs (max 16) | unbounded | `torrent/create_files.zig`, `session/creation.zig:121-122` |
| v2 metainfo parse | 4,096 files inline, 65,536 scaled | unbounded | `torrent/metainfo_v2.zig:14-15` |
| `.torrent` import and magnet metadata | 4 MiB default, up to 32 MiB (`max_metadata_size`) | 30 MiB | `peer/extension.zig:6-8`, `session/engine_memory.zig` (`torrent_capacity`) |
| Download peers per torrent | 8 default, up to `download_peers_max` (startup, default 32, at most 255) on v1, v2 and hybrid; per-peer state, one uTP transport per peer and the piece buffers above 32 peers live in a lazily committed startup arena per active workspace. Pieces in flight: `max(32, download_peers_max)` within 256 KiB of buffer per peer (`download_peers.piece_slots_target`) | `connections_limit=200` session-wide | `session/download_peers.zig`, `torrent/scheduler.zig` (`swarm_peers_max`), `session/active_pool.zig` |
| Peers per seed | 2 default, up to 255 (`connections_limit`/`seed_peers_max`), under a session budget | `connections_limit` | `session/seed_monitor.zig:6-7` |
| uTP | Startup-sized: `clamp(seed_connections_max + download_peers_max, 16, 255)` incoming uTP bridges and 112 more multiplexer endpoints (at most 512) | unbounded | `session/utp_ingress.zig:12-18` |
| `peer_info` entries per torrent | `min(510, max(64, seed_peers_max + 2 × download_peers_max))` live, 200 known | unbounded | `session/peer_stats.zig`, `session/engine_memory.zig` (`peer_records_capacity`) |
| Alert queue | up to 4,096 (`alert_queue_size`) | 2,000 | `session/alerts.zig` |
| Piece deadlines per torrent | 1,024 default, up to 4,096 (`piece_deadlines_max` at Engine open, SDK `EngineCapacity.piece_deadlines_max`). The deadline table, its alert flags and the start snapshot live in lazily committed per-slot memory sized from the capacity; swarm copies live in the startup v1/v2 swarm workspaces and are kept sorted, so picking stays linear | unbounded | `torrent/block_picker.zig` (`deadlines_max`, `DeadlineOrder`), `session/piece_controls.zig` (`Memory`) |
| Stream readers / read fences | 64 / 255 | n/a | `session/stream_reservations.zig`, `stream_fences.zig` |
| IP filter ranges | 25,000 | unbounded | `net/ip_filter.zig:4` |
| LSD transfers | the loaded count (startup) | unbounded | `lsd/service.zig` (`Memory.init`) |
| SSL torrents | the loaded count + 1 (startup) | unbounded | `session/ssl_torrents.zig` (`Memory.init_torrents`) |
| RTC | `max(16, active_transfers_max)` torrents × 2 slots | n/a | `session/rtc_swarm.zig` (`slots_per_torrent`), Engine `rtc_slot_count` |
| Relay origins | 128 | n/a | `session/relay_origins.zig:7` |
| Engine I/O workers | `min(requested, 3968, OS threads available)` | `aio_threads` etc. | `io/thread_budget.zig`, `io/runtime.zig` |
| Manual peers | 16 endpoints per torrent | peer list | `session/manual_peers.zig` |

`v2_peers_max` ranges over 1–`download_peers_max`; see [capacity.md](capacity.md).

## Feature areas

### Peer protocol

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| BEP 3 wire, handshake, bitfield, have, request/cancel; inbound and outbound data peers | complete | Inbound peers join the v1, v2 and hybrid download swarms (`incoming_routes.zig`, `incoming_swarm_test.zig`, Engine "engine inbound peers: …", `v2_swarm_test.zig` "v2 swarm inbound: …"). Peers stay connected when a download becomes a seed, on TCP and uTP (`seed_handoff.zig`, `seed_handoff_test.zig`) |
| Duplicate connection resolution | complete | The connection opened by the greater peer id survives, on v1 and v2 (`incoming_swarm_test.zig`, `v2_swarm_test.zig`) |
| Fast extension (BEP 6), allowed-fast, suggest | partial | Implemented and used; no `suggest_mode`; no dedicated interop |
| Extension protocol (BEP 10) with ut_metadata, ut_pex, lt_donthave, upload_only, lt_tex, ut_holepunch | complete | All on v1 and v2/hybrid swarms |
| v2 hash request/hashes/reject (BEP 52) | complete | – |
| Peer ID / `peer_info::client` | complete | `peer_stats.zig` `format_client` |
| `allow_multiple_connections_per_ip` | complete | v1 and v2 swarms, libtorrent default (false) |
| `send_redundant_have` | complete | Live on v1 swarms; v2 peers take the current value when they connect |
| `predictive_piece_announce`, `close_redundant_connections` | absent | – |
| Custom extension plugins (`add_extension`) | absent | – |

### Piece picking

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| Rarest-first, file priorities 0–7 | complete | `set_file_priorities`; resume carries more than 64 file priorities |
| Piece priorities (`piece_priority`, `prioritize_pieces`) | complete | Engine `piece_priorities`, `prioritize_pieces`, `piece_priority`, `set_piece_priority`, on v1 and v2. Saved to resume and applied from it (`engine_pieces_test.zig`, `v2_swarm_test.zig` "priority zero pieces are skipped") |
| Block-level multi-peer picking, endgame | complete | `torrent/block_picker.zig`; v2 strict endgame test |
| Sequential download | complete | `set_sequential_download`, resume `sequential_download`, v1 and v2 (`engine_pieces_test.zig` "sequential download verifies pieces in index order"); a higher file or piece priority comes first |
| `set_piece_deadline` / time-critical pieces | complete | `set_piece_deadline`, `reset_piece_deadline`, `clear_piece_deadlines`; the `read_piece` alert carries the bytes. Limited to 64 deadlines per torrent |
| `piece_extent_affinity`, `whole_pieces_threshold`, `prioritize_partial_pieces`, `initial_picker_threshold`, `auto_sequential` | absent | – |
| Smart ban / parole | partial | v1 attributes per block, bounded to 16 pieces × 256 blocks; v2 attributes by Merkle leaf; a sole contributor is banned at once and a shared contributor when its trust points reach `trust_points_ban` (-7); bans go to the torrent's `banned_peers` table (200 per address family, oldest evicted when full) and never to the session IP filter; no parole mode |
| Share mode | complete | v1 and v2 (`v2_swarm_test.zig` "v2 swarm share mode: …", `engine_settings_test.zig` "share_mode_target") |

### Choking

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| `fixed_slots_choker`, `rate_based_choker` | complete | `session/choker.zig` |
| Seed algorithms round_robin, fastest_upload, anti_leech | complete | – |
| Optimistic unchoke, `num_optimistic_unchoke_slots` | complete | Live session key (`swarm_settings.Live`, `Choker.reconfigure`) |
| `unchoke_interval`, `optimistic_unchoke_interval` | complete | Live on v1 and v2 swarms and custom-choked seeds |
| `unchoke_slots_limit` session-wide | partial | Live, but applied per torrent |

### Disk I/O and storage

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| Multi-file storage, offsets above 4 GiB, file pool | complete | `engine_storage_test.zig`: 2,000-file v1, 6,000-file v2 and hybrid (seed, select, resume); `file_pool_size` |
| Part file for unselected files | complete | libtorrent `.<hash>.parts` layout (`storage/part_file.zig`), `use_part_file` setting, on v1 static and dynamic selection (`reselection.zig` "dynamic libtorrent part file holds and exports boundary bytes"). Deselected bytes move into the part file rather than staying in place. v2 and hybrid pieces never span files, so unselected v2 files never hold data (`storage/v2.zig` `.omit`) |
| `move_storage` | complete | Engine `move_storage` pauses, moves, rolls back on failure and resumes, with libtorrent's flags including `reset_save_path` (re-verifies at the new path) and `reset_save_path_unchecked` (`engine_storage_test.zig`, including v2 and hybrid seeds) |
| `rename_file` | complete | Engine `rename_file` for multi-file and single-file torrents (single-file paths are relative to the save path), `mapped_files` in resume; v2 and hybrid Engine tests |
| `storage_mode` allocate/sparse | complete | v1 and v2 |
| Disk cache and I/O threads | partial | Fixed startup workers (`io/pool.zig`); `aio_threads` and `hashing_threads` are N/A; no cache tunables |
| Custom disk I/O interface | absent | – |
| `force_recheck`, ordered check queue, `active_checking` | complete | `session/check_queue.zig`. `force_recheck` on v1, v2 and hybrid seeds and `start_seed({ check_mode: "full" })` verify every piece read-only past corruption (`storage/full_check.zig`: SHA-1 for v1, the Merkle piece layers for v2, both hashes for hybrid pieces) and fill the piece map; paused torrents are checked (also on `admit_storage`) and stay paused (Engine "engine v2 check: …", `sdk/tests/v2_seed_lifecycle_network.ts`). A check does not need a free transfer slot, as in libtorrent: `active_checking` (1 to 16, default 1) sets how many queued checks run at once, each in a reserved workspace, and a waiting or running check is outside `active_downloads`, `active_seeds` and `active_limit` (`engine_check_test.zig`). Two differences: a running torrent keeps transferring until its check starts, where libtorrent stops it at once; a torrent added while a transfer slot is free checks its files at once, outside this limit |
| Manual peers (`connect_peer`) in the peer list, reconnect with backoff | partial | `session/manual_peers.zig`: 16 endpoints per torrent, redialled while the torrent has no peer, dropped after 3 failures, with a fixed 3 s base interval. The swarm peer list follows the `max_failcount` and `min_reconnect_time` settings; manual endpoints do not |
| No peers is not an error | complete | `NoPeers`, `PeerDiscoveryUnsupported` and peer connection failures retry discovery with backoff instead of failing (`session/peer_wait.zig`) |

### Trackers

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| HTTP/HTTPS and UDP trackers, compact, BEP 41, gzip | complete | – |
| Tiers, in-tier shuffle, `announce_to_all_tiers`, `announce_to_all_trackers` | complete | Every download path and the seed announcer shuffle within tiers |
| `trackers()`, `add_tracker`, `replace_trackers` | complete | Replaced lists persist through resume |
| `scrape_tracker`, `auto_scrape_interval` | complete | HTTP and UDP |
| Tracker and scrape alerts | complete | Posted at the source by the tracker tasks: `tracker_announce` (with the event), `tracker_reply`, `tracker_warning`, `tracker_error`, `scrape_reply`, `scrape_failed`. `dht_reply` is derived by `alerts.Watch` |
| `tracker id`, `warning message`, `min interval` | complete | – |
| `announce_ip`, BEP 7 `ipv4=`/`ipv6=` | complete | One address |
| `min_announce_interval`, `num_want` | complete | – |
| `stop_tracker_timeout` | partial | Default 1 s instead of 5 s. `close` waits for all `stopped` messages together: 1 s without an answer, 3 s in total, or this value where it is longer |
| `tracker_backoff` | partial | Scales the 15 s doubling retry curve by `tracker_backoff`/250, applied at torrent start |
| `force_reannounce` | complete | Engine `reannounce` |
| `apply_ip_filter_to_trackers` | complete | Download lifecycle and seed announcer refuse filtered tracker endpoints (`TrackerBlocked`) |
| `validate_https_trackers`, `ssrf_mitigation` | partial | Certificates are always validated, with no setting to change that; `ssrf_mitigation` covers HTTP trackers, lt_tex, web seeds and `xs=` sources |
| Hybrid torrents announce both swarms | complete | Downloads, seeds and auto-seeds announce the v1 and the truncated v2 hash (`v2_swarm_test.zig` "separate v1 and v2 tracker announces", `v2_seed.zig` "hybrid seed announces the truncated v2 and the v1 swarm to trackers"). The secondary seed announcer publishes to its own status board, so Engine `trackers()` lists each tracker once per announced hash with `info_hash_version` (`engine_tracker_test.zig` "hybrid seeds report the v1 and the v2 announce of each tracker") |
| BEP 22 local tracker discovery | n/a | ZigTorrent extra (opt-in), out of scope |

### DHT

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| Session-wide DHT node shared by all torrents | complete | v1, v2 and hybrid (both hashes) registered by `sync_dht` |
| `enable_dht` and default bootstrap start the node | complete | With `enable_dht` on, the first listener starts the DHT on the shared uTP socket without an address (Engine `autostart_listener_dht`); `InitOptions.dht_autostart` (SDK `dht_autostart`) still starts it at open. `InitOptions.network_autostart` (SDK `network_autostart: false`, capacity bit 31 of the metadata word) turns LSD and listener DHT autostart off; Zig test builds default it off and every SDK test helper passes `false` (`engine_session_test.zig` "engine autostart: …") |
| DHT state persistence | complete | `save_state` and `load_state` |
| Live DHT settings (22 of 28 DHT names) | complete | A settings change restarts the node |
| Remaining DHT tuning | absent | `dht_aggressive_lookups`, `dht_extended_routing_table`, `dht_max_torrent_search_reply`, `dht_privacy_lookups`, `dht_restrict_search_ips`, `use_dht_as_fallback` |
| `apply_filter_to_dht` | complete | `engine_dht_test.zig` "IP filter drops queries and routes from blocked nodes" |
| BEP 32/33/42/43/44/51 | complete | See the BEP matrix |
| `dht_get_item`/`dht_put_item`, `dht_sample_infohashes`, mutable torrent watch and publish | complete | SDK; loopback tests. BEP 46 publish: `dht_publish_mutable_torrent`, `publish_mutable_torrent` (CAS update, periodic republish) |
| `dht_direct_request`, `dht_live_nodes`, `dht_get_peers` (raw) | absent | – |
| Interop with the public DHT or another node | partial | Optional `test-public-dht` (`-Dpublic-network=true`) passed 2026-11-20: public-router bootstrap, BEP 51 sample_infohashes and a get_peers scrape on a sampled infohash. Bootstrap takes 4 s to 68 s here and sometimes misses its 90 s window, because router.bittorrent.com and router.utorrent.com do not answer from this network |

### uTP

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| uTP transport, shared UDP port, IPv4/IPv6, seeding over uTP | complete | libtorrent 2.1.2 interop; the Engine multiplexer and incoming bridges are sized at startup from the peer capacities |
| Encryption over uTP | complete | See Encryption |
| `enable_{incoming,outgoing}_{tcp,utp}` | complete | Session switches; live for listeners. With TCP off, `listen_tcp` binds only the uTP multiplexer (plus the shared DHT) and seeds over uTP (`sdk/tests/utp_only_network.ts`) |
| `mixed_mode_algorithm` TCP/uTP balancing | absent | – |
| `utp_*` tuning (9 keys) | complete | One `net/utp/connection.zig` `Tuning`, re-read live by every stream |

### NAT traversal

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| NAT-PMP | complete | The gateway comes from the routing table on macOS, Linux and Windows (`net/interfaces_gateway.zig` `discover`); renewal and epoch reset |
| PCP | complete | First in the PCP → NAT-PMP → UPnP fallback (`session/port_mapping.zig:19`), with an IPv6 lane (`port_mapping_test.zig` "IPv6 PCP lane") |
| UPnP IGD | complete | SSDP discovery (`upnp/ssdp.zig`), reached when PCP and NAT-PMP are silent (`port_mapping_test.zig` "silent PCP and NAT-PMP reach SSDP-discovered UPnP") |
| Automatic mapping of the listen ports | complete | Engine `sync_port_mapping` maps the TCP listener and the uTP or DHT UDP port and remaps on change (`port_mapping_test.zig` "listeners auto-map through the explicit gateway and remap") |
| External IP from mappings | complete | Votes feed the DHT node id, BEP 40 and local tracker discovery |
| `enable_upnp`, `enable_natpmp` on by default | partial | Deliberately off by default (libtorrent: on) so an Engine never opens router mappings unasked; turning either on maps the listener ports live (`port_mapping_test.zig` "listeners auto-map through the explicit gateway and remap") |
| `upnp_ignore_nonrouters` | absent | – |
| `enable_ip_notifier` | absent | – |
| BEP 55 holepunch | complete | v1 and v2 download swarms, seed relay, PEX 0x08. `test-libtorrent-holepunch` relay and uTP-target legs passed 2026-11-19. On 2026-11-20 a libtorrent initiator holepunched through an Engine seed relay to a NAT-filtered Zig target and to a libtorrent target (the target reports `holepunched`). No real NAT |
| Real gateway interop | absent | In-repo fake gateways only. Linux and Windows route discovery has not been run on those OSes |

### Proxies

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| HTTP CONNECT, SOCKS4/4a, SOCKS5 with auth (TCP) | complete | Peers, HTTP trackers, webseeds, SSL relay |
| SOCKS5 UDP associate | partial | The DHT node, UDP trackers, outgoing uTP (v1, v2, hybrid, metadata) and uTP seeding go through `net/proxy/udp_relay.zig` and fail closed. A uTP seed opens its own associate (`session/seed_utp_relay.zig`), accepts SYNs the relay wraps (the SOCKS5 header source is the peer), announces the relay port, and stops when the control connection closes (`engine_relay_seed_test.zig`). The shared outgoing associate never blocks `start`: a refused or lost associate fails uTP dials per peer with `ProxyUdpAssociateFailed` and is re-opened with backoff (250 ms to 30 s; `swarm_utp_relay.zig`). A UDP tracker re-associates on the next announce, and a manual reannounce skips the retry backoff. Missing: TCP incoming (SOCKS5 BIND), auto-seed after download behind a proxy, seed re-association. A `socks5` alert is derived from the shared associate's last failure. DHT item, scrape and crawl clients refuse while relayed |
| `proxy_hostnames` (remote DNS) | complete | TCP and UDP-associate paths |
| Proxy server given as a hostname | complete | Resolved once by `apply_settings` (`net/proxy/host.zig`) |
| Fail-closed exposure | complete (stricter than libtorrent) | `zt_proxy_require` disables direct side channels; the outgoing SSL relay goes through the proxy (`ssl_torrents.zig` "outgoing SSL dial is tunneled through the configured SOCKS5 proxy") |
| `anonymous_mode` | absent | – |
| Real proxy server interop | absent | In-process fake relays only (`src/proxy_test.zig` in `test-unit`; `tools/proxy_gate.py`) |

### Encryption

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| MSE/PE handshake, RC4 and plaintext levels, TCP | complete | All outgoing and incoming TCP paths |
| PE over uTP | complete | Outgoing and incoming |
| `out_enc_policy`, `in_enc_policy`, `allowed_enc_level`, `prefer_rc4` | complete | libtorrent defaults |
| Retry encrypted after a plaintext failure on the same connect | partial | One fallback; a 64-entry per-address cache only affects the next attempt |
| Interop | partial | `test-libtorrent-mse` passed 2026-11-20 with 8 rows: forced RC4 over TCP and uTP, Zig dial and accept, seed and download. The preferred policy is not run against libtorrent |

### Filtering

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| `ip_filter` (IPv4/IPv6 ranges) on peers | complete | TCP, uTP, relays (real origin), RTC |
| `port_filter` | complete | – |
| Live disconnect on filter change | complete | `net/ip_filter_controller.zig` |
| Filter trackers and DHT nodes | complete | `apply_ip_filter_to_trackers`, `apply_filter_to_dht` |
| Real remote address through loopback relays | complete | `session/relay_origins.zig`; I2P and RTC origins lack end-to-end tests |
| libtorrent differential | complete | `test-libtorrent-ip-filter` 16/16 agree (2026-11-19), 4 ranges only |

### Peer classes

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| Built-in classes and per-class rate limits | complete | Fixed `global`, `tcp`, `utp` and `local` classes, enforced in v1 and v2/hybrid downloads and in seeds (Engine "engine v2 controls: local peer class download limit gates a v2 swarm", `v2_swarm_test.zig` "v2 swarm classes: …") |
| `create_peer_class`, `set_peer_class_filter`, `peer_class_type_filter` | absent | – |
| `connection_limit_factor`, upload/download priority | absent | Validated and stored, never enforced |
| `ignore_unchoke_slots` for local | complete | – |

### Resume and session state

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| `save_resume_data` in libtorrent format | partial | Written from live state: pieces, `unfinished` (from the download queue), `piece_priority`, `sequential_download`, `upload_mode`, save_path, trackers with tiers, totals, times, flags, file priorities, url seeds, `mapped_files`, peers, rate limits, file stamps, `info` and piece layers (`resume_session.zig`). `max_connections`, `max_uploads`, `disable_dht`/`lsd`/`pex`, `banned_peers` and, for v2 and hybrid, `trees` generated from the piece layers in libtorrent's sparse format and padded file order (bounded to 1,024 entries and 192 KiB, otherwise copied forward). `save_path` uses libtorrent's meaning (parent of the content root) |
| Load resume, trusted bitfield without recheck | complete | Only when every file's size and mtime match |
| Load resume: flags, limits, priorities, peers, trackers, webseeds, mapped files | partial | Applied: paused, auto_managed, seed_mode, super_seeding, share_mode, upload_mode, sequential_download, rate limits, file and piece priorities, peers, trackers, web seeds, mapped files, and unfinished blocks on v1 and v2. `max_connections` caps download peers and seed connections, `max_uploads` caps unchoke slots, `disable_dht`/`disable_lsd` withdraw the torrent from the DHT and LSD, `disable_pex` stops advertising, sending and accepting ut_pex on v1, v2 and hybrid swarms and on v1, v2, hybrid and automatic seeds (`engine_parity_test.zig` "disable_pex from resume data withholds ut_pex on v2 and hybrid seeds"), `banned_peers` (and peers banned at runtime by smart ban, which are saved back) rejects peers from resume, trackers, PEX, DHT, LSD, `connect_peer`, incoming TCP (including relayed origins), holepunch and RTC on downloads, and incoming TCP and outgoing peers on seeds. Incoming uTP connections to v1, v2 and hybrid seeds are refused too (`download_scale_test.zig` "seed bans: incoming uTP from a banned address is refused before any upload") |
| libtorrent reads ours, we read libtorrent's | partial | `test-libtorrent-resume` (passed 2026-11-19): 29 fields agree both ways at the codec level. Engine-written files for a hybrid and a v2-only torrent are read by libtorrent with identical fields, trees validated against the file roots, and the torrent seeds in a libtorrent session |
| `save_state` / `load_state` | complete | Settings (154 keys, 142 libtorrent names; `test-libtorrent-settings` passed 2026-11-19 with no difference), DHT state, IP filter, port filter and peer classes (`engine_pieces_test.zig` "save_state round trips ip filter port filter and peer classes"). libtorrent's session state likewise holds no torrent list |
| `set_resume_directory` (auto save) | n/a | ZigTorrent extra |

### Alerts and status

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| Alert queue (`pop_alerts`, `alert_mask`, `alert_queue_size`) | partial | 65 kinds (`session/alerts.zig` `Kind`) against about 100 in libtorrent; per-type status in `docs/alerts-coverage.md`. Peer, piece, file, hash, tracker, storage move, rename, file priority, job failure (`torrent_error`, `file_error`, `metadata_failed`), pause, resume and removal alerts are posted at the source. `state_changed`, `torrent_finished`, `metadata_received`, `stats`, `external_ip`, port mapping and DHT bootstrap are still derived by Engine observation (`alerts.Watch`). Fixed ring with `alerts_dropped` accounting |
| `torrent_status` | complete | – |
| `session_stats` / counters, `post_session_stats` | partial | 42 counters (`SessionStats`), also posted as a `session_stats` alert by `post_session_stats`; libtorrent has about 300 metrics (no disk, uTP or per-message metrics) |
| `post_dht_stats` | partial | `dht_stats` alert with node, search, torrent, message and byte totals; no per-bucket routing table or active lookup list |
| `get_peer_info` | complete | v1 and v2 swarms and seeds; at most 64 entries per torrent |
| `get_download_queue`, `file_progress`, `piece_availability`, `have_piece`, `read_piece` | complete | Engine `download_queue`, `file_progress`, `piece_availability`, `have_piece`, `read_piece` (`engine_pieces_test.zig`) |
| `post_torrent_updates` | complete | One `state_update` alert per torrent whose status changed since the previous call (libtorrent packs them in one alert) |

### Streaming and deadlines

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| Read pieces while downloading (`read_piece`) | complete | `read`, `read_piece`, `reserve_range`, `read_reserved`, `release_range`, read fences |
| `set_piece_deadline` with `alert_when_available` | complete | Up to `piece_deadlines_max` deadlines per torrent (1,024 default, 4,096 ceiling); `engine_deadline_scale_test.zig` drives 1,100 |

### Seeding modes and queueing

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| Super seeding | complete | – |
| Seed mode (lazy hash) | complete | `session/seed_mode.zig` |
| Upload-only, partial seed, `upload_mode` | complete | v1 and v2 |
| Share mode | complete | v1 and v2 |
| Auto-managed queue (`active_downloads`, `active_seeds`, `active_limit`, `dont_count_slow_torrents`, `auto_manage_startup`, queue moves) | complete | Up to 4,096 entries; seeds rotate through the active pool (`engine_scale_test.zig` "600 loaded seeds share 8 active workspaces and rotate"). With `dont_count_slow_torrents`, a seed below `inactive_up_rate` after `auto_manage_startup` is not counted, and when a queued torrent finds every workspace lent, the longest-running idle seed is paused to hand its workspace over ("idle auto-managed seeds rotate their workspaces to queued seeds"). Idle seeds are paused rather than parked: they stop announcing until their next turn |
| `share_ratio_limit`, `seed_time_ratio_limit`, `seed_time_limit` | complete | A seed past a limit keeps seeding and gives its slot to seeds below their limits; only the active limits pause it |
| Pause/resume, `seeding_outgoing_connections` | complete | `test-seed-outgoing-sdk` (24 cases per runtime against an incoming-only libtorrent, passed 2026-11-19) |
| Connected peers kept when a download finishes | complete | `seed_handoff.zig` (v1, v2, magnets, TCP and uTP) |

### Webseeds

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| BEP 19 url seeds, v1/v2/hybrid, from metainfo and magnet `ws=` | complete | Added automatically on `start`/`start_v2` (magnet `ws=` once metadata arrives). Hostnames resolve when the source is dialed: locally without a proxy or with `proxy_hostnames: false`, otherwise remote proxy DNS; fail closed when the proxy policy denies webseeds (`webseed/dial.zig`, `webseed_engine_test.zig`) |
| Explicit `webseeds` start option | complete | `address` optional; same proxy and DNS policy as automatic sources |
| Magnet `xs=`/`as=` (BEP 9 exact/acceptable source) | partial | v1 `btih` magnets: the `.torrent` is fetched through the proxy policy before peer metadata exchange, bounded by `max_metadata_size` and checked against the info hash (`webseed/exact_source.zig`). `btmh` and hybrid magnets: the full `.torrent` (with piece layers) is checked against the v2 hash and, for hybrid, the v1 hash (`adopt_v2`); an `xs=`-only `btmh` magnet needs no peer source. Fetched sequentially, not alongside peers |
| BEP 17 http seeds | complete | v1, v2 and hybrid (`webseed/adapter.zig`, `webseed/root.zig` `download_http_seed_v2`). Hybrid uses the v1 hash and padded piece length; pure v2 uses the truncated v2 hash |
| `add_url_seed`/`remove_url_seed`/`url_seeds` | complete | Download mode, after metadata |
| Ban and retry of failing seeds | complete | – |
| `max_web_seed_connections`, `urlseed_*` settings | partial | `urlseed_timeout`, `urlseed_wait_retry`, `web_seed_name_lookup_retry`, `ban_web_seeds` and `max_web_seed_connections` (0 disables; one web seed at a time); `urlseed_pipeline_size` and `urlseed_max_request_bytes` are fixed (one ranged request per piece) |

### I2P

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| SAM v3 session, stream connect/accept | partial | `net/i2p/*`, `session/i2p_peers.zig`; manual `connect_i2p_peer` |
| `.i2p` trackers over SAM | absent | Refused with `I2pTrackerRequiresSam` (`tracker/announce_network.zig:51`) |
| I2P peers from trackers/PEX, `allow_i2p_mixed` | partial | Setting applied to the session; no automatic I2P peers |
| Real router interop | absent | Fake SAM only |

### SSL torrents

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| `ssl-cert` torrents, SNI = info hash, mutual auth | complete | TLS 1.3 with x25519/P-256 key shares and HelloRetryRequest. Ed25519, ECDSA P-256 and RSA 2048–4096 identities from PKCS#8, SEC1 or PKCS#1 PEM (`tls/peer_identity.zig`) |
| SSL listen socket | complete | Separate listener relaying to the TCP listener; the real origin is kept |
| TLS for every peer of an SSL torrent | complete | Every swarm, metadata and seed dial on v1, v2 and hybrid; magnets switch to TLS when the metadata carries `ssl-cert`; seeds refuse plaintext (`engine_network_test.zig` "SSL torrent dials every peer through TLS and refuses plaintext", "SSL metadata from a magnet switches the swarm and admission to TLS") |
| `set_ssl_certificate` | complete | – |
| v2/hybrid SSL torrents | complete | The truncated v2 hash is an SNI alias (`net/ssl_peer.zig`, `ssl_torrents.zig` "hybrid torrent dials by truncated v2 alias with RSA and P-256 PEM keys") |
| libtorrent/OpenSSL interop | complete | `test-libtorrent-ssl` passed 2026-11-19: 6 rows (v1, v2 and hybrid; Zig dial and accept; RSA and P-256 keys), and a foreign root is refused |

### WebTorrent

| libtorrent feature (2.1 WebTorrent support) | ZigTorrent | Gap |
| --- | --- | --- |
| WebSocket tracker signaling | complete | `tracker/websocket*.zig` |
| Native WebRTC (ICE/DTLS/SCTP/DataChannel) | complete | `net/{ice,dtls,sctp,webrtc,stun,turn}` |
| Engine WebRTC peers | partial | v1, v2 (truncated hash) and hybrid (both hashes), with TURN relay fallback and DTLS close (`engine_rtc_test.zig`). Missing: more than 2 slots per torrent; `turns:` and TCP TURN (`rtc_turn.zig:64`); hostname TURN and tracker URLs; use under a proxy; private torrents |
| WebTorrent interop | partial | `test-native-rtc-webtorrent` drives the probe. `test-webtorrent-engine` (2026-11-20) seeds a v1 torrent from the Engine to WebTorrent 3.0.21 and downloads one from it over WebRTC through the SDK. Bun only; no v2 or hybrid run |
| `webtorrent_stun_server`, `webtorrent_connection_timeout`, `min_websocket_announce_interval` | partial | Per-call `stun_server` and `turn_servers`; no session settings |

### Torrent creation and API surface

| libtorrent feature | ZigTorrent | Gap |
| --- | --- | --- |
| `create_torrent` v1 | complete | Up to 65,536 files; attributes and padding |
| `create_torrent` v2 / hybrid | complete | Engine creation jobs and SDK `version: "v1" \| "v2" \| "hybrid"`, up to `files_capacity` files (`session/creation.zig` "v2 and hybrid versions produce v2 metadata from a directory") |
| `add_torrent_params` breadth | partial | Separate `start`, `start_v2`, `start_seed` and magnet entry points. v2 magnets and `StartV2.swarm` accept per-torrent `SwarmTuning` (merged with session keys) |
| Per-torrent limits (`set_upload_limit`, `set_download_limit`, `set_max_connections`, `set_max_uploads`) | partial | All four live (Engine `set_max_connections`, `set_max_uploads`, `torrent_limits`; SDK methods of the same names; ABI operations 122 and 123). `max_uploads` caps unchoke slots at the next choke round on downloads and seeds. `max_connections` disconnects download workers above it and stops seed admissions; a running download is raised live only up to the worker count it started with, a positive value becomes the peer count of the next start |

## settings_pack coverage

libtorrent 2.1.2 has 228 named settings: 14 string, 132 int and 82 bool. Deprecated indices
without a name are excluded.

`network_settings.zig` saves and loads 154 keys:

- 142 libtorrent names: 80 supported and 62 partial. That is **62.3%** of libtorrent's names.
  Three names moved from supported to partial in this audit because their behaviour differs:
  `enable_natpmp` and `enable_upnp` default to false, and `unchoke_slots_limit` applies per
  torrent.
- 12 ZigTorrent-specific keys.

Of the remaining libtorrent names, 69 are gaps and 16 are N/A. Each key is listed in
[settings-coverage.md](settings-coverage.md). `zig build test-libtorrent-settings`
round-trips session params in both directions against libtorrent 2.1.2. On 2026-11-19 it
passed with 142 shared names, 12 ZigTorrent-only keys and no difference.

Groups below are counted by name from the per-key table:

| Group | Covered / names | Missing names |
| --- | --- | --- |
| Encryption | 4 / 4 | – |
| I2P | 9 / 9 | – |
| Proxy | 8 / 10 | `proxy_send_host_in_connect`, `socks5_udp_send_local_ep` |
| Queueing / seeding limits | 16 / 17 | `incoming_starts_queued_torrents` |
| Port mapping (UPnP, NAT-PMP) | 5 / 6 | `upnp_ignore_nonrouters` |
| Tracker, announce and scrape | 20 / 24 | `announce_crypto_support`, `min_websocket_announce_interval`, `predictive_piece_announce`, `validate_https_trackers` |
| DHT | 22 / 28 | `dht_aggressive_lookups`, `dht_extended_routing_table`, `dht_max_torrent_search_reply`, `dht_privacy_lookups`, `dht_restrict_search_ips`, `use_dht_as_fallback` |
| uTP | 9 / 10 | `mixed_mode_algorithm` |
| Choking, request queue, redundancy | 10 / 14 | `close_redundant_connections`, `optimistic_disk_retry`, `rate_choker_initial_threshold`, `report_redundant_bytes` |
| Web seeds | 5 / 8 | `report_web_seed_downloads`, `urlseed_max_request_bytes`, `urlseed_pipeline_size` |
| WebTorrent | 0 / 4 | `max_webtorrent_offers`, `min_websocket_announce_interval`, `webtorrent_connection_timeout`, `webtorrent_stun_server` |
| Disk, cache and picker | 4 / 21 | 17, including `suggest_mode`, `piece_extent_affinity`, `disk_io_read_mode` and `disk_io_write_mode` |

Groups overlap where a name matches two of them, so the rows do not add up to 228.

## Area summary

An area is complete when every row in it is complete or n/a.

| Area | Status | Rows (complete / partial / absent / n/a) |
| --- | --- | --- |
| Peer protocol | partial | 7 / 1 / 2 / 0 |
| Piece picking | partial | 6 / 1 / 1 / 0 |
| Choking | partial | 4 / 1 / 0 / 0 |
| Disk I/O / storage | partial | 7 / 2 / 1 / 0 |
| Trackers | partial | 11 / 3 / 0 / 1 |
| DHT | partial | 6 / 1 / 3 / 0 |
| uTP | partial | 4 / 0 / 1 / 0 |
| NAT traversal | partial | 6 / 1 / 3 / 0 |
| Proxies | partial | 4 / 1 / 2 / 0 |
| Encryption | partial | 3 / 2 / 0 / 0 |
| Filtering | complete | 6 / 0 / 0 / 0 |
| Peer classes | partial | 2 / 0 / 2 / 0 |
| Resume / state | partial | 2 / 3 / 0 / 1 |
| Alerts / status | partial | 4 / 3 / 0 / 0 |
| Streaming / deadlines | complete | 2 / 0 / 0 / 0 |
| Seeding modes / queueing | complete | 8 / 0 / 0 / 0 |
| Webseeds | partial | 5 / 2 / 0 / 0 |
| I2P | partial | 0 / 2 / 2 / 0 |
| SSL torrents | complete | 6 / 0 / 0 / 0 |
| WebTorrent | partial | 2 / 3 / 0 / 0 |
| Torrent creation / API surface | partial | 2 / 2 / 0 / 0 |
| Settings coverage | partial (142 of 228 names, 62.3%) | – |

Totals: 22 areas. 4 are complete (Filtering, Streaming / deadlines, Seeding modes / queueing,
SSL torrents), 18 are partial and none is absent. SSL torrents became complete with its first
libtorrent verdict. Encryption is partial: the 2026-11-18 audit marked it complete although
two of its rows (encrypted retry and interop) were partial.

Feature rows: 144, counted by the first status word.

| Status | Rows |
| --- | --- |
| complete | 97 |
| partial | 28 |
| absent | 17 |
| n/a | 2 |

The 2026-11-18 audit reported 139 rows: 86 complete, 31 partial, 20 absent and 2 n/a. Rows
added since then were counted here. Rows that changed status in this audit:
`send_redundant_have`, `unchoke_interval`/`optimistic_unchoke_interval`, `utp_*` tuning and
SSL interop became complete; the remaining DHT tuning row now names its six missing keys.

## Prioritized remaining work

Only real, current, in-scope gaps are listed. Work in flight by another agent at audit time
(auto-seed after a proxied download, DHT re-association, `x.pe` redial, RTC seed
`listen_address`) is listed as in flight, not as done. Sizes: S is one day or less, M a few
days, L 1–2 weeks. The order follows the BEP 52 priority, then user impact and dependency.

| # | Work | Files | Size |
| --- | --- | --- | --- |
| 1 | Download scale remainders: a v2 uTP swarm test above eight peers (v1 has one), and raising a running download's connection count live above its start count | `session/v2_download.zig`, `session/download_scale_test.zig` | S |
| 2 | Proxy remainders: SOCKS5 BIND for incoming TCP, `anonymous_mode`, a real dante/tinyproxy step in the build. In flight: auto-seed after a proxied download and seed re-association | `net/proxy/socks5.zig`, `session/seed_utp_relay.zig`, `session/swarm_utp_relay.zig`, `build.zig`, `tools/proxy_gate.py` | M |
| 3 | Interop breadth: MSE over uTP and the preferred policy, holepunch with libtorrent as initiator, a WebTorrent step through the Engine, a public-DHT smoke run, `test-utp-network` building its own driver, and execution on Linux and Windows of the SDK binaries, gateway discovery and LSD enumeration | `tests/reference/*`, `tests/reference/libtorrent_interop.py`, `build.zig`, `sdk/tests/native_rtc_webtorrent_network.mjs`, CI | M |
| 4 | Alert remainders: the 21 gap alerts in `docs/alerts-coverage.md`; post `state_changed`, `torrent_finished` and `metadata_received` at the source instead of deriving them; disk and uTP counters | `session/alerts.zig`, `session/engine.zig`, `session/progress.zig`, `dht/` | M |
| 5 | Resume remainders: block-level `trees` leaves, libtorrent file indices (with implicit v2 pad files) for `file_priority` and `mapped_files` | `session/seed.zig`, `session/v2_seed.zig`, `session/resume_session.zig` | M |
| 6 | Settings breadth: 69 gap names, mostly disk/cache/picker (17), DHT (6), WebTorrent (4), `validate_https_trackers`; `unchoke_slots_limit` across the session | `session/network_settings.zig`, `bindings/network_settings.zig`, `sdk/src/types.ts`, consumers | L |
| 7 | Fixed per-Engine caps: 2 RTC slots per torrent, 16 manual peers per torrent (piece deadlines are now startup-sized, up to 4,096) | `session/rtc_swarm.zig`, `session/manual_peers.zig` | M |
| 8 | Engine WebRTC remainders: `turns:` and TCP TURN, hostname TURN and tracker URLs, use under a proxy, private torrents, session-level WebTorrent settings | `session/rtc_swarm.zig`, `session/rtc_turn.zig`, `session/rtc_peer.zig` | M |
| 9 | BEP 46 automatic swap of a running download to the changed torrent (publish API done; swap is application-driven today) | `session/engine.zig`, `sdk/src/mutable_torrent.ts` | S |
| 10 | Storage test depth: virtual pad files when a v1 download has a file selection | `storage/files.zig` | S |
| 11 | Magnet `xs=` fetched alongside peer metadata exchange instead of before it (v1, v2 and hybrid) | `webseed/exact_source.zig`, `session/magnet.zig`, `session/v2_magnet.zig` | S |
| 12 | Browser `.torrent` file selection API (magnet `so=` works) | `bindings/browser.zig`, `sdk/src/wasm` | S |
| 13 | Custom peer classes (`create_peer_class`, `set_peer_class_filter`), and enforcement of `connection_limit_factor` and class priorities | `session/peer_classes.zig` | M |

Next after these:

- I2P `.i2p` trackers over SAM, automatic I2P peers, a real router step (M).
- `suggest_mode`, `predictive_piece_announce`, `close_redundant_connections`, picker tunables
  and smart-ban parole (M).
- `mixed_mode_algorithm` (S).
- `dht_direct_request`, `dht_live_nodes` and raw `dht_get_peers` (S).
- Timer-driven BEP 40 eviction on v2 swarms (S).
- `add_extension` plugin API (L).
