# zigtorrent SDK checkpoint 2026-11-19b

**Tarball:** `zigtorrent-sdk-20261119b-ced3ae5-dirty-1e128f9.tgz` (read-only, never overwritten; earlier checkpoints are kept).

- **SHA-256:** `387ed01e25c87570a727164cced725e29c48f43181bfafc48ab51f9aa07f7c03`
- **Size:** 13.4 MB packed, with 5 native builds (darwin-arm64, darwin-x64, linux-x64, linux-arm64, win32-x64), all ReleaseSafe.
- **Smoke test (darwin-arm64):** installed from the tarball, then an Engine with active 32 × download peers 64 × seed peers 128 was created and closed, under Bun 1.4.4 and Node v24.4.0.
- **Not yet run:** the Linux and Windows builds.

## Gates passed on this tree

71 build steps were run one after another, and all passed on the final code:

- **Zig suites:** fmt, install, test-unit, test-integration, test-simulation.
- **SDK suites:**
  - test-sdk-unit, test-session-features-sdk, test-readonly-dht-sdk;
  - every `*-sdk*` step that has no `--reference` driver.
- **Transport suites:** test-rtc-transfer, test-utp, test-utp-swarm-network.
- **v2 suites:** all 27 `test-v2-*` steps.
- **libtorrent 2.1.2 interop:** mse, ip-filter, holepunch, resume, ssl, settings.
- **Other checks:** `bun run check`, the test-reachability check.
- **uTP fuzzing:** the uTP code changed in this checkpoint, so 4 fuzz targets were run (connection, duplex, multiplexer, packet). Each ran at least 20K iterations; every verdict passed with a complete report and unchanged inputs.
- **`test-v2-utp-sdk-reference`:** passed once with a locally built libtorrent uTP driver, during the v2 seed work.

Not run here because they need a reference driver: the interop part of transport-fallback, seed-outgoing and shared-tcp.

## Changes since 20261119

### Your list

1. **Capacity.**
   - **Real limit:** macOS caps a process at 2048 threads (`kern.num_taskthreads`), and each download peer uses one I/O thread.
   - **Worker pool:** the engine sizes it to the threads actually available, as `min(requested, 3968, OS cap − threads in use − 64)`. If the pool is smaller than requested, it lowers `connections_limit` to match and refuses extra peers up front.
   - **New errors:** `ThreadLimitReached` (fewer than 96 threads available) and `ActiveTransfersAboveLoaded` (`active_transfers_max > transfers_max`; this was probably your InvalidEngineRequest).
   - **What now works:** 32×64×128, 16×128 and 8×255.
   - **Cost:** about 39 KiB plus 1 MiB of reserved stack per worker. See `docs/capacity.md`.
2. **`apply_settings` ordering.** Proxy exposure is checked against the state after the change. Disabled services (LSD, DHT, NAT and the listener) are then stopped, so one call is enough. Closing and reopening an engine now starts from default network settings.
3. **uTP behind a required SOCKS5.**
   - With the UDP associate, `transport: "utp"` and `"auto"` download for real from IPv4 and IPv6 seeds, with TCP refused.
   - IPv6 peers on the associate socket are no longer refused.
   - With `"auto"`, a SOCKS5 refusal on TCP falls back to uTP.
4. **`"auto"` means "whichever transports are enabled".** `start_seed` with no transport now means auto (flag bit 64; older SDKs that send 0 still mean TCP). TransportDisabled is returned only when no transport is enabled.
5. **`replace_trackers` / `add_tracker` after `seed_after_download` finishes.** The seeding phase runs an announcer that follows the current tracker list, and `reannounce` reaches it. A seed started with `announce_trackers: true` and no trackers can now be reannounced, instead of returning InvalidTrackerStatus.
6. **Super-seed with 2 downloaders.** The cause was the one-connection-per-IP rule: on loopback, the two downloaders dropped their connection to each other.
   - Loopback addresses are now exempt from that rule.
   - A duplicate PEX entry that failed the torrent is fixed.
   - The three-engine scenario completes.
   - This is a deliberate difference from libtorrent, which instead enables `allow_multiple_connections_per_ip` in its multi-client tests.
7. **Proxy and authentication errors** (AuthenticationRejected, ProxyRefused, a refusal on the associate) are now per-tracker or per-source failures. They no longer cause a torrent_error or the `failed` state. Changing the proxy live is not done, as agreed: remove, apply, then restart.
8. **WebRTC regression (0 bytes).** The download had no other peer source and was not set to `keep_discovering`, so it failed with NoPeers at once. Its automatic restart then cancelled the RTC session that had just connected. Now, whenever RTC trackers are set, a download waits for peers instead of failing. Covered by the new SDK test `rtc_transfer_network.ts`, which uses your exact setup and checks the bytes.

### Also in this checkpoint

- **DHT bootstrap:** accepts `host:port`, resolved locally. With a proxy set, hostnames are refused with ProxyHostnameUnresolved rather than resolved locally (no DNS leak).
- **IPv6 text:** IPv6 addresses are printed in RFC 5952 form (`::1`), so your normalisation is no longer needed.
- **v2 and hybrid seeds:**
  - Paused or queued `seed_after_download` handles give back their workspace; storage is reopened on resume or read.
  - `check_mode: "full"` and `force_recheck` work on v2 and hybrid (Merkle hashes, read-only).
  - `disable_pex` applies to every seed.
  - `trackers()` lists each tracker once per announced hash, with `info_hash_version: "v1" | "v2"`.
- **Idle seeds:** an idle auto-managed seed (with `dont_count_slow_torrents`, below `inactive_up_rate`) is paused to free its workspace for a queued torrent. It stops announcing until its next turn.
- **uTP:** abandoned dials now send a RESET, so the remote frees its slot immediately instead of after a timeout of about 9 s.
- **libtorrent settings:** 124 of 228 are covered (was 98). New:
  - per-phase peer timeouts: handshake, peer, request, piece, inactivity;
  - tracker timeouts, backoff and `announce_port`;
  - DHT policy: fail count, branching, routing IP restriction, BEP 42 enforcement;
  - socket buffers and DSCP;
  - `peer_fingerprint` and `handshake_client_version`;
  - webseed limits.

## SDK API changes (additive)

- `SeedOptions.transport` accepts and defaults to `"auto"`.
- `AnnounceEntry.info_hash_version`.
- New error codes: `ThreadLimitReached`, `ActiveTransfersAboveLoaded`, and others.
- 26 new `SessionSettings` keys.

## Behaviour changes to watch

- `start_seed` without a transport now means auto, not TCP.
- The listed IPv6 formatting.
- With RTC trackers set, `start` waits for peers instead of failing.
- Loopback peers don't count against one-connection-per-IP.
- An idle auto-managed seed can be paused by rotation.
- `trackers()` on a hybrid seed returns two entries per tracker.

## Known limits

- **Seeding behind a required SOCKS5:** not supported.
- **Download peers:** still one OS thread each, about 2000 in total on macOS.
- **Idle seeds:** no parking. A rotated idle seed stops announcing.
- **Inactive seeds and `active_limit`:** inactive seeds are not counted against `active_limit`.
- **Test flakes:** one idle-rotation assertion in `v2_seed_lifecycle_network.ts` flaked once under load, then passed 6/6 when isolated.
- **Untested builds:** Linux and Windows have never been run.
