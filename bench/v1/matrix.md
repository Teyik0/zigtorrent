# Native v1: independent seeder, corruption repair and multi-file storage

These scenarios extend the native benchmark without changing production Zig code.
The C++ reference now also serves verified data as a standalone libtorrent seeder
and flushes every torrent file after download. The JS driver remains outside all
measured clients. Libtorrent is the existing upstream Homebrew 2.1.2 library.

## Protocol

All cases use 256 MiB of deterministic content, 256 KiB v1 pieces, one TCP peer on
loopback and no trackers, DHT, PEX, uTP or encryption. Source validation and listener
startup finish before client timing. There is one warmup and five measured trials
per client, alternating execution order. Each seeder is restarted for each trial.
Only the native client is measured: process wall time, user+system CPU and peak RSS.
Full-output SHA-256 and each output file's length are checked after timing.

The updated C++ executable is used for every case in this matrix. Its SHA-256 differs
from older reports because it includes seeding and general multi-file flushing. This
is why a new Zig-seeder control is also measured. Binary and library fingerprints
must match across this matrix. Comparisons to older runs are exploratory only.

| Case | Seeder | Initial output | Expected missing data |
| --- | --- | --- | --- |
| control-zig-seeder | Zig | Absent | 256 MiB |
| libtorrent-seeder | Libtorrent | Absent | 256 MiB |
| repair-one | Libtorrent | Complete, one byte altered in middle piece | 256 KiB |
| repair-many | Libtorrent | Complete, one byte altered in each of 16 spread pieces | 4 MiB |
| multi64 | Libtorrent | Absent, 64-file v1 torrent | 256 MiB |

Corrupt outputs are created from the source and modified before timing, then fsynced
and hashed. No trusted resume bitmap is supplied. Both clients revalidate the existing
file. Each corruption is inside a different piece, so the exact missing payload is
known. Initial fingerprints must match across clients and repetitions.

The libtorrent seeder emits total_payload_upload when stopped after the client exits.
Every libtorrent-seeded trial requires that counter to exactly equal the expected
missing data. This checks repair payload and detects redundant piece downloads in
these fixtures; it does not count TCP framing, handshakes or protocol messages.
Seeder counters are collected after the timed client interval. The Zig-seeder control
has no equivalent payload counter and records null for uploaded_bytes.

The multi-file fixture has 64 files with exactly the same concatenated byte content
as the single-file torrent. The first 63 files each contain 4 MiB + 17 bytes; the last
holds the remainder. All 63 interior file boundaries therefore cross piece boundaries.
Zig receives output/payload as its explicit directory; libtorrent receives output as
save_path and creates the metainfo root payload. Both produce identical relative paths,
file sizes and aggregate SHA-256 in metainfo order. Source splitting is independently
verified before measurement. Native flushing covers every data file.

The report's mib_s uses expected_missing_bytes / total process time. For tiny repairs
this includes a full-file check and must not be interpreted as network transfer speed.
Wall time and CPU are the primary repair metrics.

## Reproduce on macOS

Build the reference with the existing command from README.md, using a distinct
output name such as /tmp/zigtorrent-bench-release/libtorrent-client-matrix. Keep the
Zig executable fixed throughout the matrix. Append the following arguments after
REPORT_JSON in the runner command:

| Case | Arguments |
| --- | --- |
| control-zig-seeder | 256 256 fresh zig |
| libtorrent-seeder | 256 256 fresh libtorrent |
| repair-one | 256 256 corrupt-one libtorrent |
| repair-many | 256 256 corrupt-many libtorrent |
| multi64 | 256 256 multi64 libtorrent |

Each report is named results-matrix-CASE.json. The driver accepts only the documented
modes and the zig/libtorrent seeder choices. Total file size and piece size remain
bounded by the earlier runner limits. Invalid options fail before creating fixtures.

## Limits

This remains a warm-cache loopback benchmark on a non-isolated development host.
The seeder CPU and memory are deliberately excluded, so the data do not compare total
system cost. Seeder choice can change request pacing and storage behavior. The C++
reference is a minimal native application, not a complete Tofu session. No WAN,
private/dirty memory, cold cache, crash durability or application playback is measured.
Peak RSS includes file mappings differently from system disk cache and is not a
measurement of all RAM used by the machine. Five repetitions do not establish statistical
significance. We report observed ranges and regressions without a universal ranking.

## Reference configuration correction

An initial native seeder attempt with the old global connections_limit=1 rejected
its incoming connection with libtorrent's "too many connections" diagnostic before
any payload transfer. This was a benchmark setup failure, not a throughput result.
The matrix reference uses a global connection ceiling of 8 and a per-torrent ceiling
of 2 for both its client and seeder modes. The harness creates exactly one client
connection per trial, with discovery disabled and loopback-only interfaces. These
ceilings leave admission headroom; the scenario remains single-peer. The entire
matrix, including its Zig-seeder control, is rerun with this same reference binary.
A preliminary 16 MiB native-seeder check verifies interoperability and payload counts.


## Recorded results

All 60 matrix outputs passed independent SHA-256 checks and file-length checks,
including all ten warmups. The 48 libtorrent-seeded trials also passed exact uploaded
payload checks. All clients and source fixtures are pinned by the reports; executable
and library fingerprints agree across the five scenarios. This is a fixed Zig binary
snapshot, not a claim to benchmark later source edits in the active repository.

Medians exclude warmup. Repair rates are omitted here because they combine full-file
revalidation with a small repair. Wall ranges include all five measured trials.

| Scenario | Client | Wall seconds | CPU seconds | Peak RSS MiB | Wall range, seconds |
| --- | --- | ---: | ---: | ---: | --- |
| Contrôle · seeder Zig | zigtorrent | 1.201 | 0.54 | 2.66 | 1.108–1.572 |
| Contrôle · seeder Zig | libtorrent | 1.091 | 0.63 | 18.69 | 1.081–1.775 |
| Seeder libtorrent | zigtorrent | 1.433 | 0.61 | 2.61 | 1.100–3.413 |
| Seeder libtorrent | libtorrent | 1.618 | 1.07 | 76.28 | 1.514–1.650 |
| Réparation · 1 pièce | zigtorrent | 0.393 | 0.37 | 2.66 | 0.377–0.414 |
| Réparation · 1 pièce | libtorrent | 0.535 | 0.16 | 15.88 | 0.530–0.578 |
| Réparation · 16 pièces | zigtorrent | 0.424 | 0.38 | 2.64 | 0.412–0.496 |
| Réparation · 16 pièces | libtorrent | 0.561 | 0.19 | 16.09 | 0.552–0.576 |
| Multifichier · 64 fichiers | zigtorrent | 1.536 | 0.63 | 2.61 | 1.347–1.935 |
| Multifichier · 64 fichiers | libtorrent | 1.838 | 1.05 | 36.27 | 1.389–2.852 |

With the libtorrent source, both native clients complete all transfers correctly,
so the download path is not limited to a Zig-to-Zig exchange. Source choice changes
the observed timings, and substantial variability remains. A common Zig source
therefore cannot be assumed either harmless or the sole bottleneck from these data.
No sustained-throughput or general engine-speed ranking is established.

Both engines recover the one-piece and sixteen-piece corruption fixtures with exactly
the missing payload. Zig has lower median end-to-end time on these repair cases, while
libtorrent uses less CPU. That difference includes native startup/connection/shutdown
behavior and is not a separate hash-speed measurement. Multi-file transfers preserve
all file lengths and concatenated content, including all 63 crossing boundaries.
RSS remains lower on the Zig client paths, with the accounting caveats above.

Validation: the C++ reference built with O3/NDEBUG and passed Clang Wall/Wextra/Werror
syntax checking. The runner passed strict Bun TypeScript checking. Four invalid mode,
seeder and fixture configurations were rejected before file creation. A subprocess
type annotation found by the checker was corrected without changing runtime behavior.
No production Zig changed; full Zig build/test checks were not rerun for this harness.
The failed connection-limit setup is documented separately rather than counted as a
successful measurement. The 16 MiB interoperability smoke run is outside the 60 samples.


The later [CPU profiling follow-up](phases.md) identifies pread_disk_io in this same
installed libtorrent library. No RSS difference in this matrix should be attributed
to a torrent-data mmap backend without further memory evidence.
