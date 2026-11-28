# Native v2 and hybrid download comparison

The measured clients are the Zig CLI (`fetch-v2`/`resume-v2`, ReleaseFast) and the
same minimal C++ executable as the v1 result, linked directly to installed
libtorrent 2.1.2.0. Both processes download from one explicit native seeder on
loopback. Bun only generates fixtures and launches native processes; it is
excluded from timing, CPU and RSS.

## Fixture

The runner builds the BEP 52 fixture itself, without dependencies: deterministic
single-file payload, 16 KiB file-tree leaves, zero-padded Merkle reduction,
`pieces root` per file, binary-keyed `piece layers` with one hash per piece, and
for the hybrid variant the v1 SHA-1 `pieces` row over the same piece length.
`zig seed-v2`, `libtorrent seed`, `fetch-v2`, `libtorrent download` and the
reverse direction all accept it, so both engines independently confirm the same
fixture. Replay command:

```sh
zig build -Doptimize=ReleaseFast --prefix /tmp/zigtorrent-bench-release
bun bench/v2/run.ts /tmp/zigtorrent-bench-release/bin/zigtorrent \
    /tmp/zigtorrent-bench-release/libtorrent-client \
    /opt/homebrew/opt/libtorrent-rasterbar/lib/libtorrent-rasterbar.2.1.dylib \
    bench/v2/results-v2-fresh-zig-seeder.json \
    [SIZE_MIB=256 PIECE_KIB=256 MODE=fresh SEEDER=zig VARIANT=v2]
```

MODE is `fresh`, `half` (preexisting valid prefix) or `complete` (resume of a
full file, no network). VARIANT is `v2` or `hybrid`. All trials pass an
independent output SHA-256 check before a result is accepted.

## Results, 256 MiB, piece 256 KiB, macOS arm64, 31 October 2026

Medians of five measured trials per client, after one discarded warmup each;
`results-*.json` in this directory holds every sample. Rate basis differs by
mode row: fresh and half divide expected missing bytes by client wall time.

| Scenario | Seeder | Client | Wall s | MiB/s | Peak RSS MiB |
| --- | --- | --- | ---: | ---: | ---: |
| v2 fresh | zig | zigtorrent | 2.68 | 95.7 | 2.8 |
| v2 fresh | zig | libtorrent | 3.01 | 85.2 | 107.3 |
| v2 fresh | libtorrent | zigtorrent | 0.89 | 286.2 | 2.8 |
| v2 fresh | libtorrent | libtorrent | 1.53 | 166.8 | 117.8 |
| v2 half | zig | zigtorrent | 1.56 | 81.9 | 2.8 |
| v2 half | zig | libtorrent | 1.75 | 73.3 | 107.7 |
| hybrid fresh | zig | zigtorrent | 7.98 | 32.1 | 2.8 |
| hybrid fresh | zig | libtorrent | 7.97 | 32.1 | 18.0 |
| hybrid fresh | libtorrent | zigtorrent | 1.20 | 213.8 | 2.8 |
| hybrid fresh | libtorrent | libtorrent | 1.60 | 160.4 | 63.7 |

Interpretation is seeder-conditioned. With the Zig seeder the serving rate caps
both clients (hybrid rows are then seeder-bound at ~32 MiB/s, not a client
comparison). With the libtorrent seeder the Zig client reaches the highest
medians at the lowest RSS; libtorrent client runs show higher RSS on every
scenario. Our hybrid serving re-verifies every uploaded block with both
SHA-256 and SHA-1 per BEP 52, which explains its substantially lower seeder
throughput than pure v2 serving.

## Limits

Single peer on loopback, warm disk cache, no tracker/PEX encryption or byte
limits under load. The host is not isolated. The C++ client releases libtorrent
but is not a Tofu client; the Zig side measures the CLI transfer path, not the
SDK Engine. No uTP, WAN or multi-peer results here. No general engine ranking
is claimed beyond these scenarios.
