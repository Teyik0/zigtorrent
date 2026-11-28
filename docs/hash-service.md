# Bounded BEP52 hash service

Native v2 and hybrid seeders now answer hash requests for leaf, intermediate,
piece and upper layers through the same existing TCP service. This closes the
seeder's previous leaf-layer gap; it is not a claim of complete BEP52 support.
The official [hash request rules](https://www.bittorrent.org/beps/bep_0052.html)
define the base as a height above16KiB leaves, an aligned power-of-two length
of at least2, and omitted proof layers already covered by the requested hashes.
Requests are independent of choke state.

## Integrity and ownership

`peer/hash_service.zig` retains two legacy entry points plus an explicit native
large-piece entry point. `respond` uses authenticated
complete-metainfo layers without data IO. `respond_with_reader` additionally
borrows a reader exposing `read_piece(file_index, local_piece_index)`. The reader
returns one whole verified piece, borrowed only until the next read. Alternatively,
read_piece_hashes reports actual leaves directly from a verified streaming scan;
its returned count, padding and root are validated before using those nodes. The seeder
maps this pair to its existing file-aligned piece index and packed storage offset,
uses the existing small-piece reader or, for native pieces above1MiB, the
per-peer authenticated Stage snapshot and captured leaf hashes.
respond_native_with_reader takes a262144-byte NativeWorkspace from the caller;
respond/respond_with_reader retain the old1MiB admission. Both validate SHA256
roots; hybrid Stage loading also authenticates SHA1 with virtual padding. It checks the session deadline before and after each read/verification.
Disk IO keeps the existing cancellation behavior; this is not a hard deadline
on an uninterruptible filesystem operation.

The service hashes real16KiB blocks, including a short final block, and creates
a flat local binary tree. Missing leaves are32zero bytes, not the SHA256 of a
zero-filled block. A short file ends at its own tree height, without padding up
to the torrent piece size. The computed piece/file root is compared with the
metadata again before using its nodes. Upper proofs come from the authenticated
piece layer. Hybrid virtual v1 padding is used for SHA1 integrity but does not
become real data in the v2 tree or storage.

A request may span pieces; a single-piece cache avoids reading a piece for every
requested leaf. The proof-tree view is local to one response. Legacy readers reread the required
pieces, detecting later source changes. Native seeding may reuse its authenticated
Stage snapshot and captured leaf hashes across requests: later external source
mutation is detected only on eviction/reload. The returned hashes still authenticate
the original snapshot; upload blocks are separately checked against those captured
hashes. Download-mode proof readers rescan verified destination data each time.
The complete response is generated before its write. Reader size/hash/disk/
capacity/deadline errors propagate without sending its partially built buffer.
HashMismatch/FileLengthMismatch stops the seeder, as for corrupted block uploads;
malformed peer requests are isolated according to the existing peer-failure policy.

## Bounds and rejection

The wire codec retains512base hashes,50proof layers and18037response bytes as
hard bounds. File metadata retains64files and65536pieces. Explicit native APIs
admit16KiB..64MiB pieces on macOS/Linux; old portable helper admissions and browser
transfers stay1MiB. Legacy respond_with_reader keeps128local hash slots/64leaves.
The shared Cache is now a borrowed slice view; native callers supply8192hash
slots/4096leaves in262144bytes, never a giant local variable on a256KiB stack.
The upper-layer reducer retains17hash slots/544bytes. A valid request can touch
at most256pieces:256MiB under the old piece limit, or16GiB nominally at64MiB.
Reader deadline/cancellation checks occur at every16KiB scan chunk. Streaming
readers and Stage cache misses authenticate the piece; the service also rebuilds
and verifies its proof tree. A cached Stage can reuse its captured leaf hashes
without rereading the original source. Fixed work is also bounded by the
file's65536piece roots and the existing64hash-request quota per peer.
The64th allowed request is processed; another request closes that peer.
The listener's existing two-client limit and session lifetime remain unchanged.

Unknown roots, file-tree out-of-range requests, an over-cap supported-syntax
length and unavailable data receive hash reject23. Invalid syntax remains a
protocol error. `HashUnavailable` from a reader is the only data error converted
to a rejection. A metadata-only caller can answer upper layers and known padding,
but rejects a response requiring unavailable lower nodes. Conflicting geometry
for duplicate roots is invalid metadata; equal roots/geometry use the first
available selected file.

These bounds do not imply constant-time service: a wide request can read/hash
many complete pieces, and repeated requests repeat that work. No throughput or
CPU improvement is claimed. JS test trees, transport/kernel allocations and
native binding memory are separate from the Zig core reservation.

## Verification and limits

Tests cover all tree layers, nonzero offsets, short files/blocks, tail padding,
proof omission, complete and partial subtrees, buffer limits and reader failures.
Independent Node clients reconstruct expected trees with Node crypto, compare
the exact wire response and reconstruct the advertised root. CLI and SDK cases
exercise pure-v2 and hybrid source data, maximum512hash requests, hostile inputs,
quota exhaustion and corruption after listening. A dedicated case receives a
16KiB chunk, immediately requests its leaf proof on the same connection and
checks uploaded_bytes16384, while hash-only control responses count0. LibTorrent remains an optional
frozen interoperability reference, not a production dependency or benchmark.

V2 downloads now announce verified pieces and use a streamed leaf provider for
their lower nodes, reauthenticating disk without disturbing the receive buffer.
The service validates provider count/padding/root; missing lower data is rejected.
See [upload during v2 download](v2-download-upload.md). Broader scheduling/recovery,
simultaneous dual-swarm discovery,
browser transports and full Tofu replacement remain separate incomplete work.
