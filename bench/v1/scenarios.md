# Native v1 scenario matrix

These scenarios use the same native Zig executable and native libtorrent client.
The SHA-256 of both binaries and the linked libtorrent library must agree between
reports before comparing their results. All clients use one TCP peer on loopback,
sequential selection, warm source cache, fresh output and a final disk flush.
One warmup per client is excluded; five measured trials per client alternate order.
Every output is independently verified with SHA-256 after timing.

| Scenario | Purpose | Raw report |
| --- | --- | --- |
| 256 MiB, 256 KiB pieces | Initial baseline | results-native-macos-arm64.json |
| 1 GiB, 256 KiB pieces | Larger transfer and memory scaling | results-native-1gib-256kib.json |
| 256 MiB, 1 MiB pieces | Piece-size effect at equal total size | results-native-256mib-1mib.json |
| 256 MiB, 50% preexisting | Resume including revalidation | results-native-resume-half.json |
| 256 MiB, 100% preexisting | Complete-file revalidation | results-native-recheck-complete.json |

Append `SIZE_MIB PIECE_KIB` to the existing runner command, after the JSON report path:
`1024 256` for the larger transfer or `256 1024` for larger pieces. With neither
argument the default remains `256 256`. Supported fixture sizes are now 16–4096 MiB;
piece sizes are powers of two from 16–1024 KiB, within the CLI's metadata budget.
Both optional arguments must be provided together. Fixture writing and independent
file hashing use reusable buffers instead of retaining the full payload in the driver.
Driver CPU and memory remain outside the measured client process.

These measurements do not isolate the size parameter from changes in host load or
disk cache between runs. The original baseline predates the buffered-driver change;
its client binaries and protocol are the same, but parent memory pressure may differ.
Reported medians describe these samples, without establishing significance or WAN
performance. Peak RSS is per-client resident memory, not total reserved memory.

## Other supported scenarios not measured here

- Native seeding, measuring upload throughput, CPU and memory with a common downloader.

Latency/loss, larger swarms, full streaming playback and browser transport need a
separate controlled setup. They are not represented by the loopback measurements.

The [resume experiments](resume.md) use the optional `half` and `complete` modes,
passed after the size arguments. They prepopulate each output before timing and
measure complete process time, without separating rehash from repair time.

## Recorded results

Medians excluding warmup, five measured trials per client and scenario.

| Scenario | Client | MiB/s | CPU seconds | Peak RSS MiB | MiB/s range |
| --- | --- | ---: | ---: | ---: | --- |
| 1 Gio · pièces 256 Kio | zigtorrent | 193.3 | 2.28 | 2.67 | 155.1–224.8 |
| 1 Gio · pièces 256 Kio | libtorrent | 190.3 | 2.47 | 119.17 | 176.0–291.4 |
| 256 Mio · pièces 1 Mio | zigtorrent | 230.6 | 0.56 | 3.34 | 215.5–244.3 |
| 256 Mio · pièces 1 Mio | libtorrent | 229.5 | 0.49 | 19.08 | 212.1–237.7 |

All 24 transfers passed full-output SHA-256 verification. All three binary/library
fingerprints match the initial native baseline. Four invalid fixture configurations
were rejected before filesystem creation. No production Zig or C++ reference code
changed, so neither the full Zig suite nor a new reference compilation was required.

On the 1 GiB sample, Zig's median CPU is lower and peak RSS stays near 2.7 MiB.
On the 1 MiB-piece sample, libtorrent's median CPU is lower. Throughput ranges overlap
in both scenarios; the direction of the small median gap changes between them.
The data do not support a general claim that either engine is faster or uses less CPU.
Zig's measured RSS is substantially lower on both native paths. This does not imply
that memory is independent of all inputs: larger pieces touch more of its fixed buffer,
and concurrency would require more state. Libtorrent's cache and full session provide
different behavior; the measured RSS does not establish a leak or an unbounded design.


The [independent-seeder matrix](matrix.md) extends coverage to libtorrent seeding,
corruption repair and 64-file storage. It uses a separately fingerprinted C++
reference build and a matching new Zig-seeder control. Its results should be read
within that matrix rather than merged into these earlier samples.
