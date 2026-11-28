# zigtorrent SDK checkpoint 2026-11-20

**Tarball:** `zigtorrent-sdk-20261120-ced3ae5-dirty-1f99f07.tgz`. It is read-only; earlier checkpoints are kept.

- **SHA-256:** `919c57f708d487d6907e07c723ff2d2e2ffb052615be38534306a2acd523d591`
- **Size:** 13.6 MB packed, with 5 native builds (darwin-arm64, darwin-x64, linux-x64, linux-arm64, win32-x64), all ReleaseSafe.
- **Smoke test on darwin-arm64**, using Bun 1.4.4 and Node v24.4.0: the tarball installs, then an Engine with 32 active × 64 download peers × 128 seed peers opens and closes. The SOCKS5 repro with no proxy listening starts with both `utp` and `auto`.
- **Not run yet:** the Linux and Windows builds.

## Gates passed on this tree

79 build steps, all passing. For the first time this includes every libtorrent reference step, each driver built automatically with libtorrent 2.1.2:

- **Core:** fmt, install, test-unit, test-integration, test-simulation.
- **SDK suites:** test-sdk-unit, test-session-features-sdk, test-readonly-dht-sdk, and every `*-sdk*` step.
- **Reference steps:**
  - test-v2-utp-sdk-reference, test-utp-sdk-reference, test-utp-seed-sdk-reference;
  - test-seed-outgoing-sdk, test-shared-tcp-sdk, test-transport-fallback-sdk;
  - the partial and dynamic seed references.
- **Transport and v2:** test-rtc-transfer, test-utp, test-utp-swarm-network, and the 27 `test-v2-*` steps.
- **libtorrent interop:** mse, ip-filter, holepunch (including the uTP-target leg), resume, ssl, settings.
- **Other checks:** `bun run check`, test reachability, and uTP fuzz (multiplexer, connection, packet; 20K+ iterations each, verdict passed).

**Flakes:**
- `test-dht-share-sdk` failed once (DhtListenerAlreadyRunning) because it didn't opt out of the new DHT autostart. It is fixed and passed on rerun.
- `test-v2-pex-sdk` failed once on `utp/v2/btmh/fresh/direct` (UnexpectedOutgoingPex), then passed 2/2 on rerun. It is a known flake in that case.

## Changes since 20261119c

### Your points

- **B' (reannounce after a refused associate).**
  - A download whose associates are all closed is relaunched by `reannounce`, which no longer returns TransferNotRunning.
  - A dead relayed tracker session is dropped, so the next announce opens a new associate.
  - Two reannounces after REP=7 send two new ASSOCIATE requests.
- **C (seed behind the relay).**
  - The seed sends a SOCKS5-framed keepalive on its own associate when it opens and every 15 s, so a proxy that learns the client from its first datagram learns it.
  - The seed also learns its real external port by sending a token to the proxy's own relay address and reading the source of the echo. It announces that port, which is your proxy's upstream port, to trackers, the DHT and PEX. If no valid echo arrives within 1.5 s, it falls back to the BND port.
  - The test fixture and the SDK proxy now have an `upstream: "always"` mode that copies yours.
  - libtorrent itself doesn't discover this port; behind SOCKS5 it announces itself as unreachable.
- **`seed_after_download` behind a required proxy:** keeps seeding over uTP through its own associate.
- **DHT behind a proxy:**
  - It re-associates with backoff (250 ms up to 30 s) after a loss or a refusal.
  - `dht_start` succeeds even when the associate is refused, and nothing is sent directly.
- **`x.pe` and manual peers:**
  - They are redialed as soon as the associate comes back, and their fail counts are cleared.
  - Failures during a relay outage don't count against them.
- **RTC on a seed with its own listener:** a `start_seed({ listen_address })` with no session `listen_tcp` now takes part in RTC.
- **Outgoing uTP dials** re-associate on their own (rate-limited, one at a time).

### Engine

- **Download scale:**
  - `max(32, download_peers_max)` pieces in flight, up to 255, for v1, v2 and hybrid.
  - One uTP connection buffer per peer. More than 8 uTP peers used to fail v1 downloads with UtpTransportCapacity.
  - Up to 255 peers are handed to the seed when a download finishes.
  - Measured on loopback with 64 TCP seeds: about 330 MiB/s, up from 220–290.
- **libtorrent defaults:**
  - LSD starts at engine open when `enable_lsd` is on.
  - The DHT starts on the first listener's shared socket when `enable_dht` is on.
  - To opt out, pass `network_autostart: false` to `create_engine`.
- **Bans** now also apply to incoming uTP connections to a seed (v1 and v2).
- **Live per-torrent limits:**
  - New calls: `set_max_connections`, `set_max_uploads` and `torrent_limits`.
  - They are saved in resume data.
  - A running download can only be raised up to the peer count it started with.
- **uTP bridges** are sized at startup: `clamp(seed connections + download peers, 16, 255)`, default 34.

## SDK API changes (additive)

- `create_engine({ network_autostart?: boolean })`
- `set_max_connections(h, n)`, `set_max_uploads(h, n)`, `torrent_limits(h)`, and the `TorrentLimits` type
- New error code `InvalidTorrentLimit`

## Behaviour changes to watch

- **LSD and DHT now autostart by default** when `enable_lsd` / `enable_dht` are on, as in libtorrent. Pass `network_autostart: false` to keep starting them yourself, which Tofu's current flow does.
- **A seed behind a SOCKS5 associate** now announces the learned upstream port, not the BND port.
- **`dht_start` behind a refused associate** now succeeds and keeps retrying.

## Known limits

- **Piece deadlines** are still capped at 64.
- **No dedicated v2 uTP test** with more than 8 peers.
- **A seed that loses its own associate** stops; it does not re-associate.
- **Download peers** still use one OS thread each, about 2000 in total on macOS.
- **Linux and Windows** have never been run.
