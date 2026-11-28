# Native v2 peer exchange

Incoming PEX is implemented after the verified v2/hybrid persistence checkpoint.
The final SDK graph passes 94/94 steps. Its new local process matrix passes
52 PEX-only cases plus four independent direct-source regression cases through
Bun FFI and Node-API. TCP and uTP are exercised. In the PEX-only cases, the
relay supplies the sole useful endpoint and no data; after it closes, the
native downloader obtains all 262,145 fresh bytes or the missing 131,073 repair
bytes from that endpoint. Native, ReleaseSafe, fuzz, memory and cross-build
checks pass.
Outgoing useful v2 PEX is not implemented; full BEP11 compliance is not claimed.

## Incoming discovery

The public v2 data handshake uses BEP10 and directional ut_pex IDs. It processes
extended messages in v2_download.Transfer.receive before the ordinary peer-state
decoder. Reuse extension.State mapping updates and zero-ID disabling. Private
torrents neither advertise nor consume PEX.

Incoming messages use our receive ID 2 even when the remote mapping is 7 or 9.
As in the v1 path, admission also requires a nonzero remote ut_pex capability;
a remote zero disables this connection's PEX admission. No remote ID is used
as a receive discriminator, and changing the mapping does not reset the timer.

peer_candidates.Pool provides provenance, deduplication, source-owned drops and
public-to-local filtering. Limits are 128 total candidates, 64 PEX candidates,
16 per source, 4096 payload bytes, 64 initial contacts, 50 later changes and
60 seconds between accepted updates. The 64-contact initial cap is local policy.
uTP candidates received through PEX require the transport flag used by the v1
implementation; directly supplied candidates retain their separate admission rule.
The fallback cursor must not revisit the initial peer.

A skipped transport candidate is distinct from a peer whose connection was
attempted. If independent explicit/tracker/DHT discovery supplies the same
endpoint later, direct admission clears its PEX provenance and flags and
reactivates a skipped or source-dropped entry, retaining the stable index.
Source-owned drops cannot subsequently revoke that independent candidate.
Promotion never refunds the historical PEX or per-source quotas, and it does
not retry a completed attempt in the current worker epoch. After the previous
worker has joined, the existing restart barrier may rearm completed endpoints
for a later file-policy generation.

The typed node slice belongs to the correct caller: resolver.metadata.nodes for
Engine/v2_magnet, Options.nodes after hybrid hydration, startup Metadata.nodes for
the direct CLI, and Buffers.nodes for direct_v2_discovery. The export operation
now reads captured spans and does not reuse these nodes. Prove lifecycle and
non-overlap with source/files/RX/TX/transport before enabling reuse. Do not cast a
v1 workspace over a live v2 workspace. Candidate storage is reserved at init;
its actual size is checked by the I/O audit.

The native SDK keeps the same methods and request formats. Engine, magnet and
CLI callers supply existing typed nodes. Direct Zig callers may explicitly
leave Options.pex_nodes null to retain the older no-PEX behavior. A nonnull
slice requires at least 2048 nodes and must not overlap metainfo, file/path
tables, the download workspace or discovery workspace; validation precedes
output and networking. No new parser reservation or worker is added.

A real relay provides the only useful second peer, then disappears. Download
or repair continues through that peer with no hidden tracker/DHT source.
The process matrix covers TCP/uTP, v2/hybrid, private exclusion, directional IDs,
remapping and zero. Close Zig tests cover malformed/truncated lists, rate limits,
transactional exhaustion, public-to-local filtering and source-owned drops.

Each runtime executes 16 public fresh/repair cases across pure BTMH and hybrid
BTMH/BTIH/dual identities, two remapping successes and eight rejection cases.
Two additional pure-v2 uTP cases per runtime test fresh/repair with an
independently supplied endpoint overriding a PEX announcement without flag 0x04.
All use complete imported metadata to isolate the data path; this campaign
does not test BEP9 PEX, IPv6 or public-swarm interoperability. TCP providers are
scripted peers; uTP providers use the real native seed engine. The transparent
test-only uTP relay uses Zig Stream, one connection, two fixed 16 KiB buffers,
a ten-second deadline and a bounded FIN/RESET close. It does not synthesize
transport sequence numbers or acknowledgements.

The old SDK produces the expected real RED: UnexpectedExtension, no negotiated
PEX and no useful-provider connection. The same fixture passes after rebuilding.
No relay data request or relay payload is permitted, and no outgoing v2 PEX
packet is expected. Rejected messages must leave the useful provider untouched.

Review found a separate direct-source precedence defect after the first global
SDK run passed all 94 steps. A real uTP RED supplies the useful endpoint both in
PEX with flag 0 and independently as the second x.pe; the provider's native
accepted-connection counter stays 0. Two close unit REDs also prove lost direct
promotion and stale drop ownership. The corrected state model has 62 targeted
tests passing in both Debug and ReleaseSafe. Post-fix network/global validation
is recorded separately from the preserved pre-fix results.

## Verification and budgets

The final source snapshot contains 522 files. Native checks pass 21/21 steps,
with 1843/1844 executed tests and one unavailable 127.0.0.2 alias skip. Its main
module executes 1404 tests, CLI 8 and native ABI 42; the already checked relay and
benchmark measurement tests are cached in that run. ReleaseSafe passes 11/11
steps and 1455 executed tests, including the relay test. The complete post-fix
SDK graph passes 94/94 steps, including 201 Bun units with 4265 assertions, six Node
units, all 56 new process cases and the existing pinned native-reference suites.
The pre-promotion 94/94 run is retained separately. Type checks pass 444 source
files and 69 consumer files; lint checks 232 files without fixes.

The dedicated fuzz target passes 13 tests: nine named helper tests plus four
import tests. One bounded fuzz callback mixes arbitrary payloads up to 4097 bytes
with generated contacts, verifies borrowed spans, and applies valid messages
to the real bounded pool. Its recorded campaign reports 10,251 runs, 251 unique
runs and 432/34,590 linked regions (1.25%). This is not whole-engine coverage.

| Measured reservation | Final bytes |
| --- | --- |
| Entire Engine structure | 31,459,776 |
| V2 download workspace | 1,850,424 |
| V2 magnet workspace | 9,380,504 |
| Candidate pool, included above | 5124 |
| Each Bun FFI / Node-API bridge, separate from Engine | 19,716,864 |
| Existing requested worker stacks, separate from Engine | 6,291,456 |

Relative to v2 persistence, Engine grows 64 bytes and each v2 workspace 5120 bytes.
The parser uses existing 2048-node buffers instead of adding a 98,304-byte
reservation. Worker count 24, task slots 32 and binding budgets are unchanged.
The fixed I/O audit observes 64 balanced post-startup acquisitions/releases,
peak 24 including startup, zero held and zero denied. These are structural and
task-pool measurements, not process RSS, JS/browser allocation control or a
measured two-full-download peak. No throughput or latency gain is claimed.

Linux x86_64-musl cross-build passes 7/7 steps; CLI, alias and addon ELF headers,
program tables, section tables and all declared file extents are validated.
Linux execution is not claimed. A prior success log hid an empty installed
addon during disk exhaustion. That installation is preserved as a failure;
only the reinstalled and validated artifacts count. Old derived cache objects
were compressed and hash/mode verified before reclaiming their original cache
paths; source, test data and earlier frozen checkpoints were preserved.

The native package is independently preserved at
`.zig-cache/checkpoints/v2-incoming-pex-macos-arm64/sdk`, including five JS
bundles, native addon, WASM and 58 runtime source/type/package files. Source,
artifact, toolchain, ELF and audit records use the prefix
`verification/2026-11-03-v2-incoming-pex-`. The source manifest SHA256 is
cfefa08a4ebf728f76f954680e6dceecfbc49ef71f4f2f074e033b66f5fc09b1.
Bare-package imports from an independent temporary consumer select src/index.ts
under Bun and dist/index.js under Node; both inspect valid metadata and open
and close the engine successfully from this frozen package.

Reproduce with zig build test-v2-pex-sdk, zig build test-v2-pex --fuzz=10000
and the complete command list in the [checks record](verification/2026-11-03-v2-incoming-pex-checks.json).
See the [source manifest](verification/2026-11-03-v2-incoming-pex-source.sha256),
[source archive](verification/2026-11-03-v2-incoming-pex-source.tar.gz),
[artifact hashes](verification/2026-11-03-v2-incoming-pex-artifacts.json),
[toolchain](verification/2026-11-03-v2-incoming-pex-toolchain.json),
[frozen package](verification/2026-11-03-v2-incoming-pex-frozen-macos.json),
[ELF validation](verification/2026-11-03-v2-incoming-pex-linux-elf.json),
[memory audit](verification/2026-11-03-v2-incoming-pex-io-audit.json) and
[logs including failures](verification/2026-11-03-v2-incoming-pex-logs.tar.gz).
The [failed Linux installation](verification/2026-11-03-v2-incoming-pex-linux-install-failure.json)
and pre-direct-promotion source archive remain separate evidence.

## Outgoing publication

Current v2 transfer has only one active outgoing peer. Publishing discovered but
unconnected endpoints, or sending an empty list, does not prove useful emission.
Outgoing PEX requires another fully handshaken contact, successful-send commits,
per-recipient added/dropped state and the existing publication rate bound.

A second control connection would need its own bounded RX and, for uTP, another
241984-byte transport workspace. A two-data-peer extension is another option.
Choose and measure this after incoming discovery works; do not claim a free
overlay or silently grow worker/task budgets. The first incoming-only milestone
must remain explicitly labelled partial until useful emission is tested.

Code inspection favors a second outgoing control connection in the existing
worker as the next milestone. Incoming seed sockets do not supply a verified
listening endpoint: their remote port may be ephemeral, and the current manager
does not maintain a publication registry. A second control connection still
requires persistent fragmented-frame state, bounded fair RX/TX polling and
independent per-recipient publication state. It must never starve data service;
its failure must not fail a healthy primary connection. Promotion to data service
must cancel unfinished requests while preserving verified pieces. The additional
241,984-byte uTP workspace and RX/TX/control state must be measured. No such
connection or outgoing v2 publication is implemented in this milestone.

Sources: [BEP10](https://www.bittorrent.org/beps/bep_0010.html),
[BEP11](https://www.bittorrent.org/beps/bep_0011.html), and the existing
peer/extension.zig, peer/pex.zig, session/peer_candidates.zig and peer/pex_publish.zig code.
No dependency exception or Tofu modification is proposed.
