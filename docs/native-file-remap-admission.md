# Native and SDK file remapping

Engine start/start_v2/start_seed accept file_paths. The SDK option is an array of
FilePathMapping objects { file_index, path }; Node, Bun and root declarations
export the type. Indices refer to the immutable SDK metadata catalogue, including
zero-length payload files and excluding hybrid/v2 virtual padding. Paths stay
relative to the chosen storage root (single files use the original path's parent).
Original metainfo, exported bytes, hashes, indices and packed byte offsets are
unchanged. Existing directories use the normal resume_existing/admission contract.
The application still owns its journaled physical rename and persisted mapping.

One fixed Mapping belongs to each Engine slot. Admission copies input before
launch; a later rejected mapped request cannot overwrite another transfer's
paths. Pause/resume retains the owner. Storage and reselection borrow that stable,
immutable mapping. Low-level storage callers must keep their Mapping alive and
unchanged until storage closes; Mapping.prepare itself copies caller path bytes.
Collections remain flat, at most64 entries/65536 bytes/64 path components, with
4096 bytes per path and255 per component. There are no new production dependencies
or runtime heap allocations in this implementation.

The earlier storage prototype copied the entire map into Workspace. Actual SDK
execution crashed under Bun and Node in storage.reselection.reselect. The archived
Node report and disassembly show215200 bytes of local frame allocation on a
262144-byte worker stack. Keeping the immutable catalogue in the slot reduces
that frame to17040 bytes, without increasing workers or stacks. The original
source/binary archives and failed process logs remain in
verification/file-remap-admission. Low-level tests now exercise the immutable
borrow contract; Engine tests retain the caller-reuse ownership requirement.

ABI42 wraps only supported admission commands. It validates lengths, reserved
fields, session equality and bounded entry records; wrappers cannot nest or wrap
close/control commands. The maximum request is1481737 bytes, including a complete
legacy import plus64 records and the65536-byte path arena. SDK tests reach that
exact bound and reject the next byte. Legacy bytes remain identical when mapping
is omitted/empty. The SDK rejects malformed UTF16, traversal, invalid indices and
mapped duplicate/prefix collisions, applying the host NFC/case policy. Native
storage checks every effective mapped/unmapped path bytewise and retains secure
component opens, length, ownership and locking checks. Bytewise checks alone do
not establish whole-filesystem Unicode equivalence.

Mapped v1 multifile sidecars use .zigtorrent-<infohash>.parts. This lets separate
torrents share an existing parent and keeps ignored bytes when local mappings
change. Legacy unmapped names stay unchanged. The same shared-parent regression
fails WouldBlock with the former name and passes with per-hash names; its sources,
producer executable and failing log are retained. Moving a destination must also
preserve its authenticated sidecar; a changed mapping is not a data-migration API.
Only one writer for an identity/parent can hold its sidecar lock.

The dedicated SDK gate passes19/19, including245 unit tests and actual Bun/Node
v1/v2/hybrid cases. Each format downloads from standalone C++ into renamed paths,
reads an ignored file through reservation/fence/read_reserved, changes selection,
checks exact materialized bytes, uploads through C++ under original metainfo names,
and reimports offline with zero writes. Input reuse, a rejected second map request,
pause/resume and original metadata/export equality are checked. That is12 mapped
C++ transfer directions across the two runtimes, plus six offline/stream cases;
it is functional TCP evidence, not performance or a race-free guarantee.

The initial helper incorrectly attempted fsync on libtorrent's implicit pad
files. Its exit1 stays failed although all three real v2 files matched exactly.
A separately archived helper skips only entries marked pad_file_at by libtorrent;
all physical files still require open/fsync/close. The new standalone binary SHA256
is50be886719b24fba00b7d51f338a3b068ebacd076f54a263b2d1460590273bce.
The original creation reference and all benchmark sources/results are preserved.

Other retained fixture failures include a by-value Slot copy, an expectation of
string paths instead of component arrays, use of the v1-only Inspector on v2,
and admit_storage before resumed metadata was ready. The final test follows the
existing metadata readiness gate and retries only MetadataNotReady while waiting.
The live LLDB launch timed out; offline disassembly and the OS report supplied
the native evidence. No timeout or failed command is reclassified as successful.

Working format, build-related dedicated SDK compilation and I/O audit pass.
Current fixed sizes: Engine87230976 bytes, binding State91470336, storage
Workspace2360. Each backend reserves22211648 bridge bytes. The runtime retains24
workers and balances64 pool acquisitions/releases with zero denied/in-use.
These are structure/pool observations, not RSS or a whole-process heap trace.
Full frozen format/build/native/audit/SDK qualification is the next serial gate.

Production Tofu is unchanged. Its C++ file indices can include padding gaps and
its paths include the save-root prefix; its adapter must translate by immutable
path, not reuse C++ indices. A full mapping table is needed to apply its Unicode
collision policy to mapped and unmapped files together. Standalone SDK Inspector
still accepts only v1; Engine.metadata supports v2/hybrid after admission, which
does not supply the missing general pre-admission inspection contract. Mapped uTP,
real product rename/restart/sidecar migration and the other replacement gates are
not qualified by these TCP tests. Do not infer a production migration from them.


Final frozen985 qualification now passes native2420/one skip, SDK167/167,
format/build/audit and22/22 default package groups. The78-file package is
/tmp/zt-file-paths-sdk, archive8210ff585f8f5be84d6f7ffb46ca5f6edde52ed25bdae6e5d6ea0e604f2fcd20.
Independent source/artifact/package and archive readbacks are in
verification/file-remap-storage/independent-final-integrity.json and
independent-package-integrity.json. Six final fixture roots/264 files are
archived separately. This checkpoint excludes later Inspector/CLI and outgoing
seed prototype changes and does not qualify current worktree or production Tofu.
