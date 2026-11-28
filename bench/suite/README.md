# Reproducible native and SDK benchmarks

The suite adapts the methodology of Bun's `bench/site` at commit
[`a4c3a5e`](https://github.com/oven-sh/bun/tree/a4c3a5eee9a6560171ccf808268d2e24ad55ace1/bench/site).
The inspected files and decisions are recorded in [method.json](method.json).
It reuses our BitTorrent peers rather than Bun's HTTP load generators.

Each case runs sequentially, with one discarded warmup and three measured rounds by default.
Raw samples, separate stdout/stderr logs, median, minimum, maximum, mean, and sample standard deviation are saved.
Binary and harness hashes are checked before and after every case. A source snapshot, tool versions,
host load, SDK copies and source hashes make a dirty working tree reviewable. Profiling belongs in
separate runs. This development Mac is not Bun's isolated Linux performance runner.

## Matrix

The matrix declares55 cases, including four new standalone Engine cases awaiting
qualification. Existing51-case evidence retains its original scope and hashes.
These families do not cover every combination of every feature:

| Family               | Variants                                                                                   |
| -------------------- | ------------------------------------------------------------------------------------------ |
| Native TCP           | v1/v2/hybrid; Zig and bare C++ libtorrent sources                                          |
| Existing data        | half present, complete revalidation, one/many corrupt pieces                               |
| Storage shape        | single file, 64 files, 16 KiB/256 KiB/1 MiB pieces                                         |
| uTP                  | v1/v2/hybrid, fresh/half present, both v2/hybrid source implementations                    |
| IPv6                 | Zig uTP/TCP clients and bare libtorrent uTP client against the same Zig source             |
| Network perturbation | same UDP relay with control, 2 ms per-direction timers, one dropped DATA datagram          |
| Sustained transfer   | 1 GiB at a common 128 MiB/s source cap; instrumented phase/window CPU and throughput                             |
| Native Engine       | v1 fresh/half/complete and1GiB controlled load through Engine; new cases not yet qualified |
| Source resources     | full seeder lifecycle CPU and RSS for both v1 source implementations                       |
| SDK                  | Bun FFI and Node-API; v1/v2/hybrid first verified read, two concurrent slots, pause/resume |
| Cached SDK resume    | v2/hybrid, Bun/Node, complete 64 MiB cache, metadata export and reimport |
| Handoff              | observed completion-to-seeding latency; null if polling misses the intermediate phase      |
| Internal kernels     | Bencode and rarest-first microbenchmarks, plus I/O resource audit                          |

Most files are 64 MiB; additional uTP/relay cases use 16 MiB. The matrix in `cases.ts` is authoritative.
Final file SHA-256 validation happens outside timed download intervals. Stream cases require both
successful prioritization and a verified read while the download is still incomplete.

## Build and run on macOS

Use the repository's Zig version and an installed libtorrent/Boost toolchain:

```sh
zig build -Doptimize=ReleaseFast --prefix /tmp/zt-suite
zig build bench-v1-build -Doptimize=ReleaseFast --prefix /tmp/zt-suite
zig build bench-engine-build -Doptimize=ReleaseFast --prefix /tmp/zt-suite
zig build sdk -Doptimize=ReleaseFast
c++ -std=c++17 -O3 -g -DNDEBUG -Wall -Wextra -Werror \
  -I/opt/homebrew/opt/boost/include bench/v1/libtorrent.cc \
  $(pkg-config --cflags --libs libtorrent-rasterbar) -o /tmp/zt-reference
BENCH_ROUNDS=4 bun bench/suite/run.ts \
  /tmp/zt-suite/bin/zigtorrent /tmp/zt-reference \
  /opt/homebrew/opt/libtorrent-rasterbar/lib/libtorrent-rasterbar.2.1.dylib \
  bench/suite/results/NEW_RUN
```

Use a new output directory for every run. Leave binaries and benchmark sources unchanged until it
finishes, and stop other builds before collecting performance data. `BENCH_CASES=id,id` selects explicit cases for a separate follow-up directory.
The coordinator checks disk space,
limits child runtimes, inhibits idle sleep with `caffeinate`, rejects wall/monotonic clock
discontinuities, preserves failures, and exits nonzero for failed cases or auxiliary checks.
`BENCH_ROUNDS` accepts 2–8, including one warmup. Three measured samples give a small local estimate,
not a confidence interval or a universal performance claim.

## Reading measurements

Bare native clients are separate processes; libtorrent runs without Bun, Tofu, or the SDK in its path.
The controller only launches processes and records results. Native `/usr/bin/time -l` CPU and peak RSS
cover the full client lifetime, including startup/revalidation. Source lifecycle CPU includes initial
source verification, so it is not active serving CPU. Pause/resume cases use the persistent C++ reference source so a client disconnect does not end a
finite Zig CLI seeding session. Other SDK cases use the Zig source. SDK CPU includes polling and JS observation;
SDK RSS is sampled process RSS. These metrics must not be pooled across accounting scopes.

Fresh-transfer MiB/s uses missing bytes divided by elapsed time. Half/complete/corruption cases need
their raw byte and time fields for interpretation: complete revalidation is not network throughput.
Instrumented `window.*` metrics cover a validated continuous transfer window, with startup excluded;
short or interrupted windows are rejected. Instrumentation changes performance and is reported
separately from the plain executable. Hash verification and fixture preparation are outside the timer.

The delay relay uses host timers, not a guaranteed RTT. The loss case drops exactly one source uTP
DATA datagram, which may carry handshake/metadata rather than application payload. Relay counters
are saved and the bounded queue fails on overflow. Compare each against its relay control.

RSS includes mappings and shared pages. It does not establish private/dirty memory or prove an
allocation explanation. The one-source transfer cases do not characterize multi-peer swarm scaling.
Loopback does not establish WAN fairness, congestion behavior, or disk-cold
performance. Browser WebRTC interop tests exist, but this suite has no comparable browser performance
baseline. Those scenarios need dedicated environments rather than a misleading local number.

Control cases hold the transfer paused for 100 ms between measuring pause and resume acknowledgements.
That hold is included in total duration and excluded from each acknowledgement latency.

The first collection and any selected follow-ups retain their own source snapshots and hashes.
They are never silently combined as repetitions of one run. Consult the final evidence index for
which run supplies each case and which initial failures remain under investigation.

Earlier collections used a shared stdout/stderr file and could overwrite overlapping log writes.
Their JSON sample reports remain available; the final collection keeps the streams in separate files.
The host also slept during earlier attempts, so those attempts are diagnostic history rather than
the final performance baseline.

For the final retained collection, see [the report](results/2026-11-03-final/REPORT.md),
[raw summaries](results/2026-11-03-final/results.json) and
[interactive native measurements](results/2026-11-03-final/comparison.html).
Official C++ and Zig admission-corpus evidence is documented separately in
[the upstream test report](../upstream/README.md).

The unbounded 2 GiB phase attempt is retained as rejected when a measured transfer was too short.
The separately recorded qualified steady case uses a 1 GiB fixture and a 128 MiB/s source cap
for both clients. The global rate limiter also applies to loopback via the documented
[global peer-class filter](https://www.libtorrent.org/manual-ref.html#peer-class-examples).
This case measures CPU under controlled load, not maximum throughput. Its binary and harness hashes
are recorded in `results/2026-11-03-steady`; it must not be pooled with the unbounded attempt.

## Standalone native Engine cases

The new engine-v1-fresh, engine-v1-half, engine-v1-complete and
engine-steady-verified cases execute zig-engine-phases. It imports metainfo and
starts the native Engine with an explicit TCP peer, then observes its actual
verified counters and physical-completion state. Startup includes bounded input
parsing, Engine allocation/initialization and prewarming. Shutdown includes
remove/close. Its measured process contains neither Bun nor Tofu nor the SDK FFI
bridge; the underlying Engine is the one used by that bridge. C++ libtorrent
runs separately as its own native client. The source cap is128MiB/s for both.

These cases remain separate from zig-phases, which directly calls the one-peer
TCP transfer function. Both retain their own binary hashes and client-scope
labels. Only the sustained fresh case requires the three-second validated
transfer window; complete-cache revalidation has no network-throughput metric.
The driver deliberately rejects the optional profiling-repeat argument supported
by the older client. RSS is resident memory, not a private-memory or allocation
trace. The new Engine cases are declared and tested as harness wiring; no new
performance result is implied until their raw records are qualified.

## Complete-cache SDK cases

The four `sdk-{bun,node}-{v2,hybrid}-cached` cases measure authenticated local
revalidation through typed `start({torrent, resume_existing:true})`, plus metadata export latency.
Each round creates a fresh engine and imports the preceding round's exported metadata. The runtime
process stays alive across rounds; this does not measure a separate process restart or power loss.
The full 64 MiB payload is prepared and flushed outside the timer. No peer, tracker or DHT is
configured. Completion must verify every byte with zero new writes and no received payload. Final
SHA-256 checks, metadata identity and export ownership across removal/close are mandatory.

Revalidation CPU/time includes the SDK observer but excludes engine construction, metadata export
and final file hashing. `factory_ms` and `export_ms` are recorded separately. These are SDK-only
measurements with no libtorrent comparison. Warmup and measured samples follow the same suite rules.
Use `BENCH_CASES=sdk-bun-v2-cached,sdk-bun-hybrid-cached,sdk-node-v2-cached,sdk-node-hybrid-cached`
with the normal coordinator command to run only this addition.

## Latest refresh

The [incoming-PEX checkpoint refresh](results/2026-11-03-refresh/REPORT.md) has 50/51 qualified
cases, including the four new cached SDK scenarios. The 1 GiB sustained case is blocked by disk,
not counted as a pass. Primary and cached collections have independent manifests. The initial
cached disk blocks and an explicitly excluded wrong-addon attempt remain archived.
