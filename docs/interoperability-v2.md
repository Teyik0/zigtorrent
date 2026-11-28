# Native pure-v2 interoperability checkpoint

The latest large-piece checkpoint is appended at the end of this document.

On 31 October 2026, the new Zig `fetch-v2` path downloaded complete pure-v2
metainfo from the independently implemented libtorrent-rasterbar seeder. This is
an interoperability check, not a performance comparison or full BEP52 claim.
No production dependency was added, vendored or installed.

## Frozen reference

The optional reference executable is built from
`tests/reference/v2_libtorrent.cc` against the already installed Homebrew
libtorrent-rasterbar2.1.2_2, runtime version2.1.2.0, ABI2. Its configuration binds
IPv4 loopback, permits TCP only, disables DHT/LSD/UPnP/NAT-PMP/uTP/PEX and protocol
encryption, and caps connections at8. A20-second lifetime and explicit stdin
`stop` command bound the fixture. Session destruction joins libtorrent teardown.
The reference itself uses libtorrent/Boost/OpenSSL allocation and is outside the
Zig core's no-allocation guarantee. It is not part of the default Zig build or CI.

Recorded environment: macOS arm64, Apple clang17.0.0(1700.6.3.2), Node24.4.0,
Boost1.92.0_1. SHA256 identifiers:

| Artifact | SHA256 |
| --- | --- |
| Installed libtorrent-rasterbar.2.1.2.dylib | 3b1d5647399f255ed9857a8f3265d27971ef7c53227cc6b340cb0359c2cb2a26 |
| Installed libtorrent/version.hpp | 533a12b27692dea9652a68685327abb049fd7d5a4e2cb673983859260a99f95b |
| Reference C++ fixture | 62a15068c40b4081aea0d30df5874b22109634a22c4e1b16243685a5c1bcee74 |
| Tested Zig executable | bbba29413c1ae371f00c661e02cae7bb89ccf957e79255f380d645781b1ffa82 |
| Built reference executable | 4d49f55034a784b4f0d72e1159d91562d13485d4980351f4b78d7244f0d1868b |
| Node metainfo/data fixture at inspection | 7a877dcc218a396f55e0d2d296f12a4145d9220361cc149041d76937b242d78d |

The reference source uses installed public API headers directly. No third-party
implementation source was copied into the project.

## Executed checks

The Node fixture constructs SHA256 roots/layers independently, writes a complete
pure-v2 torrent and expected payload files, then exits in fixture mode. The
reference parses that torrent and serves its data. libtorrent represents its
logical file alignment using virtual pad entries. The fixture maps only the three
real files to expected/a, expected/nested/c and expected/nested/empty; padding
entries are left virtual. This mapping is test-only, not a torrent rewrite.

| Case | Piece size | Payload bytes compared | Result |
| --- | --- | --- | --- |
| Standard multifile | 32768 | 72770 | All file bytes match; reference upload count72770 |
| Eight-request-sized first piece | 131072 | 171074 | All file bytes match; reference upload count171074 |

Both cases include a one-byte last piece in a nonfinal file, another file's short
last piece and an empty file. No virtual gap bytes are written to output files.
Each completed output then passed `resume-v2` against127.0.0.1:1 with a3-second
budget. Reference and Zig processes exited successfully, with explicit reference
stop and byte-for-byte comparisons. The reference's disconnect report is ordinary
TCP EOF after Zig completion, not a protocol failure.

Metainfo hashes observed:

- Standard:62ff7f408fffb446a2e015a9d09b89bf1f98042e55bf27d33830c497ba8b5231.
- Larger piece:e3c682d6356600b54c8a771aeb4a9bed9d5e702ec532b7c48b8256a92f4e0b87.

Local verification records are `/tmp/zt-v2-interop-result.json`,
`/tmp/zt-v2-interop-pipeline-result.json`, `/tmp/zt-v2-native-standard.log` and
`/tmp/zt-v2-native-pipeline.log`. They are local run evidence, not portable fixtures.

## Reproduction with an installed reference

From the repository root, compile only the optional reference:

```sh
clang++ -std=c++20 -O2 -I/opt/homebrew/include tests/reference/v2_libtorrent.cc -o /tmp/zt-v2-libtorrent $(pkg-config --cflags --libs libtorrent-rasterbar)
zig build -j1
```

Generate the standard fixture in an isolated directory by running the absolute
path to `sdk/tests/v2_peer.ts` with Node and argument `fixture`. It writes
v2.torrent and expected/. Start the reference with the absolute torrent path and
expected directory. It prints `listening:127.0.0.1:PORT` with a space after the
colon. Within its20-second lifetime run:

```sh
zig-out/bin/zigtorrent fetch-v2 TORRENT 127.0.0.1:PORT OUTPUT_DIRECTORY 10000
zig-out/bin/zigtorrent resume-v2 TORRENT 127.0.0.1:1 OUTPUT_DIRECTORY 3000
```

Compare each of a, nested/c and nested/empty against the corresponding expected
file with cmp. Send `stop` followed by newline to reference stdin and require exit0.
For the larger-piece dataset, start the Node fixture in `pipeline` mode and stop
its TCP server after readiness; its already-written metainfo/data are then served
by libtorrent, not by that Node server. The recorded runs automate these steps
with process deadlines and compare all bytes, without relying on elapsed speed.

The initial reference compile omitted the umbrella Homebrew include directory
and could not find Boost; adding the explicit include path above fixed it.
Neither dependency installation nor a Zig production workaround was needed.

Not covered: v2 seeding from Zig, hash-proof service, magnets/metadata resolution,
trackers/DHT, multiple data peers, hybrids, browser transport, public-Internet
conditions, throughput/CPU/RSS/latency, or Tofu integration.

## Subsequent direct-magnet CLI and SDK checkpoint

After implementing BEP9 plus authenticated piece-layer acquisition, the current
magnet-v2 CLI and the native SDK start({magnet}) were each exercised against the
same frozen C++ executable and installed libtorrent2.1.2.0 reference above. Both
start with only a full btmh hash and explicit peer, obtain info/layers over the
network, then download and compare every real file byte.

| Dataset | Piece bytes | Payload bytes per client | CLI | SDK under Bun / Node-API |
| --- | ---: | ---: | --- | --- |
| Standard | 32768 | 72770 | Exact match, exit0 | Exact match, complete |
| Larger first piece | 131072 | 171074 | Exact match, exit0 | Exact match, complete |

Reference counters were145540 and342148 uploaded data bytes respectively, exactly
two clients' real payload totals, excluding virtual pad files and metadata/hash
control messages. The reference closed cleanly after explicit stop. Each client
used three successive TCP connections; ordinary EOF diagnostics were retained.
SDK metadata carried the full expected hash/version2; verified_bytes and
received_bytes matched72770 or171074. The SDK check used the Node-API backend
under Bun, not the externally pending Bun FFI backend.

Current frozen SHA256 identifiers for these runs:

| Artifact | SHA256 |
| --- | --- |
| CLI | 6d3ca54681007089a32d77c3d4f7acb54e5f3c6ee3d1d47cd648804aff02aae6 |
| SDK native addon | f3a36ab6650afc2d024454036e02824ec5e5f7b257e24b226b5cd89f7ee55619 |
| Node dataset fixture | 2014410180e81c95d6d31475542444a3713ed05dc298b8fea7788a4163d77151 |

The C++ source/binary and installed library version remain those frozen in the
first table. Local evidence is /tmp/zt-v2-magnet-interop-result.json and
/tmp/zt-v2-magnet-interop-pipeline-result.json, plus the corresponding .log files.
The orchestration script is /tmp/zt-v2-magnet-interop.ts. Reproduce by generating
the standard/pipeline dataset as above, starting the reference, then invoking
magnet-v2 with magnet:?xt=urn:btmh:1220FULL_HASH&x.pe=ADDRESS, or SDK start() with
that URI. Use a fresh output per client and compare a, nested/c and nested/empty.
This adds no production dependency and is not a throughput, CPU, memory, latency,
public-network, seeding, hybrid, browser or Tofu benchmark/compliance result.

## Discovery-driver regression checkpoint

Both standard72770byte and larger-piece171074byte CLI/SDK transfers above were
rerun after introducing the shared v2 discovery driver, against the same frozen
reference. All files, full SHA256 metadata and payload counters matched again;
reference totals remained145540/342148 with clean teardown. These reference runs
still use explicit peers: tracker/DHT/HTTPS evidence comes from independent
protocol fixtures, not libtorrent discovery. Current artifact SHA256 values:

| Artifact | SHA256 |
| --- | --- |
| CLI | 25ab3805aaf4fdd54a3f25d4f546b76f6561b940738807ff47527a53a35634de |
| SDK native addon | e610e6c13505950cd2e5e2ab070cf8efce090c0acc5244146a548b9d5b604010 |
| Node dataset fixture | 54845935bce8899dacb7dd61af885ef0a06c2ac38ae1130d24f90e5cd09d251a |

Local run logs: /tmp/zt-v2-discovery-interop.log and
/tmp/zt-v2-discovery-interop-pipeline.log. Historical checkpoints above retain
their original artifact identities. No performance gain is inferred.

## Zig seeding to a hash-only libtorrent client

The reference source now also has an optional download mode. It loads the fixture
only to extract its full hash, passes no torrent_info to add_torrent, connects to
one explicitly configured Zig TCP peer and therefore retrieves metadata and
required hashes over the network. DHT/LSD/UPnP/NAT-PMP/uTP/PEX/encryption stay
disabled; the reference has8connections maximum and a15second download deadline.
No production dependency is added. Historical source/binary identities above
refer to their original checkpoints; the new duplex reference is frozen below.

Reproduce with the already installed optional reference libraries:

```sh
clang++ -std=c++20 -O2 -I/opt/homebrew/include tests/reference/v2_libtorrent.cc -o /tmp/zt-v2-libtorrent-duplex $(pkg-config --cflags --libs libtorrent-rasterbar)
zig build sdk -j1
bun tests/reference/v2_seed_interop.ts /tmp/zt-v2-libtorrent-duplex zig-out/bin/zigtorrent sdk/native/zigtorrent.node
```

The checked-in Bun orchestration generates independent Node fixtures, starts a
bounded seed-v2 CLI and a persistent native SDK seeder, runs reference downloads,
compares every file and joins/kills child processes on all exits. Only generated
temporary outputs are created. Both dataset variants pass:

| Piece bytes | Real payload bytes per client | CLI seeder | SDK seeder under Bun/Node-API |
| ---: | ---: | --- | --- |
| 32768 | 72770 | Exact files, reference and server exit0 | Exact files, uploaded72770, clean close |
| 131072 | 171074 | Exact files, reference and server exit0 | Exact files, uploaded171074, clean close |

| Artifact | SHA256 |
| --- | --- |
| Duplex reference C++ source | 3acd278a07316c9965d314b97ef53c2acf7ae3b8f04d93509e39e22e29232c41 |
| Duplex reference binary | ef286da4b6762bda29c94e63e33c40219a85e07f314ea53a759eb6104cc6f315 |
| Tested CLI | c421de4814e35ad7337c6bf4f0df4745f971a093cd5db1b53aac456cf9c41f09 |
| Tested SDK addon | 011bbad6c82614ca30342785fdd30802390b4bb402fa0755a25638965bd79e6a |
| Dataset fixture | 54845935bce8899dacb7dd61af885ef0a06c2ac38ae1130d24f90e5cd09d251a |
| Orchestration source | bbe71c59aa25f5a74344f7a351476ff0b3362e41e3324b84206a61a231ab20be |

Local evidence: /tmp/zt-v2-seeding-interop-final.log. The first reference compile omitted
the installed pkg-config preprocessor flags and failed its OpenSSL/RTC header
guard; the exact command above resolved that optional fixture build. The Zig
production build did not need a dependency or exception.

These successful clients exercise the supported piece-layer path, not arbitrary
leaf-layer requests. The latter are still explicitly rejected by the seeder.
No general BEP52 conformity, public-network coverage, throughput/CPU/RSS/latency
comparison or Tofu migration result is established by this checkpoint.


## Hybrid v2-transport checkpoint

The reference now accepts explicit hybrid/download-hybrid modes; existing pure-v2
seed/download modes retain their behavior. Hybrid download starts with only the
SHA256 identifier to select the v2 transport, then receives hybrid metadata and
checks both identities. This is not evidence for v1-only handshakes or joining
both swarms. DHT/PEX/LSD/uTP/encryption remain disabled with the frozen settings.

```sh
clang++ -std=c++20 -O2 -I/opt/homebrew/include tests/reference/v2_libtorrent.cc -o /tmp/zt-hybrid-libtorrent $(pkg-config --cflags --libs libtorrent-rasterbar)
zig build sdk -j1
bun tests/reference/v2_seed_interop.ts /tmp/zt-hybrid-libtorrent zig-out/bin/zigtorrent sdk/native/zigtorrent.node --hybrid
```

The independently generated hybrid has32768byte pieces,72770real bytes,
32767virtual padding bytes and105537logical v1 bytes. CLI and SDK clients resolve
a dual magnet from the reference seeder and download72770bytes exactly, exposing
the full expected SHA256 and SHA1. Reference uploaded bytes total145540 for both.
In reverse, hash-only reference clients retrieve metadata/hashes/data from CLI
and SDK seeders and compare every real file. Each receives89153piece payload
bytes:72770real bytes and16383requested virtual zeros. SDK uploaded_bytes reports
89153, retaining wire-byte semantics. All reference/CLI processes exit0 and SDK
close joins resources. Source .pad files are unnecessary and never created by Zig.

An initial real-client run failed InvalidBlockRange because the seeder did not
serve requested padding. Serving bounded virtual zeros after double verification
fixed that production defect. A later harness comparison incorrectly expected the
pure-v2 advisory directory name; selecting the actual hybrid name fixed only the
harness. Both failures remain in local probe logs, without being counted as pass.
The final run is /tmp/zt-hybrid-interop-verified.log; pure-v2 regression checks with
the same artifacts pass72770/171074byte datasets in
/tmp/zt-hybrid-pure-interop-verified.log.

Current frozen SHA256 identities:

| Artifact | SHA256 |
| --- | --- |
| Reference binary | 72d36d665f300a9c5acb6cc370db7e612df92b178b6e114518a5b9a454aa628c |
| CLI | e402964d5bc2c12366217fedd4360ae31fbf31ccc64e200a18b9758e266075f6 |
| SDK addon | 07040bacbf20fbca277ca938f413eb36247793f2cbb7e0de43e3ea4d602ea5dd |
| Independent hybrid fixture | b3f079528eb8a669bdbf5110386436cd3875f689d1112e002fe4413f350bcf3c |
| Reference C++ source | b00a6b09c8b1d39fa87670d2cd2f8b7d6e8494386cce9b7a92e2c7a83269e63c |
| Orchestration source | d199ba71a38ccca14589b9b41a336f12b5c410f6d32b959ce909145e98f4ecfb |

The reference library/version remains libtorrent2.1.2.0 as frozen above. This
checkpoint adds no production dependency and establishes no throughput, CPU,
RSS, latency, public-network, browser or Tofu performance claim. Lower hash
layers and hybrid v1 swarm support remain open. See hybrid-torrents.md.


## Hybrid SHA1-handshake interoperability checkpoint

The optional reference now also has download-hybrid-v1, bootstrapping from only
SHA1 with no torrent_info passed to add_torrent. The same hybrid is then retrieved
from CLI/SDK seeders. The native seeder echoes SHA1, serves BEP9 and virtual
padding and preserves both catalogue hashes; optional upgrade is not performed.
In reverse, the reference seeder still supports both hashes. To prove the Zig
client's fallback, tests/reference/v1_only_proxy.ts rejects SHA256 handshakes and
forwards only matching SHA1 unchanged, with bounded clients/buffers/deadlines.
It is a test constraint, not a v1-only libtorrent build or production transport.

```sh
clang++ -std=c++20 -O2 -I/opt/homebrew/include tests/reference/v2_libtorrent.cc -o /tmp/zt-hybrid-v1-libtorrent $(pkg-config --cflags --libs libtorrent-rasterbar)
zig build sdk -j1
bun tests/reference/v2_seed_interop.ts /tmp/zt-hybrid-v1-libtorrent zig-out/bin/zigtorrent sdk/native/zigtorrent.node --hybrid-v1
```

Actual results for the fixed72770real/105537logical-v1-byte dataset:

| Direction | CLI | SDK under Bun/Node-API |
| --- | --- | --- |
| SHA1-bootstrap reference client from Zig seeder | Exact files,89153payload bytes | Exact files,89153uploaded bytes |
| Zig complete catalogue from SHA1-only relay/reference | Exact files, exit0 | Exact files,72770received/verified bytes |

The relay reports exactly2accepted SHA1,2refused other hashes and4total attempts
across both Zig clients, proving one initial rejection plus one SHA1 connection
per client. Identities stay stable in separate independent TCP tests. Metadata
exposes both hashes; the reference uploaded145540data bytes total. Reference,
relay and CLI processes exit0; SDK close joins. Each run's JSON now also preserves
per-file dataset lengths/SHA256 and raw-info SHA1, and hashes the imported hybrid
fixture generator as well as its entry point.

Frozen current artifact SHA256 identities:

| Artifact | SHA256 |
| --- | --- |
| zt-hybrid-v1-libtorrent | 9a5134ae2c76d780b40a994413bc49d56daf4413228150b6fef3aaddcfd05b7e |
| zigtorrent | c62bc62254c2eaa1b00649d0997b362978941e023fce00307a5858524fb04bea |
| zigtorrent.node | ff6a663e87146f1e6e0ed6c4c4faabc4a42941d9409ce182555c3d047ba5b6b4 |
| hybrid_peer.ts | 84b368a6eadc83a12b3a06cb41f965f49a80494166644850601088edda9afe5d |
| v2_libtorrent.cc | d97a73938dbd47876c838a1acfe8d8d799e9771f3ac77a83fcf0a4d630af1200 |
| hybrid_fixture.ts | 1e04367667e860f222f366f7ee45ad6ea08e408ba587510572fa3f3367a0f489 |
| v1_only_proxy.ts | 42a6c1cb5dbe9ec24f4aadb57a61f18fcc8ad4156c140c3adc01d9880112d221 |
| v2_seed_interop.ts | b29a222176f12ec3a11eecb1a0d8ddafd338e061a729d31900158865f5dc4889 |

The frozen libtorrent library/version and network settings remain those documented
above. Evidence: /tmp/zt-hybrid-v1-interop-final.log. Current pure-v2 and hybrid-v2
regressions also pass in /tmp/zt-hybrid-v1-pure-interop-final.log and
/tmp/zt-hybrid-v1-v2-interop-final.log, using the same CLI/addon/reference artifacts.
No relay timings are used as performance results. BTIH-only hybrid metadata/layer
resolution, v1 namespace discovery/announcements, dual-swarm scheduling and optional
on-connection upgrade remain outside this verified checkpoint.


## BTIH-only hybrid metadata bootstrap checkpoint

The CLI `magnet` command and SDK `start` now download the same hybrid using
only `xt=urn:btih:SHA1` and an explicit peer. Full raw-info SHA1 authentication
precedes hybrid detection and SHA256/layer validation. The client advertises the
BEP52 upgrade bit; if the reference replies with truncated SHA256, that response
is verified against the same authenticated raw info before any layer/data/output.
The strict standalone metadata handshake behavior is unchanged by default.

```sh
zig build -j1
zig build sdk -j1
bun tests/reference/v2_seed_interop.ts /tmp/zt-hybrid-v1-libtorrent zig-out/bin/zigtorrent sdk/native/zigtorrent.node --hybrid-btih
bun tests/reference/v2_seed_interop.ts /tmp/zt-hybrid-v1-libtorrent zig-out/bin/zigtorrent sdk/native/zigtorrent.node --hybrid-btih --trace
```

The direct run verifies exact32769byte and40001byte files plus an empty file,
72770received/verified real bytes, SHA1
05b442be7f8c749352c80a3e36be6feb29f3384a and full SHA256
153a1abc1281ebab930c3609fe946ac6be0f6165fd7490d80b24c07009f50a53.
Reference hash-only clients also download from CLI/SDK seeders as before, with
89153wire bytes including virtual padding. Clean SDK close and process exit0
are checked. All four reference modes (pure-v2, hybrid-v2, hybrid-v1 and hybrid
BTIH) pass with these artifacts and the unchanged frozen reference version/config.

The optional bounded trace relay forwards both known identities unchanged and
records the first68bytes of each response. It observed both clients sending SHA1
and receiving truncated SHA256, followed by authenticated layer/data connections.
It is a functional diagnosis fixture; its JS/kernel buffering is outside core
budgets and its timings are not benchmark evidence. The direct run uses no relay.
Independent Bun/Node peers also test unchanged SHA1 echoes and an incorrect
upgrade prefix after valid BEP9, rejecting the latter before layers/output.

Current frozen artifact SHA256 identities:

| Artifact | SHA256 |
| --- | --- |
| zt-hybrid-v1-libtorrent | 9a5134ae2c76d780b40a994413bc49d56daf4413228150b6fef3aaddcfd05b7e |
| zigtorrent | 9fc0c5a311a8dff4f31aa1eea2025a178e8bbe9799cde896503c31db45fdbe5c |
| zigtorrent.node | 9bdeff7c2af47bbed4e484b446ca06e977c055465e0bb0385cbc7f84e83aa87a |
| hybrid_peer.ts | aa408045d8e5c5a6b3ded00900d816084ec92e5cc193bd2d4c0f227eab0cb00b |
| v2_libtorrent.cc | d97a73938dbd47876c838a1acfe8d8d799e9771f3ac77a83fcf0a4d630af1200 |
| hybrid_fixture.ts | 74ea8fafba0733cb98be683ea54ae0b0a5025a589cb05f5abf9deea37a7bd940 |
| v2_seed_interop.ts | c9de0fd177abf4574a0413ebed2801ae3bd498144d0ccfdd3ab0bb450dec0ed4 |

Evidence: /tmp/zt-btih-interop-final.log and /tmp/zt-btih-interop-upgrade.log;
regressions /tmp/zt-btih-{pure,v1,v2}-regression.log. Missing external layers are
still an error for v1-only peers. Simultaneous dual-swarm discovery/announcements,
full hash service and broader scheduling remain outside this checkpoint.


## Seeder leaf-proof checkpoint

The seeder now serves leaf/intermediate/piece/upper hashes through bounded
verified disk reads; [hash service](hash-service.md) records exact semantics,
budgets and independent Node proof checks. Both pure-v2 and hybrid proof clients
pass under Bun/Node, including an immediately following leaf request after a
serviced16KiB chunk. Source mutation after listening sends no partial proof and
stops the seeder. Hash-only replies do not inflate uploaded data counters.

All four previously documented reference commands pass again with the current
artifacts: pure-v2, hybrid-v2, hybrid-v1 and hybrid-BTIH. These are transfer
regressions; the independent Node tree tests prove the new leaf response behavior.
LibTorrent's unchanged successful transfers alone would not prove that coverage.
Evidence: /tmp/zt-lower-{pure,btih,v1,v2}-final.log and
/tmp/zt-lower-{bun,node}-final.log. Reference version/configuration remain frozen
as above; no external production dependency or comparative benchmark was added.

Current artifact SHA256 identities:

| Artifact | SHA256 |
| --- | --- |
| zt-hybrid-v1-libtorrent | 9a5134ae2c76d780b40a994413bc49d56daf4413228150b6fef3aaddcfd05b7e |
| zigtorrent | 722ffa31ef98bc5d8a7e9aa2e7fa84d5a199d686aa38ec148eb378c0a7351c76 |
| zigtorrent.node | 6b31ba8c649e4dd113123115a020f692dc89f3b2c6f2f739de24ab3c39b0bbf9 |
| hybrid_peer.ts | aa408045d8e5c5a6b3ded00900d816084ec92e5cc193bd2d4c0f227eab0cb00b |
| v2_libtorrent.cc | d97a73938dbd47876c838a1acfe8d8d799e9771f3ac77a83fcf0a4d630af1200 |
| hybrid_fixture.ts | 74ea8fafba0733cb98be683ea54ae0b0a5025a589cb05f5abf9deea37a7bd940 |
| v2_seed_interop.ts | c9de0fd177abf4574a0413ebed2801ae3bd498144d0ccfdd3ab0bb450dec0ed4 |
| lower_hash_client.ts | bd7e0cbb6b587275ceaf0734d4847564193cb6730f3b4c7c8f719d75415f8632 |
| lower_hash_network.ts | b88062b71f94a566e5e0efa92fce15392d09f03ca4441f69fa64260116c25f0e |


## Bidirectional v2 download checkpoint

The v2 worker now sends a verified resume bitfield/HAVEs and uploads authenticated
blocks and leaf hashes on its existing connection. A bounded16KiB disk scan
captures bytes before full verification, preserving unfinished download data.
[Download uploads](v2-download-upload.md) records exact quotas, SHA1 fallback
refusals and unimplemented persistent seeding/connection scheduling behavior.

The four frozen reference modes pass again with final CLI/addon artifacts:
pure-v2, hybrid-v2, hybrid-v1 and BTIH-only hybrid. Reference library/configuration
remain unchanged. These regression checks establish interoperability; independent
Node overlap/leaf-proof/upload tests establish the specific new behavior, not
libtorrent's successful seeding alone. Native package/CLI artifacts are rebuilt
with the same Zig0.17.0 toolchain. No performance advantage is inferred.
Evidence: /tmp/zt-v2-upload-{pure,btih,v1,v2}-verified.log.

Frozen artifact SHA256 identities:

| Artifact | SHA256 |
| --- | --- |
| zt-hybrid-v1-libtorrent | 9a5134ae2c76d780b40a994413bc49d56daf4413228150b6fef3aaddcfd05b7e |
| zigtorrent | fc011d0ec3e46c4e9f1d605dddb452e9df899e1036d5035a6446e5143505dcf0 |
| zigtorrent.node | 9b09e178c83bb7ee02de6376358be869041e79d55dc5fa48e38a87558cc16f8e |
| hybrid_peer.ts | 2aef16ac0fcd98392adf9b32ad482d7669ffcc139b83d3f43dc69d60cfdfd009 |
| v2_libtorrent.cc | d97a73938dbd47876c838a1acfe8d8d799e9771f3ac77a83fcf0a4d630af1200 |
| hybrid_fixture.ts | 74ea8fafba0733cb98be683ea54ae0b0a5025a589cb05f5abf9deea37a7bd940 |
| v2_seed_interop.ts | c9de0fd177abf4574a0413ebed2801ae3bd498144d0ccfdd3ab0bb450dec0ed4 |

Independent bidirectional fixture SHA256 identities at this checkpoint:

| Artifact | SHA256 |
| --- | --- |
| v2_upload_peer.ts | c53274372ce35d6b769e95cb34e1873fd6d18d3d1aec6a6587a38205e1e8afa0 |
| v2_upload_fixture.ts | 928ccde2aaef05b2af267feb8eb03306d5332b81224a66e687b3643832134b89 |
| v2_upload_network.ts | a7e98394208c060b81f18b921be805962c38a3c1f49896a383f4ed3265292443 |


## Initial selected-file checkpoint

Native SDK selected_files uses real catalogue indices. BTIH/dual so retains the
original v1 list including padding; BTMH-only so uses canonical real-file order,
an explicitly documented extension. [V2 file selection](v2-file-selection.md)
records the no-sidecar storage, selected progress/full metadata distinction,
bounds and remaining dynamic-selection limitations.

A small independent native query parses hybrid metadata and so=0/1/2/3 with the
installed frozen libtorrent2.1.2.0 public API. It confirms a at0, padding at1,
nested/c at2 and nested/empty at3. The query uses the upload fixture with65537byte
a and40001byte c. It is a metadata/index check, not a network benchmark. The
reference helper adds no production dependency or copied implementation source.

```sh
clang++ -std=c++20 -O2 -I/opt/homebrew/include tests/reference/selection_libtorrent.cc -o /tmp/zt-selection-libtorrent $(pkg-config --cflags --libs libtorrent-rasterbar)
/tmp/zt-selection-libtorrent hybrid.torrent 'magnet:?xt=urn:btih:SHA1&so=2'
```

Separately, actual CLI and SDK downloads from the reference use the existing
hybrid transfer fixture (a32769/c40001/empty; total72770). BTIH-only and dual
magnets with so=2 both transfer exactly40001verified/received c bytes; a, empty
and .zigtorrent.parts are absent. Metadata still has the full dual identities and
catalogue. This proves the namespace conversion and actual transfer, beyond the
index query. Direct SDK selected_files and all selection lifecycle cases are
independently exercised against Node peers under Bun/Node.

```sh
bun tests/reference/v2_seed_interop.ts /tmp/zt-hybrid-v1-libtorrent zig-out/bin/zigtorrent sdk/native/zigtorrent.node --hybrid-btih --selected
bun tests/reference/v2_seed_interop.ts /tmp/zt-hybrid-v1-libtorrent zig-out/bin/zigtorrent sdk/native/zigtorrent.node --selected
```

The four all-file reference modes also pass on these final same artifacts
(pure-v2, hybrid-v2, hybrid-v1 and BTIH-only), preserving the previous reverse
seeding and padding checks. Exact data/source hashes are retained in each run's
JSON. Evidence: /tmp/zt-v2-selection-reference.json,
/tmp/zt-v2-selection-selected-interop.log,
/tmp/zt-v2-selection-selected-dual-interop.log and
/tmp/zt-v2-selection-{pure,btih,v1,v2}-interop.log.
No performance or full BEP53/BEP52 claim follows from these checks.

Frozen current SHA256 identities:

| Artifact | SHA256 |
| --- | --- |
| zt-hybrid-v1-libtorrent | 9a5134ae2c76d780b40a994413bc49d56daf4413228150b6fef3aaddcfd05b7e |
| zigtorrent | 88ae9ee4e3754262e0320bfc6d7571e092cbbc28dbf92c44bbac38368d20795f |
| zigtorrent.node | 1f986700d1e655cf425b9f853cea799d8cfbc63e44686785cdacd385edf02532 |
| hybrid_peer.ts | 5c5d4a42abfe3b904eefc0b366c4241811bbae25e4b62bcb69371b836b62c45f |
| v2_libtorrent.cc | d97a73938dbd47876c838a1acfe8d8d799e9771f3ac77a83fcf0a4d630af1200 |
| hybrid_fixture.ts | 74ea8fafba0733cb98be683ea54ae0b0a5025a589cb05f5abf9deea37a7bd940 |
| v2_seed_interop.ts | d05e18f2d5c57edb5a3af4d07559afb9e3ac0dfc0c843dd9f7666971569bf584 |
| selection_libtorrent.cc | b5ef1b9fb1ebda0407ec4f214bb43783224b77760aa870b14b38e81ee8a1fcb5 |
| zt-selection-libtorrent | 18592c41b12655400cb4d3808848612c1409270fcdc5a278051adc313fa8f490 |
| v2_selection_peer.ts | ea7e262e7bf0aa69b91b43ebfbbd0e22fc997fdfa0636f5e4aacb337bc5ad692 |
| v2_selection_network.ts | 5d9fe95c51234e3e374ca94ff9ed89a1c9bb62fa0327531484718341ffe6956c |
| v2_codec.ts | 5390f4afec094168e4a3d7d10975aadc3450dd04ec396f57da60d7867b1405be |

## Large native pieces, November 1, 2026

`sdk/tests/large_v2_interop.ts` adds bounded 4/64 MiB datasets. File `a` has one
full piece plus 32769 bytes, `nested/c` has 32769 bytes, and `nested/empty` is
empty. Authenticated piece layers therefore contain two hashes. Every real byte
is compared with 16 KiB buffers; actual totals are 4259842 and 67174402 bytes.
The script snapshots its addon, Node bundle and reference before execution.

Fourteen default cases pass under Node 24.4.0 and libtorrent 2.1.2.0: four native
full-metainfo downloads, four native seed-to-hash-only-reference transfers, four
BTMH pure/hybrid magnets and two BTIH hybrid magnets. A bounded TCP observer
records actual BEP9 request/response counts of 1/1 and BEP52 message21/22 counts
of 1/1 on reverse transfers. Those requests use base_layer8/12, index0, length2,
proof_layers0: authenticated piece layers, not lower-leaf proofs. Earlier
single-piece-file runs had zero hash requests and are not claimed as such coverage.
Lower-leaf pagination remains covered by the separate independent SDK client.

Four additional `--direction=wire-v1` cases pass for 4/64 MiB hybrids. During
native download, the relay rejects exactly the initial 68-byte SHA256 handshake,
forwards no bytes upstream for that attempt, then observes the declared SHA1 in
both request and response with the same peer ID. The transfer uses full metainfo
and 262/4102 actual PIECE messages, rather than merely BTIH metadata bootstrap.
Native seeding to the reference's `download-hybrid-v1` mode likewise observes
matching SHA1 handshakes, one BEP9 exchange, data messages and no BEP52 request,
as expected for that strict-v1 route. All real files compare exactly. SHA1 values
are 484d8cb0e1087d05c17f063ba4965230443082a9 and
75894df2e923d4dcfe7e00ff491f1e275e8485d8 respectively.

Hybrid reference uploads include 16383 authenticated virtual padding bytes:
4276225 and 67190785 wire payload bytes, while verified/written totals remain
real-file bytes. These counters exclude metadata/hash protocol overhead.
The reference remains TCP-only, with DHT/LSD/UPnP/NAT-PMP/uTP/PEX/encryption
inactive. Its seed/download lifetimes remain 20/15 seconds. The SDK reference
seeder explicitly uses a 15-second connection deadline. No production timeout
was increased, no dependency installed, and no C++ source changed for this run.

Frozen SHA256 values:

| Artifact | SHA256 |
| --- | --- |
| Native addon | 6da47e32db7f6206c9415eaa5a5b4a9c31c1cecbe7dfe26a6f6832432763c41d |
| Node bundle | 18bedf9af614728afe71e242e7b15aa1a11a92e2f91b62617763e6a09b506ddb |
| Reference executable | 6818c264a1ba2218e9262414a77466b59ab1f8c140f0d20a875a0093e3a13541 |
| Reference C++ source | d97a73938dbd47876c838a1acfe8d8d799e9771f3ac77a83fcf0a4d630af1200 |
| Interop script after SHA1 extension | 809d2c349e26c2ae95acd852679de80e55b810b03bfb773c39b2acbf08af15a6 |

The earlier default 14-case cohort used script e214c122136aae890205d6b68d13874f0a99d241e7518f2339e4288740f03c0e;
the extension added the four forced-SHA1 cases without changing its default case list.
Logs: /tmp/zt-large-v2-interop-final.log and
/tmp/zt-large-v2-interop-wire-v1-{4,64}.log. All children, sockets and temporary
files were collected. These are correctness/interop results, not fair throughput,
CPU, peak-memory, latency or time-to-play measurements, and not full BEP52 compliance.

On the recorded macOS/Homebrew host, reproduce with an already installed reference
library and headers:

```sh
clang++ -std=c++20 -O2 -I/opt/homebrew/include tests/reference/v2_libtorrent.cc -o /tmp/zt-large-v2-libtorrent $(pkg-config --cflags --libs libtorrent-rasterbar)
zig build sdk -j1
caffeinate -is node sdk/tests/large_v2_interop.ts --reference=/tmp/zt-large-v2-libtorrent
caffeinate -is node sdk/tests/large_v2_interop.ts --reference=/tmp/zt-large-v2-libtorrent --direction=wire-v1
```

The old /tmp/zt-v2-libtorrent is a different, pure-only binary and must not be
silently substituted for this duplex/hybrid reference. Source and executable
fingerprints above identify the actual reference used. Linux execution remains
unverified at this checkpoint; `caffeinate` is a test-host macOS utility.
