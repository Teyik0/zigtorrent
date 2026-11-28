# zigtorrent SDK checkpoint 2026-11-19c

**Tarball:** `zigtorrent-sdk-20261119c-ced3ae5-dirty-8d37cfa.tgz`, read-only. Earlier checkpoints are kept.

- **SHA-256:** `828ef61134a1cfd661947014859f74f2b736c4dcd3eb0003c5d5fc51bf8e08b3`
- **Size:** 13.5 MB packed. Native builds for darwin-arm64, darwin-x64, linux-x64, linux-arm64 and win32-x64, all ReleaseSafe.
- **Smoke test, darwin-arm64:** installed from the tarball, then opened and closed an Engine with 32 active × 64 download peers × 128 seed peers, under Bun 1.4.4 and Node v24.4.0. Your SOCKS5 repro, with no proxy listening on 1080, now starts both `utp` and `auto`. Before this checkpoint both returned ProxyExposureDenied.
- **Linux and Windows:** never run yet.

## Gates passed on this tree

- **Build:** fmt, install.
- **Zig tests:** test-unit, test-integration, test-simulation.
- **SDK suites:**
  - test-sdk-unit, test-session-features-sdk, test-readonly-dht-sdk;
  - every `*-sdk*` step that has no `--reference` driver.
- **Transport and v2:** test-rtc-transfer, test-utp, test-utp-swarm-network, and the 27 `test-v2-*` steps.
- **libtorrent 2.1.2 interop:** mse, ip-filter, holepunch, resume, ssl, settings.
- **Other checks:**
  - `bun run check`;
  - test reachability;
  - uTP fuzz on multiplexer, connection and packet: 20K+ iterations each, verdict passed.
- **Flake:** `test-file-policy-sdk-network` failed once on a piece-order assertion that depends on timing (`requests[0].piece` 1 or 2). It then passed 3 out of 3 reruns.

## Changes since 20261119b

### Your points

- **SOCKS5 without UDP ASSOCIATE (CONNECT-only proxy, or proxy down at start).**
  - `start` with `utp` or `auto` now succeeds.
  - uTP dials fail per peer with the new error `ProxyUdpAssociateFailed`, which is retryable.
  - The shared associate is reopened in the background with backoff, from 250 ms up to 30 s.
  - `auto` keeps using TCP through the proxy.
  - Never any direct UDP.
- **Lost association (B).** When a UDP tracker session's control connection closes, or its announce fails, the session is dropped and re-associated on the next announce. A manual `reannounce` now skips the retry backoff.
- **WebRTC stall (A).**
  - **Cause:** a bridged RTC session was torn down without a DTLS close_notify. The remote sat on a dead data channel until ICE consent expired, about 25 s, and nothing reconnected meanwhile.
  - **Fix:** sessions now close gracefully, with their own 1 s deadline, so the other side re-discovers and reconnects through the tracker.
  - **Test:** `rtc_transfer_network.ts` now covers three variants on Bun and Node: plain, your throttled setup, and reconnect with admission delayed by 4 s.
  - **Not reproduced:** I could not trigger your exact "one block then 0 peers" stall on the previous build with your immediate-admit setup. If you still see it, send the downloader's `rtc_snapshot()` (sessions_failed, last_failure, bytes in/out) and your `peer_timeout_ms`.

### Engine

- **Seeding behind a required SOCKS5.**
  - A uTP seed opens its own associate, accepts incoming uTP through the relay, and announces the relay's IP and port to trackers.
  - TCP seeding, `listen_tcp` and LSD remain ProxyExposureDenied.
  - If the associate breaks, the seed stops (fail-closed).
  - `auto` on a seed under a required proxy picks uTP.
- **Libtorrent settings:** 142 of 228 now supported (was 124).
  - Each peer in the peer list has a persistent fail counter and a reconnect clock: `max_failcount`, `min_reconnect_time`, `connection_speed`, `torrent_connect_boost`, `max_paused_peerlist_size`, `no_connect_privileged_ports`.
  - An explicit `connect_peer` resets that peer's fail counter.
  - Queue cadence follows `auto_manage_interval`, and the queue also reacts to events. `active_dht_limit`, `active_tracker_limit` and `active_lsd_limit` are applied.
  - Trackers: `prefer_udp_trackers`, `max_concurrent_http_announces`, `allow_idna`.
  - DHT: `dht_block_timeout`, `dht_ignore_dark_internet`, `dht_prefer_verified_node_ids`.
- **Alerts:** 65 kinds (was 50).
  - New: `incoming_connection`, `block_finished`, `block_downloading`, `block_timeout`, `unwanted_block`, `url_seed`, `trackerid`, `fastresume_rejected`, `dht_put`, `dht_mutable_item`, `dht_immutable_item`, `lsd_error`, `i2p`, `socks5`, `udp_error`.
  - Alert kind numbers now go up to 127. The `alerts_dropped` mask has a second 64-bit word.
- **uTP:** an abandoned dial now sends a RESET. This was already in 19b.
- **SDK fix:** the seed snapshot decoder rejected downloads with more than 2 active connections. It now accepts up to 510.

## SDK API changes (additive)

- New error code `ProxyUdpAssociateFailed` (2486).
- 18 new optional `SessionSettings` keys.
- 15 new typed alert variants. `alerts_dropped` is decoded from both mask words.

## Behaviour changes to watch

- **SOCKS5 + `utp`/`auto` when the associate is down:** `start` now succeeds instead of failing synchronously.
- **Dial pacing:**
  - Dials are rate-limited by `connection_speed`.
  - Peers that fail `max_failcount` times wait `min_reconnect_time` before they are redialed.
  - Proxied or relayed dial failures don't count toward a peer's fail counter.
- **Tracker id:** two tracker-id flows now post a `trackerid` alert.

## Known limits

- **Proxy:**
  - `seed_after_download` is still refused behind a required proxy.
  - The DHT does not re-associate after a lost association.
  - A magnet with only `x.pe=` peers does not redial when the associate comes back.
- **Download peers:** still one OS thread each, about 2000 in total on macOS.
- **Idle seeds:** no parking. A rotated idle seed stops announcing.
- **RTC:** a `start_seed` with its own `listen_address` and no session `listen_tcp` doesn't take part in RTC.
- **Platforms:** Linux and Windows never run yet.
