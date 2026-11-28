# Native direct pure-v2 download

The Zig API `v2_download.fetch` and CLI now transfer complete pure-v2 torrents
over TCP, validate each piece using the authenticated SHA256 Merkle metadata,
write only verified data and flush storage before successful completion.

```sh
zig build -j1
zig-out/bin/zigtorrent fetch-v2 example.torrent 127.0.0.1:6881 output-directory 30000
zig-out/bin/zigtorrent resume-v2 example.torrent 127.0.0.1:6881 output-directory 30000
```

The metainfo must contain its complete piece layers. The endpoint is an explicit
literal IPv4/IPv6 peer address, not a tracker. Output is always a directory,
including single-file torrents, and file-tree paths are rootless: the advisory
name is not prepended. Existing v1 command argument contracts are unchanged.

## Data and integrity

File boundaries align wire piece indices but do not insert bytes into the actual
files. `torrent/v2_layout.zig` maps each wire index to its file, per-file index,
actual length and packed payload offset. A one-byte last piece in a nonfinal file
therefore produces a one-byte request and write, not a padded full-size piece.

`storage/v2.zig` translates only file lengths and path spans into a private view
for the existing secure storage opener. That view is not v1 torrent metadata and
has no invented v1 hashes. Existing path-conflict, symlink, hardlink, regular-file,
lock, read-only and size guards apply. Initial selection masks now omit unselected paths without a sidecar; all
metadata paths are still validated. See [file selection](v2-file-selection.md).

A public Zig caller must obtain Torrent through metainfo_v2.parse and preserve
its borrowed source and file/path arrays unchanged for the entire operation.
Startup layout validation checks totals, spans and Merkle layer roots. Per-piece
verification checks the mapped descriptor and expected hash without rehashing
all layers for every piece. No untrusted condition relies on an assertion.

The complete infohash is SHA256; the TCP handshake carries its20-byte truncated
identifier, as specified by [BEP52](https://www.bittorrent.org/beps/bep_0052.html).
Eight fixed pending slots pipeline at most eight16KiB requests. Responses may be
out of order but must match an outstanding index/offset/length exactly. Corrupt,
duplicate or unsolicited blocks do not reach storage. Choking preserves pending
requests until explicit responses/rejections. Matching reject16 fails explicitly;
malformed/unsolicited rejections and unexpected hash responses fail closed.

Resume reads and Merkle-checks each existing piece, requests only absent/corrupt
ones, and preserves already verified pieces. A complete resume, or an empty file,
finishes without opening a peer socket. The final sync is still performed.

## Bounds

- Metainfo source:1MiB; CLI parsing:65536 nodes,64 files,4096 path spans.
- Native piece size:power of two from16KiB through64MiB on macOS/Linux; maximum65536 wire pieces.
- Browser transfers and old portable helper admissions remain1MiB.
- One TCP peer, eight pending blocks. Frame allowance is8388608 control slack plus
  the selected files'16KiB block count, at most276824064 frames. The200GiB test is
  synthetic catalogue arithmetic, not an actual200GiB transfer benchmark.
- Global timeout:1..4294967295ms for the native Engine; CLI commands retain
  1..60000ms. Peer/source operations keep their short bounds. The global deadline
  covers connect, handshake, transfer and resume checks.
- Workspace:1512944 bytes, including the3112-byte v2 storage workspace, on the
  recorded macOS/aarch64 target. It is caller-owned/preallocated before networking.
- No allocator, resizing, recursion or dynamic queue is used by the transfer.

The CLI separately preallocates its bounded metainfo/source buffers during
startup. The current native Engine reservation is 29764800 bytes, including
native v1/v2/hybrid large-piece state. The v2 data workspace adds147968bytes of
Stage state and262144bytes of caller-owned proof tree. Complete v2 magnet state
reserves9043024bytes and fits the10087376byte slot union. One Stage per v2 download
slot gives at most two retained Stage files/128MiB of temporary payload across
two slots. Source/raw-info/layer/completed-metainfo buffers remain1MiB; transient
directory handles, page cache and final files are separate. Requested runtime worker
stacks/pool reservations retain their existing bounds. These capacities are not
RSS, kernel-buffer or JS-runtime allocation measurements. File reads/sync are
checked against the deadline before/after operations; the kernel call itself is
not guaranteed to be preemptible by the network timeout.

## Actual coverage and limits

Independent Node SHA256 fixtures exercise multiple files, short nonfinal pieces,
empty files, eight outstanding requests before responses, corruption before any
write, wrong handshake, unsolicited/duplicate blocks, truncation, oversized frames,
rejections, timeout, tampered layers, source limits and selective resume repair.
The complete v2 network group is available as `zig build test-v2-network`; this
step reruns process tests even if the compiled test binary is cached.

[Native reference interoperability](interoperability-v2.md) also downloads from
libtorrent2.1.2 at32KiB/128KiB piece sizes, compares all72770/171074 payload bytes,
and verifies offline resume. This is not a speed, CPU, RSS or latency benchmark.

The worker now announces its verified resume bitfield and post-write HAVEs, and
serves verified data blocks and leaf proofs on its existing connection. A bounded
streaming disk scan preserves the current receive buffer and checks both hashes
for hybrids. Exact protocol refusals,64upload/64hash-request quotas and memory
bounds are in [upload during v2 download](v2-download-upload.md). Missing lower
nodes receive reject23; responses remain capped at512base hashes. Automatic
persistent seeding and broader swarm scheduling remain incomplete; no full
BEP52 conformance is claimed.
See [hash exchange](v2-hash-exchange.md).
There is now a [direct v2 magnet path](v2-magnets.md) with BEP9 and verified
piece-layer acquisition, bounded DNS/tracker/explicit-DHT discovery and native
seeding. Consistent hybrids use this v2 transport with double integrity. V2 PEX,
multi-peer scheduler, dynamic runtime file exclusion, persistent session state,
browser engine and simultaneous dual-swarm discovery remain absent. BTIH-only
hybrid bootstrap retains SHA1 discovery and hydrates verified layers. A
complete hybrid catalogue now retries a failed v2 data handshake once with SHA1;
data still passes both hashes. The shared Engine/SDK expose start_v2
with complete metainfo and a literal peer. The existing read/prioritize operations
now support v2, and metadata() exposes its full SHA256 catalogue through the
[distinct v2 metadata format](sdk-v2-metadata.md). Existing v1 magnet admission
is unchanged.

## Verified SDK ranges

`read(handle, { file_index, offset_bytes, length_bytes })` accepts file-local
ranges of1..65536bytes. Storage is published after opening, and a piece becomes
readable only after full Merkle validation and a successful write, or successful
resume verification. Before returning bytes, the read path rereads and rehashes
each touched piece. Large pieces use16KiB of the existing1MiB Engine scratch
and capture the output from the same authenticated scan; no persistent read
cache or Stage is created for Engine.read. Files changed externally
therefore fail with HashMismatch rather than supplying unverified bytes. Partial
requests return RangeNotReady. JS receives owned bytes that survive later calls.

`prioritize` publishes one atomic piece-index window covering the requested range
and at most16MiB beyond it, clamped to the same file. The downloader finishes its
current piece, chooses unfinished window pieces first, then resumes ordinary
remaining pieces. Initial file exclusion is now available through selected_files/so, while
multiple priority classes and dynamic changes remain incomplete. The bitmap/storage/window reuse existing
Live fields without creating fictitious v1 metadata. Control calls are serialized;
joined workers precede storage close/reset on remove/resume/Engine close.
Paused/finished handles retain storage for reads until release.

Independent Bun/Node fixtures withhold real TCP responses while the application
changes priority, verify request order after the current piece, read a completed
later piece while an earlier piece is still blocked, reject missing ranges and
detect a deliberate on-disk modification. They then release responses and compare
all output bytes. Core range/scheduler tests include fixed hostile inputs/fuzzing. Run
`zig build test-v2-stream -j1` for just this module, or add `--fuzz=10000`
for the bounded mutation campaign.

## Useful-data and request deadlines

A non-null peer timeout now bounds useful progress and each outstanding request, as well
as network inactivity. Keepalive/HAVE/choke traffic, incomplete PIECE frames, uploads and
hash responses do not extend it. A requested block accepted by the receiver renews useful
progress; older outstanding requests keep their own expiry. Piece integrity remains
mandatory before writing. Expiration returns Timeout rather than immediately reissuing.

Direct Engine downloads use 3000 ms. V2/hybrid magnets retain their configured inactivity
timeout, while block/progress budgets use its maximum with 3000 ms. Low-level CLI calls
with null retain the legacy global budget. The global deadline is
never extended by valid progress. See [native deadlines](native-transfer-timeouts.md)
for the real Node/Bun cases, clock arithmetic and remaining recovery limitations.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
