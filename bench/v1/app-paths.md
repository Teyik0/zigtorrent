# Native v1 download comparison

This development harness uses the installed Bun runtime and its standard APIs. It adds
no package or production dependency and does not change Tofu. Its allocations belong to
the benchmark driver, not the bounded Zig core.

## Superseded experiment

This comparison includes Bun and the Tofu addon only on the libtorrent side. It is
not a valid engine-to-engine baseline and must not be used to rank the engines.
The addon runner has been replaced with a direct native libtorrent executable.
See README.md for the corrected protocol. Historical raw data are retained in
results-app-paths-macos-arm64.json; the historical chart is results-app-paths.html.

## Scenario

256 MiB deterministic single-file v1 torrent, 256 KiB pieces, one TCP peer on loopback,
no trackers, DHT, PEX, uTP or encryption. Each client downloads from a newly started
copy of the same Zig seeder. Source verification and listener startup finish before
timing begins. The source cache is warm; output files are fresh. There is one warmup
per client followed by three measured trials, with alternating execution order.

The timed interval includes client startup, connection, download, SHA-1 checks, disk
flush and shutdown. Libtorrent uses the existing Tofu addon through Bun, sequential
selection and a 5 ms completion poll; Zig uses the direct CLI fetch path. After closing
the libtorrent session, the wrapper explicitly fsyncs the output before exiting. Each
result is accepted only after independent SHA-256 comparison of the entire output.
All eight transfers passed. Client deadlines and seeder readiness are bounded.

CPU and peak RSS come from macOS `/usr/bin/time -l` for the client process. They exclude
the seeder, parent harness, and final independent SHA-256 check. Bun and the Tofu binding
are included for libtorrent. RSS is resident memory, not reserved memory or the sum of
all process budgets. These numbers do not compare the two SDK implementations.

## Recorded result

Medians excluding warmup; raw values are in results-app-paths-macos-arm64.json.

| Client path | Total seconds | Effective MiB/s | CPU seconds | Peak RSS MiB |
| --- | ---: | ---: | ---: | ---: |
| Zig CLI | 1.513 | 169.2 | 0.56 | 2.63 |
| Libtorrent via Bun/Tofu | 1.323 | 193.5 | 0.57 | 53.06 |

Measured throughput ranges: Zig 160.1–176.5 MiB/s, libtorrent 127.7–223.7 MiB/s.
Libtorrent's median effective throughput is about 14% higher in this run. Three trials
and overlapping ranges do not establish a stable performance advantage. A preliminary
64 MiB trial favored Zig; that result was not retained as the headline because startup
has more influence on short transfers.

## Limits

This is a local end-to-end smoke benchmark, not isolated engine throughput. The common
Zig seeder can limit both clients. The host was not isolated from other development
work, caches were not dropped, and no confidence interval is claimed. Startup, flushing,
shutdown and the libtorrent binding have different costs. Identical settings do not
imply identical request scheduling or transport defaults.

This run provides no evidence about WAN latency/loss, multi-peer swarms, concurrent
seeding, browser transport, Tofu playback latency, or SDK-to-SDK memory. No time-to-play
metric was collected. Larger repeated runs on an idle host and a second independent
seeder are required before drawing a general engine performance conclusion.

No production Zig code changed; the full Zig test suite was not rerun for this harness.
