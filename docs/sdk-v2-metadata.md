# Native v2 catalogue and SDK boundary

The native Engine's complete-metainfo `start_v2` path now supports the same SDK
`metadata(handle)` operation as v1. The catalogue is available immediately after
admission: it borrows the slot-owned immutable source and flat parser tables,
which survive pause/completion until removal/close. Direct Zig callers use
`Engine.metadata_v2`; its v1 counterpart retains its existing return type.

The TypeScript result `ResolvedTorrentMetadata` distinguishes v2 with
`meta_version: 2` and `info_hash_algorithm: "sha256"`. Its `info_hash` is the full
32-byte identifier encoded as64hex characters, not the20-byte TCP truncation.
V1 results retain their old shape, without adding fields or changing ZTM1/ZT01.
Narrow the union before accessing the v2-only fields:

```ts
const { data: metadata, error } = await engine.metadata(handle);
if (error !== null) throw error;
if (metadata.meta_version === 2) {
    console.log(metadata.info_hash_algorithm, metadata.info_hash);
    for (const file of metadata.files) {
        console.log(file.path, file.pieces_root, file.piece_start, file.piece_count);
    }
}
```

All v2 results, file arrays, file objects and path arrays are frozen. Strings,
hex roots and bigint lengths/packed offsets are JS-owned, surviving later native
calls, metadata-buffer reuse, removal and engine shutdown. `multi_file` is true
for this rootless output-directory profile, including a single file. It describes
the storage layout rather than inventing a BEP3 single-file info dictionary.
`private_torrent` retains the parsed private flag. Empty files have zero pieces
and a null root. Wire indices align each file to its own first piece, while
`offset_bytes` packs only real payload bytes without artificial padding files.

## Binary contract

Operation7 remains the request. V2 responses use ZTM2 with24-byte header:
magic[4], session:u32, handle:u32, flags:u32, source_len:u32, records_len:u32,
followed by the source and ZT02 records. All integers are little-endian.
Flags must be1(rootless directory) or3(directory and private).

ZT02 has80-byte header: magic[4], files:u32, pieces:u32, name span[2*u32],
path count:u32, payload length:u64, piece length:u64, SHA256[32], announce span[2*u32].
Each40-byte file record holds length:u64, packed offset:u64, first path:u32,
path count:u32, first wire piece:u32, piece count:u32, root span[2*u32].
Path records are two u32 source offsets. An empty file uses root span0/0.
This is an independent metadata format, not an AST or borrowed native pointer graph.

## Bounds and validation

| Resource | Limit |
| --- | ---: |
| Source | 1MiB |
| Files / path records / depth per file | 64 /4096 /64 |
| Native piece length / wire pieces | 16KiB..64MiB, power of two /65536 |
| Serialized records | 35436bytes maximum, including hybrid header |
| Complete v2 response | 1084036bytes maximum, including hybrid header |
| Existing global native result buffer | 1278044bytes, unchanged |
| Path bytes per file, including separators | 4096 |
| Aggregate serialized path component bytes | 262144 |

Native transfer admission for large pieces is macOS/Linux-specific; metadata
serialization itself remains bounded and platform-neutral. Browser transfers and
legacy portable layout/proof helpers retain their1MiB piece limit. Source and
record capacities do not grow with the native64MiB piece admission.

The serializer and JS decoder check spans, counts, root presence/width, exact
record length, contiguous packed offsets and per-file piece counts/indices.
Capacity and inconsistent u64 totals fail explicitly. The core writes into its
existing caller/result buffers; no core allocation or growing table was added.
JS uses bounded arrays/strings; the aggregate path bound prevents forged repeated
spans from expanding into gigabytes of decoded strings. UTF8 and unsafe path
components fail explicitly in JS. These are shape and resource checks, not JS
reimplementation of the SHA256/Merkle verifier; the native parser authenticates
the actual metainfo/layers used by the downloader.

Lengths stay bigint throughout JS. With this profile's piece-count and piece-size
limits, the structural upper bound is 4 TiB before the separate metainfo/layer-byte
capacity is considered. Consequently a forged length above
2^53 is rejected for inconsistent capacity, not presented as a successful giant
v2 torrent test. V1 bigint behavior remains covered separately.

Bun/Node network fixtures independently compute the full info hash and file roots,
exercise public/private and empty/nested files, mutate the caller's source after
start, read during transfer, resume offline and verify result lifetime. Decoder
tests cover all truncated prefixes, hostile counts/spans/root widths, shared and
detached buffers, unsafe UTF8/paths, per-file/global string expansion and oversized
u64 values. Native tests include fixed hostile cases and a separate
`zig build test-v2-metadata-abi -j1 --fuzz=10000` campaign.

The WASM/Inspector API still accepts v1 inspection only; this milestone adds no
browser engine. [Direct v2 magnets](v2-magnets.md) now acquire BEP9 info and authenticated piece
layers, and the native downloader serves bounded piece-layer proofs. Bounded
v2 discovery and native v2/hybrid seeding are now available through the later
shared Engine paths; full leaf service and hybrid v1 swarms remain absent. New SDK/native artifacts must be
built together: previous SDK decoders do not understand ZTM2/ZT02. No readiness
for the full Tofu replacement or performance gain is inferred from this catalogue.


The subsequent hybrid extension preserves ZT02/80byte pure-v2 records and adds
ZT03/108byte records for hybrids inside the same ZTM2 envelope. Maximum records
are now35436bytes; the native result buffer remains unchanged. Typed hybrid
metadata additionally exposes the authenticated SHA1 and logical v1 length.
See [hybrid ABI details](hybrid-torrents.md); rebuild JS/native artifacts together.
