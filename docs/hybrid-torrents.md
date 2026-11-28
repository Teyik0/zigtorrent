# Native hybrid integrity and v1/v2 peer handshakes

The shared v2 parser, Engine/SDK start_v2 and start_seed, and the v2 CLI commands
now accept structurally consistent hybrid metainfo. Engine.start also accepts a
magnet containing both btih and btmh, selecting the v2 route and authenticating
both identifiers before layer requests. A btmh-only magnet may likewise resolve
hybrid metadata; all pieces are still checked against both hash families.
Complete hybrid catalogues also support SHA1 data connections and seeders accept
SHA1/SHA256 peers on one port. A btih-only hybrid magnet now resolves authenticated
BEP9 metadata, acquires verified v2 layers and downloads with both hash checks.
Dual-swarm discovery/announcements remain incomplete;
no complete BEP52 support is claimed.

```sh
zig build sdk -j1
zig-out/bin/zigtorrent fetch-v2 hybrid.torrent 127.0.0.1:6881 output-directory 30000
zig-out/bin/zigtorrent seed-v2 hybrid.torrent 127.0.0.1:6881 source-directory 30000 3
zig-out/bin/zigtorrent magnet-v2 'magnet:?xt=urn:btmh:1220SHA256&xt=urn:btih:SHA1&x.pe=127.0.0.1:6881' output-directory 30000
zig-out/bin/zigtorrent magnet 'magnet:?xt=urn:btih:SHA1&x.pe=127.0.0.1:6881' output-directory 30000
bun sdk/examples/download_v2.ts hybrid.torrent 127.0.0.1:6881 output-directory
bun sdk/examples/seed.ts hybrid.torrent source-directory 127.0.0.1:6881
```

## Validation and integrity

The official [BEP52 upgrade path](https://www.bittorrent.org/beps/bep_0052.html)
requires matching file names, order and alignment before sharing storage, plus
both piece hashes during download. The new torrent/hybrid.zig validates those
relationships against the same canonical info bytes used for SHA256 and SHA1.
It requires pieces and exactly one of files/length, exact SHA1 hash count,
matching real-file paths/order/lengths, and padding that fills a partial piece.
Single-file hybrids must agree with the v1 implicit name. Empty files consume no
piece; optional final padding and padding paths omitted according to BEP47 are
accepted. Specified padding paths must be safe and cannot collide with real
files or their directory prefixes. Unsupported attribute/symlink interpretations
are rejected explicitly. No node traversal uses recursion or a heap graph.

Before any piece is written or served, the v2 Merkle check must pass, then SHA1
is computed over its actual bytes and the virtual zeros required by the v1
layout. Wrong SHA1 with correct SHA256 fails HashMismatch. The same helper is
used by new transfers, resume revalidation, live reads and seeding, so no path
silently trusts just one hash. No fallback to one hash family occurs after a
mismatch. Bad structure fails before output creation; a cryptographic data
inconsistency can only be discovered when the relevant data is available and
fails before its write.

The [BEP47 padding rules](https://www.bittorrent.org/beps/bep_0047.html) also
require serving requested padding for compatibility. A hybrid seeder therefore
answers valid requests covering a short file's alignment tail with generated
zeros, after reauthenticating the real piece. The final wire-piece bound reflects
optional final padding. Pure-v2 gap requests retain their previous rejection.
Padding-only requests are also bounded by the declared v1 piece extent. No .pad
file is created or read; the user directory and SDK catalogue contain real files
only. Network upload counters count actual piece-message payload, including
transmitted virtual zeros; verified/written byte totals describe real files.

A dual magnet requires authenticated hybrid metadata and a matching SHA1, rather
than accepting an artificial SHA1 of pure-v2 metadata as a v1 swarm identifier.
Wrong btih fails after BEP9 and before layer/data requests. Resolved cache identity
is checked before replaying trackers or querying DHT after resume. Existing private
policy, deadlines, source capacities and explicit saturation errors remain.
A btmh/dual magnet discovers with truncated SHA256; a btih-only magnet retains
SHA1 throughout tracker/DHT discovery, including metadata, layers and resume.
Neither route automatically announces both namespaces.

## SDK and ABI

Existing methods/options stay unchanged. Hybrid metadata retains meta_version2,
info_hash_algorithm sha256 and the full SHA256 info_hash, and additionally has:

```ts
{ hybrid: true, info_hash_v1: "40 lowercase hex", v1_length_bytes: 105537n }
```

The TypeScript type discriminates these fields together. Pure-v2 objects omit
these properties, preserving their prior shape. Files remain relative real-file
paths, packed payload offsets and aligned wire piece indices. Results are frozen
JS-owned objects. Inspector.inspect/WASM inspection still follows its existing
v1-only interface; this adds no browser engine or hybrid inspector.

The ZTM2 envelope contains ZT02 records with their original80byte header for
pure-v2, or ZT03 records with108byte header for hybrids. ZT03 appends SHA1 at80..100
and little-endian v1 length at100..108; file/path records retain their schema but
start28bytes later. Maximum record output is35436bytes. Native/JS artifacts must
be built together; older decoders fail explicitly on the new record tag. New
InvalidHybrid241/HybridMismatch242 codes append to the stable registry without
renumbering existing codes. Both source and public declarations are checked.

## Bounds and verification

The parser uses caller nodes/files/path spans, caps v1 file entries at8192 and
retains just a40byte hybrid descriptor. Native Engine paths retain64real files,
4096path spans,1MiB source and65536piece indices with native16KiB..64MiB pieces
on macOS/Linux; browser transfers and old portable helper admissions stay1MiB. Core
Engine is29764800bytes; the10087376byte slot union reuses the legacy transfer
buffer for a3668128byte hybrid hydration workspace (alignment8), below its
4515864byte capacity. The current Engine includes native v1/v2/hybrid large-piece
state; Stage descriptors and disk payload are budgeted separately. A232byte per-slot cache retains the verified catalogue,
peer and tracker mask; Live is8536bytes. Runtime task reservations are unchanged.
SHA1 zero padding uses a fixed4096byte stack block. There is no new runtime heap
allocation. These structural sizes do not measure JS/kernel/browser memory or RSS.

Tests cover multi/single/empty files, optional final/pathless padding, unsafe or
colliding paths, wrong order/lengths/attributes/counts, every truncated input and
capacities, deterministic mutations and fuzzing. Independent Node peers under
Bun/Node test complete metadata, dual magnet, no-network complete resume, metadata
ownership, wrong btih before layers, wrong SHA1 before writes/listening and real
seeding. A dedicated padding client verifies32768wire bytes as one data byte and
32767zeros, with a matching v1 hash and unchanged source files. Pure-v2 gap-rejection
regressions pass. Independent Zig CLI scenarios verify complete info, dual magnet,
malformed padding and Zig-to-Zig hybrid resolution/seeding.

Frozen libtorrent2.1.2.0 checks pass in both directions over the v2 transport:
CLI/SDK download72770real bytes and both identifiers match; hash-only libtorrent
clients download those files from CLI/SDK seeders. The latter receive89153piece
payload bytes (72770real +16383virtual zeros), while the v1 logical total is105537.
These distinct quantities are intentionally not presented as equal. See
[reference reproduction](interoperability-v2.md). No performance gain is claimed.

Remaining hybrid work: simultaneous v1/v2 discovery/announcements and dual-swarm scheduling,
standalone v1 padding-aware storage, general file attributes, browser transfers,
lower hash data service during downloading and broader peer/public-network interoperability.
Native seeders serve all hash layers through [verified reads](hash-service.md).


## Legacy hybrid peer connections

A hybrid seeder now waits for an incoming handshake and accepts only its declared
SHA1 or truncated SHA256 identifier. It authenticates both raw-info hashes before
listening, echoes the selected hash and shares the same read-only files, fixed
two-client controller, metadata quota and dual piece checks. Wrong hashes receive
no handshake response. V1 and v2 clients can be active simultaneously; neither
gets a separate storage copy or a physical padding file. Plain non-extension
v1 peers and BEP9 peers are both tested. The optional BEP52 on-connection upgrade
is deliberately not advertised: a SHA1 connection remains SHA1 even if the peer
suggests upgrading. It can connect directly with SHA256 on another connection.

For a complete hybrid catalogue, the data downloader initially attempts the v2
handshake. A compatible handshake/connect failure permits one new connection
with SHA1 to the same address. Both use the same peer identity, storage and
absolute deadline; the peer idle cap still applies. Pure-v2 data never retries
with SHA1. The first stream closes before the second opens. No fallback occurs
after a handshake was accepted, or after a data, Merkle, SHA1 or storage error.
There is no infinite retry queue. An unsuccessful initial handshake contributes
to the existing peer-error/connection counters. No extra protocol-selection SDK
option was added; complete metadata and the existing start_v2 call suffice.

V1 data requests still avoid virtual padding, as BEP47 recommends. Every real
piece must satisfy both SHA1 (with zeros) and SHA256 before writing or exposing
verified data. Resume/read behavior is identical. metadata.meta_version2 and its
SHA256 info_hash describe the catalogue, not which handshake a particular peer
used. Seeding/upload counters continue counting actual wire payload.

Independent Bun/Node tests prove a SHA256 refusal followed by exactly one SHA1
handshake, stable identity, correct files, offline resume and wrong-SHA1 failure
before writes. A mixed v1/v2 pair occupies both server slots, gets BEP9 under its
chosen identity and transfers178307wire bytes (105537v1 +72770v2). A peer requesting
upgrade remains SHA1 and transfers another105537bytes. Hostile v1 ranges are
isolated; wrong/silent peers and clean cancellation are tested natively.

Real libtorrent checks now include a hash-only SHA1 client downloading from CLI
and SDK seeders. In the other direction a bounded test relay rejects SHA256
handshakes and forwards only SHA1 unchanged to the reference. Each CLI/SDK client
therefore makes one rejected initial attempt and one SHA1 data connection; the
relay reports two accepted SHA1/two refused others/four total across both clients.
All real files and dual identifiers match. The relay is an interoperability
fixture, not a production transport or a comparative performance setup. Exact
commands/artifact identities are in interoperability-v2.md.

Magnets still require a source capable of supplying v2 metadata/layers: a strict
v1-only peer cannot supply arbitrary external v2 layers. No layers are invented
or trusted from an unavailable source. Tracker/DHT discovery and seeding
announcements use the selected magnet namespace (SHA1 for btih-only, SHA256 for
btmh/dual); seeding announcements still use SHA256. Simultaneous dual-swarm
scheduling and seeding announcements remain open.


## BTIH-only hybrid bootstrap

The legacy magnet driver first authenticates BEP9 raw info with the requested
SHA1. A genuine hybrid then switches to bounded v2 hydration, verifies the full
SHA256, validates file/order/padding equivalence and obtains authenticated piece
layers before publishing a catalogue or opening output. A pure-v2 dictionary
under an artificial btih is rejected. An explicit `so` selection of a hybrid now follows the link namespace: BTIH/dual
uses original v1 indices including padding, BTMH-only uses real catalogue order.
The SDK selected_files array always uses real catalogue order. Only chosen files
are created; metadata remains complete. See [v2 file selection](v2-file-selection.md).
Invalid indices fail before layer/output IO and no missing pieces are marked verified.

The initiator advertises the BEP52 upgrade bit while resolving a btih magnet.
A peer may echo SHA1 or respond with truncated SHA256. An alternate response is
accepted only after BEP9 SHA1 verification and verification that its prefix
matches SHA256 of that same hybrid info. Strict direct metadata operations retain
their original handshake identity checks. This is a metadata bootstrap upgrade;
our seeder still chooses to echo SHA1 instead of initiating an upgrade itself.

Metadata readiness is a release/acquire publication of the catalogue and format
once hydration has succeeded. SDK polling while layers are held sees
MetadataNotReady. Pause joins the worker; resume reauthenticates the retained
catalogue, replays discovery with the known real-byte `left` total and avoids
another BEP9 exchange. Download, live reads, resume and seeding continue verifying
both hash families. A missing v2 layer from a strict-v1-only source is an explicit
failure, never an invented root or a downgrade to single-hash trust.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
