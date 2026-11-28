# zigtorrent SDK checkpoint 2026-11-18c

**Tarball:** `zigtorrent-sdk-20261118c-ced3ae5-dirty-8d52458.tgz`. It is read-only and will not be overwritten. The previous checkpoints are left in place.

- **SHA-256:** `5053aaff0689891cfa678decfef78183f8e07bd066e3c683373c74ad8c9dada1`
- **Size:** 12.8 MB packed. It contains five ReleaseSafe native builds, with the same layout and loader as checkpoint 18b.
- **Checked on darwin-arm64:** the tarball installs, then an Engine is created and closed with `transfers_max: 256`, under Bun 1.4.4 and Node v24.4.0. Only darwin-arm64 has been run; the Linux and Windows builds were still checked statically only.

## Tests passed on this tree

- Formatting and build: `zig fmt --check`, install
- Zig suites: test-unit, test-integration, test-simulation
- SDK suites: test-sdk-unit, test-session-features-sdk, test-readonly-dht-sdk
- Transport suites: test-rtc-transfer, test-utp, test-utp-swarm-network, and the uTP fuzz gate (8 targets, 20K iterations each)
- v2 suites: test-v2-seed, test-v2-download, test-v2-magnet, test-v2-storage, test-v2-network
- libtorrent 2.1.2 interop: mse, ip-filter, holepunch, resume (now also libtorrent reading resume files the Engine wrote, for hybrid and v2), ssl, settings
- Also: the test reachability check and `bun run check`

Not run: `test-v2-utp-sdk-reference`, because its libtorrent driver is not installed on the build machine.

## Changes since checkpoint 18b

### Changes in behaviour

- **Queued downloads hold no workspace.** Adding more downloads than `active_transfers_max` now queues the extra ones instead of failing with `ActiveTransfersExhausted`. A queued download is loaded paused and counted in `num_queued_download_torrents`. Downloads start in load order as workspaces free up, and give their workspace back when paused, stopped, removed, completed or failed.
  - Tested with 600 loaded downloads and 8 workspaces, rotating until all complete.
  - Two cases still keep their workspace:
    - a `seed_after_download` torrent after it switches to seeding;
    - a torrent with dynamic file selection while its incoming seed is active.
- **`peer_info` returns more peers.** It can now return up to 510 peers per torrent, sized `seed_peers_max + 64` (it was 64).
- **The session `connections_limit` now limits downloads too, and changes take effect immediately.**
  - Downloads reserve from the session connection budget before dialing; when the budget is full they wait and retry.
  - A change to `connections_limit` applies immediately to the session budget. The per-torrent limit is still set when the torrent launches.
- **Choking and request-queue settings apply live** to running torrents:
  - `choking_algorithm`, `seed_choking_algorithm`, `unchoke_slots_limit`
  - `num_optimistic_unchoke_slots`, `unchoke_interval`, `optimistic_unchoke_interval`
  - `seeding_piece_quota`, `request_queue_time`, `send_redundant_have`, `max_out_request_queue`
- **Resume files are now applied on load:**
  - `max_connections`, `max_uploads`
  - `disable_dht`, `disable_lsd`, `disable_pex` (`disable_pex` affects v1 only)
  - `banned_peers`: these peers are refused with `PeerBanned` when they come from resume data, LSD, the DHT or `connect_peer`.
- **Resume files are now written from live state:** `trees` for v2 and hybrid torrents is built from the torrent itself, and `save_path` uses libtorrent's meaning, the parent of the content folder.
- **BEP 47 file attributes:** executable bits and symlinks are applied when a v1 download completes. Without a file selection, pad files are no longer written to disk.

### New or wider APIs

All of these are additions; nothing existing changes shape.

- **Types:** `RtcOptions`, `RtcSnapshot` and `RtcTurnServer` are now exported from the package index.
- **`MoveStorageFlags`:**
  - `"reset_save_path"` changes the save path without moving files, then re-checks them.
  - `"reset_save_path_unchecked"` changes the save path only.
- **`rename_file`:** now works on single-file torrents.
- **New optional `SessionSettings`:**
  - `utp_target_delay`, `utp_gain_factor`, `utp_min_timeout`, `utp_loss_multiplier`
  - `utp_cwnd_reduce_timer`, `utp_syn_resends`, `utp_fin_resends`, `utp_num_resends`, `utp_connect_timeout`
  - `max_allowed_in_request_queue`, `tracker_maximum_response_length`, `urlseed_timeout`, `user_agent`

  Settings coverage is now 98 of 228 libtorrent names. Every name and its status is listed in `docs/settings-coverage.md`.
- **v2 and hybrid starts accept per-torrent swarm tuning,** the same options as v1. They are no longer refused with `SwarmOptionsUnsupportedFormat`.

### Capacities

| Area | Before | Now |
|---|---|---|
| LSD | 16 torrents | every loaded torrent; up to 20 hashes per packet, about 50 torrents per interface every 5 minutes |
| RTC | 16 torrents | `max(16, active_transfers_max)` |
| SSL | 8 torrents | the number of loaded torrents |

The full table is in `docs/capacity.md`.

### Protocol (BEP 52 and related)

- **Hybrid seeds and auto-seeds announce both swarms to trackers:** the v1 hash and the truncated v2 hash.
- **BEP 40 on v2:** peers are ranked using the `yourip` address from the extension handshake, and the lowest-priority peer is evicted when all slots are full.
- **BEP 17 http seeds work for v2 and hybrid torrents.** For pure v2, the hash used is a best guess, because BEP 17 does not define one.
- **v1 torrents with dynamic file selection** use libtorrent's `.parts` file when `use_part_file` is on.

## Known limits

- **v2 download swarms are capped at 32 peers per torrent** (`v2_peers_max` 1-32). v1 download swarms are also capped at 32.
- **Idle seeds still hold a workspace.** Auto-managed rotation through `active_seeds` and `seed_time_limit` works.
- **Banned peers are only partly enforced:** peers that arrive from trackers, PEX or incoming connections are not refused yet.
- **`disable_pex`** does not apply to v2 swarms.
- **Linux and Windows have never been run.** Please report the first CI results.
