# Official libtorrent tests and Zig corpus admission

Two different checks are retained here. Passing the C++ suite does not establish that the Zig
implementation passes those C++ tests: they directly call libtorrent's internal C++ APIs.

## Unmodified official C++ suite

Source: libtorrent 2.1.2, clean checkout at
[`6da363d2994f17c0b3c0450d124cf73a31a73847`](https://github.com/arvidn/libtorrent/tree/6da363d2994f17c0b3c0450d124cf73a31a73847).
The wrapper builds upstream's own static Release library and its unmodified tests.
WebTorrent is disabled; examples, tools and Python bindings are disabled. Upstream itself excludes
`test_natpmp.cpp` and utility sources from its executable test glob. Feature-guarded assertions may
be inactive in this configuration; this is not every possible libtorrent build configuration.

Run on 2026-11-02: **119/119 CTest executables passed**, 280.86 seconds, two concurrent jobs,
180-second per-test timeout. See [ctest.log](results/2026-11-02/ctest.log),
[JUnit](results/2026-11-02/ctest.xml) and [manifest](results/2026-11-02/manifest.json).
`LastTest.log`, CMake cache, discovery, executable hashes and linkage are retained.
The generated 1.1 GiB build directory was removed after successful archival because disk space was
low; its removal is recorded in `cleanup.json`. The source checkout was not modified.

An initial attempt linked tests to the installed shared library. It failed because internal test
symbols are not exported; the failure log is retained. The successful run used a full static
upstream build, not a reduced replacement test suite.

```sh
bun bench/upstream/run.ts /path/to/clean/pinned/libtorrent \
  /tmp/zt-official-tests bench/upstream/results/NEW_RUN
```

Requires CMake, a C++ compiler, Boost and OpenSSL discoverable by CMake. `--reuse-build` explicitly
allows reuse of an existing configured build. Do not reuse a result directory.

## Official fixtures parsed by our Zig implementation

`corpus.ts` extracts the accepted/rejected torrent filenames from upstream's `test_torrent_info.cpp`.
`corpus.zig` calls our production metainfo parsers with bounded, preallocated storage. It checks
**admission only**, not upstream's detailed metadata, filesystem or session assertions.

```sh
zig build bench-upstream-build -Doptimize=ReleaseSafe
bun bench/upstream/corpus.ts /path/to/clean/pinned/libtorrent \
  zig-out/bin/upstream-corpus bench/upstream/results/NEW_CORPUS.json
```

Final result: **77/104 admission decisions agree, 27 differ**. Full fixture names, hashes, actual
parser errors and classifications are in [zig-corpus.json](results/2026-11-02/zig-corpus.json).
These differences are not counted as passes:

| Difference | Count | Meaning |
| --- | ---: | --- |
| Path/text handling | 15 | Zig rejects rather than normalizing unsafe, empty or invalid paths |
| Bencode key ordering | 3 | Zig requires sorted dictionary keys |
| File attributes/symlinks | 3 | These fixture attributes are not supported |
| Trailing data | 2 | Zig rejects a trailing newline outside the Bencode value |
| Missing piece layers | 2 | Full Zig admission requires the layers; upstream can retain incomplete metadata |
| Zero-length torrents | 2 | Zig admits empty data; upstream rejects these two fixtures |

The first run found a genuine invalid acceptance: a nonempty v2 file with an all-zero pieces root.
A regression test failed before the fix and passes after it; the production parser now returns
`InvalidPiecesRoot`. The final agreement count increased from 76 to 77. There are no remaining
unclassified differences in this corpus, but the listed compatibility differences remain real.
The existing selected-index test used a now-invalid all-zero root; its fixture was corrected to
keep testing index validation after metadata authentication. Initial failure logs are preserved.

## Our broader checks

Final Zig suite: 19/19 build steps succeeded, **1764 passed, 1 skipped, 0 failed**. The skip requires
the unavailable `127.0.0.2` loopback alias. Final SDK suite: **77/77 build steps succeeded**, covering
Bun/Node and independent libtorrent interoperability references. Logs and exact commands are in
[verification](results/2026-11-02/verification). These checks complement admission checks; neither
proves complete equivalence with all libtorrent behavior.

Later concurrent core edits made the current working tree fail to compile (`dht_scratch` missing
in `src/session/engine.zig`). The archived baseline still builds. The passing Zig/SDK counts above
refer to the baseline, not those subsequent edits; current build failure logs are retained in
`verification/current-build.log`. No current-tree test success is claimed after that failure.
