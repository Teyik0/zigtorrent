# Changelog

All notable changes to ZigTorrent are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.1.1] - 2026-12-21

Windows support: the full Zig and SDK test suites now pass on Windows, Linux and macOS in CI.

### Fixed

- Windows datagram receives survive stale ICMP errors, and an oversized datagram is
  reported as truncated
- Windows TCP listeners refuse a second listener on the same address, and listeners on
  port 0 pick a random dynamic port that both TCP and UDP can bind
- TCP seed listeners queue concurrent dials instead of refusing them when Windows
  answers a full backlog with a reset
- Banned and evicted TCP streams are aborted so pending Windows reads end
- uTP drains queued datagrams before sending a FIN, and the incoming uTP listener
  stops promptly on engine close
- Windows symlink rereads accept native separators, and the DHT lock rejects a
  symlink to a directory
- The SDK reads the native addon header without `Bun.mmap` and resolves paths with
  `fileURLToPath`, so it loads on Windows
- `metadata_received` is posted before the first `piece_finished`, and
  `torrent_finished` after the last piece and file alerts

### Known limitations

- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The SDK is distributed as a tarball on the GitHub release, not on npm
- The API can change before 1.0

## [0.1.0] - 2026-12-20

First public release: a BitTorrent engine in Zig with a command line client and a
TypeScript SDK for Bun, Node and the browser.

### Known limitations

- Windows is experimental: the SDK binary is provided, but part of the test suite fails there
- On Linux, a few time-bound tests on large v2 pieces still fail on slow Debug CI runners
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The SDK is distributed as a tarball on the GitHub release, not on npm
- The API can change before 1.0

### Added
- 26 more `settings_pack` keys with real effect (124 of 228 covered): per-phase peer
  timeouts, peer list and PEX source limits, peer socket buffers and DSCP, tracker client timing and backoff,
  `announce_port`, peer fingerprint and client version, DHT routing policy and search
  branching, web seed limits; saved, loaded, exposed in the SDK and round-tripped with
  libtorrent 2.1.2
- `download_peers_max` engine capacity (default 32, up to 255): v1, v2 and hybrid download
  swarms keep per-peer state in a lazily committed startup arena per active workspace
- Resume and smart-ban peer bans now refuse tracker, PEX, incoming, holepunch and RTC peers;
  `disable_pex` also applies to v2 and hybrid swarms
- Native SDK resolved metadata, verified reads during transfer and file-range
  prioritization with 16 MiB lookahead; working Bun ReadableStream example
- Pure bounded piece picker, atomic verified-read publication and streaming
  network tests under actual Bun and Node processes
- Bounded multi-file v1 storage shared by CLI and native SDK downloads,
  resume and CLI seeding, including cross-file pieces and path confinement
- Multi-file network tests under Bun/Node and CLI, plus deterministic opening/
  flush fault injection and bounded metadata-layout fuzzing
- Native SDK engine: Bun FFI and Node-API asynchronous v1 magnet downloads,
  two fixed slots, atomic progress, pause/resume/remove/close and post-flush completion
- Real Bun and Node SDK transfer tests, including pause, corruption repair,
  output exclusivity, saturation, stale handles and socket cleanup
- Bencode codec — iterative parser with fixed-capacity stack, zero allocations
- BitTorrent handshake encoder and validator (`src/peer/handshake.zig`)
- Peer wire protocol codec — all 9 v1 message types, fragmented receive, backpressure (`src/peer/message.zig`)
- Piece assembler — bounded block slots, SHA-1 integrity verification, corruption retry (`src/torrent/piece.zig`)
- Peer state machine — choke/interest, availability bitmap, bounded in-flight requests, expiry (`src/peer/state.zig`)
- TCP download command `fetch` — single peer, piece-by-piece verify and write, exclusive file creation
- TCP seeding command `seed` — pre-verify full file, single-piece cache, tamper detection mid-session
- BEP matrix (`docs/bep-matrix.md`) — 57 explicit entries with status, dependencies, and platform notes
- Architecture and Tofu audit (`docs/tofu-and-architecture-audit.md`)
- Progress tracker (`docs/progress.md`)
- Fuzz targets for Bencode, handshake, peer message, and peer state
- `lefthook.yml` — pre-commit format and build check

### Fixed

- Active uTP close repeats the final ACK within operation and global deadlines,
  recovering finite ACK loss without extending the existing close grace

- Standalone uTP skips final-ACK grace after a confirmed passive FIN exchange;
  active and simultaneous closes retain their existing grace interval
- Batched ACK fuzz fixtures include the configured reader workload in their
  bounded iteration budget, with regressions for both minimum-reader failures
- Pieces finished while file priorities change are requested again instead of stalling the transfer
- A peer sending corrupt data is banned for that torrent only and never added to the user's IP filter
- One deadline covers every retry while a download waits for peers
- Peer sockets disable Nagle coalescing, so small protocol messages are sent immediately
- The DHT routing cache is synced to disk on Linux through a readable directory handle

[Unreleased]: https://github.com/Teyik0/zigtorrent/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/Teyik0/zigtorrent/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/Teyik0/zigtorrent/releases/tag/v0.1.0
