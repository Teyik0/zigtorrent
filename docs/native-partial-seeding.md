# Native partial seeding after a static download

The native implementation,36-case SDK matrix and16-case independent libtorrent
matrix pass. Debug/ReleaseSafe, the full configured SDK graph and final native
reference checks are verified below. This is not a full Tofu replacement.

`seed_after_download` now accepts static v1/v2/hybrid file selections. The same
handle starts an incoming listener only after its selected download returns
successfully from the existing disk-flush barrier. The retained storage and
authenticated catalogue remain available; ignored files need not exist.

Use magnet `so` selection for `start`, or `selected_files` for `start_v2`, with
the existing `seed_after_download` options. No new production dependency, native
ABI operation or SDK option is introduced. Complete-source defaults are preserved.

For example, given a magnet without an existing `so` parameter and a destination:

```ts
const result = await engine.start({
    magnet: `${magnet}&so=0`,
    output_path,
    seed_after_download: {},
});
if (result.error) throw result.error;
const handle = result.data;
```

For complete v2/hybrid metainfo, the corresponding input is:

```ts
const result = await engine.start_v2({
    torrent,
    peer_address,
    output_path,
    selected_files: [0],
    seed_after_download: {},
});
if (result.error) throw result.error;
```

The full metadata catalogue and infohash remain unchanged. The bitfield describes
complete verified pieces, including collateral bytes of a v1 piece crossing an
ignored file. It is not a file-selection mask. A selected empty file can produce
an empty bitfield while the listener still serves the authenticated metadata.

Snapshot `state: "complete"` and `mode: "seed"` mean that the selected download
has flushed and entered upload mode; they do not assert that every torrent piece
is present. Applications must observe `listening` and `bound_address` for listener
readiness. Tracker `left` counts missing global real bytes, independently of the
selected target. Periodic and stopped UDP/HTTP announces preserve that value and
the actual received/uploaded counters. While global real bytes are missing,
selected-target completion must not emit a global `completed` event. A boundary
piece may legitimately contain all remaining data of a small torrent.

The seeders copy a validated availability bitmap into startup-owned storage.
Each peer receives a stable copy before its remote bitfield is initialized, so
remote messages and reused scratch buffers cannot alter the upload permission.
Unavailable data requests close only that connection; another client can still
download an available piece. Every served data piece retains the existing
SHA1/Merkle authentication and bounded Stage/cache behavior.

V2 piece-layer proofs authenticated by the metadata can be served without the
corresponding file. Proofs needing unavailable disk leaves are rejected. Hybrid
SHA1 padding remains virtual and is not counted as missing real data. Incoming
connections use the existing bounded TCP/uTP servers and two-client limit.

Pause/remove/close cancel and join the listener. Resume reuses retained metadata
and file descriptors and revalidates available pieces; it does not require the
ignored files. Full selection retains its previous whole-storage length checks.
Source mutation or truncation still cannot produce an unauthenticated upload.

Implementation: `src/session/seed_availability.zig` validates/copies bitmaps and
computes global remaining bytes; `seed.zig` and `v2_seed.zig` enforce availability;
the existing magnet/direct auto-seeding paths capture the verified state after
download. `src/tracker/announcer.zig` now carries an explicit, default-zero `left`.

## Verification checkpoint

The SDK first reproduced `AutoSeedingSelectedFilesUnsupported` against the prior
addon. After rebuilding,18cases per runtime pass: v1 partial/empty over TCP/uTP;
pure-v2 and hybrid direct/BTMH/dual/BTIH routes; empty-v2 selection; repeated reads,
two clients, ignored paths, pause/offline resume and complete metadata identity.

TCP clients independently observe exact bitfields and unavailable-request
isolation. uTP uses another native SDK handle; it is not an independent wire
bitfield or partial-seeding interoperability proof. A bounded independent UDP
tracker checks positive global `left` and no false `completed` during the
download, seeding and resume phases. No JavaScript assertion substitutes for a
physical fsync proof; the transfer's existing flush/error path remains the gate
before entering the seeder.

V1 seeder tests pass19/19 in Debug and ReleaseSafe, including sidecar pieces,
partial verification, request refusal and availability aliases. Initial global
unit tests passed1332/1334; two new v2 test setups required correction: a BEP52
hash request used forbidden length1, and a progress object had no total metadata.
The corrected tests pass6/6 including imports. Final full graphs now pass.

An independent libtorrent2.1.2.0 client also passes8cases per runtime: v1,
pure-v2, hybrid BTMH bootstrap and hybrid BTIH bootstrap, each over TCP/uTP.
Only the hash and initial file priorities are supplied to libtorrent; it fetches
metadata and data from the SDK after the original source is removed. The selected
file is checked exactly, excluded paths remain absent, selected completion is
finished while `is_seeding` remains false, and client flush/drain plus server-port
reuse are checked. Hybrid bootstrap identities do not prove a payload-v1-only
connection after possible BEP52 negotiation.

Selected file bytes, libtorrent wanted-piece bytes and payload bytes are distinct.
For example, the v1 fixture selects5000file bytes but receives32768piece bytes;
the hybrid fixture selects262145bytes and receives278528payload bytes. These
are correctness observations, not an equal-condition performance comparison.
Both libtorrent headers and runtime are pinned to2.1.2.0, with binary and loaded
Homebrew library hashes recorded separately. The test client is not a production
dependency and does not replace the earlier frozen native references.

Verification on Zig0.17.0, Bun1.4.4, Node24.4.0, macOS arm64:

- Format/default build: pass,4/4 build steps.
- Debug and ReleaseSafe units:1334/1334 each, including1288module tests,8CLI
  tests and38native ABI tests.
- Combined complete Zig/SDK graph:93/93 steps,1723/1724 Zig tests with one
  unavailable127.0.0.2 integration alias. SDK units177Bun+6Node and all configured
  native network scripts pass, including the36new cases.
- Final Zig/SDK-unit/partial/reservation/reference graph:54/54 steps,
  1723/1724tests; the same one alias skip is independently confirmed with
  `EADDRNOTAVAIL`. This includes16new libtorrent partial cases and previous
  full uTP/IPv6 reference regressions. Integration381/382, swarm6, simulation2.
- Bitmap model fuzz:10048runs,48unique. The boolean oracle independently decides
  hostile padding validity and checks failed-copy atomicity. The filtered target
  reports12/12tests, including8bitmap cases and4import blocks. It is not Engine
  simulation or whole-project coverage.
- Native SDK type checks419source/69declaration-check files and lint207files pass.
- Linux x86_64-musl CLI/addon cross-build7/7; not executed. The new partial
  process matrices are IPv4 loopback; existing full IPv6 regressions pass.
- I/O audit3/3: Engine31324864bytes, a16384-byte fixed reservation increase from
  the preceding checkpoint. Each seed workspace gains8192bytes; native bridges
  remain18913856each. No whole-process RSS or throughput/CPU gain is claimed.

The488source/config files are pinned in
`verification/2026-11-02-partial-seeding-source.sha256`, manifest SHA256
`263952efb07d8cb7bb2fd8474764ca0c05bf19b0b772d93c00ae542b51b4fbeb`.
A normalized, content-verified source archive is retained at
`verification/2026-11-02-partial-seeding-source.tar.gz`, SHA256
`7d2e0eb5e64d13cb3f49aa08f826cb9bcb6e42e628050739c44cfeb28f3b83bf`.
This preserves the checked inputs; it is not a claim of bit-identical native
binaries across build paths/platforms. Toolchain and artifact/library hashes are
in the matching `-toolchain.json` and `-artifacts.json` files. Browser JS/WASM
bytes are unchanged from the preceding checkpoint; browser RTC was not rerun.

Reproduce the optional reference client using the already installed test-only
libtorrent2.1.2 headers/libraries:

```sh
clang++ -std=c++20 -O2 tests/reference/partial_seed_libtorrent.cc $(pkg-config --cflags --libs libtorrent-rasterbar) -o /tmp/zt-partial-seed-libtorrent-20261102
zig build test-partial-seed-sdk-reference -Dpartial-seed-reference=/tmp/zt-partial-seed-libtorrent-20261102 -j1
```

Core/SDK production builds require no libtorrent dependency. The complete main
check commands and their actual run scopes are in
[the progress checkpoint](progress.md#november-2-static-partial-incoming-seeding).

## Remaining limits

The selection is static while seeding. `dynamic_selection` with
`seed_after_download` remains explicitly rejected. A mutable download coordinator
needs its own persistent incoming listener and coordinated availability/cache
updates; simply removing that guard would stop priority/range control or advertise
unavailable bytes. Upload on existing outgoing download connections already
exists and is separate from that missing incoming listener.

SDK snapshots retain selected-target progress. This milestone does not expose a
new global availability bitmap/counter API or event history; tracker accounting
uses the verified global bitmap internally. Full Tofu status/event mapping still
needs those contracts to be completed and validated.

Standalone `start_seed` expects a complete source unless `file_priorities` leaves files
out. Browser/native WebRTC
parity, full Tofu validation, fair final benchmarks and partial-seeding checks on
other operating systems remain open. No throughput, CPU, RSS or conformance gain
is claimed from these process tests.

The later [global-availability API](native-global-availability.md) now exposes the
native bitmap and counters; it is outside this older frozen source checkpoint.
