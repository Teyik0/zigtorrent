# Native SCTP and DCEP codec checkpoint

root.sctp now exposes fixed-buffer packet, chunk and DCEP codecs. The native
ICE/DTLS diagnostic decodes actual Chromium SCTP INIT packets with their checksum
verified. There is no SCTP association, reliability/congestion engine, DCEP stream
state or open native DataChannel yet. Neither the Engine nor the WASM ABI changes.

## Implemented formats and bounds

packet.zig parses SCTP common headers and flat chunk indices into caller storage.
It verifies CRC32c with a zeroed checksum field and the SCTP little-endian checksum
encoding, rejects zero ports, invalid lengths, truncation and oversized inputs,
and borrows body slices. Encoding preflights capacity and aliases before writing.
Chunk padding is emitted as zeroes and ignored on receipt. Parameter parsing
accepts final padding either inside or outside the chunk length. The four unknown
chunk/parameter action values are exposed without pretending to implement their
association-level responses.

The maximum packet is16384bytes, matching the existing DTLS plaintext bound rather
than a path MTU promise. There are at most32chunks and32parameters. Index fields
use u32 offsets, with no heap, recursive traversal or pointer-linked collection.
The caller owns both byte buffers and index storage and must retain them unchanged while
borrowed views are live. Index and payload/output overlaps reject explicitly.

chunks.zig reads/writes INIT/INIT ACK fixed fields and parameters, DATA TSN/stream/
SSN/PPID/fragment flags and payload, and SACK cumulative acknowledgement/window,
gaps and duplicates. It validates nonzero initiate tags/stream counts and the
initial1500-byte minimum receiver window. A zero SACK window remains valid.
SACK permits at most32gap blocks and32duplicate TSNs, with checked extents and
ordered non-overlapping gaps. DATA requires a non-empty SCTP payload. Reserved
received DATA flag bits are ignored; the encoder rejects unsupported outgoing
flag bits. No sequence-window or peer-stream admission follows from decoding.

The separate validate_dtls_init check rejects address/hostname/supported-address
parameters forbidden by the intended single-homed DTLS profile. Cookie admission,
INIT ACK cookie requirements, duplicate parameter policy, verification tag state,
bundle order and actual unknown-parameter responses still belong to the missing
association. A structurally decoded message is not an admitted association.

dcep.zig decodes OPEN/ACK and encodes exact messages, validates UTF8 and lengths,
and borrows label/protocol slices. Its local bounds are1024label bytes and256protocol
bytes. Reliable channel types ignore the received reliability parameter and emit
zero; nonzero outgoing reliable parameters reject. All six standardized type
values are represented so unsupported transport policy can be explicit later.
Their representation does not implement partial reliability or unordered streams.
Stream parity/occupancy, PPID50/ordered/reliable admission, opening, user-message
PPIDs, fragmentation, reset and channel closure remain unimplemented.

The normative format references are [RFC9260](https://www.rfc-editor.org/rfc/rfc9260.html),
[RFC8261](https://www.rfc-editor.org/rfc/rfc8261.html),
[RFC8831](https://www.rfc-editor.org/rfc/rfc8831.html) and
[RFC8832](https://www.rfc-editor.org/rfc/rfc8832.html). Their retrieved text/hashes
are retained with the evidence. No complete SCTP/WebRTC conformance is claimed.

## Independent checks actually executed

testing/generate.py produces nine deterministic binary fixtures using Python
struct and a separate bitwise CRC32c implementation, with no production dependency.
These are generated reference vectors, not official RFC vectors or an independent
full SCTP endpoint. They cover INIT/ACK, DCEP OPEN inside DATA, binary/empty-message
PPIDs, TSN boundary values, SACK gaps/duplicates, cookie+data bundling and heartbeat.
Zig parsing/encoding compares exact whole packets against those bytes. Generator
--check verifies bytes and hashes rather than silently regenerating fixtures.

The existing browser fixture adds --inspect-sctp, valid only with --dtls and no
fault injection. It exchanges actual ICE credentials and mutual DTLS fingerprints,
then native decodes and logs the first authenticated application packet as INIT.
All three Chromium152 cases pass: IPv4, IPv6 and forced ICE controlling conflict.
The received44-byte packets have chunk length30, two optional parameters, nonzero
tags,5MiB peer receive window and65535offered streams. A second Python decoder
independently verifies the captured fields, CRC, extents and padding. The first
actual packet is retained as a Zig regression fixture with source/browser metadata.
The large remote stream/window values are parsed without allocating corresponding
storage. Negotiating a locally bounded association remains future work.

The diagnostic reports datachannel:false and the page checks its channel is not
open. It does not send INIT ACK or DCEP ACK. The existing ICE/DTLS handshake,
consent renewal, encrypted close and zero task-pool acquisitions after startup
remain observed. These checks prove one-way INIT decoding, not an SCTP connection
or a torrent transfer. Browser-internal allocations remain outside Zig's budget.

Twenty isolated tests pass in Debug and ReleaseSafe. Tests include all INIT
truncations and every bit flip of a reference packet, malformed fixed fields,
parameter padding, aliases/capacity, maximum SACK counts, invalid gap order, DCEP
truncation/UTF8/type/reliability errors and bounded borrowed slices. Three focused
fuzz campaigns complete: packet/parameters10102runs, typed chunks10103runs and
DCEP10100runs, with86/103/100unique runs respectively. These are the recorded
campaign counts; small later runs only locate and pin the exact fuzz executables.
They are parser campaigns, not an association or full transport fuzz claim.

## Qualification and evidence

zig fmt --check build.zig src and zig build pass. SDK check passes460source files
and71type-fixture files; lint passes248files. The full Zig graph finishes red:
17/21steps,1980/1987tests passing,5skipped and2failures. Both failures are the same
concurrent native ABI test, live peer admission rejects zero and omitted ports,
executed through root and the ABI runner: expected InvalidPort, got
InvalidEngineRequest. src/bindings/engine.zig is preserved and its observed source
is archived separately. No all-green global qualification is claimed.

verification/native-sctp-codecs contains source snapshots/complete input archive,
Python and real browser packets, exact probe/fuzz binaries, logs and hashes/modes.
Initial lazy-import-only compilation is not counted as codec verification; the
first actual test compile failed on a test alignment cast, which was corrected.
That error log remains. The global native failure remains visible. During concurrent
builds free space briefly fell to354MiB, then recovered; nothing was deleted here.
Shared build runner/reference changes, SDK addons, native engine, uTP work and
benchmark results were preserved. No performance measurements are reported.

Reproduce codec tests with zig build test-sctp and -Doptimize=ReleaseSafe.
For browser inspection, build webrtc-probe, then run
bun sdk/tests/browser_native_ice.ts --dtls --inspect-sctp --external-browser
and navigate each printed URL in the shared browser. Earlier ICE/DTLS evidence
and capability declarations remain unchanged. The next required step is a real
bounded SCTP association with cookie exchange, acknowledgements, retransmission,
congestion/reassembly/backpressure and shutdown, followed by DCEP/reset and native
WebTorrent signaling, the DTLS server role/relay and Tofu's actual transfer gate.
