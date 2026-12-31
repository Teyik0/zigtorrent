# settings_pack coverage

Status of every libtorrent 2.1.2 `settings_pack` name in ZigTorrent. The list comes from
`lt::name_for_setting` over every string, int and bool index; deprecated indices without a
name are excluded. That leaves 228 names: 14 string, 132 int and 82 bool.

Statuses:

- **supported**: saved and loaded under the libtorrent name, and applied with libtorrent's meaning.
- **partial**: saved, loaded and applied, with a documented difference (bounds, defaults, start-time only).
- **gap**: supportable, not wired yet.
- **N/A**: deprecated or tied to a libtorrent subsystem ZigTorrent does not have.

Every supported or partial key is stored in `src/session/network_settings.zig`, saved by
`Engine.save_state`, loaded by `Engine.load_state`/`apply_settings`, and exposed in the SDK
(`sdk/src/session_state_codec.ts`, `SessionSettings` in `sdk/src/types.ts`). Paths below are
relative to `src/`.

## Summary

| Status | Count |
| --- | --- |
| supported | 80 |
| partial | 63 |
| gap | 69 |
| N/A | 16 |
| total | 228 |

Covered (supported + partial): 143 of 228 names, 62.7%. Before this change: 124 of 228 (54.4%).

Re-checked 2026-11-19 against the code: every supported or partial name is read and written by
the settings modules (`session/*_settings.zig`). Three rows moved from supported to partial
because their behaviour differs from libtorrent: `enable_natpmp` and `enable_upnp` default to
false, and `unchoke_slots_limit` applies per torrent. `enable_lsd` now starts LSD when it is
set, but not at Engine open. `zig build test-libtorrent-settings` passed the same day with 142
shared names and no differences.

ZigTorrent-specific keys saved next to them: `files_capacity`, `storage_mode`, `use_part_file`,
`ssl_listen` (deprecated in libtorrent 2.x, kept), `zt_enable_pcp`, `zt_port_mapping_ipv6`,
`zt_local_tracker_discovery`, `zt_local_tracker_dns`, `zt_proxy_dht`, `zt_proxy_require`,
`zt_proxy_udp_associate` and `zt_proxy_webseeds`. libtorrent ignores them when it loads the state.

## Session defaults and per-torrent options

Swarm keys (choking, request queue, `connections_limit`, `peer_connect_timeout`,
`share_mode_target`) are session defaults. `Engine.start` merges them into each new torrent:
a field of `Start.swarm` (or `Start.peer_timeout_ms`) left at its built-in default takes the
session value; a field set explicitly keeps its value. `connections_limit` always caps
`swarm.peers_max`. v2 starts and seeds take the session choking configuration when it differs
from the defaults.

Choking and request-queue keys also apply live, as in libtorrent. `Engine.apply_settings`
publishes them to `swarm_settings.Live`; each torrent subscribes to the fields it took from the
session (explicit per-torrent values stay fixed). v1 swarms re-read choking, request queue time,
queue depth and redundant-have on every choke decision; v2 swarms reconfigure their choker live
and give new peer connections the current request values; seeds reconfigure their choker live
when they run one. `Choker.reconfigure` keeps peer state and reruns the regular unchoke round.

The nine uTP keys form one `net/utp/connection.zig` `Tuning`, published through the engine's
`TuningSource`. The ingress and relay multiplexers and direct outgoing streams point at it, and
every stream re-reads it when its generation changes, so changes reach open connections.

`max_allowed_in_request_queue`, `urlseed_timeout`, `tracker_maximum_response_length` and
`user_agent` are applied when a torrent starts. The last two travel in the tracker
`announce_network.Network` limits used by every HTTP announce and scrape.

## Peer, tracker client, socket, identity, DHT and web seed keys

These groups live in `session/peer_settings.zig` (`Connections`, `Sockets`),
`session/tracker_settings.zig` (`TrackerClient`), `session/identity_settings.zig`,
`dht/settings.zig` and `session/tuning_settings.zig` (`Peer`). Each field is saved and loaded
under its libtorrent name.

- Peer timeouts. `handshake_timeout`, `peer_timeout`, `request_timeout`, `piece_timeout` and
  `inactivity_timeout` each have their own field in `swarm_settings.PeerTimeouts`, so they no
  longer share the single peer budget. `peer_connect_timeout` now covers only the dial. A
  torrent that keeps the default `Start.peer_timeout_ms` takes the session values and
  subscribes to them through `swarm_settings.Live`, so changes reach running v1 downloads. An
  explicit per-torrent budget keeps the old single-budget behaviour. `handshake_timeout` also
  bounds the incoming listener handshake, live.
- Sockets. `net/socket_options.zig` applies SO_SNDBUF, SO_RCVBUF, TCP_NOTSENT_LOWAT and
  IP_TOS / IPV6_TCLASS to new outgoing v1 TCP peer sockets and to accepted TCP peers.
- Tracker client. `tracker_completion_timeout`, `tracker_receive_timeout`, `tracker_backoff`,
  `udp_tracker_token_expiry` and `announce_port` travel in `download.TrackerTuning` to every
  download lifecycle (v1, v2 and hybrid magnets, direct v2 discovery).
- Identity. `peer_fingerprint` prefixes peer ids generated through `seed.session_peer_id`, and
  `handshake_client_version` is sent as `v` in the extension handshake.
- DHT. `dht_max_fail_count`, `dht_restrict_routing_ips` and `dht_enforce_node_id` form the
  routing table `Policy`, and `dht_search_branching` bounds queries in flight per node search.
  A change restarts the node, as for the other `dht_*` keys.

## Peer dialing, queue cadence and announce admission

- Peer list. The v1 swarm's candidate pool (`session/peer_candidates.zig`) carries a fail
  counter and the time of the last failure per peer. It lives in slot memory
  (`Slot.peer_list`) and is copied in and out of the active workspace, so it persists across
  transfer retries and pause/resume like libtorrent's `peer_list` instead of being rebuilt
  from the discovered peers each round. New peers are merged in; a peer at `max_failcount`
  is skipped and its record reused when the list is full. Pausing trims the list to
  `max_paused_peerlist_size`.
- Dial rate. `session/dial_control.zig` holds the session-wide `connection_speed` token
  bucket (refilled per millisecond, one second of burst) and the live fail/reconnect policy;
  `torrent_connect_boost` grants each transfer round that many ungated dials first. All are
  in the `Dialing` group (`session/peer_settings.zig`) and apply live.
- Queue. `auto_manage_interval` paces queue management on the native tick; events (see the
  table) trigger it early. After each plan, `queue.assign_announces` walks the auto-managed
  active torrents in queue order and admits each to the DHT, trackers and LSD while
  `active_dht_limit`, `active_tracker_limit` and `active_lsd_limit` allow (-1 is
  unlimited).
- Trackers. `prefer_udp_trackers`, `max_concurrent_http_announces` and `allow_idna` form the
  `TrackerPolicy` group (`session/tracker_settings.zig`); the gate and IDNA flag travel in
  the HTTP client `Limits` of every announce.

ZigTorrent defaults for the timeout keys reproduce the previous engine constants (3 s peer
budget, 3 s tracker budget, 15 s UDP retransmit base, 2 DHT failures, 3 queries in flight),
so a session that never sets them behaves as before. The table lists each difference.

## Rate limits

`upload_rate_limit` and `download_rate_limit` use libtorrent units: bytes per second, 0 means
unlimited. They configure the global scope of `session/transfer_rates.zig`, the same bucket
as `set_rate_limits(0, ...)`, so `save_state` reports whichever was set last. A global limit
of 0 bytes/s set through `set_rate_limits` is saved as 1, since libtorrent has no
"blocked" value.

## Interop

`zig build test-libtorrent-settings` (`tests/reference/settings_libtorrent.cc`,
`src/settings_probe.zig`) checks these points:

1. libtorrent writes session params with non-default settings. Zig loads them and saves them
   again with every written key unchanged.
2. libtorrent reads the Zig state back, and every libtorrent-named key Zig wrote has the same
   value in libtorrent.
3. Zig writes its own non-default settings, and libtorrent reads them unchanged.

libtorrent 2.1.2 maps the name `announce_to_all_tiers` to its `announce_to_all_trackers`
enum value, and the reverse. Names round-trip exactly, but code that sets the enum in C++
writes the other name.

## All settings

| Setting | Type | libtorrent default | Status | Applied in | Notes |
| --- | --- | --- | --- | --- | --- |
| `active_checking` | int | `1` | supported | `session/check_queue.zig` | Live. Each allowed check has its own workspace, so none needs a free transfer slot |
| `active_dht_limit` | int | `88` | supported | `session/queue.zig`, `session/engine.zig` | Live. Auto-managed active torrents announce to the DHT in queue order up to the limit; the others are detached from the DHT |
| `active_downloads` | int | `3` | supported | `session/queue.zig via engine.zig manage_queue` | Live |
| `active_limit` | int | `500` | supported | `session/queue.zig via engine.zig manage_queue` | Live |
| `active_lsd_limit` | int | `60` | supported | `session/queue.zig`, `session/engine.zig` | Live. Torrents beyond the limit are unsubscribed from LSD and resubscribed when admitted |
| `active_seeds` | int | `5` | supported | `session/queue.zig via engine.zig manage_queue` | Live |
| `active_tracker_limit` | int | `1600` | partial | `session/queue.zig`, `tracker/announce_network.zig` | Live. Auto-managed active torrents beyond the limit stop announcing: seed announcers wait, download announces fail with `TrackerAnnounceLimited` (a tracker error, where libtorrent stays silent) |
| `aio_threads` | int | `10` | N/A |  | libtorrent thread pools; ZigTorrent schedules work on its own Io runtime |
| `alert_mask` | int | `1` | supported | `session/alerts.zig` | Live |
| `alert_queue_size` | int | `2000` | supported | `session/alerts.zig` | Live |
| `allow_i2p_mixed` | bool | `0` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `allow_idna` | bool | `0` | partial | `tracker/http_client.zig`, `tracker/announce_network.zig` | Tracker hostnames with an `xn--` label or non-ASCII bytes are refused (`IdnaHostnameRejected`) unless allowed. Web seed hostnames are not checked |
| `allow_multiple_connections_per_ip` | bool | `0` | supported | `engine.zig apply_tracker_settings` | Applied to torrents started after the change |
| `allow_multiple_connections_per_pid` | bool | `0` | N/A |  | Depends on libtorrent's per-process peer id scheme |
| `allow_partial_disk_writes` | bool | `1` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `allowed_enc_level` | int | `3` | supported | `net/mse/policy.zig via engine.zig apply_network` | Applied to torrents started after the change |
| `allowed_fast_set_size` | int | `5` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `always_send_user_agent` | bool | `0` | gap |  | Not wired |
| `announce_crypto_support` | bool | `1` | gap |  | Not wired |
| `announce_ip` | string | `""` | supported | `engine.zig apply_tracker_settings` | Applied to torrents started after the change |
| `announce_port` | int | `0` | partial | `tracker/download_lifecycle.zig` options | Overrides the port sent by download lifecycles; seed-only announcers keep the listen port; applied at torrent start |
| `announce_to_all_tiers` | bool | `0` | supported | `engine.zig apply_tracker_settings` | Keyed by name; libtorrent 2.1.2 swaps these two names against its enum values |
| `announce_to_all_trackers` | bool | `0` | supported | `engine.zig apply_tracker_settings` | Keyed by name; libtorrent 2.1.2 swaps these two names against its enum values |
| `anonymous_mode` | bool | `0` | gap |  | Client identity strings are fixed |
| `apply_filter_to_dht` | bool | `1` | supported | `engine.zig dht_start` | Live through a DHT restart |
| `apply_ip_filter_to_trackers` | bool | `1` | supported | `engine.zig apply_tracker_settings` | Applied to torrents started after the change |
| `auto_manage_interval` | int | `30` | partial | `session/engine.zig` | Live. With the native ticker, queue management runs every `auto_manage_interval` seconds and on events: queue or settings changes, auto-managed toggles, any torrent added, removed, paused, resumed, finished or failed, and while a start decision waits for an active slot (this keeps the idle-seed rotation running). Without a ticker every Engine call is an observation and plans the queue |
| `auto_manage_prefer_seeds` | bool | `0` | supported | `session/queue.zig via engine.zig manage_queue` | Live |
| `auto_manage_startup` | int | `60` | supported | `session/queue.zig via engine.zig manage_queue` | Live |
| `auto_scrape_interval` | int | `1800` | supported | `engine.zig apply_tracker_settings` | Applied to torrents started after the change |
| `auto_scrape_min_interval` | int | `300` | partial | `engine.zig apply_tracker_settings` | Floors the session scrape interval; explicit per-torrent scrape intervals are kept |
| `auto_sequential` | bool | `1` | gap |  | Not wired |
| `ban_web_seeds` | bool | `1` | partial | `webseed/catalog.zig` ban_corrupted | Disables web seeds that fail piece verification; applied at torrent start |
| `checking_mem_usage` | int | `256` | N/A |  | libtorrent checking buffer pool; the full check runs on its fixed startup workspace |
| `choking_algorithm` | int | `0` | supported | `session/swarm_settings.zig` Live, `session/choker.zig` reconfigure | Live: running torrents pick up session changes (v1 swarm, v2 swarm, custom-choked seeds); values clamped to 128 peers |
| `close_file_interval` | int | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `close_redundant_connections` | bool | `1` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `connect_seed_every_n_download` | int | `10` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `connection_speed` | int | `30` | partial | `session/dial_control.zig` | Live. A session-wide token bucket gates every v1 and v2 dial of a known peer; 0 stops them as in libtorrent. Hole punched dials and magnet metadata lookups are ungated |
| `connections_limit` | int | `200` | partial | `session/swarm_settings.zig` | Caps each torrent's peer count (libtorrent: session-wide); applied at torrent start |
| `connections_slack` | int | `10` | gap |  | Socket buffers and DSCP are fixed |
| `dht_aggressive_lookups` | bool | `1` | gap |  | `dht/lookup.zig` keeps `dht_search_branching` queries in flight and ends after the closest replies; the aggressive and non-aggressive termination rules are not separated |
| `dht_announce_interval` | int | `900` | supported | `dht/settings.zig, dht/server.zig; engine.zig restarts the node` | Live through a DHT restart |
| `dht_block_ratelimit` | int | `5` | supported | `dht/settings.zig, dht/server.zig; engine.zig restarts the node` | Live through a DHT restart |
| `dht_block_timeout` | int | `300` | supported | `dht/server_quota.zig` | A source over `dht_block_ratelimit` is ignored for this many seconds. A change restarts the node |
| `dht_bootstrap_nodes` | string | `dht.libtorrent.org:25401` | supported | `dht/settings.zig, dht/server.zig; engine.zig restarts the node` | Live through a DHT restart |
| `dht_enforce_node_id` | bool | `0` | partial | `dht/routing_table.zig` Policy | BEP 42 check for routing entries; ZigTorrent default true; live through a DHT restart |
| `dht_extended_routing_table` | bool | `1` | gap |  | DHT lookup and routing policy is fixed (dht/) |
| `dht_ignore_dark_internet` | bool | `1` | supported | `dht/server.zig` | Drops DHT packets from libtorrent's list of unrouted IPv4 class A networks. A change restarts the node |
| `dht_item_lifetime` | int | `0` | partial | `dht/item_store.zig` | 0 means never expire, as in libtorrent; ZigTorrent default is 7200 s, not 0 |
| `dht_max_dht_items` | int | `700` | partial | `dht/server.zig apply_settings` | Capped at 256 torrents and 64 items (fixed stores); larger values are refused |
| `dht_max_fail_count` | int | `20` | partial | `dht/routing_table.zig` Policy | Failures before a routing node is bad; ZigTorrent default 2, at most 255; live through a DHT restart |
| `dht_max_infohashes_sample_count` | int | `20` | partial | `dht/server_protocol.zig` | Clamped to 20 samples |
| `dht_max_peers` | int | `500` | partial | `dht/server_store.zig` | Clamped to 16 peers per info-hash |
| `dht_max_peers_reply` | int | `100` | supported | `dht/settings.zig, dht/server.zig; engine.zig restarts the node` | Live through a DHT restart |
| `dht_max_torrent_search_reply` | int | `20` | gap |  | DHT lookup and routing policy is fixed (dht/) |
| `dht_max_torrents` | int | `2000` | partial | `dht/server.zig apply_settings` | Capped at 256 torrents and 64 items (fixed stores); larger values are refused |
| `dht_prefer_verified_node_ids` | bool | `1` | supported | `dht/routing_table.zig` | A full bucket replaces a node without a BEP 42 verified id by a verified one. A change restarts the node |
| `dht_privacy_lookups` | bool | `0` | gap |  | Lookups send the full target to every node; the obfuscated-target intermediate queries are not implemented |
| `dht_read_only` | bool | `0` | supported | `dht/settings.zig, dht/server.zig; engine.zig restarts the node` | Live through a DHT restart |
| `dht_restrict_routing_ips` | bool | `1` | partial | `dht/routing_table.zig` Policy | One routing entry per IP; local and private addresses are exempt; live through a DHT restart |
| `dht_restrict_search_ips` | bool | `1` | gap |  | DHT lookup and routing policy is fixed (dht/) |
| `dht_sample_infohashes_interval` | int | `21600` | supported | `dht/settings.zig, dht/server.zig; engine.zig restarts the node` | Live through a DHT restart |
| `dht_search_branching` | int | `5` | partial | `dht/torrent_search.zig`, `dht/candidates.zig` | Queries in flight per node search; ZigTorrent default 3, at most 64; live through a DHT restart |
| `dht_upload_rate_limit` | int | `8000` | supported | `dht/settings.zig, dht/server.zig; engine.zig restarts the node` | Live through a DHT restart |
| `disable_hash_checks` | bool | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `disk_disable_copy_on_write` | bool | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `disk_io_read_mode` | int | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `disk_io_write_mode` | int | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `disk_write_mode` | int | `1` | N/A |  | Specific to libtorrent's mmap disk backend |
| `dont_count_slow_torrents` | bool | `1` | supported | `session/queue.zig via engine.zig manage_queue` | Live |
| `download_rate_limit` | int | `0` | supported | `engine.zig apply_global_rates / session/transfer_rates.zig` | Live, global scope; same bucket as set_rate_limits(0) |
| `enable_dht` | bool | `1` | supported | `dht/settings.zig, dht/server.zig; engine.zig restarts the node` | Live through a DHT restart |
| `enable_incoming_tcp` | bool | `1` | supported | `engine.zig listen_tcp / apply_transports` | Live: disabling stops the listener (EngineBusy while torrents run) |
| `enable_incoming_utp` | bool | `1` | supported | `engine.zig listen_tcp / apply_transports` | Live: disabling stops the listener (EngineBusy while torrents run) |
| `enable_ip_notifier` | bool | `1` | gap |  | Network monitoring and resolver caching are fixed |
| `enable_lsd` | bool | `1` | partial | `engine.zig autostart_lsd / apply_settings / load_state` | Live. Setting it to true (a false-to-true change, or a loaded state that names it) starts LSD on the automatic interfaces; false stops it. The default is true, but LSD is not started when the Engine opens, unlike libtorrent |
| `enable_natpmp` | bool | `1` | partial | `engine.zig port_mapping_desired / session/port_mapping.zig` | Live: a policy change restarts the mapping service. Defaults to false (`network_settings.zig`), libtorrent to true |
| `enable_outgoing_tcp` | bool | `1` | supported | `network_settings.zig validate_transfer` | Transfers needing a disabled transport are refused (TransportDisabled) |
| `enable_outgoing_utp` | bool | `1` | supported | `network_settings.zig validate_transfer` | Transfers needing a disabled transport are refused (TransportDisabled) |
| `enable_set_file_valid_data` | bool | `0` | N/A |  | Windows SetFileValidData privilege; not used |
| `enable_upnp` | bool | `1` | partial | `engine.zig port_mapping_desired / session/port_mapping.zig` | Live: a policy change restarts the mapping service. Defaults to false (`network_settings.zig`), libtorrent to true |
| `file_pool_size` | int | `40` | partial | `storage/files.zig` | Bounded by the startup file pool allocation |
| `handshake_client_version` | string | `""` | partial | `peer/extension.zig` encode_handshake | Sent as `v` in the extension handshake of v1 and v2 downloads and v1 seeds; empty omits `v`; at most 32 bytes; applied at torrent start |
| `handshake_timeout` | int | `10` | partial | `session/swarm.zig` Worker session, `session/incoming_listener.zig` | Measured from the established connection on v1 downloads and for the incoming handshake; ZigTorrent default 3 s (the peer budget), maximum 60 s; live |
| `hashing_threads` | int | `1` | N/A |  | libtorrent thread pools; ZigTorrent schedules work on its own Io runtime |
| `i2p_hostname` | string | `""` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `i2p_inbound_length` | int | `3` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `i2p_inbound_length_variance` | int | `0` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `i2p_inbound_quantity` | int | `3` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `i2p_outbound_length` | int | `3` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `i2p_outbound_length_variance` | int | `0` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `i2p_outbound_quantity` | int | `3` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `i2p_port` | int | `0` | supported | `session/i2p_peers.zig (SAM tunnel options)` | Used when the I2P session is created |
| `in_enc_policy` | int | `1` | supported | `net/mse/policy.zig via engine.zig apply_network` | Applied to torrents started after the change |
| `inactive_down_rate` | int | `2048` | supported | `session/queue.zig via engine.zig manage_queue` | Live |
| `inactive_up_rate` | int | `2048` | supported | `session/queue.zig via engine.zig manage_queue` | Live |
| `inactivity_timeout` | int | `600` | partial | `session/swarm.zig` check_inactivity | Drops v1 download peers that exchanged no payload for this long while neither side is interested; live |
| `incoming_starts_queued_torrents` | bool | `0` | gap |  | Queue does not limit announces per source; it runs on every observation |
| `initial_picker_threshold` | int | `4` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `listen_interfaces` | string | `0.0.0.0:6881,[::]:6881` | gap |  | Listening is explicit (listen_tcp); interface selection is owned by net/interfaces |
| `listen_queue_size` | int | `5` | gap |  | Listening is explicit (listen_tcp); interface selection is owned by net/interfaces |
| `listen_system_port_fallback` | bool | `1` | gap |  | Listening is explicit (listen_tcp); interface selection is owned by net/interfaces |
| `local_service_announce_interval` | int | `300` | supported | `lsd/policy.zig` | Live: the LSD registry re-announces each torrent at this cadence |
| `max_allowed_in_request_queue` | int | `2000` | partial | `session/upload_rates.zig` Queue.limit | Bounds each peer upload queue (v1 swarm, seeds); capped at 512; applied at torrent start |
| `max_concurrent_http_announces` | int | `50` | supported | `tracker/http_gate.zig` | Live. A session-wide gate bounds HTTP(S) announces in flight. Trackers that have not answered in the last 10 minutes share at most half of the places. An announce without a place after its timeout is tried again later and is not a failure of the tracker. The `stopped` of a removed or paused torrent does not take a place: at most 16 are sent at a time, or 64 on `close` or when more than 512 wait |
| `max_failcount` | int | `3` | partial | `session/peer_candidates.zig`, `session/dial_control.zig` | Live. The v1 swarm keeps a per-peer fail counter in its peer list; a peer at the limit is no longer dialed and its record can be reused. Only refused and unreachable dials count; proxied and relayed routes do not count, since the failure cannot be attributed to the peer. An explicit add (`connect_peer`, magnet `x.pe`, manual redial) clears the counter, as libtorrent's `connect_peer` connects at once |
| `max_http_recv_buffer_size` | int | `835584` | gap |  | Socket buffers and DSCP are fixed |
| `max_metadata_size` | int | `31457280` | partial | `peer/metadata.zig` | Bounded by the startup metadata allocation |
| `max_out_request_queue` | int | `500` | partial | `session/swarm.zig` apply_live | Live for v1 swarms; clamped to 2..2048 requests on v1 and v2; ZigTorrent defaults to 2000, limited by the `reqq` a peer announces or by 500 without one. A v2 peer less than 5 ms away queues at most 128. Beyond 64 a peer queues at most 0.5 s of its latest rate, a full queue is bounded by twice the fastest measured round trip, at least that round trip plus 50 ms (1.25 round trips plus 10 ms for 10 s after a deadline or stream request), and peers share the piece memory by wanted depth |
| `max_paused_peerlist_size` | int | `1000` | partial | `session/peer_candidates.zig`, `session/engine.zig` | The v1 peer list lives in slot memory and persists across retries and pause/resume, as libtorrent's peer_list. Pausing trims it to this size. The list holds at most 255 peers, so limits above 255 have no effect |
| `max_peer_recv_buffer_size` | int | `2097152` | gap |  | Socket buffers and DSCP are fixed |
| `max_peerlist_size` | int | `3000` | partial | `session/peer_candidates.zig` records_limit | Caps peers learned from PEX, trackers and DHT during a v1 transfer; bounded by the 255-entry pool; applied at torrent start |
| `max_pex_peers` | int | `50` | partial | `session/peer_candidates.zig` source_limit | Peers accepted from one PEX source on v1 downloads; bounded by 50; applied at torrent start |
| `max_piece_count` | int | `2097152` | gap |  | Not wired |
| `max_queued_disk_bytes` | int | `104857600` | N/A |  | No asynchronous disk write queue: verified blocks are written by the piece writer in place |
| `max_rejects` | int | `50` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `max_retry_port_bind` | int | `10` | gap |  | Listening is explicit (listen_tcp); interface selection is owned by net/interfaces |
| `max_suggest_pieces` | int | `16` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `max_web_seed_connections` | int | `3` | partial | `session/swarm.zig`, `session/v2_download.zig` | 0 disables web seeds; any other value runs one web seed at a time (single staging workspace); applied at torrent start |
| `max_webtorrent_offers` | int | `10` | gap |  | WebTorrent options are per-call (rtc_swarm), not session settings |
| `metadata_token_limit` | int | `2500000` | gap |  | Not wired |
| `min_announce_interval` | int | `300` | supported | `engine.zig apply_tracker_settings` | Applied to torrents started after the change |
| `min_reconnect_time` | int | `60` | partial | `session/peer_candidates.zig` | Live. A failed peer waits `fail_count * min_reconnect_time` before the next dial (libtorrent waits `(failcount + 1) *` after any disconnect). Clean disconnects redial at once because the swarm ends its own connections at epoch boundaries |
| `min_websocket_announce_interval` | int | `60` | gap |  | WebTorrent options are per-call (rtc_swarm), not session settings |
| `mixed_mode_algorithm` | int | `1` | gap |  | uTP constants are compile-time in net/utp (congestion.zig, connection.zig); runtime plumbing goes through the swarm |
| `mmap_file_size_cutoff` | int | `40` | N/A |  | Specific to libtorrent's mmap disk backend |
| `natpmp_gateway` | string | `""` | supported | `engine.zig port_mapping_desired / session/port_mapping.zig` | Live: a policy change restarts the mapping service |
| `natpmp_lease_duration` | int | `3600` | supported | `engine.zig port_mapping_desired / session/port_mapping.zig` | Live: a policy change restarts the mapping service |
| `no_atime_storage` | bool | `1` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `no_connect_privileged_ports` | bool | `0` | partial | `session/peer_candidates.zig` | Live. v1 swarm dials skip peers on ports below 1024 |
| `no_recheck_incomplete_resume` | bool | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `num_optimistic_unchoke_slots` | int | `0` | supported | `session/swarm_settings.zig` Live, `session/choker.zig` reconfigure | Live: running torrents pick up session changes (v1 swarm, v2 swarm, custom-choked seeds); values clamped to 128 peers |
| `num_outgoing_ports` | int | `0` | gap |  | Listening is explicit (listen_tcp); interface selection is owned by net/interfaces |
| `num_want` | int | `200` | supported | `engine.zig apply_tracker_settings` | Applied to torrents started after the change |
| `optimistic_disk_retry` | int | `600` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `optimistic_unchoke_interval` | int | `30` | supported | `session/swarm_settings.zig` Live, `session/choker.zig` reconfigure | Live: running torrents pick up session changes (v1 swarm, v2 swarm, custom-choked seeds); values clamped to 128 peers |
| `out_enc_policy` | int | `1` | supported | `net/mse/policy.zig via engine.zig apply_network` | Applied to torrents started after the change |
| `outgoing_interfaces` | string | `""` | gap |  | Listening is explicit (listen_tcp); interface selection is owned by net/interfaces |
| `outgoing_port` | int | `0` | gap |  | Listening is explicit (listen_tcp); interface selection is owned by net/interfaces |
| `peer_connect_timeout` | int | `15` | partial | `session/swarm_settings.zig, engine.zig session_start` | Dial budget of v1 downloads (the handshake, request and silence phases have their own keys); default 3 s instead of 15 s; maximum 60 s; applied at torrent start |
| `peer_dscp` | int | `1` | partial | `net/socket_options.zig` via `net/tcp_peer.zig`, `session/incoming_listener.zig` | IP_TOS / IPV6_TCLASS on new TCP peer sockets; uTP and web seed sockets are not marked |
| `peer_fingerprint` | string | `-LT2120-` | partial | `peer/peer_id.zig` fingerprinted, `seed.zig` session_peer_id | Prefix of the peer ids of v1 and v2 downloads, magnets and v1 seeds (truncated to 20 bytes); v2 seed sessions keep `-ZT0001-`; default `-ZT0001-`; applied at torrent start |
| `peer_timeout` | int | `120` | partial | `session/swarm.zig` silence deadline | Silence allowed while no request is outstanding on v1 downloads; ZigTorrent default 3 s, maximum 3600 s; live |
| `peer_turnover` | int | `4` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `peer_turnover_cutoff` | int | `90` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `peer_turnover_interval` | int | `300` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `piece_extent_affinity` | bool | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `piece_timeout` | int | `20` | partial | `session/swarm.zig` silence deadline | Silence allowed while requests are outstanding on v1 downloads; ZigTorrent default 3 s, maximum 3600 s; live |
| `predictive_piece_announce` | int | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `prefer_rc4` | bool | `0` | supported | `net/mse/policy.zig via engine.zig apply_network` | Applied to torrents started after the change |
| `prefer_udp_trackers` | bool | `1` | supported | `tracker/tiers.zig` | After the per-tier shuffle, a UDP tracker moves ahead of an HTTP tracker with the same host in its tier (seed announcer and download discovery). Applied when the tracker list is ordered |
| `prioritize_partial_pieces` | bool | `0` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `proxy_hostname` | string | `""` | supported | `engine.zig apply_settings / net/proxy` | Refused while torrents run |
| `proxy_hostnames` | bool | `1` | supported | `engine.zig apply_settings / net/proxy` | Refused while torrents run |
| `proxy_password` | string | `""` | supported | `engine.zig apply_settings / net/proxy` | Refused while torrents run |
| `proxy_peer_connections` | bool | `1` | supported | `engine.zig apply_settings / net/proxy` | Refused while torrents run |
| `proxy_port` | int | `0` | supported | `engine.zig apply_settings / net/proxy` | Refused while torrents run |
| `proxy_send_host_in_connect` | bool | `0` | gap |  | Proxy wire options are fixed |
| `proxy_tracker_connections` | bool | `1` | supported | `engine.zig apply_settings / net/proxy` | Refused while torrents run |
| `proxy_type` | int | `0` | partial | `network_settings.zig proxy_kind_from` | No i2p_proxy type (6) |
| `proxy_username` | string | `""` | supported | `engine.zig apply_settings / net/proxy` | Refused while torrents run |
| `rate_choker_initial_threshold` | int | `1024` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `rate_limit_ip_overhead` | bool | `1` | gap |  | Socket buffers and DSCP are fixed |
| `read_cache_line_size` | int | `32` | N/A |  | No effect in libtorrent 2.x (kept for compatibility) |
| `recv_socket_buffer_size` | int | `0` | partial | `net/socket_options.zig` via `net/tcp_peer.zig`, `session/incoming_listener.zig` | SO_RCVBUF on new outgoing v1 TCP peer sockets and accepted TCP peers; 0 keeps the OS default; not applied to uTP |
| `report_redundant_bytes` | bool | `1` | gap |  | Same as `report_true_downloaded` |
| `report_true_downloaded` | bool | `0` | gap |  | Announces report verified payload bytes from the transfer counters; separating wasted and protocol bytes needs per-source counters in `tracker/download_accounting.zig` |
| `report_web_seed_downloads` | bool | `1` | gap |  | Web seed bytes are not counted apart from peer bytes |
| `request_queue_time` | int | `3` | supported | `session/swarm.zig` apply_live | Live for v1 swarms; v2 peers take the current value when they connect |
| `request_timeout` | int | `60` | partial | `session/swarm.zig` request expiry | Per-request expiry on v1 downloads; an expired request drops the peer instead of re-requesting the block; ZigTorrent default 3 s, maximum 3600 s; live |
| `resolver_cache_timeout` | int | `1200` | gap |  | Network monitoring and resolver caching are fixed |
| `seed_choking_algorithm` | int | `0` | supported | `session/swarm_settings.zig` Live, `session/choker.zig` reconfigure | Live: running torrents pick up session changes (v1 swarm, v2 swarm, custom-choked seeds); values clamped to 128 peers |
| `seed_time_limit` | int | `86400` | supported | `session/queue.zig via engine.zig manage_queue` | Live. A seed past it keeps seeding and ranks after the seeds below their limits; `-1` turns it off |
| `seed_time_ratio_limit` | int | `700` | supported | `session/queue.zig via engine.zig manage_queue` | Live. A seed past it keeps seeding and ranks after the seeds below their limits; `-1` turns it off |
| `seeding_outgoing_connections` | bool | `1` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `seeding_piece_quota` | int | `20` | supported | `session/swarm_settings.zig` Live, `session/choker.zig` reconfigure | Live: running torrents pick up session changes (v1 swarm, v2 swarm, custom-choked seeds); values clamped to 128 peers |
| `send_buffer_low_watermark` | int | `10240` | N/A |  | Uploads write each block straight from the piece read to the socket; there is no user-space send buffer to bound. The kernel buffer is `send_socket_buffer_size` |
| `send_buffer_watermark` | int | `512000` | N/A |  | Same as `send_buffer_low_watermark` |
| `send_buffer_watermark_factor` | int | `50` | N/A |  | Same as `send_buffer_low_watermark` |
| `send_not_sent_low_watermark` | int | `16384` | partial | `net/socket_options.zig` via `net/tcp_peer.zig`, `session/incoming_listener.zig` | TCP_NOTSENT_LOWAT on new TCP peer sockets (Linux and macOS); 0 leaves it unset |
| `send_redundant_have` | bool | `1` | supported | `session/swarm.zig` apply_live | Live for v1 swarms; v2 peers take the current value when they connect |
| `send_socket_buffer_size` | int | `0` | partial | `net/socket_options.zig` via `net/tcp_peer.zig`, `session/incoming_listener.zig` | SO_SNDBUF on new outgoing v1 TCP peer sockets and accepted TCP peers; 0 keeps the OS default; not applied to uTP |
| `share_mode_target` | int | `3` | partial | `engine.zig session_share_mode` | Applied to share-mode torrents started after the change |
| `share_ratio_limit` | int | `200` | supported | `session/queue.zig via engine.zig manage_queue` | Live. A seed past it keeps seeding and ranks after the seeds below their limits; `-1` turns it off |
| `smooth_connects` | bool | `1` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `socks5_udp_send_local_ep` | bool | `0` | gap |  | Proxy wire options are fixed |
| `ssrf_mitigation` | bool | `1` | partial | `tracker/ssrf.zig`, `engine.zig tracker_limits` | HTTP trackers on loopback, private, link-local, CGNAT or unique-local addresses must use a path ending in `/announce`; tracker URLs received from peers (lt_tex) on such hosts are dropped. Web seeds and `xs=` sources on those addresses are refused unless added by the user or `allow_local_web_seeds` (ZigTorrent key, default `0`) is set; applied to torrents started after the change |
| `stop_tracker_timeout` | int | `5` | partial | `engine.zig apply_tracker_settings` | Default 1 s instead of 5 s; maximum 60 s. `close` waits for all `stopped` messages together: 1 s without an answer, 3 s in total, or this value where it is longer |
| `strict_end_game_mode` | bool | `1` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `suggest_mode` | int | `0` | gap |  | Disk and cache behaviour is fixed (storage/) |
| `support_merkle_torrents` | bool | `0` | gap |  | Not wired |
| `support_share_mode` | bool | `1` | N/A |  | Share mode is always available |
| `tick_interval` | int | `500` | N/A |  | libtorrent internal event-loop tick; ZigTorrent has no global tick |
| `torrent_connect_boost` | int | `30` | partial | `session/dial_control.zig` | The first N dials of each v1 or v2 transfer round bypass `connection_speed`. Read when the transfer starts |
| `tracker_backoff` | int | `250` | partial | `tracker/schedule.zig` scaled_backoff_delay_ms | Scales the 15 s doubling retry curve by tracker_backoff/250, minimum 1 s; applied at torrent start |
| `tracker_completion_timeout` | int | `30` | partial | `tracker/download_lifecycle.zig` via `engine.zig apply_tracker_settings` | Announce and scrape budget of download lifecycles when the torrent keeps the default source timeout; ZigTorrent default 3 s, maximum 60 s; applied at torrent start |
| `tracker_maximum_response_length` | int | `1048576` | partial | `tracker/http_client.zig` Limits, `tracker/http_framing.zig` | HTTP tracker body limit; effectively capped by the 64 KiB response buffer; applied at torrent start |
| `tracker_receive_timeout` | int | `10` | partial | `tracker/udp_client.zig` Timing | Base of the doubling UDP tracker retransmit interval; ZigTorrent default 15 s (BEP 15), maximum 60 s; HTTP trackers use the completion budget; applied at torrent start |
| `udp_tracker_token_expiry` | int | `60` | partial | `tracker/udp_client.zig` Timing | UDP connection id lifetime of download lifecycles; applied at torrent start |
| `unchoke_interval` | int | `15` | supported | `session/swarm_settings.zig` Live, `session/choker.zig` reconfigure | Live: running torrents pick up session changes (v1 swarm, v2 swarm, custom-choked seeds); values clamped to 128 peers |
| `unchoke_slots_limit` | int | `8` | partial | `session/swarm_settings.zig` Live, `session/choker.zig` reconfigure | Live: running torrents pick up session changes (v1 swarm, v2 swarm, custom-choked seeds); values clamped to 128 peers; a change reruns the unchoke round immediately. The limit applies per torrent; libtorrent applies it across the session |
| `upload_rate_limit` | int | `0` | supported | `engine.zig apply_global_rates / session/transfer_rates.zig` | Live, global scope; same bucket as set_rate_limits(0) |
| `upnp_ignore_nonrouters` | bool | `0` | gap |  | Network monitoring and resolver caching are fixed |
| `upnp_lease_duration` | int | `3600` | supported | `engine.zig port_mapping_desired / session/port_mapping.zig` | Live: a policy change restarts the mapping service |
| `urlseed_max_request_bytes` | int | `16777216` | gap |  | Same as `urlseed_pipeline_size`: a request covers exactly one piece, so requests cannot be split or merged |
| `urlseed_pipeline_size` | int | `5` | gap |  | The web seed worker issues one ranged GET per piece through one staged piece buffer; pipelining needs several stages per source |
| `urlseed_timeout` | int | `20` | partial | `session/webseed_sources.zig`, `session/swarm.zig` WebseedWorker | Per-piece web seed fetch budget; ZigTorrent default 3 s, maximum 60 s; applied at torrent start |
| `urlseed_wait_retry` | int | `30` | partial | `webseed/catalog.zig` set_wait_retry | Initial retry delay of failed BEP 17 http seeds; URL seeds are banned or kept per `ban_web_seeds`; applied at torrent start |
| `use_dht_as_fallback` | bool | `0` | gap |  | DHT lookup and routing policy is fixed (dht/) |
| `use_parole_mode` | bool | `1` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `user_agent` | string | `libtorrent/2.1.2.0` | partial | `tracker/http_client.zig` Limits | Sent to HTTP trackers (empty omits the header); default `ZigTorrent`; web seed requests send no User-Agent; applied at torrent start |
| `utp_connect_timeout` | int | `3000` | partial | `net/utp/connection.zig` start_client | Initial SYN RTO, doubled per timeout as in libtorrent; ZigTorrent default 1000 ms (libtorrent 3000); new connections |
| `utp_cwnd_reduce_timer` | int | `100` | partial | `net/utp/congestion.zig` reduce_interval_us | Live; minimum spacing between two loss reductions (combined with RTT and utp_min_timeout) |
| `utp_fin_resends` | int | `2` | partial | `net/utp/connection.zig` Tuning | Live; range 1..7, ZigTorrent default 7 (libtorrent 2) |
| `utp_gain_factor` | int | `3000` | supported | `net/utp/congestion.zig` Tuning via `connection.TuningSource` | Live |
| `utp_loss_multiplier` | int | `50` | supported | `net/utp/congestion.zig` Tuning via `connection.TuningSource` | Live; window scale on a non-timeout loss |
| `utp_min_timeout` | int | `500` | supported | `net/utp/congestion.zig` Tuning via `connection.TuningSource` | Live; minimum RTO |
| `utp_num_resends` | int | `3` | partial | `net/utp/connection.zig` Tuning | Live; range 1..7, ZigTorrent default 7 (libtorrent 3) |
| `utp_syn_resends` | int | `2` | partial | `net/utp/connection.zig` Tuning | Live; range 1..7, ZigTorrent default 7 (libtorrent 2) |
| `utp_target_delay` | int | `100` | supported | `net/utp/congestion.zig` Tuning via `connection.TuningSource` | Live: every uTP stream re-reads the session tuning |
| `validate_https_trackers` | bool | `1` | gap |  | HTTPS trackers always verify the chain and host against the supplied trust bundle (`tls/client.zig`); a no-verify mode needs a leaf-key-only path in the TLS 1.3 client |
| `volatile_read_cache` | bool | `0` | N/A |  | No effect in libtorrent 2.x (kept for compatibility) |
| `web_seed_name_lookup_retry` | int | `1800` | partial | `webseed/catalog.zig` | A failed host lookup defers that web seed for this many seconds. Applies to the HTTP seed path the v1 swarm uses |
| `webtorrent_connection_timeout` | int | `120` | gap |  | WebTorrent options are per-call (rtc_swarm), not session settings |
| `webtorrent_stun_server` | string | `stun.l.google.com:19302` | gap |  | WebTorrent options are per-call (rtc_swarm), not session settings |
| `whole_pieces_threshold` | int | `20` | gap |  | Swarm and peer internals use fixed constants (session/swarm.zig, peer/); needs swarm plumbing |
| `write_cache_line_size` | int | `16` | N/A |  | No effect in libtorrent 2.x (kept for compatibility) |
