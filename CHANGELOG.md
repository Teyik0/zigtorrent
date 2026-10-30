# Changelog

All notable changes to ZigTorrent are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- Bencode codec — iterative parser with fixed-capacity stack, zero allocations
- BitTorrent handshake encoder and validator (`src/handshake.zig`)
- Peer wire protocol codec — all 9 v1 message types, fragmented receive, backpressure (`src/peer_message.zig`)
- Piece assembler — bounded block slots, SHA-1 integrity verification, corruption retry (`src/piece.zig`)
- Peer state machine — choke/interest, availability bitmap, bounded in-flight requests, expiry (`src/peer_state.zig`)
- TCP download command `fetch` — single peer, piece-by-piece verify and write, exclusive file creation
- TCP seeding command `seed` — pre-verify full file, single-piece cache, tamper detection mid-session
- BEP matrix (`docs/bep-matrix.md`) — 57 explicit entries with status, dependencies, and platform notes
- Architecture and Tofu audit (`docs/tofu-and-architecture-audit.md`)
- Progress tracker (`docs/progress.md`)
- Fuzz targets for Bencode, handshake, peer message, and peer state
- `lefthook.yml` — pre-commit format and build check
