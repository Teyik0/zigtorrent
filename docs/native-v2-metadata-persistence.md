# Native v2 and hybrid metadata persistence

Verified on November 3, 2026, macOS arm64 with Zig 0.17.0, Bun 1.4.4 and
Node 24.4.0. The complete SDK graph passes 91/91 steps, including 52 new real
process cases. Debug and ReleaseSafe pass 1,437 unit tests each. This checkpoint
does not establish full-project completion or readiness to replace Tofu.

## SDK contract

The existing `start({ magnet, torrent, ... })` now imports complete v1, pure-v2
and hybrid metadata. `export_torrent(handle)` returns caller-owned metainfo bytes
that remain valid after other commands, removal and engine close. Bun uses direct
FFI and Node uses Node-API, with the same typed `Promise<Result<T>>` interface.
The package remains `sdk/`, named `@zigtorrent/sdk`; the native artifact is
`sdk/native/zigtorrent.node`. Opcodes 30/31 and their wire layouts are unchanged.

The importer authenticates raw info, every identity supplied by the magnet,
hybrid consistency and all required Merkle layers before launching a worker or
touching output files, peers or trackers. A conflicting BTIH/BTMH is rejected.
Required layers include ignored files, as specified by
[BEP 52](https://www.bittorrent.org/beps/bep_0052.html). Missing layers are not
accepted for deferred completion. Lower hash-proof caches are separate from this
metainfo completeness requirement.

Public imported documents can combine their known tracker catalogue with magnet
sources. Private documents retain the supplied authorized catalogue and reject
DHT, explicit peers and tracker substitutions before transfer. Export preserves
raw info and layer bytes and reconstructs known tracker tiers for imported,
direct and magnet-derived metadata. Unknown outside-info fields are not retained.

For hybrid magnets containing BTIH, `so` uses legacy file indices, including
padding entries. Native v2 metadata and priority/range APIs use file indices
without those padding entries. One regression fixture was corrected from legacy
index 1, the padding entry, to index 2 for the second real file. Production
selection semantics and exact assertions were retained.

## Rehash before discovery

The engine opens and reauthenticates selected local files before requiring a
peer. Complete local data flushes successfully without a network source. A
complete cached resume without an incoming listener does not start a new tracker
session. Missing data triggers authorized tracker/DHT discovery and bounded peer
fallback while retaining verified pieces. Static and dynamic selections follow
these rules, including an initially empty selection and later activation.

A prepared incoming listener can publish independently of the scan. Tracker work
runs in a bounded task and joins before Source reuse or shutdown, so a stalled
tracker cannot block local flush or listener availability. The initial data peer
is excluded for the whole fallback traversal. An established data failure remains
more informative than subsequent connection refusals; later useful data peers
are still tried, including peers that could not supply BEP 9 metadata.

Resume rehashes disk instead of trusting a persisted verification bitmap. The SDK
does not persist metadata, priority policy or process-local reader/fence handles
for the application. The application must save exported bytes durably according
to its own storage contract. These tests restart after graceful flush, not power loss.

## Memory and bounds

Normalization reuses the existing resolver source buffer; the imported path reuses
its metadata frame for at most 32,768 URL bytes. A complete native v2 bundle,
excluding the separately retained catalogue, is capped at 1,048,576 bytes. The
exported envelope remains capped at 1,083,881 bytes, and requests at 1,169,889 bytes.
No new large buffer, runtime allocation, recursive traversal or worker-pool growth
was introduced.

The final audit measures Engine at 31,459,712 bytes, an increase of 64 bytes over
the v1 persistence checkpoint. Capturing the raw piece-layers span adds eight
bytes to Torrent and avoids reinterpreting active workspaces during export.
Live is 8,544 bytes; View is 424 temporary bytes. Each native bridge remains
19,716,864 bytes, with both bridge globals present in the unified artifact.
The core retains 24 workers, 32 task slots and 6,291,456 requested stack bytes.

The 32-exchange audit balances 64 post-startup acquisitions/releases, peaks at
24 slots including startup and leaves none held or denied. This is reserved
structure/task accounting, not RSS or a measured peak of two full downloads.
JS ownership/GC and transport budgets remain separate; see
[native backend ownership](sdk-native-backends.md). No performance gain is claimed.

## Verification

- Format, default build 4/4 and SDK build 9/9 pass.
- Configured native graph 19/19 passes 1,826/1,827 tests: 1,437 units,
  381/382 integration cases, six swarm and two simulation cases. Only the
  unavailable 127.0.0.2 alias test is skipped; reference cases execute.
- ReleaseSafe passes 1,437/1,437 units. SDK 91/91 includes 201 Bun unit tests,
  six Node tests and the fixed libtorrent 2.1.2.0 reference clients.
- The 52 new cases comprise 32 offline restarts, eight data-only TCP repairs
  through trackers/DHT, four activations of ignored data and eight standalone
  seed exports followed by uploads. Both runtimes cover TCP/uTP and pure-v2 or
  hybrid BTIH/BTMH/dual identities. Distinct processes, stopped/removed origins,
  zero new offline writes, exact reads, owned exports and upload after flush are checked.
- Corrupt/missing layers, wrong SHA256 or hybrid SHA1 and private discovery routes
  fail before output or peer/tracker I/O. Repairs check exact pieces and bytes
  without BEP 9; the fixture geometry also needs no new hash requests.
- Types 440+69 and lint 228 pass.
- Fuzzing reports 20,049 aggregate executions, 28 unique and 335/35,543 linked
  regions (0.94%). Two callbacks cover arbitrary bounded input and generated
  structural dictionaries; 34 target tests include 30 named tests and four import
  tests. The report does not provide separate per-callback run totals. It is not
  whole-engine or cryptographic-protocol fuzz coverage.
- Linux x86_64-musl cross-build 7/7 passes. All program/section extents in the three
  ELF artifacts validate, including identical CLI aliases. They are not executed
  on this macOS host. Browser JS and WASM match the prior hashes; browser RTC is
  not rerun for this native-only feature.

## Regressions retained

The original SDK admission RED was UnsupportedFormat. An early native fixture had
an invalid empty `so` parameter; it was corrected without relaxing selection.

Review found a real standalone-seed export overlay bug after the first broad
native graph had passed. Writing parser nodes at offset 0 overwrote the seed file
table: the native RED shows length 3 becoming 0; the isolated SDK RED gets
InvalidMetadata after export. Export now reads authenticated captured spans and
writes no workspace. Real pure/hybrid TCP/uTP export-then-upload tests cover it.
The provisional pre-fix source archive is retained separately.

The first broad SDK graph then passed 55/91 steps with three direct failures:
retrying the initial peer masked Timeout with reset under both runtimes, and
premature cached-resume announcements created a third tracker STARTED. Native
REDs, unchanged SDK assertions and complete engine/file-policy preflights under
Bun/Node verify both corrections. The final 91/91 graph includes them.

## Evidence and remaining scope

The normalized source archive pins 516 files. Nineteen artifact hashes, tool
versions, ELF validation, memory audit and 83 archived logs were checked against
the frozen source tree:

- [Sources](verification/2026-11-03-v2-metadata-persistence-source.sha256) and
  [source archive](verification/2026-11-03-v2-metadata-persistence-source.tar.gz).
- [Exact checks](verification/2026-11-03-v2-metadata-persistence-checks.json),
  [artifacts](verification/2026-11-03-v2-metadata-persistence-artifacts.json),
  [tools](verification/2026-11-03-v2-metadata-persistence-toolchain.json) and
  [Linux validation](verification/2026-11-03-v2-metadata-persistence-linux-elf.json).
- [Memory audit](verification/2026-11-03-v2-metadata-persistence-io-audit.json) and
  [logs, including failures](verification/2026-11-03-v2-metadata-persistence-logs.tar.gz).

Reproduce targeted process checks with `zig build test-v2-metadata-persistence-sdk`.
The complete commands, reference paths and exact scopes are in the checks JSON.

At this frozen persistence checkpoint, data-only repair is TCP-tested; uTP
repair and native v2 PEX are not included. The subsequent
[incoming PEX milestone](native-v2-pex-plan.md) distinguishes tested candidate
discovery from useful outgoing publication. Native WebRTC, wider
capacity, full browser Engine parity, automatic transport/family fallback,
simultaneous hybrid dual-swarm scheduling, public Web PKI, actual Tofu migration
and fair final benchmarks remain open. HTTPS still requires an explicit trust
root. Tofu files are untouched; no ready notification, publication or production
dependency was added.
