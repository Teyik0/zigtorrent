# zigtorrent SDK checkpoint 2026-11-19

**Tarball:** `zigtorrent-sdk-20261119-ced3ae5-dirty-a6861db.tgz`. It is read-only and will not be overwritten. Older checkpoints are left in place.

- **SHA-256:** `a95a970c3d3154c9a079afcff7cbd99dfe5362257e0798f91e2b728951445070`
- **Size:** 13.3 MB packed. It contains five ReleaseSafe native builds: darwin-arm64, darwin-x64, linux-x64, linux-arm64 and win32-x64.
- **Smoke test:** with Bun 1.4.4 and Node v24.4.0 on darwin-arm64, installing from the tarball, creating an Engine with `download_peers_max: 64` and closing it worked. `post_torrent_updates` and `force_recheck` are present.
- **Linux and Windows builds:** still never run.

## Gates green on this tree

- **Formatting and build:** fmt, install.
- **Core suites:** test-unit, test-integration, test-simulation.
- **SDK suites:**
  - test-sdk-unit, test-session-features-sdk, test-readonly-dht-sdk;
  - every `*-sdk*` step that does not need a `--reference` driver;
  - `bun run check`;
  - `sdk/examples/session.ts` under Bun and Node.
- **Transport and v2:**
  - test-rtc-transfer, test-utp, test-utp-swarm-network;
  - all 26 `test-v2-*` steps.
- **libtorrent 2.1.2 interop:** mse, ip-filter, holepunch, resume, ssl, settings.
- **Fuzzing:** the uTP multiplexer fuzz gate (20K runs, verdict passed).
- **Test reachability check:** passes.

**Not run, because they need a `--reference` driver that is not installed:**
- the interop part of test-transport-fallback-sdk (its other parts pass);
- test-seed-outgoing-sdk;
- test-shared-tcp-sdk;
- test-v2-utp-sdk-reference.

## Your bug reports

### Bug 1 / item 9: tracker peers never dialed

- **Cause:** when you pass `torrent:` bytes, the first announce ran in announce-only mode. It sent `num_want=0` and dropped the peers in the reply. The next announce came about 290 s later.
- **Fix:** the first announce now asks for peers and hands them to the swarm immediately.
- **`reannounce` after `admit_storage`:** a call right after admission is now queued instead of returning `InvalidTrackerStatus`.
- **New test step:** `test-udp-tracker-dial-sdk` (Bun and Node), against a real BEP 15 tracker. It covers `.torrent` and `magnet tr=udp`, dynamic and plain starts, `defer_storage` on and off, and listening on 127.0.0.1 and 0.0.0.0.

### Bug 2: direct magnet stops after about 3 MB with NativeFailure

- **Cause:** the real error was `ConnectionCapacityExceeded`. With `dynamic_selection` and `seed_after_download`, the per-torrent connection limit was hard-coded to 4; without auto-seed it was 2. When the 5th peer finished its handshake, the engine treated the error as fatal and dropped every peer.
- **Second defect:** with `keep_discovering`, once all known peers had dropped, they were never redialed.
- **Fixes:**
  - The limit is now download peers + seed peers, between 4 and 510.
  - `ConnectionCapacityExceeded` is now a per-peer failure, not a fatal one.
  - Known peers are retried with backoff from 1 s up to 60 s.
- **New test:** `tofu_swarm_network.ts` (Bun and Node) uses your exact options on a 256 MiB single file with several seeds and misbehaving peers. It kills every seed at 6 MB, restarts them, and requires the download to finish with a matching SHA-1.
- The 170 MB file size was only a sparse write. Storage was not involved.

### Item 10: WebRTC peers in `peer_info`

- `connection_type` is now `"rtc"`, with the real remote address.
- Direction: a downloader shows outgoing, a seed shows incoming.
- Tested at the engine level only.

### Item 11: DHT address

- `0.0.0.0` and `[::]` are accepted.
- `dht_start` with port 0, or with the listener's port, shares the listener's UDP socket. This works with `0.0.0.0:0` too. After `listen_tcp_stop`, the DHT keeps its own socket.
- **Behaviour change:** while a listener is running, `dht_start` with port 0 now shares the listener's port. It no longer gets its own ephemeral port.
- **New test step:** `test-dht-share-sdk`.

### Items 2-7

| Item | Status | Details |
|---|---|---|
| 1 / 2: uTP-only listener | done | With incoming TCP off and incoming uTP on, `listen_tcp` binds uTP alone, plus the DHT on the same socket. Seeds and `seed_after_download` serve over uTP; TCP connections are refused. Tested in both directions across two processes. |
| 2 / 3: persistent `connect_peer` endpoints | done | Up to 16 endpoints per torrent. They are redialed while there are no peers, at 3 s × (failures + 1), and dropped after 3 failed redials. A super-seed test covers it. |
| 3 / 4: seeding behind SOCKS5 | **not done** | With `zt_proxy_require`, listening and seeding still return `ProxyExposureDenied`. An attempt that went through the UDP associate never completed incoming connections, and it was reverted. Seeds behind a proxy also refuse to announce. This limitation stands. |
| 4 / 5: full check | done (v1) | `start_seed({ check_mode: "full" })` and `force_recheck(h)` on a v1 seed verify every piece read-only, which is safe on hardlinks. They keep going past mismatches and fill `availability().piece_bits` and `pieces_verified`. Complete data → seeding. Incomplete data → paused, `state: "downloading"`, no error. For v2 seeds, `check_mode: "full"` returns `RecheckUnsupported`. |
| 5 / 6: `resume_existing` with a missing root | done | A missing multi-file root is created, as for a fresh download. A static single-file resume of a missing file still returns `FileNotFound`. |
| 6 / 7: paused check | done | `start` → `pause` → `admit_storage`: the check runs while paused, `torrent_checked` is posted, and the torrent stays paused. |
| 7: NoPeers | done | `NoPeers`, `PeerDiscoveryUnsupported` and peer connection failures no longer post `torrent_error` or set `status.error`. The torrent keeps discovering. `Timeout`, `HashMismatch` and storage errors are still reported. |

### Webseeds and `xs` / `as`

- **`address` is optional.** In `WebseedSource`, a source with no `address` is resolved when it is dialed: locally when there is no proxy, by the proxy when `proxy_hostnames` is set.
- **Fail-closed:** when policy denies webseeds, nothing is resolved or dialed. If the proxy is unreachable, there is no direct fallback.
- **TLS through tunnels:** HTTPS through a tunnel still verifies the hostname.
- **Automatic sources:** `url-list` and `httpseeds` from the metainfo, and `ws=` (also on bare magnets once metadata arrives), are used automatically on every start path. You no longer need to pass the `url-list` into `webseeds`.
- **Magnet `xs=` / `as=` (btih):** the `.torrent` is fetched over HTTP(S) before peer metadata exchange. The fetch goes through the proxy when one is set, is size-bounded by `max_metadata_size`, must match the infohash, and rejects redirects. If it fails, the engine falls back to peers.
- **Not covered by `xs=` / `as=`:** btmh magnets.

## Also new since 18c

- **Native tick (every second):** it drives the queue, alerts (`state_changed`, `torrent_finished`, `metadata_received`) and seed limits without any JS call. A `set_auto_managed` change takes effect at the next tick.
- **O(1) handle lookup.** Measured on 1000 torrents:

  | Call | Bun | Node |
  |---|---|---|
  | `torrent_status` on all 1000 handles | ~190 ms | ~9 ms |
  | `pop_alerts` | ~1.5 ms | ~0.2 ms |

- **`post_torrent_updates()`:** posts one `state_update` alert per changed torrent. `post_session_stats()` (42 counters) and `post_dht_stats()` are also available.
- **Alerts:**
  - 50 kinds in total.
  - `add_torrent` is posted for every add.
  - Tracker reply, error and warning alerts are per URL, with seeds, leechers and interval.
- **Stable error codes:** every native error name has its own code, so there are no more `NativeFailure` fallbacks.
- **Peers:**
  - `EngineCapacity.download_peers_max` goes up to 255 (default 32); use it with `swarm.peers_max`.
  - Bans are enforced on every peer source: trackers, PEX, DHT, LSD, incoming, holepunch and RTC.
- **Listeners and transports:**
  - `listen_tcp` can be called at any time. Running torrents move to the new listener and lose their current connections.
  - DHT and uTP share one UDP socket, and port mapping covers it.
- **Settings and peer behaviour:**
  - `enable_lsd: true` starts LSD.
  - `x.pe` peers are redialed after a resume.
- **Pausing and resume:**
  - Paused and queued post-download seeds give back their workspace. This is v1 only; v2 and hybrid still keep it.
  - `read` on a paused seed reopens its storage.
  - The listen port is kept across pause and resume, and the DHT node ID survives a restart.
- **Defaults aligned with libtorrent:** outgoing encryption is on by default, one connection per IP by default, and `min_announce_interval` is 300 s.
- **Hybrid torrents** announce both hashes, and `reannounce` reaches both.
- **Webseed proxy:** the proxy now also applies to the v2 direct webseed path.

## SDK API changes (additive)

- `EngineCapacity.download_peers_max`
- `WebseedSource.address` is optional
- `SeedOptions.check_mode: "fast" | "full"`, and the new type `SeedCheckMode`
- `force_recheck` on v1 seeds
- `post_torrent_updates`, `post_session_stats`, `post_dht_stats`
- 14 new typed alert kinds: `TorrentStateUpdate`, `DhtStats`, `AnnounceEvent`, and others
- Tracker alerts gain `seeds`, `leechers` and `interval_s`
- `RtcOptions`, `RtcSnapshot` and `RtcTurnServer` are exported
- `MoveStorageFlags` reset values
- 13 new `SessionSettings` keys from the previous checkpoint

## Behaviour changes to watch

- `listen_tcp` and `listen_tcp_stop` no longer return `EngineBusy`.
- `dht_start` with port 0 shares the listener port.
- Status calls no longer drive queue management; the tick does.
- Torrents with no peers no longer error.
- Outgoing encryption is on by default. Plaintext-only peers take a second connection attempt.

## Known limits

- **Seeding behind a required SOCKS5 proxy** is not supported (item 4).
- **Not yet released on pause:**
  - v2 and hybrid `seed_after_download` handles keep their workspace when paused.
  - Idle seeds still hold a workspace.
- **v2 seeds:**
  - Full check is not available.
  - `disable_pex` is only partly applied (see the parity doc).
- **Bans:** engine bans are by IP across the whole session, not per peer.
- **Linux and Windows builds:** never run yet. Please report the first CI results.
