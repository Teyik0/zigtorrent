# zigtorrent SDK checkpoint 2026-11-18b

This replaces the first 2026-11-18 checkpoint and fixes the two Tofu blockers: the per-Engine transfer limit and the missing Linux and Windows binaries.

**Tarball:** `zigtorrent-sdk-20261118b-ced3ae5-dirty-eb60767.tgz`. It is read-only and will not be overwritten; the previous tarball is left untouched.

- **SHA-256:** `5d71a2d5e56b6bb1dabfefaa648bfc2d2e29a53b441acc2391673ace60e61187`
- **Size:** 12.7 MB packed, up from 2.7 MB, because it now ships five native builds.
- **Checked from the tarball:** installed it and created and closed an Engine (`transfers_max: 256`) under Bun 1.4.4 and Node v24.4.0.

## Native artifacts

All builds are ReleaseSafe. The loader picks `native/${process.platform}-${process.arch}/zigtorrent.node`. It falls back to the old `native/zigtorrent.node` only when that file matches the current OS. Otherwise it returns `InvalidNativeAddon`, naming the platform.

| Platform | Format | Run so far |
|---|---|---|
| darwin-arm64 | Mach-O, macOS 13.0 or later | yes: all SDK suites |
| darwin-x64 | Mach-O, macOS 13.0 or later | no, checked statically only |
| linux-x64 | ELF, glibc 2.28 or later | no, checked statically only: only `napi_*` and glibc symbols are undefined |
| linux-arm64 | ELF, glibc 2.28 or later | no, checked statically only |
| win32-x64 | PE32+ DLL | no, checked statically only: imports only IPHLPAPI, ntdll and KERNEL32; N-API is resolved at load time from the host process, so it works under node.exe and bun.exe |

**Linux and Windows have never been executed.** There is no Docker or VM on the build machine, so Tofu CI will be the first real run. There is no win32-arm64 build.

## Tests passed on this tree

- **Format and build:** `zig fmt --check` and install.
- **Zig suites:** test-unit, test-integration and test-simulation.
- **SDK suites:** test-sdk-unit, test-session-features-sdk and test-readonly-dht-sdk.
- **Transports:** test-rtc-transfer, test-utp and test-utp-swarm-network.
- **libtorrent 2.1.2 interop:** mse, ip-filter, holepunch, resume, ssl and settings.
- **Other checks:** the test reachability check and `bun run check`.

## Changes since checkpoint 2026-11-18

None of these break existing callers.

### Capacity

| Limit | Before | Now |
|---|---|---|
| Loaded transfers | 16 | up to 4096 (`EngineCapacity.transfers_max`) |
| Active transfers (heavy workspaces) | 16 | `active_transfers_max`, default `min(loaded, 16)` |
| Seed peers per torrent | 32 | up to 255 (`seed_peers_max`, an alias of `connections_limit`) |

- **What "active" means:** only active transfers hold a heavy workspace. Extra seeds are loaded paused and queued, then rotate in following `active_downloads`, `active_seeds` and `active_limit`, as in libtorrent.
- **Session-wide connections:** the session-wide `connections_limit` (default 200) caps connections across all torrents.
- **Memory (measured on macOS, ReleaseSafe):** see the table below; full figures are in `docs/capacity.md`.
- **New error:** `ActiveTransfersExhausted` (code 700).
- **Limitation, downloads:** a download keeps its workspace from add until removal. Loaded downloads are therefore capped by `active_transfers_max`, and adding one when none is free fails with `ActiveTransfersExhausted`. Seeds do not have this limit.

| State | Memory actually used |
|---|---|
| Loaded but inactive torrent | about 0.5 MiB |
| Active seed with no peers | about 2.4 MiB extra |
| 600 loaded torrents | about 270 MiB in total |

Each seed peer reserves 2.36 MiB of virtual memory, which is only touched while the peer is connected.

### v2 file selection at add time

- The limit goes from 64 to 4096 files.
- `selected_files` accepts indices up to 4095.

### WebRTC

- **v2 and hybrid:** supported in the Engine. v2 torrents announce on WebSocket trackers with the v2 info hash truncated to 20 bytes; hybrid torrents announce with both hashes, as libtorrent does.
- **TURN:** `set_rtc_trackers` accepts up to 2 TURN servers (`turn:` followed by an IP literal, UDP only).
- **New snapshot counters:** `turn_servers`, `sessions_relayed`, `relay_failures`.
- **Not exported yet:** the RTC types, including `RtcTurnServer`, are not exported from the package index.

### Settings

- **31 new libtorrent `settings_pack` names** with a real effect, as new optional fields on `SessionSettings`. Coverage is now 85 of 228 names; `docs/settings-coverage.md` lists them all.
- **New types:** `ChokingAlgorithm` and `SeedChokingAlgorithm`.
- **Defaults that differ from libtorrent:**

| Setting | zigtorrent | libtorrent |
|---|---|---|
| `peer_connect_timeout` | 3 s | 15 s |
| `dht_item_lifetime` | 7200 s | 0 |
| `stop_tracker_timeout` | 1 s | 5 s |

### Proxy

- **uTP through SOCKS5:** outgoing uTP peer connections now go through a SOCKS5 UDP relay. Before, uTP was disabled whenever a proxy was set.
- **Still missing:** seeding and incoming uTP connections over the relay.

### SSL torrents

- **Magnet links:** metadata is fetched in plaintext, as libtorrent does. If the metadata contains `ssl-cert`, the torrent switches to TLS-only.
- **Plaintext refused on seeds:** every seed path now refuses plaintext peers.
- **Relay pool:** the SSL relay pool is sized at startup (16 to 256).

### Other changes

- v2 resume reloads unfinished blocks.
- `ut_pex` is sent on every v2 and hybrid peer connection.
- Windows gateway discovery and LSD interface enumeration are implemented, but never run on Windows.

## Status of Tofu's gap list

**Done:**
- the transfer limit (with the download limitation above);
- seed peers;
- Linux and Windows binaries (statically checked only);
- the 64-file limit at v2 start;
- uTP over SOCKS5 for outgoing connections;
- SSL from magnet links;
- LSD on Windows (statically checked only).

**Still missing:**
- uTP over SOCKS5 for seeding and incoming connections;
- TURN over TLS or TCP;
- small fixed limits: LSD covers 16 torrents, RTC 16, SSL 8, and `peer_info` returns at most 64 peers per torrent.
