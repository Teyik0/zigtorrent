# zigtorrent SDK checkpoint 2026-11-20b

**Tarball:** `zigtorrent-sdk-20261120b-ced3ae5-dirty-5a0e08d.tgz` (read-only; earlier checkpoints are kept).

- **SHA-256:** `4f5f18a19f90f9b058ad911d1183646aa77d710b10317fa08a5ad73670a682ce`
- **Size:** 13.6 MB packed, with 5 ReleaseSafe native builds: darwin-arm64, darwin-x64, linux-x64, linux-arm64, win32-x64.
- **Smoke test on darwin-arm64:** the tarball installs, and an Engine with 32 active × 64 download peers × 128 seed peers opens and closes under Bun 1.4.4 and Node v24.4.0.
- **Not run:** the Linux and Windows builds.

## Gates passed on this tree

All 81 steps pass:
- **Build:** fmt, install.
- **Core suites:** test-unit, test-integration, test-simulation.
- **SDK suites:** test-sdk-unit, test-session-features-sdk, test-readonly-dht-sdk, and every `*-sdk*` step, including all libtorrent reference steps.
- **Transport and v2:** test-rtc-transfer, test-utp, test-utp-swarm-network, and the 27 `test-v2-*` steps.
- **libtorrent interop:** every `test-libtorrent-*` step (mse, ip-filter, holepunch, resume, ssl, settings, and the new v2).
- **WebTorrent:** test-webtorrent-engine (new; Engine against WebTorrent 3.0.21).
- **Other checks:** test reachability, `bun run check`.

Two caveats:
- The first pass of 4 steps failed because I had pruned the build cache, not because of the code. All 4 passed on rerun.
- The `tofu_parity` paused-check case flaked twice inside the step during the interop agent's run, then passed 3 out of 3 times.

## Changes since 20261120

### Your points

- **D. `auto` + `seed_after_download` behind a required proxy.** This combination is no longer refused, including with `enable_incoming_tcp: false`.
  - The download uses TCP through CONNECT plus uTP through the shared associate.
  - The seeding phase then seeds over uTP through its own associate.
  - With a CONNECT-only proxy, the seeding phase keeps running with no inbound connections. It serves only peers handed over by the download, plus outgoing peers, and never goes direct. In that mode, peers returned by trackers are not dialed.
- **E. Proxy association state.**
  - `dht_snapshot()` and `dht_start`/`dht_stop` return `proxy_association` (`"none" | "up" | "retrying"`), `proxy_last_error` and `proxy_retries`.
  - `listen_tcp_snapshot().utp_relay` exposes the same fields for the shared download associate.
  - A `socks5` alert is posted on refusal and again on recovery; a `udp_error` alert is posted on loss. Both carry `source` (`dht` / `tracker` / `utp` / `seed`), the state and the retry count. There is one alert per transition.
  - The `tracker` and `seed` sources are defined but not emitted yet.

**ABI note.** The DHT listener result grows from 272 to 288 bytes. The TCP listener reserved bytes and the proxy alert payloads changed too. This SDK and its native builds must ship together, as they do in this tarball.

### BEP and libtorrent parity

- **BEP 46 publish API.**
  - `dht_publish_mutable_torrent(options)` publishes once.
  - `publish_mutable_torrent(options)` returns a publisher with:
    - `uri`: `magnet:?xs=urn:btpk:…&s=…`
    - `update(info_hash)`: publishes the next sequence number, with CAS
    - `current()`, `republish()` and `stop()`
  - The publisher republishes every 30 minutes by default. A lost CAS returns `DhtItemCasMismatch`.
- **BEP 53 in the browser build.** `so=` is accepted. Re-adding a torrent doesn't merge selections, as in libtorrent.
- **Piece deadlines.** The limit is set by `EngineCapacity.piece_deadlines_max`: default 1024, maximum 4096. It was a hard cap of 64.
- **`xs=` on v2 and hybrid magnets.** The fetched .torrent is verified against the v2 info hash (and the v1 hash for hybrids). A v2 magnet with only `xs=` and no peers can start.

### Interop fixes found against libtorrent and WebTorrent

- Magnet downloads from libtorrent were refused by Zig seeds. An extended metadata request that arrived before the bitfield was rejected; it is now accepted.
- Torrents whose only trackers are `ws://` or `wss://` were rejected. They are now accepted and handled by WebRTC discovery.
- v1 downloads over the WebRTC bridge no longer negotiate MSE. WebTorrent closed those connections.
- Public DHT bootstrap now tries all 4 libtorrent default routers immediately, and uses nodes returned by routers whose node IDs aren't BEP 42 compliant.
- New interop steps, all passing:
  - MSE over uTP, in both directions;
  - libtorrent as holepunch initiator, toward a Zig target and toward a libtorrent target;
  - the v2 libtorrent harness;
  - the Engine against WebTorrent, in both directions;
  - the optional public DHT step (`-Dpublic-network=true`).

## SDK API changes (additive)

- `dht_publish_mutable_torrent`, `publish_mutable_torrent`
- `EngineCapacity.piece_deadlines_max`
- `ProxyAssociationState`, `ProxyAssociationSource`, `ProxyAssociationSnapshot`
- `DhtListenerSnapshot` gains proxy fields; `TcpListenerSnapshot` gains `utp_relay`
- Typed payloads for `socks5` and `udp_error` alerts

## Known limits

- The Engine has not been tested as a holepunch target behind a real NAT.
- WebTorrent through the Engine is tested on Bun only, with v1 torrents only.
- A seed that loses its own associate stops; it does not re-associate.
- Download peers still use one OS thread each, which caps them at about 2000 on macOS.
- The Linux and Windows builds have never been run.
