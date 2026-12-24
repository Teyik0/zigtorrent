# Native file and directory creation

The working SDK exposes `Engine.create_torrent(options)` on Bun FFI and Node-API.
It accepts an absolute source path, optional power-of-two piece length between
16384 and4194304 bytes, comment, creator, ordered tracker URLs and privacy.
Omitting piece length chooses a bounded automatic size. Private creation
requires a tracker. The result is an owned `Uint8Array` of v1 metainfo; creation
does not add or start a transfer, write source files or announce to trackers.

Filesystem discovery uses a fixed directory stack and flat file/path arrays.
Files are sorted by relative path before hashing. Empty files inside a nonempty
torrent are retained, and pieces cross file boundaries without resetting SHA1.
An empty directory or a source whose total length is zero is rejected. Symbolic links and special files
are rejected; normal read-only storage opens each path component without
following symlinks. Captured inode, length, mtime and ctime are checked before
and after hashing, then paths are reopened to detect replacement. This is not
an atomic filesystem snapshot; Tofu must still rehash existing data before
allowing a generated torrent to seed.

Metadata capacity is checked with a bounded preview before any source-data
read. The first regression failed because an undersized output buffer still
reached the injected file reader. After the correction the same test returns
WriteFailed without reading. The earlier failure and executable are retained.

One `Job` owns copied request strings, a filesystem workspace and a separate
result buffer. It borrows one task from the24-worker startup runtime and uses
no additional worker pool or production dependency. The coordinator returns
immediately; operations38/39/40 start, poll and release a generation-tagged job.
A completed result remains owned until consumed. Other Engine response writes
cannot overwrite it. Explicit close and backend-owner shutdown cancel/join
the job before destroying the runtime. Saturation returns
ConcurrencyUnavailable without consuming a job ID or growing resources.

The SDK polls sequentially and retries QueueFull/EngineBusy while it owns a job.
Failure releases that job; stale IDs cannot cancel a replacement. Cleanup
failure preserves both errors as CreationCleanupFailed. The narrow
src/creation.ts noAwaitInLoops override keeps this dependent protocol sequential;
parallel polling would consume queue capacity without advancing the worker.

The Tofu schema permits4096 UTF16 code units of comment. The initial4096-byte
implementation rejected valid CJK input; its failing test is retained. The
new comment bound is12288 UTF8 bytes, creator4096 bytes, input53248 bytes plus
the request header/tracker records. The startup buffers cover this bound;
the actual Bun/Node maximum-input case is part of the creation test. No text
is truncated.

Evidence is in `verification/creation-files`. The latest focused native graph
passes33 tests, and SDK codec/lifecycle tests pass9. The final dedicated SDK
step passes15/15, including239 unit tests and real Bun/Node creation/C++ cases
with the corrected comment/input budget and metadata preflight. Earlier working-addon
checks pass actual file/directory creation, repeated identity, typed failures,
two occupied seed slots, concurrent-creation refusal and close/reopen under
Bun and Node. Three independent C++ transfers per runtime pass: SDK-created
public metainfo served by Zig, C++ seed downloaded by Zig, and SDK-created
private metainfo served by Zig. Every131089-byte dataset and its empty file
are checked exactly. Initial runs precede the final comment-budget/preflight
overlay and are retained separately; the dedicated15-step pass covers that
overlay. The frozen976 native suite now passes23/23 steps with2399 passed
tests and one skipped; format/build and the I/O audit pass. Complete SDK
qualification passes163/163 stages with terminal exit0 and complete logs. All976
source hashes and four emitted artifacts were independently rechecked after
archive readback.

The standalone C++ source/header/binary, source/fixture archives, per-command
logs and hashes are retained. The initial C++ compilation omitted its local
phases.hpp and is recorded separately. The first Bun API diagnostic overlapped
test-script formatting; only the subsequent stable-input runs are promoted.
These functional transfers are not new performance measurements.

Run `zig build test-creation-sdk -Dcreation-reference=PATH -j1` for both runtimes,
codecs and independent C++ transfers. Without that optional standalone reference,
the script records cpp_interop=false and qualifies only the native API cases.
The full test-sdk graph includes the same creation cases. Frozen976 passes
format/build/native/audit/SDK; later capacity/remapping changes require their
own combined qualification.

The current storage/API limit is64 files,1024 discovered directories and64
path components. Path/metadata buffers are fixed. The info dictionary remains
limited to1MiB and the envelope to 1083881 bytes, below Tofu's8MiB product cap.
Files with more entries, larger metadata, v2/hybrid creation and browser
creation are not delivered here. The CLI keeps its separate single-file path.
Production Tofu remains owned by its other thread and is not changed by this
delivery. Other replacement gates and final native/C++ benchmarks stay open.

The frozen audit measures1757840 bytes for the filesystem workspace,2895136
bytes for the creation job (including its53248-byte input), and39807232 bytes
for native binding State. Engine itself remains35633984 bytes with two retained
transfer slots. The pool audit balances64 acquisitions/releases with peak24
including startup, zero denied and zero in-use at exit. These structure/pool
measurements do not constitute a whole-process heap trace.

The local package is qualified at `/tmp/zt-creation-sdk`:77 files,18/18 consumer
groups under default package-name Bun/Node loading, including six exact creation
transfers through independent C++ processes. File hashes and all archive members
were independently rechecked. Package archive SHA256:
a7886ad9e08f40cc77c591add813cd78005d140686354eef71a60ec4e3062245.
It contains creation976, not the later configured capacity or shared remapping.
Production Tofu migration and final performance remain open.

The final targeted working and frozen creation fixtures are archived together
with distinct run labels in verification/creation-files/targeted-fixtures.tar.gz.
All356 regular-file members (2835742 bytes) and their original files verify by
SHA256 after archive readback; four symlinks are recorded as text in the adjacent
manifest, without extraction links. Each of the four runtime outcomes explicitly
records cpp_interop=true, exact131089 bytes, close/reopen and occupied-slot
creation. Archive SHA256:
79f5647ca13d8b720a4a21ba3d4074ed5a334b28a39bdb02c1b48ebc821f635c.
Working and frozen repetitions are separate evidence, not additional distinct
coverage or a full-SDK result.

The final full-SDK/package creation fixtures are independently archived with
separate run labels in qualified-creation-fixtures.tar.gz:356 regular files and
four textual symlink records, verified by readback and original-file hashes.
Archive SHA256cb2151989b84e2548ecca2ca946e4d2c09c6a4d1bb8671a3f8ada66e4181b211.
These are repeated functional cases, not additional distinct coverage.
