# Native resume and complete-file revalidation

Both scenarios use the same 256 MiB single-file v1 fixture, with 256 KiB pieces,
and the exact same native clients/library as the earlier baseline (hashes checked).
The common Zig seeder runs on loopback. No JS binding is inside either measured
process. No production code or C++ reference change was needed.

## Reproduce

Append `256 256 half` or `256 256 complete` to the runner command from README.md,
after a distinct report filename. The optional mode defaults to `fresh` for the
previous download scenarios. Unsupported modes fail before creating files.

Before every timed process, the parent copies the source into a fresh output folder.
For `half`, it truncates that copy to a complete-piece boundary at 128 MiB. For
`complete`, it keeps all 256 MiB. It fsyncs and hashes the initial file outside the
timed interval. All clients/trials have identical initial file hashes and lengths.
The cache is deliberately warm. Neither engine receives trusted resume data.

Zig runs its existing `resume` command. Libtorrent runs the unchanged direct C++
client, which checks existing storage during admission. Both must revalidate data
from disk. The elapsed interval includes startup, checking, any required transfer,
final flush and shutdown. It does not separately time each phase. The native peer
is available in both scenarios; the benchmark does not force an offline recheck.
The C++ client may establish a connection while checking; Zig can finish locally.
That difference in native startup behavior is included in the measurement.

Each client has one excluded warmup then five measured trials, alternating order.
Every completed output passes independent full-file SHA-256 validation. The reports
record CPU, peak RSS, initial/final hashes and binary/library fingerprints.

For half-resume, `mib_s` uses the expected 128 MiB of missing data divided by total
process time. It is an effective completion rate, not measured wire throughput:
network payload counters were not captured, so no exact no-redownload proof is
claimed here. For complete-file checking, `mib_s` is null. Do not compare those
rates directly to fresh-download throughput or call recheck a network speed.

## Results

Medians excluding warmup. Ranges show measured wall-time variability.

| Scenario | Native client | Wall seconds | CPU seconds | Peak RSS MiB | Wall range, seconds |
| --- | --- | ---: | ---: | ---: | --- |
| Reprise à 50 % | zigtorrent | 0.761 | 0.45 | 2.62 | 0.730–0.778 |
| Reprise à 50 % | libtorrent | 0.838 | 0.40 | 17.20 | 0.802–0.858 |
| Fichier déjà complet | zigtorrent | 0.347 | 0.34 | 2.61 | 0.336–0.358 |
| Fichier déjà complet | libtorrent | 0.153 | 0.15 | 15.08 | 0.148–0.160 |

All 24 outputs matched the fixture. The initial and final hashes also match for all
complete-file checks. The unknown-mode rejection was exercised before filesystem
creation. No production Zig changed, so the full Zig suite was not rerun.

On this sample, Zig finishes half-resume sooner but consumes more CPU. Libtorrent
finishes complete-file revalidation much sooner and consumes less CPU. A separate
profile is required to attribute the difference to hashing, I/O or parallelism.
The data do not establish a general CPU advantage for Zig. Its measured peak RSS
remains lower on these client paths.

As before, RSS does not account identically for file mappings and system disk cache;
it is not a measurement of all machine RAM consumed. These are short, warm-cache
runs on a non-isolated host, not cold-disk or WAN results. The full native SDK,
private/dirty memory, network bytes, crash recovery and multi-peer resume were not
measured. The correctness checks cover final content, not each internal transition.
