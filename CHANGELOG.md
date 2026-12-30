# Changelog

All notable changes to ZigTorrent are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.1.5] - 2026-12-30

Fixes v2 and hybrid downloads that could stop for good. The SDK API does not change.

### Fixed

- A v2 or hybrid download no longer stops for good when a peer connects to it and announces
  its listen port, as libtorrent and Transmission do. No block was requested any more from any
  peer, and no error was reported

### Known limitations

- The known limitations of 0.1.4 still apply

## [0.1.4] - 2026-12-28

Gives memory back on Windows, and fixes `snapshot()` on a seed with several peers. The SDK API
does not change.

### Fixed

- On Windows, pausing or removing a torrent gives the memory of its workspace back to the
  system. The engine used to write zeroes over the whole workspace, so 30 paused torrents
  could hold 13 GB, and pausing them took several seconds
- On Windows, a torrent that finishes its download no longer keeps the memory it used to
  download while it seeds
- `snapshot()` works on a torrent that seeds to more than two peers. It returned
  `InvalidEngineSnapshot`, and so could `connect_peer()`, `pause()` and `resume()` although
  the engine had done the work

### Known limitations

- On Windows, a running torrent still reserves its whole workspace against the memory limit
  of the system, 435 MB with 128 seed peers and 64 download peers. Lower
  `capacity.seed_peers_max` or `capacity.active_transfers_max` to reduce it
- When Windows refuses that memory, a started or resumed torrent waits and starts as soon as
  the memory is available. Reading a paused torrent with several files returns
  `ActiveTransfersExhausted` meanwhile, and adding a torrent can fail with `OutOfMemory`
- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The API can change before 1.0

## [0.1.3] - 2026-12-23

Fixes two issues listed as known limitations of 0.1.2. The SDK API does not change.

### Fixed

- A peer is no longer dropped when verifying and writing one piece takes longer than its
  timeout: time spent on local work does not count against the peer, in v1 and v2
- On Windows, the SDK no longer writes a stack trace to stderr when it picks a port that
  the system reserves, so a parent process that pipes stderr cannot block on it

### Known limitations

- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The API can change before 1.0

## [0.1.2] - 2026-12-22

Fixes a v1 download that one corrupt peer could stop, and packet loss on Windows.
Every CI job passes on Windows, Linux and macOS.

### Fixed

- A v1 download no longer ends with `PieceNotDownloading` when a peer sends corrupt data
  while another peer is writing into the same piece
- Windows keeps a datagram that arrives as a receive deadline expires, so uTP, DHT and
  UDP trackers no longer lose packets there
- A uTP seed no longer reports `ConnectionReset` when the peer resets after both sides
  have finished
- A seed keeps a uTP peer that is still acknowledging uploaded data
- A started download reads `checking_files` until its existing files are scanned
- On Bun, a close that reports a gateway error releases the engine first, so a new engine
  can open right after it
- Debug builds of the command line client no longer write a stack trace for system errors
  they handle

### Added

- The SDK is published on npm as `@zigtorrent/sdk`

### Known limitations

- On Windows, the SDK can write a long trace to stderr when it picks a port that the
  system reserves, before it tries another one. A parent process that pipes stderr must
  read it, or the pipe can fill and block
- A peer is dropped and dialed again when verifying and writing one piece takes longer
  than its timeout, for example 64 MiB pieces on a very slow disk. No verified data is lost
- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The API can change before 1.0

## [0.1.1] - 2026-12-21

Windows support. Some Zig and SDK tests still failed in CI on Windows, and one on Linux.

### Known issues, fixed in 0.1.2

- One peer sending corrupt data can end a whole v1 download with `PieceNotDownloading`
- Windows can lose a datagram that arrives as a receive deadline expires, which affects
  uTP, DHT and UDP trackers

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

- On Windows, the SDK can write a long trace to stderr when it picks a port that the
  system reserves; a parent process that pipes stderr must read it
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

[Unreleased]: https://github.com/Teyik0/zigtorrent/compare/v0.1.5...HEAD
[0.1.5]: https://github.com/Teyik0/zigtorrent/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/Teyik0/zigtorrent/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/Teyik0/zigtorrent/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/Teyik0/zigtorrent/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/Teyik0/zigtorrent/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/Teyik0/zigtorrent/releases/tag/v0.1.0
