# ZigTorrent

BitTorrent engine written from scratch in Zig, with bounded preallocated core storage
and no production dependencies.

[![CI](https://github.com/Teyik0/zigtorrent/actions/workflows/ci.yaml/badge.svg)](https://github.com/Teyik0/zigtorrent/actions/workflows/ci.yaml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

## What is it?

ZigTorrent aims to provide a complete BitTorrent engine with:

- **Zig core** — shared library with zero runtime allocations, fixed-capacity pools, flat data structures
- **Native bindings** — direct Bun FFI and Node-API for Node, sharing the Zig engine
- **WASM target** — browser-compatible build with a minimal JS adapter for network APIs
- **TypeScript SDK** — fully typed, covering both Node and browser targets
- **Tofu integration** — engine replacement and reproducible performance comparisons

The engine is written from scratch in Zig, with TypeScript runtime adapters.
SDK development tools are separate from production dependencies.

## Benchmark and compatibility evidence

The [native/SDK benchmark suite](bench/suite/README.md) records repeatable scenarios, raw samples,
CPU/RSS accounting, hashes and Bun-inspired methodology.
[Official libtorrent tests and Zig corpus checks](bench/upstream/README.md) have separate results:
C++ reference tests do not run against Zig.

## Status

> **0.1.6 is the current release.** Native v1, v2 and hybrid transfers and the Bun/Node SDK work.
> Full BitTorrent/WebTorrent coverage is incomplete and the API can change before 1.0.

| Platform | SDK binary | Support |
|----------|------------|---------|
| macOS arm64 | Yes | Full Zig and SDK test suites pass in CI |
| Linux x64 | Yes | Full Zig and SDK test suites pass in CI |
| macOS x64, Linux arm64 | Yes | Cross-compiled, not tested |
| Windows x64 | Yes | Full Zig and SDK test suites pass in CI |

| Layer | Status |
|-------|--------|
| Bencode codec | ✅ Done |
| BitTorrent handshake | ✅ Done |
| Peer wire protocol (v1 messages) | ✅ Done |
| Piece integrity (SHA-1, assembly) | ✅ Done |
| Peer state machine | ✅ Done |
| TCP download (`fetch`) | Single/multi-file v1, up to 64 files |
| TCP seeding (`seed`) | Single/multi-file v1, two simultaneous peers, bounded total connections |
| Disk resume | SHA-1 revalidation, CLI and native SDK |
| Magnet metadata / discovery | v1 discovery; pure-v2 btmh with up to16 literal peers, verified BEP9/layers, CLI and SDK |
| Tracker HTTP/HTTPS (BEP 3) | Native discovery/lifecycle; restricted TLS with explicit Ed25519, ECDSA or RSA trust root |
| Peer exchange | Incoming/outgoing IPv4/IPv6 PEX during native public v1 data transfer; [incoming-only v2/hybrid PEX](docs/native-v2-pex-plan.md) verified through Bun/Node over TCP/uTP |
| DHT discovery / seed publication | Bounded IPv4/IPv6 lookup and periodic announce_peer, explicit bootstrap, CLI and SDK |
| Multi-peer download | Two data peers per torrent with eight pending blocks each |
| uTP transport (BEP 29) | Native IPv4/IPv6 [v1/v2/hybrid CLI](docs/cli-transports.md), shared-port seeding and [v1 magnet SDK download/streaming](docs/native-utp-download.md); [persistent v1/v2/hybrid SDK transfer and seeding](docs/native-v2-utp.md) |
| Torrent v2/hybrid (BEP 52) | Bounded native v2/hybrid transfer, magnets, verified ranges, selection and hash proofs; broader scheduling remains incomplete |
| Bun / Node SDK | Direct Bun FFI or Node-API; typed asynchronous engine, v1/v2/hybrid transfers and inspection |
| Mutable file priorities | Opt-in v1/v2/hybrid generations, storage transactions and verified offline reuse; [bounds and verification](docs/native-v2-dynamic-selection.md) |
| Global availability | Owned bitmap and bigint counters through both native backends; [scope, tests and flush distinction](docs/native-global-availability.md) |
| Metadata persistence | Owned metainfo export and v1/v2/hybrid import into a new process; disk rehash, tracker/DHT repair and post-flush seeding under Bun/Node; [contract and limits](docs/native-v2-metadata-persistence.md) |
| Native range streaming | Independent reader reservations, 16 MiB anticipation and per-reader flush fences; [tested scope](docs/native-stream-reservations.md) |
| Partial incoming seeding | Static and mutable selected downloads serve verified pieces on the same handle; TCP/uTP [SDK and libtorrent checks](docs/native-dynamic-seeding.md), with explicit DHT and platform limits |
| WASM + TypeScript SDK | v1 inspection, metainfo or BTIH/BEP9 download, verified public v1 seeding; one browser peer per instance |
| WebRTC DataChannels | Browser direct channel or bounded WebTorrent tracker signaling; native WebRTC pending |
| Tofu integration | ⏳ Planned |
| Benchmarks vs libtorrent | ⏳ Planned |

## Install the SDK

```sh
bun add @zigtorrent/sdk
npm install @zigtorrent/sdk
```

The package includes the native addon for every platform above. See the
[SDK guide](sdk/README.md) and the [examples](sdk/examples).

## Requirements

- [Zig](https://ziglang.org/download/) ≥ 0.17.0

## Usage

`zig build` installs both `zig-out/bin/zigtorrent` and its shorthand `zig-out/bin/zt`.
Both accept the same commands.

```sh
# Download from a single peer
zig-out/bin/zigtorrent fetch file.torrent IP:port output-file

# Create a v1 torrent from one file, with optional piece size and tracker
zig-out/bin/zigtorrent create source.bin source.torrent 262144

# Seed to a single peer
zig-out/bin/zigtorrent seed file.torrent IP:port source-file

# Seed to three peers in all, for at most 30 seconds
zig-out/bin/zigtorrent seed file.torrent IP:port source-file 30000 3
```

Every `seed` command takes the time and the number of connections last. The default is one
connection, and the exit code then tells whether that peer was served without an error. With
several connections, a peer that fails leaves alone: `peer 192.0.2.1:6881 left: <error>` goes to
stderr and the others are served. The exit code is 0 once all the connections have been used. It is
1 when the time runs out first, or on a local error such as damaged data.

## Build

```sh
zig build          # Build the binary
zig build test     # Run all Zig unit, integration and simulation tests
zig build test-unit # Run unit and native ABI tests
zig build test-integration # Run real-process and loopback network tests
zig build test-simulation # Run deterministic peer/wire/piece fault simulations
zig build test-simulation -Dsimulation-seed=42 # Replay a numeric seed
zig build test-transfer-deadline # Test pure transfer/operation deadline arithmetic
zig build sdk      # Build Bun/Node engine SDK and browser WASM SDK
zig build test-sdk-unit # Test SDK codecs and bindings without network fixtures
zig build test-sdk # Test SDK and real native transfers under Bun and Node
```

The integration suite launches the built CLI as a separate process and uses independent
Zig peers, trackers and DNS responders over loopback. It requires no Python or external
network. The UDP retransmission scenario deliberately takes 15 real seconds. CI runs
unit, integration and simulation targets separately; `zig build test` runs all locally.

The existing `test-tcp`, `test-storage-network`, `test-tracker-network`,
`test-metadata-network`, `test-magnet-network`, `test-metadata-seed` and
`test-magnet-tracker` commands remain compatibility aliases for the complete Zig
integration suite. Combining aliases in one invocation runs the suite once.
See [the migration coverage map](docs/test-migration.md) for all 115 ported scenarios.

The deterministic simulation runs the production peer state machine, message receiver
and piece assembler using fixed buffers and a virtual millisecond clock. A numeric
seed chooses block order, fragmentation and delay. It injects loss, late responses,
choke, partial-frame disconnection and corruption, then checks eventual byte-exact
recovery in a healthy phase. Every seed is replayed twice and its schedule trace
and outcome compared; failures print the replay command. Pinned seeds include zero
and the maximum `u64`. This is a peer/wire/piece simulation, not a complete engine,
disk or OS simulator, and does not replace the real-process integration tests.

## Architecture

ZigTorrent studies [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md)
and [Yuku's indexed structures](docs/yuku-architecture-audit.md), while enforcing
its own stricter allocation and recursion constraints:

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
- [Native SDK API, memory budgets and limits](docs/native-sdk-engine.md)
- [DHT seed publication, network bounds and limits](docs/dht-seeding.md)
- [Peer exchange and bounded publication](docs/peer-exchange.md)
- [Upload while downloading and memory budgets](docs/download-upload.md)
- [Observed rarest-first and reproducible selection measurements](docs/rarest-first.md)
- [Multi-file storage, resume and path confinement](docs/multi-file-storage.md)
- [Native verified reads and range priority](docs/native-streaming.md)
- [BEP52 hash layers, proofs and verified seeder reads](docs/hash-service.md)
- [Verified uploads during v2 downloads](docs/v2-download-upload.md)
- [Initial file selection for v2 and hybrid torrents](docs/v2-file-selection.md)
- [Browser v1 seeding, source ownership and real WebTorrent tests](docs/browser-seeding.md)
- [Native v1/v2/hybrid download-to-seeding and offline resume](docs/native-auto-seeding.md)
- [Long native transfers and short operation deadlines](docs/native-transfer-timeouts.md)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE) © 2026 teyik0

See [receiving piece withdrawals](docs/dont-have.md).

Native magnet downloads support [initial file selection](docs/file-selection.md)
with verified crossing pieces and resume.

The separate [incoming DHT service](docs/dht-server.md) supports token-protected
peer publication and real trackerless transfers through an explicit bootstrap.
Its [flat routing table](docs/dht-routing.md) verifies contacts, follows explicit
bootstrap referrals and refreshes stale buckets. An explicit
[routing cache](docs/dht-routing-cache.md) adds atomic checkpoints and revalidation
after restart. The native Engine/SDK now exposes an optional
[DHT listener with graceful close](docs/native-dht-listener.md). Public transfers
can use its returned address explicitly; private transfers remain excluded.
Automatic public bootstrap and external-IP consensus remain incomplete.

[Native HTTP trackers](docs/http-trackers.md) now support bounded discovery and
download/seeding announcements, alongside UDP. HTTPS uses an explicit trust root
and the restricted TLS profile described below.

An offline [restricted certificate-chain verifier](docs/certificate-validation.md)
is available through `verify-chain` and is used for native HTTPS trackers.

The [restricted TLS transport](docs/tls-client.md) supports `tls-get` with an explicit
DER root. Native tracker/SDK downloads and seeding expose the same explicit trust
configuration. The separate [tls-get-pem command](docs/pem-trust.md) accepts a
bounded explicit PEM bundle. General public Web PKI support remains incomplete.


[Direct pure-v2 download and resume](docs/v2-download.md) are available through
fetch-v2 and resume-v2 with complete metainfo and an explicit TCP peer. Pieces
are Merkle-checked before writes; real libtorrent2.1.2 interoperability is recorded.
The native SDK also supports bounded v2 discovery, hybrid magnets and seeding.
Seeders serve [leaf and upper-layer proofs](docs/hash-service.md) from verified
data. [Browser v1 downloads](docs/browser-download.md) use a WebRTC DataChannel and caller
storage, with optional [WebTorrent tracker signaling](docs/webtorrent-signaling.md) and
authenticated [BTIH/BEP9 magnets](docs/browser-magnets.md).
[Browser public v1 seeding](docs/browser-seeding.md) verifies an existing source and serves
metadata and data to one peer through a tracker responder. Real WebTorrent 3.0.21 tests
cover both directions. Persistent browser multi-peer service, broader discovery, native
WebRTC, broader v2 scheduling and complete Tofu integration remain incomplete; the
[matrix](docs/bep-matrix.md) records the exact limits.


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](docs/native-v2-utp.md). Earlier checkpoint counts are historical.
