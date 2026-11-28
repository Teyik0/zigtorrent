# Native uTP benchmarks

The measured processes are the Zig executable and a C++ executable linked directly
to libtorrent. Bun generates fixtures, launches processes and optionally relays UDP.
Its CPU and memory are excluded from the native process counters. Build the native
executables as described in [the v1 benchmark](../v1/README.md).

The runner requires macOS, an existing native libtorrent reference executable, and
space for the source and output plus a 256 MiB margin. Example receiver comparison:

```sh
BENCH_UTP_SOURCE=libtorrent BENCH_ROUNDS=7 bun bench/utp/run.ts \
    /tmp/zigtorrent-bench-release/bin/zigtorrent receiver.json \
    64 256 fresh /tmp/zigtorrent-bench-release/libtorrent-client
```

The same independent libtorrent source serves the Zig uTP client, the Zig TCP
calibration and the native libtorrent uTP client. Three clients cycle through all
six possible orders; two clients alternate. The default seven rounds provide one
warmup and six retained rounds with every client occupying each position twice.
The first round is marked warmup when multiple rounds are requested. Every retained
transfer must pass output length, SHA-256 and source payload counter checks.

`BENCH_ORDER_OFFSET=0..5` shifts the starting order and is recorded in JSON. When
comparing binaries in separate one-round processes, cycle this offset through
all six values in each retained outer block to preserve positional balance.

To compare two Zig binaries against the same native control, set
`BENCH_UTP_COMPARE_BINARY=/path/to/candidate` alongside
`BENCH_UTP_SOURCE=libtorrent`. Each round then runs `utp` (the positional binary),
`utp-alt` (the candidate) and `lt-utp` against the same generated source fixture.
Each transfer uses a fresh native source process. This mode requires IPv4 and
excludes sender measurement and instrumented binaries. Schema 4 records the actual
client executable and SHA-256 for every transfer. Default comparisons retain
schema 3 and their TCP calibration. Balance all six orders, discard warmups and
reject whole blocks affected by concurrent builds or tests.

Set `BENCH_UDP_RELAY=control`, `delay` or `loss` to collect packet and byte counters
in both directions. Delay adds a requested JavaScript timer per direction, defaulting
to 2 ms. Set `BENCH_UDP_DELAY_MS=1..1000` with the `delay` mode to select another
value. Other relay modes reject this setting. Reports include the requested delay,
delayed delivery count, maximum scheduler lateness/earliness and peak queue occupancy.
Loss drops one source DATA datagram. These are bounded fault scenarios, not a
complete WAN model. The pending timer queue remains bounded at 1,024 entries;
exhaustion is an explicit failure. Configuration is checked before fixture creation.
See [configurable delay validation](results/2026-11-05-configurable-delay/README.md).

Relay reports include `source_data_timing` and `receiver_data_timing`. Times are
milliseconds since relay creation, observed before fault injection. Each direction
records its first and last DATA arrival and largest gap, including the two sequence
numbers around that gap. Empty directions retain null timestamps. Retransmitted
and empty DATA packets are included; these fields do not measure unique payload
delivery, ACK latency, or CPU time. A gap near an RTO is a diagnostic clue, not proof
of its cause. DATA span excludes startup before the first DATA packet and teardown
after the last one; keep the existing end-to-end measurements alongside it.

## Measuring the sender

`BENCH_MEASURE_SEED=1` measures the native source as well. This mode requires IPv4,
fresh output and a native reference executable. It always uses the same libtorrent
C++ receiver; changing `BENCH_UTP_SOURCE` changes only the sender implementation.

```sh
BENCH_MEASURE_SEED=1 BENCH_UTP_SOURCE=zig BENCH_ROUNDS=6 \
    bun bench/utp/run.ts /tmp/zigtorrent-bench-release/bin/zigtorrent \
    source-zig.json 64 256 fresh /tmp/zigtorrent-bench-release/libtorrent-client

BENCH_MEASURE_SEED=1 BENCH_UTP_SOURCE=libtorrent BENCH_ROUNDS=6 \
    bun bench/utp/run.ts /tmp/zigtorrent-bench-release/bin/zigtorrent \
    source-libtorrent.json 64 256 fresh /tmp/zigtorrent-bench-release/libtorrent-client
```

`source_usage` and `source_time_report` contain `/usr/bin/time -l` observations of
the native sender: user/system CPU seconds, peak RSS, physical footprint and optional
hardware/OS counters. `usage` and `time_report` still describe the common receiver.
Keep all input binaries unchanged and collect multiple groups with reversed source
order on an otherwise idle host before comparing medians and ranges.

Source measurement includes initialization, source verification and serving through
the receiver's successful exit. Both source implementations receive SIGINT at that
point if still running. The time utility reports native counters on this path;
`source_stop_requested` and `source_exit_code` record it. Code 130 is accepted only
when this stop was requested. Natural exit 0 is also accepted. This window does not
wait for graceful source teardown and must not be presented as its complete lifecycle.
`source_elapsed_s` includes readiness and waiting for the receiver; it is not isolated
network throughput. The receiver duration includes verification, fsync and shutdown.

The source runs in its own process group using
[Bun's detached option](https://bun.com/reference/globals/bun/Spawn/BaseOptions/detached).
Unexpected source failures, failed receivers and forced watchdog termination reject
the measurement. Error cleanup kills the private source group, including its time
wrapper, so an aborted source does not survive into later trials.

The independently verified fresh receiver output proves the delivered payload in
sender mode. `uploaded_bytes` remains null because SIGINT does not collect a native
logical upload counter. It is not replaced with an expected byte count. Use relay
counters for observed wire bytes and datagrams, including retransmissions.

Relay reports include `source_payload_sizes` and `receiver_payload_sizes`:
fixed-size histograms indexed by DATA payload bytes, excluding uTP headers and
up to 32 chained extensions. Counts include observed dropped packets and retries.
Malformed or truncated extension chains reject the measurement. Older frozen
harnesses omit these fields.

## Closing diagnostics

Relay reports include first_fin, source_fin, receiver_fin and a bounded close_events
trace of sixteen FIN/STATE headers. close_events_truncated indicates extra events.
The trace records observed packet order, not proof of passive closure. The
[closing-order audit](results/2026-11-04-close-order/README.md) retains a native
observation and a separately labelled experimental header rewrite. Normal relay
operation never rewrites these headers. Frozen older harnesses omit the new fields.

Receiver process duration includes each implementation's own shutdown behavior.
The C++ benchmark does not explicitly establish the zero-uTP-gauge drain used by
its interoperability fixture. Treat it as observed native process lifetime rather
than proof of identical graceful-close guarantees. Payload readiness, fsync,
protocol drain and process teardown need separate evidence when explaining gaps.

Standalone streams now omit the final-ACK grace only after a confirmed passive
close: the first transmitted local FIN must already acknowledge the remote FIN,
and that local FIN must itself be acknowledged. A later retransmission cannot
retroactively establish this proof. Active and simultaneous closes keep the
existing 1.5 s grace; shared-port streams keep their retirement path. The
[passive-close report](results/2026-11-04-passive-close/README.md) records the tests,
strict fuzz gates and the comparative campaign's current status.

## Guarded uTP state fuzzing

Use `bench/utp/fuzz.py` for every uTP fuzz target, including `connection`,
`flow-control`, `batching` and `duplex`. A Zig build exit code of zero and its final
success summary are insufficient: a worker failure can appear earlier in the same
log. The wrapper requires a complete iteration report, rejects worker failures,
checks source fingerprints and writes an explicit `passed` verdict to `result.json`.
Performance collectors must require that verdict before sampling.

For example:

```sh
python3 bench/utp/fuzz.py batching --iterations 20K --output /tmp/utp-batching-fuzz
```

The reader workload in the batching fixture has its own derived iteration budget,
plus a bounded recovery allowance. The minimum reader quantum and maximum reader
period must fit that budget even with startup and partial reads; the exact two
boundary seeds are retained as ordinary regression tests.

The congestion controller has a separate bounded transition fuzzer for startup,
loss, missing delay samples, hostile ACK lengths and backwards clocks:

```sh
python3 bench/utp/fuzz.py congestion --iterations 20K --output /tmp/utp-congestion-fuzz
```

```sh
python3 bench/utp/fuzz.py path-mtu --iterations 20K --output /tmp/utp-path-mtu-fuzz
```

This isolated target checks bounded probe selection, emission, matching/late ACKs,
loss and clock/size invariants. The driver rejects incomplete iteration reports,
failures or changed input fingerprints. This currently validates the pure search
controller, not actual path probing; socket integration and native black-hole/IPv6
coverage are separate gates before larger packets can enter performance results.

Active-close completion now sends at most two additional final STATE ACKs per
close call, within the operation/global deadline, before the existing grace or
retirement path. Confirmed passive close adds no packets. The 1.5 s grace and
fixed deadline remain unchanged. This recovers the tested finite two-ACK losses
without the rejected 2 s prototype's longer active wait. Additional control
packets and their CPU/wire cost still require qualified comparative measurement.
See [the ACK-repeat experiment](results/2026-11-05-active-ack-repeat/README.md).


The current-snapshot request-32 candidate and its matched eight-request control
are documented in [the paired validation report](results/2026-11-05-current-capacity32/README.md).
Both snapshots pass their full suites; the candidate also passes strict capacity
fuzzing and native loss/reorder checks. Production remains at eight requests.
The new matched-cohort collector defers explicitly on a busy host, preserves
partial attempts and cleans up native process groups on cancellation. Qualified
current-cohort performance results are not yet available. The separate
[older-pair diagnostic](results/2026-11-05-capacity-diagnostic/README.md) is not a
qualified or current-build comparison.

The [208 KiB receive-window experiment](results/2026-11-05-receive208/README.md) passes full tests, strict fuzzing
and native interoperability within the existing 768 KiB transport budget.
The 512 KiB variant was rejected for exceeding it. Both remain private
experiments; qualified comparisons against native libtorrent are pending.
