# Instrumented native phases, sustained transfer and revalidation profiles

This harness applies the relevant parts of Bun's benchmark methodology: separate
process timing from active work, measure CPU over the same active window, retain
individual samples, and profile independently from performance measurements.
Reference: https://github.com/oven-sh/bun/tree/main/bench/site

## Native clients

The Zig worker in phases.zig calls the production tcp.fetch_with_storage function
with its existing atomic Progress object. A bounded observer records progress,
monotonic wall time and getrusage(RUSAGE_SELF) CPU about every 10 ms. No production
network/storage code is modified. Source files and parse buffers are allocated
before the transfer; telemetry has a fixed capacity of 16,384 observations.

The C++ reference's optional phases mode uses the same libtorrent session settings
as the earlier native comparator. It observes checking state, total_done and finish/
cache-flush alerts, with a 10 ms delay between status observations. It records final
fsync before session shutdown. Native seeding still verifies its source and reports
exact uploaded payload after the timed client exits. Both clients use one TCP peer.

These instrumented paths differ from the original CLI benchmarks. Observation,
status RPCs, an additional Zig task and telemetry buffers have overhead. Their
results must not be merged into the old uninstrumented samples.

## Phases and resolution

- startup: in-process initialization and metadata/storage setup before checking;
- verifying: observed disk verification, including scheduling within one sample;
- transferring: observed transfer/verified progress; setup boundaries differ;
- flushing: observed completion/flush work when the phase is actually captured;
- shutdown: explicit final cleanup boundary through native completion.

Phase wall/CPU sums use adjacent observations. Native CPU is user+system time across
all process threads. Missing phases are unresolved, not proven zero-cost. Zig can
complete a short flush between observations; its tail can then be attributed to the
last observed phase. C++ has explicit flush markers. Sub-10 ms phases cannot be
compared precisely with this instrumentation. Process launch/loader, final JSON
serialization and parent scheduling lie partly outside the internal observation
span. The external process duration is retained rather than relabelled as transfer.

## Sustained window

The fresh-download scenario uses a 2 GiB single-file v1 torrent, 1 MiB pieces and a
common native libtorrent seeder. Source startup/verification is outside client timing.
The first continuous transferring segment with nonzero verified data is selected.
After one second of progress warmup, the first observation is the window start;
the first observation at least three seconds later is its end. Both observations
must remain in the same transfer segment. Short/discontinuous windows are rejected.

Window throughput is the difference in verified bytes over the observed duration.
CPU seconds per GiB uses exactly the same endpoints. Zig progress follows verified
piece writes; libtorrent total_done follows its own completion accounting, before
final flush. This is buffered verified progress, not physical disk durability or
wire throughput. The unmeasured tail and final flush remain in the phase record.

One complete transfer per client is discarded as warmup, then three per client are
recorded in alternating order. Window duration is at least three seconds rather
than exactly three seconds because of observation granularity and scheduling.
No bandwidth cap is applied. Final full-file SHA-256, output length and exact source
payload must pass for every transfer. Source and client buffers use normal OS caching.
The fixture is not guaranteed fully resident on this 8 GiB development machine.

## Build and reproduce

```sh
zig build bench-v1-build -Doptimize=ReleaseFast --prefix /tmp/zigtorrent-bench-phases
c++ -std=c++17 -O3 -g -DNDEBUG -Wall -Wextra -Werror \
    -I/opt/homebrew/opt/boost/include bench/v1/libtorrent.cc \
    $(pkg-config --cflags --libs libtorrent-rasterbar) \
    -o /tmp/zigtorrent-bench-release/libtorrent-phases
BENCH_PHASES=1 BENCH_ROUNDS=4 BENCH_REQUIRE_WINDOW=1 \
    bun bench/v1/run.ts /tmp/zigtorrent-bench-phases/bin/zig-phases \
    /tmp/zigtorrent-bench-release/libtorrent-phases \
    /opt/homebrew/opt/libtorrent-rasterbar/lib/libtorrent-rasterbar.2.1.dylib \
    bench/v1/results-steady.json 2048 1024 fresh libtorrent
```

The runner's fixture limit is now 4 GiB; selected runs use 2 GiB to fit available
RAM/disk resources. The raw single-file source is renamed into the seeder directory
rather than copied again. Sample arrays, phase summaries, external usage, binary/
library fingerprints and each observed window are retained in schema-version-2 JSON.
The earlier flat user_s/system_s/rss_bytes fields are retained for regular runs.
BENCH_ROUNDS is bounded to 1..8. Instrumented runs require the native libtorrent seeder.

## Revalidation profiling

Performance comparisons and sampling profiles use separate runs. In profile mode,
the output is already complete and each native client repeats verification 64 times
so that macOS sample can attach and collect five seconds at 1 ms intervals. The
parent spawns the native process directly and passes its actual PID to sample.
All payload counters must remain zero, and the final file must match the fixture.

Zig repeats checking within one initialized runtime and open Storage. C++ recreates
its session each repetition. These are deliberately long diagnostic workloads,
not equal-lifecycle benchmark rows. The profile shows functions to investigate;
its total time and CPU are excluded from performance comparisons. Sample captures
waiting threads too: stack counts are not CPU-time percentages.

```sh
BENCH_PHASES=1 BENCH_ROUNDS=1 BENCH_PROFILE_DIR=bench/v1/profiles \
    bun bench/v1/run.ts /tmp/zigtorrent-bench-phases/bin/zig-phases \
    /tmp/zigtorrent-bench-release/libtorrent-phases \
    /opt/homebrew/opt/libtorrent-rasterbar/lib/libtorrent-rasterbar.2.1.dylib \
    bench/v1/results-recheck-profile.json 256 256 complete libtorrent
```

For unprofiled revalidation phases, omit BENCH_PROFILE_DIR and use BENCH_ROUNDS=4
with a distinct report filename. The single recheck then retains native lifecycle
costs rather than the diagnostic repetition loop.

## Limits

The host is not dedicated or idle; no CPU affinity, thermal or filesystem cache
control is asserted. The shared seeder and OS disk cache can still limit results.
No private/dirty-memory attribution was added: RSS retains the mmap/page-cache
caveat from earlier measurements. CPU profiles are attribution evidence, not an
optimization or proof of a language-wide advantage. No WAN or playback result is
claimed. Hyperfine was not installed; existing native timing tools are retained.


## Observed results

Eight 2 GiB transfers passed full-file SHA-256, file length and exact 2 GiB source
payload checks. Both clients provide one warmup and three measured steady windows.
Eight unprofiled complete-file checks and two repeated-check profiling runs also
passed final content validation; their source payload counters remained exactly zero.
All three reports share the same native executable and libtorrent fingerprints.
Profiled samples are excluded from the performance tables below.

| Client | Window MiB/s, median | Window MiB/s range | CPU seconds/GiB, median | Process seconds, median |
| --- | ---: | --- | ---: | ---: |
| zigtorrent | 178.6 | 135.9–192.0 | 2.16 | 17.131 |
| libtorrent | 176.3 | 163.6–201.0 | 1.88 | 13.984 |

The three-second windows and full-process averages tell different stories. The
windows are predetermined portions of each transfer, not representations of the
entire file. Host/scheduling/cache variation remains large; overlapping samples do
not support a general speed or CPU ranking from this run.

Complete-file revalidation phases, medians over three unprofiled runs per client:

| Client | Phase | Observed wall ms | Observed CPU ms |
| --- | --- | ---: | ---: |
| zigtorrent | startup | 0.327 | 0.458 |
| zigtorrent | verifying | 345.420 | 341.190 |
| zigtorrent | shutdown | 0.155 | 0.781 |
| libtorrent | startup | 10.863 | 10.955 |
| libtorrent | verifying | 134.822 | 134.571 |
| libtorrent | flushing | 0.166 | 0.175 |
| libtorrent | shutdown | 0.684 | 0.749 |

Zig's flushing phase was too short to be separately observed in these recheck runs;
it is not reported as zero. Its last observation interval can include flush/close
work. The verification-phase gap is much larger than the ten-millisecond sampling
resolution. Sampled phases locate a cost area; they do not isolate pure SHA-1 speed.

## CPU profile findings

The five-second native profiles are retained in profiles/zigtorrent-0.txt and
profiles/libtorrent-0.txt. The Zig profile contains crypto.Sha1.hash and many
crypto.Sha1.round frames under the repeated check path. The libtorrent disk-hash
workers contain lcrypto::hasher::update, SHA1_Update_thunk and sha1_block_armv8 in
the installed OpenSSL libcrypto.4.dylib. Hashing is a concrete optimization area to
investigate with an isolated SHA-1 benchmark; this profile alone does not quantify
how much of the elapsed difference that implementation choice causes. The native
library's assembly path and Zig's stdlib path are different; no optimization was
applied to the production core as part of this task.

The C++ diagnostic also captures repeated session construction and library setup.
Waiting threads are visible in both profiles. No stack count is converted into a
percentage of CPU time, and diagnostic loop timings are not compared as performance.

## Correction to the earlier memory hypothesis

The installed reference's profile explicitly contains pread_disk_io_constructor,
pread_disk_io::thread_fun and pread_storage::read. This is direct evidence for a
pread storage backend in this run. Its libtorrent library SHA-256 matches the earlier
native reports. The earlier suggestion that mmap explained this reference's higher
RSS was unproven and is not supported by this observation. No replacement attribution
to a specific cache/allocator is made without a memory profile. RSS alone remains
insufficient to quantify private allocations or total system memory usage.

## Verification

Required zig fmt --check build.zig src, zig build and zig build test pass. The new
macOS telemetry unit test is included in the normal Zig unit/test steps. The native
reference compiled with Wall/Wextra/Werror. Three analysis tests cover timing sums,
warmup exclusion, short/invalid clocks and discontinuous transfer segments; strict
Bun TypeScript checking passes. Additional smoke checks validated both instrumented
clients before the retained runs. No profiler failure or dropped observation was
ignored; exhausted telemetry capacity is an explicit error.
