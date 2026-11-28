# Native v1 download comparison

The measured clients are a Zig CLI and a minimal C++ executable linked directly to
upstream libtorrent. Neither measured process uses Bun, Node, Tofu, or a JS binding.
The Bun parent only generates fixtures and launches native processes. It is excluded
from client timing, CPU and RSS. No production dependency or Tofu file is changed.

## Reproduce on macOS

Requires an existing libtorrent development installation, Boost headers, pkg-config,
Clang, Zig and Bun. The external libraries are the comparison target, not ZigTorrent
production dependencies. This run used Homebrew libtorrent-rasterbar 2.1.2_2,
Apple Clang 17.0.0, Zig 0.17.0 and Bun 1.4.4 on Apple M2, macOS Darwin 25.3.0.

```sh
zig build -Doptimize=ReleaseFast --prefix /tmp/zigtorrent-bench-release
c++ -std=c++17 -O3 -DNDEBUG -I/opt/homebrew/opt/boost/include \
    bench/v1/libtorrent.cc $(pkg-config --cflags --libs libtorrent-rasterbar) \
    -o /tmp/zigtorrent-bench-release/libtorrent-client
bun bench/v1/run.ts /tmp/zigtorrent-bench-release/bin/zigtorrent \
    /tmp/zigtorrent-bench-release/libtorrent-client \
    /opt/homebrew/opt/libtorrent-rasterbar/lib/libtorrent-rasterbar.2.1.dylib \
    bench/v1/results-native-macos-arm64.json
```

The library argument must identify the dylib actually linked by the reference client.
Check with `otool -L`; this run's linkage is retained in native-linkage.txt. The JSON
records both executable hashes, the libtorrent dylib hash, reported version, host,
fixture parameters and all trial results. The library reports version 2.1.2.0.
The C++ reference uses the installed library unchanged, with its native disk backend.
Its alert mask enables error, status, storage, peer and connection events required
by the harness. Per-block progress and session/torrent/peer diagnostic logging are
disabled. Older archived binaries enabled all alerts; keep their results grouped
by executable fingerprint rather than mixing the two configurations.

The runner also accepts optional `SIZE_MIB PIECE_KIB` arguments after the report
path. See [additional scenarios](scenarios.md) for the 1 GiB transfer and 1 MiB
piece experiments. Fixture generation and file hashing use reusable buffers.
An additional mode after those arguments selects `fresh` (default), `half`
(preexisting valid prefix) or `complete` (full-file revalidation). See the
[resume benchmark](resume.md) for protocol, results and rate definitions.
The [independent-seeder matrix](matrix.md) adds `corrupt-one`, `corrupt-many`
and `multi64` modes, plus a final optional `SEEDER` argument (`zig` by default,
`libtorrent` for the native reference seeder). Its updated reference executable
requires a new control run; older report fingerprints refer to older executables.

## Protocol

256 MiB deterministic single-file v1 torrent, 256 KiB pieces, one TCP peer on loopback.
DHT, LSD, PEX, NAT discovery, uTP and encryption are disabled; no tracker is provided.
Both clients use sequential download from a fresh copy of the same Zig seeder.
Source verification and listener readiness complete before timing. Cache is warm;
each output is fresh. One warmup per client is discarded, then five trials per client
are measured with alternating execution order.

Wall time spans native client launch through exit: initialization, connection,
SHA-1 verification, writing, flush and shutdown are included. The C++ client waits
for torrent_finished_alert, requests flush_cache, waits for cache_flushed_alert,
destroys the session, then explicitly fsyncs the output. It does not poll JavaScript
or take application snapshots. Alert waiting and the download have a 120 s deadline;
the parent applies a 130 s process deadline and a bounded seeder readiness wait.

macOS `/usr/bin/time -l` measures the native client's CPU seconds and peak RSS.
The source peer and parent driver are excluded. Independent full-output SHA-256
verification happens after timing and must pass for every accepted measurement.
RSS is resident memory, not virtual/reserved memory or an allocation guarantee.

## Results

Medians excluding warmup; see results-native-macos-arm64.json for all samples.

| Native client | Wall seconds | Effective MiB/s | CPU seconds | Peak RSS MiB |
| --- | ---: | ---: | ---: | ---: |
| Zig CLI, ReleaseFast | 1.292 | 198.1 | 0.56 | 2.66 |
| Libtorrent C++, O3 | 1.223 | 209.4 | 0.62 | 17.08 |

Observed throughput ranges: Zig 178.9–200.6 MiB/s; libtorrent 188.8–234.7 MiB/s.
The libtorrent median is approximately 5.7% higher in this run. The ranges overlap;
five trials on this host do not establish a general speed advantage.
All twelve transfers passed independent SHA-256 verification. Invalid port and
missing torrent errors were also exercised on the C++ reference.

## Interpretation and limits

This is a native end-to-end local smoke benchmark, not steady-state engine speed.
The host was not isolated from other development work. The common Zig seeder can
limit both clients; disk cache is warm and no WAN delay/loss is injected. Client
startup, shutdown, storage backends, request scheduling and TCP defaults can differ.
A small CLI and a full session also activate different amounts of library machinery.
The reported CPU/RSS belong to these native download paths, not the respective SDKs.

No WAN, multi-peer, sustained seeding or playback-latency result is claimed. More
samples on an idle machine, larger transfers and an independent seeder are needed
before ranking the engines generally. No production Zig code changed; the full
Zig test suite was not rerun. The reference compiled successfully with optimization.

## Superseded result

The previous experiment measured the libtorrent Tofu addon under Bun against a Zig
CLI. That asymmetry prevents using it as an engine-to-engine comparison. Historical
results are explicitly retained in app-paths.md, results-app-paths-macos-arm64.json
and results-app-paths.html. They are superseded by the native protocol above; the
old addon runner was removed.


## Instrumented follow-up

[Phase measurements and CPU profiles](phases.md) add a macOS-only native Zig worker,
observed verification/transfer/cleanup phases and a sustained window with matching
CPU endpoints. These are instrumented client paths with separate fingerprints.
The current fixture limit is 4 GiB; the retained sustained run uses 2 GiB.
Profiles are diagnostic runs and are excluded from performance medians.

The installed libtorrent profile identifies pread_disk_io. The earlier mmap
explanation for its higher RSS was a hypothesis, not an established cause; see
the explicit correction in phases.md before attributing memory differences.
