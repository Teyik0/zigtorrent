# Alert coverage against libtorrent 2.1.2

Reference: `alert_types.hpp` of libtorrent-rasterbar 2.1.2. ZigTorrent alert kinds live in
`src/session/alerts.zig` (`Kind`); the wire format is `src/bindings/alerts.zig`, the SDK
decoder `sdk/src/alerts_codec.ts`.

ZigTorrent has 65 alert kinds (50 before this change). Kinds are numbered up to 127; the
`alerts_dropped` record carries the lost kinds as a 128-bit mask (low word at offset 40, high
word at offset 48), and the SDK decodes both words. The queue is a fixed ring of
`capacity_max` (4,096) records sized by `alert_queue_size` (default 2,000). Alerts posted
while the ring is full are dropped and counted; the next `pop_alerts` appends one
`alerts_dropped` alert with the dropped count and the kinds that were lost, like
libtorrent's `alerts_dropped_alert`. Every post, masked or not, increments a per-kind
total that feeds the session counters.

How an alert is posted:

- **source**: posted by the code that performs the event, on the thread where it
  happens (peer threads, tracker tasks, storage writers, Engine API calls).
- **derived**: posted by `alerts.Watch` / `alerts.SessionWatch` when the Engine observes
  a state change. The Engine observes on every API call that reads state (`pop_alerts`,
  `torrent_status`, `session_stats`, `post_torrent_updates` and similar), so the
  timestamp is the observation time, not the event time.
- **requested**: posted because the caller asked (`post_torrent_updates`,
  `post_session_stats`, `post_dht_stats`, `read_piece`). These ignore the alert mask, as
  libtorrent's `session_stats_alert` and `dht_stats_alert` have an empty category.

Status values: **supported**, **n/a** (no matching behaviour in ZigTorrent, with the
reason), **gap** (the behaviour exists but no alert is posted yet).

## Torrent lifecycle

| libtorrent alert | ZigTorrent kind | Status | Notes |
| --- | --- | --- | --- |
| `add_torrent_alert` | `add_torrent` | supported | source, for every add path (`start`, `start_v2`, `start_seed`, magnets, `.torrent` bytes, `defer_storage`), with the error name when the add fails. Always posted, whatever the alert mask, as libtorrent documents. Apps can rely on it as the single "torrent exists" event; `metadata_received` stays specific to magnets, as in libtorrent |
| `torrent_added_alert` | `add_torrent` | n/a | Deprecated in libtorrent; `add_torrent_alert` replaces it |
| `torrent_removed_alert` | `torrent_removed` | supported | source (Engine `remove`) |
| `torrent_paused_alert` | `torrent_paused` | supported | source (Engine `pause`) |
| `torrent_resumed_alert` | `torrent_resumed` | supported | source (Engine `resume_transfer`) |
| `torrent_finished_alert` | `torrent_finished` | supported | derived from the completion state |
| `state_changed_alert` | `state_changed` | supported | derived: the torrent state is computed from the transfer phase, metadata and mode |
| `torrent_checked_alert` | `torrent_checked` | supported | source (check queue completion) |
| `torrent_error_alert` | `torrent_error` | supported | source when the transfer job fails (`Slot.run`); derived for listener and file policy failures |
| `file_error_alert` | `file_error` | supported | source when the job fails with a storage error; derived otherwise |
| `metadata_received_alert` | `metadata_received` | supported | derived when metadata becomes ready |
| `metadata_failed_alert` | `metadata_failed` | supported | source when the job fails before metadata is ready |
| `state_update_alert` | `state_update` | supported | requested by `post_torrent_updates`: one alert per torrent whose status changed since the previous call, each carrying a compact status (state, flags, progress, rates, peers, seeds, queue position, totals). libtorrent packs all statuses in one alert |
| `torrent_need_cert_alert` | `torrent_need_cert` | supported | source when an SSL torrent starts without a certificate |
| `torrent_deleted_alert` | – | n/a | `remove` never deletes files; there is no `delete_files` option |
| `torrent_delete_failed_alert` | – | n/a | Same as above |
| `torrent_conflict_alert` | – | gap | A hybrid add whose second infohash belongs to another torrent is rejected with an error before a handle exists; libtorrent posts the alert for a live torrent whose metadata reveals the conflict, which ZigTorrent does not detect after the add |
| `fastresume_rejected_alert` | `fastresume_rejected` | supported | source, in the add path when the resume data is rejected (`InvalidResumeData`, `InvalidResumeBitfield`, `ResumeInfoHashMismatch`, `InvalidResumeFormat`, `ResumeBitfieldRequiresResume`), with the error name. The add then fails (libtorrent keeps the torrent and rechecks) |
| `trackerid_alert` | `trackerid` | supported | source, after `tracker_reply` when the response carries a tracker id; tracker index and URL. The id itself is echoed on later announces and readable from the tracker board |
| `oversized_file_alert` | – | n/a | Storage does not detect files larger than the torrent declares |

## Pieces, files and storage

| libtorrent alert | ZigTorrent kind | Status | Notes |
| --- | --- | --- | --- |
| `piece_finished_alert` | `piece_finished` | supported | source: `Live.mark_downloaded` in the v1 swarm, the v2 swarm and the TCP fallback paths. Pieces confirmed by checking stay silent, like libtorrent |
| `hash_failed_alert` | `hash_failed` | supported | source (swarm hash check) |
| `file_completed_alert` | `file_completed` | supported | source: posted by `Live.mark_downloaded` when the last piece of a file arrives, at most once per file. Files beyond the 4,096th are not tracked |
| `read_piece_alert` | `read_piece` | supported | requested (`read_piece`, piece deadlines with `alert_when_available`) |
| `file_renamed_alert` | `file_renamed` | supported | source (Engine `rename_file`); carries the file index, not the new name |
| `file_rename_failed_alert` | `file_rename_failed` | supported | source; file index and error |
| `storage_moved_alert` | `storage_moved` | supported | source (Engine `move_storage`); the paths are not carried |
| `storage_moved_failed_alert` | `storage_moved_failed` | supported | source; error only |
| `file_prio_alert` | `file_prio` | supported | source when `set_file_priorities` is accepted or rejected (libtorrent posts it after the disk thread applies the priorities) |
| `save_resume_data_alert` | `save_resume_data` | supported | source; carries the length, the bytes go to the caller's buffer |
| `save_resume_data_failed_alert` | `save_resume_data_failed` | supported | source |
| `cache_flushed_alert` | – | n/a | There is no disk cache and no `flush_cache` call |
| `mmap_cache_alert` | – | n/a | No mmap cache |
| `block_finished_alert` | `block_finished` | supported | source (v1 swarm), when a received block is written; piece, block index and peer endpoint |
| `block_downloading_alert` | `block_downloading` | supported | source (v1 swarm), for each block request sent |
| `block_timeout_alert` | `block_timeout` | supported | source (v1 swarm), for each pending request whose deadline passed, before the peer is dropped |
| `block_uploaded_alert` | – | gap | Seeding sends blocks without alerts |
| `unwanted_block_alert` | `unwanted_block` | supported | source (v1 swarm), when the picker reports a block nobody requested |
| `request_dropped_alert` | – | gap | Rejected requests are handled without alerts |
| `file_progress_alert` | – | gap | `file_progress` answers synchronously |
| `piece_info_alert` | – | gap | `download_queue` answers synchronously |
| `piece_availability_alert` | – | gap | `piece_availability` answers synchronously |
| `file_priorities_alert` | – | gap | `file_policy` answers synchronously |
| `file_status_alert` | – | gap | No asynchronous file status call |

## Peers

| libtorrent alert | ZigTorrent kind | Status | Notes |
| --- | --- | --- | --- |
| `peer_connect_alert` | `peer_connect` | supported | source (`peer_stats.Table.connect`) |
| `peer_disconnected_alert` | `peer_disconnected` | supported | source; carries the error name |
| `peer_error_alert` | `peer_error` | supported | source; posted after `peer_disconnected` when the disconnect reason is an error other than `EndOfStream` or `Canceled` |
| `peer_ban_alert` | `peer_ban` | supported | source |
| `peer_blocked_alert` | `peer_blocked` | supported | source for individual peers; derived aggregate counts for IP and port filter denials |
| `peer_snubbed_alert` | `peer_snubbed` | supported | source: posted when a peer update sets the snubbed flag |
| `peer_unsnubbed_alert` | `peer_unsnubbed` | supported | source: posted when the snubbed flag clears |
| `lsd_peer_alert` | `lsd_peer` | supported | source, after an LSD peer is accepted for the torrent |
| `invalid_request_alert` | – | gap | Invalid requests close the connection without an alert |
| `incoming_connection_alert` | `incoming_connection` | supported | source, for every TCP connection the shared listener accepts, before the handshake; endpoint and socket type. uTP accepts are not alerted |
| `peer_info_alert` | – | gap | `peer_info` answers synchronously |
| `ip_ban_alert` | – | gap | Bans go through `peer_ban` |

## Trackers

| libtorrent alert | ZigTorrent kind | Status | Notes |
| --- | --- | --- | --- |
| `tracker_announce_alert` | `tracker_announce` | supported | source, before each announce; carries the event (`none`, `completed`, `started`, `stopped`) and the tracker URL |
| `tracker_reply_alert` | `tracker_reply` | supported | source, one alert per tracker URL: tracker index and URL, `num_peers`, seeds, leechers, interval. Derived from counters only when the direct path is not wired |
| `tracker_error_alert` | `tracker_error` | supported | source, per URL: error code, the tracker's failure message, failure count, last seeds, leechers and interval |
| `tracker_warning_alert` | `tracker_warning` | supported | source, per URL, with the warning message |
| `scrape_reply_alert` | `scrape_reply` | supported | source |
| `scrape_failed_alert` | `scrape_failed` | supported | source |
| `dht_reply_alert` | `dht_reply` | supported | derived from the DHT announce counters |
| `tracker_list_alert` | – | gap | `trackers` answers synchronously |

## DHT

| libtorrent alert | ZigTorrent kind | Status | Notes |
| --- | --- | --- | --- |
| `dht_bootstrap_alert` | `dht_bootstrap` | supported | derived when the first contacts appear |
| `dht_stats_alert` | `dht_stats` | supported | requested by `post_dht_stats`: IPv4 and IPv6 routing nodes, active searches, tracked torrents, messages and bytes in and out. libtorrent's per-bucket routing table and active lookup list are not carried |
| `dht_announce_alert` | – | gap | Incoming `announce_peer` is served in `dht/server_protocol.zig` without an alert; the DHT server has no sink into the session queue |
| `dht_get_peers_alert` | – | gap | Same as `dht_announce_alert` |
| `dht_outgoing_get_peers_alert` | – | gap | Outgoing lookups are counted, not alerted |
| `dht_error_alert` | – | gap | DHT listener failures surface as `listen_failed` and in `dht_snapshot` |
| `dht_immutable_item_alert` | `dht_immutable_item` | supported | source, the first time `dht_operation_poll` returns a `get_item` result without a sequence number; carries the value length. The target and value stay in the poll result |
| `dht_mutable_item_alert` | `dht_mutable_item` | supported | Same, for a result with a sequence number; carries the sequence and value length |
| `dht_put_alert` | `dht_put` | supported | source, the first time `dht_operation_poll` returns a `put_item` result; carries the acknowledgement count |
| `dht_sample_infohashes_alert` | – | gap | BEP 51 results come from `dht_operation_poll` |
| `dht_get_peers_reply_alert` | – | gap | Lookup replies are not alerted |
| `dht_live_nodes_alert` | – | gap | `dht_snapshot` exposes contacts synchronously |
| `dht_direct_response_alert` | – | n/a | No `dht_direct_request` API |
| `dht_log_alert` | – | n/a | No log text is produced |
| `dht_pkt_alert` | – | n/a | No packet logging |

## Session and network

| libtorrent alert | ZigTorrent kind | Status | Notes |
| --- | --- | --- | --- |
| `session_stats_alert` | `session_stats` | supported | requested by `post_session_stats`: a snapshot of the 42 session counters. Up to 8 snapshots wait in the queue; more are dropped and reported by `alerts_dropped` |
| `session_stats_header_alert` | – | n/a | Counter names are fixed in the SDK (`session_counters`) and in `SessionStats` |
| `stats_alert` | `stats` | supported | derived once per second per torrent |
| `performance_alert` | `performance` | supported | source for the request queue limit; derived for rate limit saturation |
| `alerts_dropped_alert` | `alerts_dropped` | supported | appended by `pop_alerts` after drops |
| `listen_succeeded_alert` | `listen_succeeded` | supported | source, one per socket: the shared TCP listener and the uTP socket each post their own with the socket type and bound endpoint |
| `listen_failed_alert` | `listen_failed` | supported | source for listen calls; derived for later listener failures |
| `external_ip_alert` | `external_ip` | supported | derived from the external address votes |
| `portmap_alert` | `portmap` | supported | derived from the NAT-PMP, PCP and UPnP snapshots |
| `portmap_error_alert` | `portmap_error` | supported | derived |
| `portmap_log_alert` | – | n/a | No log text is produced |
| `udp_error_alert` | `udp_error` | supported | derived when the shared uTP socket counts new network errors (`UdpNetworkError`); no endpoint |
| `i2p_alert` | `i2p` | supported | derived from the I2P SAM service failure, with its error name, once per distinct failure |
| `socks5_alert` | `socks5` | supported | derived from the shared SOCKS5 UDP associate failure (`ProxyUdpAssociateFailed`), once per distinct failure |
| `lsd_error_alert` | `lsd_error` | supported | derived from the LSD service failure, once per distinct failure |
| `session_error_alert` | – | gap | Session-level errors return from the failing call; no background session error path exists to alert from |
| `url_seed_alert` | `url_seed` | supported | source, when a web seed fetch fails in the v1 swarm; web seed index and error name |
| `anonymous_mode_alert` | – | n/a | No anonymous mode setting |
| `incoming_request_alert` | – | gap | Incoming piece requests are served without alerts |
| `log_alert` | – | n/a | No log text is produced |
| `torrent_log_alert` | – | n/a | No log text and no `torrent_log` mask consumer |
| `peer_log_alert` | – | n/a | No log text and no `peer_log` mask consumer |
| `picker_log_alert` | – | n/a | Same |

## Session counters

`session_stats` and the `session_stats` alert carry 42 counters (25 before). The 17 new
ones use libtorrent names: `ses.num_piece_passed`, `ses.num_piece_failed`,
`peer.num_banned_peers`, `peer.disconnected_peers`, `ses.num_have_pieces`,
`ses.num_total_pieces_added`, `peer.num_ssl_peers`, `peer.num_i2p_peers`,
`peer.num_peers_down_interested`, `peer.num_peers_up_interested`,
`peer.num_peers_up_unchoked`, `peer.num_peers_down_unchoked`, `dht.dht_torrents`,
`dht.dht_messages_in`, `dht.dht_messages_out`, `dht.dht_bytes_in`, `dht.dht_bytes_out`.
The piece, ban and disconnect counts come from the per-kind alert totals, so they count
events even when the alert mask filters the alert out. libtorrent has about 300 metrics;
the disk, uTP, socket size and per-message metrics are not collected.

The tracker URL and message are resolved from the torrent's tracker board when the
batch is encoded, by tracker index; a tracker list replaced between the post and the pop
can make the URL refer to the new entry at that index.

`Queue.post`, `Queue.post_requested` and `Sink.post` are thread-safe and allocation-free.
`Engine.post_torrent_updates`, `post_session_stats` and `post_dht_stats` take only the
Engine, allocate nothing and run the same observation as the other Engine calls, so a
native engine tick on the Engine's thread can call them without a JavaScript round trip.
