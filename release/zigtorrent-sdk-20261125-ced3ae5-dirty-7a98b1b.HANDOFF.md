# zigtorrent SDK checkpoint 2026-11-25

**Tarball:** `zigtorrent-sdk-20261125-ced3ae5-dirty-7a98b1b.tgz` (read-only; earlier checkpoints are kept).

- **SHA-256:** `7a98b1b75f7ef6ed0dc6abea49ffca3013f3bcd05590b7a64d7e62e7961e5468`
- **Size:** 13.66 MB packed, 5 ReleaseSafe native builds (darwin-arm64, darwin-x64, linux-x64, linux-arm64, win32-x64).
- **Smoke test on darwin-arm64:** the tarball installs, and an Engine opens and closes under Bun 1.4.5 and Node v24.4.0.
- **Not run:** the Linux and Windows builds.

**ABI and SDK API:** no change since 20261120b. Error code 524 (`PortMappingCleanupPending`) stays in the table but is no longer returned.

## Behaviour changes

### Port mapping: prompt stop

- One cancellation could be absorbed while the worker cleaned up a provider (for example a NAT-PMP delete). The worker then moved on to UPnP and never exited, so stop waited forever. The worker now checks a stop flag at every step.
- Each stop has 500 ms in total to delete mappings, across NAT-PMP, PCP, PCP IPv6 and UPnP. Before, a silent gateway could cost 3 s per UPnP or PCP request.
- A gateway that does not answer these deletions no longer makes `close()` return an error. A refusal still does. Undeleted mappings expire with their lease; permanent UPnP leases remain.
- When listener ports change, a UPnP mapping that could not be deleted in time is deleted later by the worker. It no longer blocks mapping until the engine is reopened.

### WebRTC discovery

- A download makes one offer at a time per info hash. Its sibling session starts once the first is connected or its attempt has ended, so the tracker has no sibling to send the offer to. Hybrid hashes are independent.
- Engine peer IDs carry a keyed tag per info hash. A seed declines offers from its own engine and keeps waiting; a download refuses answers from its own engine.
- An unanswered offer is dropped after 8 s and replaced about 1 s later with a fresh one. Tracker connection is limited to 8 s per tracker, and ICE/DTLS setup to 15 s.
- A seed session leaves the tracker swarm once it has answered, and a download session once it is connected. WebSocket tracker counts therefore exclude busy sessions.
- Detaching a torrent no longer hangs when cancellation lands while a session is closing.

## Gates passed on this tree

- fmt, `zig build`, `test-unit`, `bun run check`
- `test-rtc-transfer`, `test-webrtc`, `test-natpmp-sdk`, `test-native-abi`
- `test-webtorrent-engine`, `test-native-rtc-webtorrent` (WebTorrent 3.0.21)
- `rtc_transfer_network.ts` under Bun and Node, all 4 variants, with the packaged addon
- New port mapping stop tests: silent gateway, blackholed connect, stalled exchange, between requests, silent NAT-PMP/PCP, port change, engine close. Port mapping suite repeated 5 times.
- Engine RTC suite: 24 runs, 240 sibling convergences, 0 failures.
- Real bittorrent-tracker, 2 processes, 128 KiB/s limit, packaged addon: 45 immediate and 45 late-storage transfers, 0 failures. On the late-storage case, the 20261120b addon failed 4 of 36.

**Not run:** the rest of the 81-step gate, including the libtorrent interop steps, and Tofu's own tests.

## Known limits

- A WebRTC session still ends after 60 s, setup time included, then reconnects.
- Offers sent to another downloader or to a dead peer still cost one 8 s retry.
- Earlier limits from 20261120b are unchanged.
