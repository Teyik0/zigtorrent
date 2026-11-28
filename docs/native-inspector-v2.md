# Native standalone v2 and hybrid inspection

The native Inspector now parses metainfo before Engine admission for v1, v2 and
hybrid torrents. The native lease and Node addon use
`bindings/native_metadata.zig`; WASM continues using `bindings/metadata.zig` and
its existing v1 contract. No browser runtime was changed.

V1 retains its exact ZT01 output. A native v2 result contains ZTI2, a little
endian u32 private flag restricted to zero or one, and the existing ZT02 or ZT03
records. Those records preserve full SHA256, hybrid SHA1, piece roots, packed
payload offsets, empty files and original component paths. The SDK returns
`InspectedTorrentMetadata` and copies decoded values before releasing the lease.
Its native Bun and Node paths share the decoder. The standalone v1 decoder and
WASM implementation keep their prior behavior.

Storage and networking do not start during inspection. All added native scratch
is static: 65536 Bencode nodes, 64 v2 files, 4096 path spans and an output buffer
of 8 + 35436 bytes. Input reuses the existing 1 MiB inspector arena. The existing
native lease protects both formats, including across Node workers. Errors reset
output; unsupported or malformed v2 metadata does not fall through to v1.
The v1 inspector retains its existing 4096-file capacity. V2 is explicitly
bounded by the current engine catalogue of 64 payload files. This does not
resolve Tofu's broader metadata or durable catalogue requirements.

Evidence is in `verification/native-inspection-formats`:

- Working native probe: both new tests and its import root pass (3 total).
  It checks SHA256, private flags, every truncated prefix, failed-result
  invalidation and subsequent legacy output. The initial omitted-piece-layers
  fixture failed and its original logs remain; the corrected fixture passes.
- SDK codec: two tests pass, checking v2/hybrid data ownership, truncation,
  flags and invalid nested records. TypeScript and final targeted style checks
  pass. Earlier import-order/format checks remain failed separately.
- Existing SDK gates now include real v2/hybrid fixtures through Bun FFI, the
  Node addon and compiled Node entry, both public and private. Expected hashes
  are computed independently from the exact fixture info dictionary; roots and
  file paths are checked against fixture output. These runtime checks have
  been added but have not yet run against the new addon.
- A 990-file source snapshot in `/tmp/zt-native-inspection-snapshot` and its
  source archive have verified hashes/readbacks. The inspector-only queued
  qualification was replaced before execution by the combined inspector/CLI
  source in `/tmp/zt-native-cli-creation-snapshot`. The cancellation and original
  archives are preserved. See native-cli-creation.md for the actual successor
  gates. No full qualification or new package success is claimed.

The earlier 985-file remapping checkpoint excludes this feature. It has passed
format/build, 2420 native tests with one skip, dedicated mapping SDK checks and
the I/O audit; its full SDK and package are still pending. Production Tofu,
WASM/browser v2 inspection, mapped uTP, final capacity, hybrid dual-swarm,
remaining native APIs and final standalone performance qualification remain open.


The inspector/CLI full SDK recovery has now terminated FAILED (152/167 steps),
with complete logs and exit1, not a live or passing run. Bun v2 seeding observes
listening=true while the phase remains verifying. Later source corrects publication
ordering; its deterministic regression fails on the old ordering and passes after
correction. The later outgoing seed source also fixes a reproduced task-creation
cancellation loss (1000 focused races) and forwards manual peer injection through
automatic seeding. The ready991 source archive is readback verified; format/build
pass and its dedicated outgoing SDK/C++ run is in progress. No full SDK/package or
product/benchmark success follows yet. See native-outgoing-seeding.md and the
separate immutable gate logs in verification/seed-outgoing.
