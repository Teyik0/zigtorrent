# zigtorrent SDK checkpoint 2026-11-18

Tarball: `zigtorrent-sdk-20261118-ced3ae5-dirty-98ecd58.tgz` (read-only; newer checkpoints get new files)

- SHA-256: `335f5593a44f0008359be54e6746bd08395d8461e14518dff878e388017b944a`
- Verified with Bun 1.4.4 and Node v24.4.0. The tarball installs and imports on both.
- The native addon is a ReleaseSafe build for macOS arm64.

## Checks passed on this tree

- Formatting and build: `zig fmt --check`, install
- Zig test suites: test-unit, test-integration, test-simulation
- SDK test suites: test-sdk-unit, test-session-features-sdk, test-readonly-dht-sdk, `bun run check`
- Transport suites: test-rtc-transfer, test-utp, test-utp-swarm-network
- uTP fuzzing: multiplexer target, 21K runs
- Interop with libtorrent 2.1.2: mse, ip-filter, holepunch, resume, ssl

## Changes since the provisional 09:42 build

### Behaviour changes

These can affect code written against the 09:42 build.

- **Command queueing.** Commands are no longer limited to 7 in flight. Extra commands wait in a JS queue instead of failing with `QueueFull`. Work still queued when the engine closes ends with `EngineClosed`.
- **`port_mapping_start` defaults.** NAT-PMP, PCP, UPnP and IPv6 are all on by default now.
- **Port mapping discovery.** An empty gateway or local address means auto-discovery, and UPnP no longer needs a URL.
- **Port mapping snapshot shape.** It now has lanes `natpmp`, `pcp`, `upnp` and `pcp6`, plus `strategy`, `active` and `external_address6`.

### New features

- **Port mapping exports.** New exported type `PortMappingStrategy`.
- **Automatic port mapping.** New session settings `enable_natpmp`, `enable_upnp`, `enable_pcp` and `port_mapping_ipv6`. When enabled, the Engine maps its listen ports automatically. All default to off, unlike libtorrent.
- **Torrent creation.**
  - `CreateTorrentOptions.version` accepts `'v1' | 'v2' | 'hybrid'` (new exported type `TorrentVersion`).
  - v2 and hybrid creation is now available, with no 64-file cap.
  - `EngineCapacity.creation_jobs` sets how many creations can run at once (1-16, default 4). When all jobs are busy, the SDK waits and retries.
- **Larger capacities.**
  - v2 and hybrid metadata go from 64 to 4096 files.
  - Streaming allows 64 readers (was 16) and 255 fences (was 64) per torrent.
  - `reserve_range` accepts a `file_index` up to 65535.
- **SSL torrents.** v1, v2 and hybrid are supported. Every peer connection uses TLS, and plaintext peers are refused. `connect_peer` returns `SslCertificateRequired` until `set_ssl_certificate` has been called.
- **Proxy.**
  - `proxy_hostname` may be a DNS name. If it does not resolve, the settings are rejected with `ProxyHostnameUnresolved`.
  - With SOCKS5, the DHT and UDP trackers go through UDP ASSOCIATE, and the proxy can do the DNS lookup.
- **Seeding transition.** Peers stay connected when a download becomes a seed, with no reconnect.
- **Resume data.** Unfinished blocks in libtorrent resume data are honoured for v1 torrents.

## Capacities

The full table is in `docs/capacity.md`, with each limit's value, file and line, and whether it is configurable. Main limits:

| Item | Limit |
|---|---|
| Transfers | 16 |
| Seed peers | 32 |
| Files in metadata (v1 and v2) | 4096 (storage supports 65,536) |
| Streaming per torrent | 64 readers, 255 fences |
| Creation jobs | 4 by default |
| `.torrent` size | 32 MiB |

One 64-entry limit remains: choosing files when starting a v2 torrent (`src/session/engine.zig:243`, `sdk/src/v2_codec.ts:84`).

## Status of Tofu's gap list

- **Done:** proxy, UPnP/NAT-PMP/PCP, super-seeding, file rename and remapping, and the capacity limits above.
- **Still missing:**
  - LSD and gateway discovery on Windows.
  - uTP peer connections through a SOCKS5 proxy. uTP stays disabled while a proxy is set.
  - WebRTC for v2, and TURN.
  - SSL torrents added from magnet links.
- **Not re-verified in this checkpoint:** outgoing v2 PEX.
