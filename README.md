# ZigTorrent

BitTorrent engine written from scratch in Zig — zero dependencies, zero runtime allocations, TigerStyle architecture.

[![CI](https://github.com/Teyik0/zigtorrent/actions/workflows/ci.yaml/badge.svg)](https://github.com/Teyik0/zigtorrent/actions/workflows/ci.yaml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

## What is it?

ZigTorrent is a complete BitTorrent engine targeting:

- **Zig core** — shared library with zero runtime allocations, fixed-capacity pools, flat data structures
- **Native Node.js bindings** — N-API addon for drop-in WebTorrent replacement
- **WASM target** — browser-compatible build with a minimal JS adapter for network APIs
- **TypeScript SDK** — fully typed, covering both Node and browser targets
- **Tofu integration** — replacing WebTorrent with measured performance improvements

All code is written from scratch in Zig. No external dependencies.

## Status

> **Early development** — core protocol layer functional, network discovery and bindings in progress.

| Layer | Status |
|-------|--------|
| Bencode codec | ✅ Done |
| BitTorrent handshake | ✅ Done |
| Peer wire protocol (v1 messages) | ✅ Done |
| Piece integrity (SHA-1, assembly) | ✅ Done |
| Peer state machine | ✅ Done |
| TCP download (`fetch`) | ✅ Done |
| TCP seeding (`seed`) | ✅ Done |
| Disk resume | 🔄 In progress |
| Tracker HTTP (BEP 3) | ⏳ Planned |
| DHT (BEP 5) | ⏳ Planned |
| Multi-peer download | ⏳ Planned |
| uTP transport (BEP 29) | ⏳ Planned |
| Torrent v2/hybrid (BEP 52) | ⏳ Planned |
| Node.js native bindings | ⏳ Planned |
| WASM + TypeScript SDK | ⏳ Planned |
| WebRTC DataChannels (BEP 55) | ⏳ Planned |
| Tofu integration | ⏳ Planned |
| Benchmarks vs libtorrent | ⏳ Planned |

## Requirements

- [Zig](https://ziglang.org/download/) ≥ 0.17.0

## Usage

```sh
# Download from a single peer
zig-out/bin/zigtorrent fetch file.torrent IP:port output-file

# Seed to a single peer
zig-out/bin/zigtorrent seed file.torrent IP:port source-file
```

## Build

```sh
zig build          # Build the binary
zig build test     # Run all tests
```

## Architecture

ZigTorrent follows [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md) and Yuku Data-Oriented Design principles:

- **No runtime allocations** — all memory preallocated at initialization
- **No pointer graphs** — flat arrays indexed by `u32` offsets
- **No recursion** — iterative parsers with fixed-capacity stacks
- **Bounded everything** — queues, connections, caches, requests all have explicit limits and backpressure
- **Untrusted inputs** — all network and file data validated with explicit errors, never `unreachable`
- **Zero comments** — self-explanatory code through precise naming and explicit types

See [AGENTS.md](AGENTS.md) for contributor and agent guidelines, and [docs/](docs/) for the BEP matrix and architecture audit.

## Documentation

- [BEP Matrix](docs/bep-matrix.md) — all BitTorrent Enhancement Proposals with implementation status
- [Architecture & Tofu Audit](docs/tofu-and-architecture-audit.md)
- [Progress & Milestones](docs/progress.md)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE) © 2026 teyik0
