# Scheduler decision microbenchmark

This measures only scheduling and identical commit work. Three current entry
points receive the same fixed inputs: legacy sequential claim, strict raw rarest
claim, and observed-inventory claim. This is not a torrent/network benchmark,
WebTorrent/libtorrent comparison, or measurement of process CPU/RSS.

The available bitmap starts full and the verified bitmap empty. One worker
claims and commits every piece. Cases use 4096 and 16,384 pieces with counts all
one, all two, or one at every third index and two elsewhere. There is no priority
window in this benchmark. Observed receives generation 1 throughout and a uniform
proof only in the all-one/all-two cases; the mixed case exercises the proven-floor
cache after its rare pieces complete. Observed and strict rarest must produce the
same order-sensitive checksum; mixed rarity intentionally differs from sequential.

Each case runs three repetitions in cyclic three-way order, so every backend
runs first once. Workspace/scheduler initialization, runtime startup, formatting,
inventory updates, mutexes, disk, hashing, networking and JS are outside the timed
region. A noinline measurement function checks completion and emits a checksum,
keeping scheduling work observable. No explicit warmup, affinity, frequency control
or isolation from other host workloads is used. These small samples characterize
algorithmic cost here, not end-to-end performance.

## Reproduce the current three-way comparison

From the repository root:

```
zig build bench-rarest -Doptimize=ReleaseSafe -j1 > /tmp/zigtorrent-rarest.jsonl
```

The executable emits six JSON lines with toolchain/target, pieces, repetitions,
median/max nanoseconds and hexadecimal checksum strings. Streaming stdout keeps
redirected lines appended rather than overwriting a seekable descriptor. Retained
runs used Zig 0.17.0, macOS aarch64 on Apple M2. Compiler target model apple_a15 is
recorded separately from the physical CPU brand. Exact commands and SHA-256 are
in [current metadata](results-observed-macos-aarch64.meta.json); values are in
[current JSON](results-observed-macos-aarch64.jsonl).

## Retained measurements before file selection

These measurements precede the wanted-piece mask added by the file-selection
milestone. Their metadata identifies that exact scheduler source. The current
Scheduler is 88 bytes rather than 72 and now checks an optional mask; no claim
is made that these timings characterize that later code.

Times are milliseconds, median / maximum over three repetitions. The last column
compares observed to sequential, keeping any remaining regression visible.

| Pieces | Pattern | Sequential ms | Strict raw rarest ms | Observed ms | Observed / sequential |
| --- | --- | ---: | ---: | ---: | ---: |
| 4096 | one_peer | 0.027 / 0.028 | 7.904 / 7.986 | 0.027 / 0.027 | 1.02× |
| 4096 | two_peers | 0.027 / 0.028 | 18.944 / 19.903 | 0.026 / 0.031 | 0.99× |
| 4096 | mixed | 0.026 / 0.026 | 13.445 / 14.011 | 0.069 / 0.070 | 2.65× |
| 16384 | one_peer | 0.104 / 0.111 | 124.010 / 125.773 | 0.108 / 0.134 | 1.04× |
| 16384 | two_peers | 0.104 / 0.104 | 300.640 / 301.338 | 0.105 / 0.105 | 1.01× |
| 16384 | mixed | 0.107 / 0.112 | 213.052 / 219.750 | 0.276 / 0.276 | 2.59× |

![Median scheduler decision times on a logarithmic axis](results-observed-macos-aarch64.svg)

Uniform observed cases are close to the sequential cost in this run; sub-percent
variation is not a meaningful speedup claim. The mixed observed case still costs
about 2.6 times sequential while producing rarest-first order. Raw rarest remains
substantially more expensive: full-vector validation and eligible-piece scans can
make a complete tiny-piece workload quadratic in piece count.

Observed uses inventory-provided uniform/generation guarantees. A global search
that proves its remaining minimum is two permits sequential tie selection until
inventory changes. Releasing an unfinished lease invalidates that proof for both
workers because a rare leased piece can become eligible again. Priority-window
claims stay strictly sequential and do not create an unproven global floor.
Candidate counters read by the observed path are checked, but the whole vector
and uniform/generation evidence are trusted internal inventory state. Direct
callers with arbitrary vectors retain the strict raw API.

An adversarial or rapidly changing mixed inventory can invalidate the cache often;
individual searches can still scan the full piece set. This fixed-generation
microbenchmark does not measure that workload or inventory-maintenance cost.
No network throughput, CPU, memory or latency gain is inferred.

## Frozen pre-optimization reference

The first two-way measurements are retained independently in
[raw JSON](results-macos-aarch64.jsonl) and [raw metadata](results-macos-aarch64.meta.json).
The exact former scheduler is archived at baseline/scheduler.zig; its SHA-256 is
0281f020b99e1a75070de69b1fbb1f93525907695424c30cb5b06f231e5b228e.
The archived baseline/main.zig changes only the Scheduler module import from the
original benchmark; reverting that line recovers the recorded original main hash.
It still uses current runtime initialization outside the timed region. The six
strict selection method bodies are unchanged in current production code.

To rebuild the frozen two-way comparison:

```
zig build-exe -OReleaseSafe --dep zigtorrent --dep baseline_scheduler -Mroot=bench/rarest/baseline/main.zig -OReleaseSafe -Mzigtorrent=src/root.zig -OReleaseSafe -Mbaseline_scheduler=bench/rarest/baseline/scheduler.zig -femit-bin=/tmp/zigtorrent-rarest-baseline
/tmp/zigtorrent-rarest-baseline > /tmp/zigtorrent-rarest-baseline.jsonl
```

Its rebuild was checked against all six retained ordering checksums. Its own
nearby scheduler tests can be run separately without importing production tests:

```
zig test bench/rarest/baseline/scheduler.zig --test-filter scheduler
```

The snapshot is a benchmark reference, not a second production implementation.
Historical and current measurements have separate metadata rather than being
combined as if produced by one run.
