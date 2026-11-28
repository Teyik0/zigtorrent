# Native MSE/PE work record

Updated 2026-11-11. `src/mse_test.zig` is now reached by `zig build test` through
`src/root.zig`. The drivers are built and run by `zig build test-libtorrent-mse`, which
passed 4/4 rows against libtorrent 2.1.2 with required RC4 (see the last section and
[libtorrent interop](interop-libtorrent.md)). The sections below are the historical record;
their "uncompiled" and "no driver has run" statements are superseded.
Owner: thread:mcp:f38acb77-6d76-44e0-9be8-360bb05d3aaf:zt-completion-p0-wave-20261106:1.
Edits cover the five owned src/net/mse files, dedicated root and this report;
subsequent explicit approval adds the two driver sources recorded below.
No capability is enabled; no shared source is edited.

## Primary sources

- [libtorrent2.1.2 crypto](https://github.com/arvidn/libtorrent/blob/v2.1.2/src/pe_crypto.cpp)
- [libtorrent2.1.2 negotiation](https://github.com/arvidn/libtorrent/blob/v2.1.2/src/bt_peer_connection.cpp)
- [RFC6229 vectors](https://www.rfc-editor.org/rfc/rfc6229)

The Vuze wiki fetch failed. BEP13 remains reserved, without a published spec.
MSE's historical DH768/SHA1/RC4 do not provide modern confidentiality, peer
identity authentication or payload integrity. VC and req hashes are protocol
checks, not message authentication codes. No password protocol is added.

## Implementation under review

DH uses std.crypto.ff.Modulus(768), fresh caller-injected20-byte entropy, and
rejects remote values below2 or at least P-1 before exponentiation. RC4 uses
fixed state and drops1024 bytes. Directional keyA/keyB derivation, req1/req2/req3,
VC, crypto fields and padding framing follow the pinned reference.
Padding is bounded512 bytes, initial payload4096 bytes in session-owned storage.
Source contains no heap allocation, pointer graph, recursion or new dependency.

initiate/respond use existing Io.Reader/Io.Writer after the proxy tunnel.
Resolver receives SHA1(req2, infohash). Core owns its bounded lookup and context;
MSE verifies its returned infohash against the requested digest. This does not
establish authenticated peer identity. Private torrent policy stays with Core.
Stream exposes standard Reader/Writer, with no new Channel. It drains initial
payload first, then decrypts only consumed source bytes. Partial reads await one
byte and consume already buffered data without waiting to fill4096 bytes.
Caller must keep Stream immobile after exposing its interfaces, avoid overlapping
source/output storage, and clear abandoned session copies. No payload is borrowed.
Cancel clears state; failed writes poison it, so encrypted bytes are never retried.

Core contract confirmed: Core owns dial/listener/hash routing/SDK, absolute
operation/idle deadlines without fragment resets, cancellation and socket close.
Plain std.net Stream Reader/Writer does not impose these deadlines by itself.
MSE cannot interrupt a blocked underlying Reader/Writer; the provided driver must
honor the contract. Deadline/cancellation integration remains an acceptance gate.

Policies disabled/preferred/required are explicit. Disabled rejects MSE entry;
preferred offers plaintext/RC4; required only accepts RC4. Negotiated plaintext
is separate from ordinary BEP3 detection. No internal fallback or reconnect.
Preferred retry requires a new proxy connection under the same explicit policy,
never an implicit direct connection. No MSE UDP transport is provided.

## Verification history and pending gates

2026-11-06: zero compiler/test/fixture jobs launched; disk observed322 then192MiB.
No worker artifact was deleted. The interrupted report-writing command did not
create this report; it is newly recorded here without inventing earlier evidence.

2026-11-07: RESTART section read, existing sources preserved. Core owns the first
exclusive compiler lane. A small dedicated-test slot is requested, not granted.
No new compiler, formatter, network fixture or full graph has been launched.
Existing code and tests remain UNCOMPILED. No pass is claimed.

Added source tests cover DH arithmetic, forbidden DH values, an RFC6229 RC4
keystream at offset1024 using an equivalent repeated key schedule, directional
fragmentation, required-policy rejection, bounded synchronization, initiator and
responder transcripts, initial payload, sentinel preservation, stream drain and
cancel. Self-generated transcripts are not independent interoperability evidence.

Next gate after explicit Core handoff: `zig test src/mse_test.zig`, retaining
compiler failures and source hashes. Then hostile framing/fragmentation/deadline
coverage and a real independent libtorrent2.1.2 required-encryption driver in
both directions with exact payload transfer. No such driver has run yet.
Root/build test reachability and Engine/SDK integration must be applied by Core.
Required global format/build/test and package checks await its scheduled lane.
Focused passes cannot establish complete protocol or global SDK qualification.

## Independent driver sources added after ownership approval

Ownership explicitly expanded to src/mse_probe.zig and
tests/reference/mse_libtorrent.cc on2026-11-07. Both are NEW reference drivers;
no pinned oracle, existing binary, fixture or shared build source was changed.
Neither driver has been compiled or executed. Disk reported about1.3GiB by the
coordinator; SDK retains the exclusive lane. No fixture has been created.

The Zig probe CLI is:

```
mse_probe dial|accept 127.0.0.1:PORT INFOHASH_HEX EXPECTED_FILE seed|download
```

It accepts IPv4 loopback only, one connection, one v1 piece, nonempty payload at
most65536 bytes, aligned16KiB requests and at most1024 peer messages. It reads the
expected content into fixed storage, performs required-RC4 MSE and BEP3, then
serves or compares every requested block. The responder hash lookup checks one
caller-provided infohash, with no list of torrent pointers. A single absolute
30-second deadline covers dial/accept, MSE and transfer, without fragment resets.
Its standard Reader/Writer socket adapter uses operateTimeout; the completion
log includes expected payload SHA256, byte count, role and direction. During
seeding, this hash identifies the bytes served; remote file/hash verification
must come from the independent downloader, not the seed's local verdict alone.
The short post-transfer delay allows independent RC4 flag observation. This is
a limited test peer, not a production scheduler or general torrent client.

The C++ reference CLI is:

```
mse_libtorrent seed|download TORRENT_FILE DATA_DIRECTORY PEER_PORT EXPECTED_FILE
```

Port0 waits for Zig dialing; a nonzero port dials the Zig accept endpoint.
It requires libtorrent headers2.1.2 and matching runtime version, logging the
version/revision. The installed headers use the string2.1.2.0, not2.1.2.
It sets incoming/outgoing encryption forced and allowed mode RC4 only, disables
uTP/DHT/LSD/UPnP/NAT-PMP, binds loopback and rejects tracker/webseed fixtures.
Only a single-file, single-piece, pure-v1 fixture with a plain file name is
accepted. Existing seed files are checked against EXPECTED_FILE, and libtorrent
must verify their torrent hashes. Download completion requires seeding state,
cache flush, payload download count, exact bytes and an observed RC4 peer flag.
Seed completion requires payload uploaded, observed remote seed and RC4 flag.
Missing observations, hash failure or30-second expiry fail; JSON success is not
inferred from an exit code or a ready/listening event.

The planned independent matrix crosses Zig dial/accept with seed/download,
using separate reference download directories and immutable fixture inputs.
The harness must preserve both process exit statuses, terminal JSON verdicts,
all stderr, source/reference identities and exact transferred bytes. No matrix
row is passed today. Required/plaintext rejection, preferred retry/proxy policy,
fragmentation, cancellation, hostile peers and integrated Engine/SDK tests remain
additional gates. No full-suite or capability claim follows from these sources.

Source-only driver identity at this handoff (not a qualification manifest):

```
8844baa24eba6bdf5f347456f53a8e25e6577cb5bbac8a98ea474dfdf8a345f2  src/mse_probe.zig
6604d9d545eacecb9cfa77d9f3bd635c0667bbc4af37f8240cb27abb219fc2d7  tests/reference/mse_libtorrent.cc
```

A source text check found no over100-column lines in the new drivers and no
code comments. The comment search returned1 because there were no matches;
it was not a failed compiler or a passing Zig format check. No format/build/test
command has run. The initial Core handoff send hit an internal server error;
a retry uses the same tool and provider, without changing models or transport.

A subsequent source-only safety delta requires the reference downloader's data
directory to exist and be empty, preventing replacement of existing fixtures or
outputs. The earlier source identity above is retained; current C++ SHA256 is
8b5ab679292939df9cf2902bb57d5d0368a9ca0eff6a69531b2b9e49534ed144.
The Zig driver identity is unchanged. This delta is also uncompiled/unexecuted.

## Format-only correction after Core gate failure

Core's retained current-worktree-format-20261107.log reports the unsupported
array repetition operator in cipher.zig and unformatted handshake.zig, alongside
other streams' failures. The original evidence is unchanged. The RC4 test now
spells out the same20-byte repeated key, avoiding that operator under Zig0.17.
`zig fmt src/net/mse src/mse_test.zig src/mse_probe.zig` exited0 and formatted
handshake.zig. The same owned paths with `zig fmt --check` exited0 with no output.
No compiler, test, probe, fixture or global formatting command was launched.
No shared source was changed. This focused format result does not supersede
Core's failed global gate and does not qualify the MSE implementation.

## Explicit single-command focused lane, 2026-11-09

Core authorized exactly `zig test src/mse_test.zig`, with no format, probe,
reference compiler, fixture, second compiler command or global gate. The command
ran once as PID95535, starting18:55:29.834906UTC and ending18:55:32.396394UTC.
Natural exit0; no signal, timeout wrapper or parent termination. All13 tests
passed, including the two import-root test blocks. Stdout is empty; complete
stderr is1062 bytes and ends with the13-test success summary.

[Machine-readable verdict](verification/mse-focused-20261109/result.json) and
[complete stderr](verification/mse-focused-20261109/stderr.log) preserve the gate.
The new gate runner, launch/process observations, before/after source manifests,
retained input bytes and before/after toolchain manifests share that directory.
Only Zig files were parsed for local dependency closure; embedded data would be
hashed as bytes, without parsing. This closure contains six Zig files and no
embedded file. Standard-library dependencies are covered by the separate complete
toolchain manifest: executable plus19501 library files,210089180 bytes total.
Both source and toolchain manifests match exactly before and after the command.
No concurrent compiler was found in the recorded preflight process snapshot.

Free space immediately before Popen was34452631552 bytes, above the4GiB gate;
after the child it was34368970752 bytes. This is a local observation for this run,
not an ongoing reservation. The lane was explicitly returned at terminal and
not reused. No correction or second compiler command followed this gate.
Capabilities remain OFF. Probe/reference binaries, real libtorrent required-RC4
interop, proxy composition and Core's dial/listener/hash-routing/SDK integration
remain open. This dedicated pass does not qualify any global package or BEP13.

## Reference interop wired into the build, 2026-11-11

`zig build test-libtorrent-mse` builds `src/mse_probe.zig`, then
`tests/reference/libtorrent_interop.py mse` compiles `tests/reference/mse_libtorrent.cc`
with `clang++ -std=c++17 -I/opt/homebrew/include` and the pkg-config flags for
libtorrent-rasterbar. The step skips with a clear message when pkg-config cannot find
libtorrent 2.1.2. Each run generates a 40000-byte, single-piece, pure-v1 fixture with no
trackers.

Result against Homebrew libtorrent-rasterbar 2.1.2 (runtime `2.1.2.0`, revision
`a610c6ef4`). Both sides used forced in/out policy and RC4 only:

| Zig | libtorrent | Verdict |
| --- | --- | --- |
| dial, seed | accept, download | passed |
| dial, download | accept, seed | passed |
| accept, seed | dial, download | passed |
| accept, download | dial, seed | passed |

A row passes only if both processes exit 0 with a JSON `passed` verdict, libtorrent
observed the RC4 peer flag and never plaintext, and both sides counted 40000 bytes. The Zig
SHA-256 must also match the fixture, and on a libtorrent download the written file must be
byte-identical. The reference driver SHA-256 was
`8b5ab679292939df9cf2902bb57d5d0368a9ca0eff6a69531b2b9e49534ed144`.

Not yet covered by an independent run: plaintext and preferred negotiation, plaintext
rejection against a forced peer, proxy composition, MSE over uTP (not implemented), and
multi-piece transfers.
