# Tofu and architecture references audit

Read-only inspection on October 30, 2026. This document distinguishes observations in the
local sources from recommendations for zigtorrent. No test of Tofu or TigerBeetle was
run during this audit. No compliance or performance is inferred from this reading.

## Observed reference versions

| Reference | Version and identity | Observed state |
|---|---|---|
| Historical Tofu | HEAD `e4dab8e`, package `0.2.8` | WebTorrent in production in the committed sources |
| Original WebTorrent | `3.0.21`, types `3.0.0` | Exact versions in `HEAD:package.json` and `HEAD:bun.lock` |
| Local Tofu | package `0.2.9` | Uncommitted libtorrent migration and many other local changes |
| Local libtorrent | `2.1.2`, SHA `6da363d2994f17c0b3c0450d124cf73a31a73847` | Version pinned by `scripts/build-libtorrent.ts:13` |
| Local TigerBeetle | SHA `fad99b69f3182f0792c34c9d6c29015ae91735e6` | Study sources, not a dependency of zigtorrent |

Tofu is located in `/Users/teyik0/Documents/Tofu`, TigerBeetle in
`/Users/teyik0/Documents/tigerbeetle`. The historical lines below are viewed with
`git -C /Users/teyik0/Documents/Tofu show HEAD:src/api/modules/torrents/service.ts`: they do not
refer to the same lines as the modified local file.

Upstream sources: [Tofu](https://github.com/Teyik0/Tofu),
[WebTorrent](https://github.com/webtorrent/webtorrent),
[libtorrent](https://github.com/arvidn/libtorrent),
[TigerBeetle at the studied revision](https://github.com/tigerbeetle/tigerbeetle/tree/fad99b69f3182f0792c34c9d6c29015ae91735e6).

## Verified historical WebTorrent usages

In `HEAD:src/api/modules/torrents/service.ts`:

- Line 255: construction `new WebTorrent(engineOptions.network)`, global rate limiting,
  `seedOutgoingConnections` tuning, and event handling and closing.
- Line 1924: add with `deselect: true`, storage path, pause, and `storeCacheSlots: 0`.
  The system's file cache replaces a per-torrent piece cache.
- The `metadata` event validates paths and reserves files before verification or writing.
  Collisions destroy the torrent with `destroyStore: false`.
- Line 1979: client-specific peer handling, dependent on the behavior of WebTorrent 3.0.21.
- Line 2398: file selection and deselection according to user priorities.
- Line 2964: reporting of the actual engine version and transfer statistics.
- Line 3047: explicit use of the private APIs `_select` and `_deselect` with `stream: true` and of the
  bitfield for read ranges. Priority 20, look-ahead of 16 MiB, reservation of 30 s,
  maximum wait of 90 s, and end-of-file priority for first access.

Recommendation: pin this version and its lock for the historical benchmarks. Measure separately
the local native reference with its exact configuration. Streaming selections must remain
independent of file priorities; reproducing only the public signatures is not
enough to preserve Tofu.

## Verified local native migration

The files `native/libtorrent/`, `scripts/build-libtorrent.ts`, and
`src/api/modules/torrents/native.ts` are untracked at inspection time. The package, the lock,
the services, and many tests are also modified. They must be preserved.

`native/libtorrent/binding.d.ts` exposes `open`, `command`, `poll`, `close`, and `createTorrent`.
The contract covers interfaces and ports, inbound/outbound TCP, µTP, DHT and bootstrap, LSD, PEX,
NAT-PMP/UPnP, IP blocking, HTTP/SOCKS5 proxies, encryption, STUN, and connection limits.

The commands and snapshots cover metadata admission before opening storage, original
and renamed paths, priorities, rarest/sequential, super-seeding, read-only shared
sources, resume, streaming ranges, flush, MSB-first bitfield, trackers, and per-transport statistics.
`NativeClient` and `NativeTorrent` convert this data into events consumed by the services.
`NativeTorrent.done` is published after the disk flush; this detail protects readers from a
download completion announced before the bytes are available on disk.

The local CMake enables WebTorrent and Node-API v8, and uses Boost/OpenSSL. These dependencies serve
the existing native reference; they are not permitted for the zigtorrent engine.

## Tofu verifications to keep

The scenarios in `tests/torrents/` cover exact transfers, pause/resume, crash and shutdown,
interrupted initialization, verification, queues, rate and seeding limits,
creation, renames, and recovery, data sharing, streaming and flush, proxy without fallback
direct route, encryption, IPv6, DHT, UDP trackers, µTP, and WebRTC.

The local test `tests/torrents/webrtc.test.ts:21` transfers 512 KiB via a WebSocket tracker without
STUN or TCP connection, verifies the WebRTC transport on both sides, and compares the final bytes.
It is an existing integration requirement, not a current proof for zigtorrent.

The rules of `Tofu/AGENTS.md` mandate the local skill
`.agents/skills/tofu-verify/SKILL.md`, `bun fix && bun tscheck`, a targeted integration with real
peers, and a full build for native or packaging changes. `src/lib/client.ts` is
protected. All new content in Tofu must be in English.

## TigerBeetle: observations in the real code

The following paths are relative to the TigerBeetle revision indicated above:

| Source | Observation | Recommended application |
|---|---|---|
| `docs/TIGER_STYLE.md:90` | Explicit control, no recursion | Bounded parsers and transitions |
| `docs/TIGER_STYLE.md:151` | Initial allocation, no allocation after initialization | Core budgets and pools |
| `docs/TIGER_STYLE.md:162` | Functions limited to 70 lines | Compliance with local rules |
| `src/message_pool.zig:189` | Buffers/messages allocated up front then free-list | Packet and connection reuse |
| `src/io.zig` | Compile-time selection of Linux/Darwin/Windows backends | Explicit per-platform capabilities |
| `src/io/common.zig`, `src/io/darwin.zig` | Explicit operations and completions | Separate protocol state from I/O |
| `src/testing/io.zig` | Controlled completion queue | Reproducible simulated I/O |
| `src/testing/time.zig` | Tick-based clock and adjustable drift | Timings without real time |
| `src/testing/storage.zig` | Injected disk latencies and faults | Resume after interruption and errors |
| `src/testing/packet_simulator.zig` | Seed, losses, retransmissions, partitions, delays, path capacity | Hostile network simulation |
| `src/testing/fuzz.zig`, `src/fuzz_tests.zig`, `src/vopr.zig` | Seed-based fuzzing and simulation | Reproduce every failure |
| `src/clients/node/node.zig`, `src/clients/node/src/translate.zig` | Node-API, validation, callback into the JS thread | Typed native boundary and explicit life cycle |

Warning: TigerBeetle's Node bindings allocate packets and buffers per request,
reallocate some responses, and configure the thread-safe function with an unbounded queue
(`max_queue_size = 0`). Copying these choices would violate the zigtorrent requirements. Provide distinct
budgets for core, binding, JS, and transport, with explicit saturation. The browser keeps
its own internal allocations; the memory of the WASM core does not bound them.

License verified in `TigerBeetle/LICENSE` and `src/clients/node/LICENSE`: Apache-2.0. The
study of principles adds no dependency. Resuming code would require attribution and compliance
with license obligations; no code was resumed during this audit.

## Yuku and audit limits

The user subsequently identified the TypeScript parser written in Zig. The official
reference is yuku-toolchain/yuku at commit 118ea7f75b6bf850ea4f64ff8a97353cf425e5e3.
Actual AST, parser, Node-API, transfer and traversal sources were examined; see
[Yuku architecture audit](yuku-architecture-audit.md) for observations and the
explicit differences from our allocation/recursion rules.

This audit neither validates the full safety of the existing implementations nor interoperability.
The observed versions identify the references to pin. Subsequent partial native loopback
benchmarks and regressions are retained in bench/v1 with their own fingerprints; the final
WebTorrent/Tofu SDK comparison remains outstanding. No zigtorrent integration of Tofu is
validated yet.
