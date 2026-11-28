# Bounded v2 integrity foundation

`src/torrent/merkle.zig` implements the SHA256 Merkle integrity rules of
[Draft BEP52](https://www.bittorrent.org/beps/bep_0052.html), official version
7392d83f374b071ca9601728c27be2d05e199e0c. This is working hash computation and
validation. The native direct download profile is described below; v2 seeding remains absent.

The streaming Builder accepts arbitrary input chunks for a declared non-empty
file length. It hashes 16384-byte leaves, retaining no full data block. The final
short block is hashed at its actual length. Missing leaves contain a zero hash;
parent hashes combine two child hashes. Padding uses whole zero subtrees, so work
is proportional to supplied data plus a bounded logarithmic tail, not the number
of absent leaves. Empty files have no pieces root and are explicitly rejected by
the root builder rather than assigned an invented digest.

`piece_root` distinguishes a small file's tree from the final short piece of a
larger file. `validate_layer` checks the supplied layer length and reconstructs
the claimed root with padding at the appropriate piece height. Incorrect layers,
lengths, indices, non-power-of-two piece sizes, incomplete input and builder reuse
fail explicitly. All storage is fixed: Builder2192 bytes,64 hash levels, no heap.
The maximum2^50 base leaves covers an unsigned64-bit file byte length.

Ten tests include nine independent Node SHA256 reference roots, chunked streaming,
16/32/64/128KiB piece-layer reconstruction, wrong data/padding/layers, overflow and
state boundaries,1000 deterministic hostile cases and a std.testing.fuzz entry.
The official example creator was read, not executed or copied; inspected source
SHA256 d28ede84d078ad214558f23d2381efbc1465bd3c9ad175b4839477910ba6546e.
`zig build test-merkle-v2` and the root test graph reach these tests.

A [direct TCP v2 download/resume path](v2-download.md) now consumes these roots
and the strict metainfo parser, maps file gaps correctly and verifies before
writing. Shared Engine/SDK start_v2 now provides download, resume and lifecycle
control using complete metainfo and a literal peer. Subsequent shared paths add
piece-layer proofs, discovery and v2/hybrid seeding with double integrity. Legacy
v1 parsers/Inspector retain their rejection of v2/hybrid inputs; Engine dispatches
them to its v2 path. BTIH-only hybrid bootstrap and native seeder leaf proofs are now implemented;
verified v2 uploads during download are now supported; simultaneous dual-swarm
scheduling and automatic download-to-seed transition remain open.
See [hash service](hash-service.md) for the seeder/data-reader boundary.

## Strict pure-v2 metainfo

`src/torrent/metainfo_v2.zig` now parses complete pure-v2 metainfo using caller
buffers. It checks exact infohash bytes, iterative lexicographic file-tree order,
per-file piece alignment, roots and authenticated piece layers, including shared
roots. Empty files have zero pieces and no synthetic root. File paths use a
strict rejection policy for traversal, separators, invalid UTF8 and unsupported
attributes/symlinks rather than silently remapping names.

Admission bounds are1MiB source,4096 files,16384 path components,65536 pieces,
and a64-entry traversal stack; the Bencode parser also retains its own total
nesting bound. File lengths are limited to signed64-bit Bencode integers; payload
sums and reserved aligned byte-space use checked unsigned64-bit arithmetic.
Borrowed source/root/layer spans and flat caller file/path arrays retain the same
lifetime requirements as the v1 Zig parser. No allocation is performed.

Sixteen parser tests include an independent exact-infohash fixture, real layer
reconstruction, empty/multiple/nested files, capacities, overflow, paths, every
truncated prefix and10000 deterministic hostile mutations plus a fuzz entry.
`zig build test-v2-metainfo` reaches the parser tests. Consistent hybrids now
validate through torrent/hybrid.zig; malformed layouts fail InvalidHybrid or
HybridMismatch. Future metadata versions return UnsupportedMetaVersion.
The standalone API now has parse_info and the native session acquires BEP9
SHA256 metadata and piece layers; see [direct v2 magnets](v2-magnets.md).
The v1 Inspector still rejects v2, while the native Engine has its separate v2 catalogue. Native Engine metadata() now exposes the
[complete v2 catalogue](sdk-v2-metadata.md), independently of the v1-only inspector.
Direct v2 storage/download integration is now
available through the Zig session, CLI and native SDK start_v2; v2 seeding remains absent.
