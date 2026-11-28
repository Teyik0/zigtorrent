# Native creation envelope fields

The frozen968 source adds tracker tiers, comment and creator to the existing
caller-buffer v1 creator. Fields outside `info` do not change its hash. The
existing single `announce` option retains its encoding; supplying both it and a
catalogue is rejected explicitly. Text fields reject invalid UTF-8, NUL and
lengths above4096 bytes. Scratch/output buffers cannot alias borrowed text or
tracker URLs.

Tracker catalogue validation and field serialization now live in
`tracker/tiers.zig`; creation and torrent export use the same implementation.
No production allocation, dependency or Engine capacity change is introduced.

The focused graph passes56 tests. An independently compiled libtorrent2.1.2 C++
program reads the generated private multifile torrent and verifies comment,
creator, tracker URLs and tiers, three file paths/lengths including an empty
file, and the exact cross-file SHA1 piece hash. It also verifies that adding
the envelope fields leaves the v1 info hash unchanged. This is metainfo
interoperability, not a new network-transfer or performance result.

Format and build pass on the pinned968 files. The complete native graph passes
23/23 steps with2380 executed passes and one skip; the full SDK passes161/161.
The I/O audit retains35633984 Engine bytes,24 warmed workers,64 balanced task
acquisitions/releases, zero denial and zero tasks in use. These structure/pool
figures are not a whole-process heap trace. Sources and verifier inputs have verified
archive readbacks; an interim artifact archive also retains the emitted test,
fixture/reference programs, generated torrents, native outputs and the resolved
libtorrent/OpenSSL reference libraries. The final seven-artifact archive and all
968 source hashes were independently rechecked after completion. Initial C++
preparations missing Boost then OpenSSL include
paths remain captured failures; the later successful compile uses installed
header paths and matching OpenSSL4 libraries.

Evidence is in `verification/creation-envelope-fields`. Concurrent creation CLI,
DataChannel and Fast Extension inputs are pinned separately in
`concurrent-inputs.json`; the full graph includes them. The source, binary and
test boundaries do not replace the earlier964 SDK package qualification.

The CLI still creates a regular source file. Later filesystem traversal and
an asynchronous creation task have27 targeted passes in the working tree; they
are excluded from this frozen968 qualification. The native/SDK creation operation
and the real Tofu creation/seeding route remain open. Creation currently accepts at most64
files at the low-level API; the product metadata cap is8MiB whereas Engine
import has its own smaller bound. These limits need resolution in the actual
product contract before the replacement gate can close.

The separate `verification/five-session-capacity` experiment proves five TCP
seeds/ten exact peers, also with five active silent-bootstrap DHT lookups, only
in an isolated five-slot copy. Engine static size rises from35633984 to86900480
bytes. Production remains at two slots. Paused/completed workspace retention,
other transports and mixed workloads remain open; no five-slot edit is adopted.
