# Admission file remapping for Tofu

A read-only refresh of the actual product implementation is pinned in
verification/file-remap-contract/reference.json and tofu-inputs.tar.gz. Four
source files were archived, checked against their originals after capture, and
verified by archive readback. This is source-contract evidence, not a passing
product rename test.

Tofu's rename route composes original metainfo paths into effective local paths.
It stops the affected native torrents, stages and publishes a journaled move,
persists filePaths with the journal commit, reconciles ownership, then restarts
previously running entries. On a precommit failure it restores the old paths and
mappings. NativeClient forwards filePaths on add; libtorrent applies them as
renamed_files. A direct C++ rename command also exists, but duplicating it does
not by itself implement the actual product workflow. Shared read-only storage
cannot be physically renamed by the native engine.

The Zig gap is admission remapping. Its metainfo and infohash must remain
immutable; file indices, piece offsets and hash checks must not follow renamed
path order. The mapping belongs to the admitted transfer and must be copied out
of reusable ABI input buffers. It must survive pause/resume and selection changes.
The product persists the mapping separately from the original metainfo.

All storage opens must agree on effective paths: v1, v2 and hybrid downloads,
read-only seed sources, ignored-file materialization, reopen/rehash and reserved
reads. Validate mapped indices, path lengths, UTF8, relative components, duplicate
and prefix collisions before opening data storage. Continue component-by-component
no-symlink opens and existing file-kind/lock/ownership checks. Internal sidecar
names and authenticated piece layout remain separate from user renames. Test
single files and nested multifile layouts, including mixed mapped/unmapped
collisions, zero-length files, malformed inputs, aliases, missing paths,
symlinks, cancellation and fixed-buffer exhaustion.

The product's rename planner additionally applies NFC/case folding to effective
paths on macOS/Windows. A new SDK must preserve that admission policy and cannot
claim Unicode/path parity from bytewise equality alone. Native I/O collision and
no-overwrite behavior still require actual filesystem tests on the target host.

The [admission implementation](native-file-remap-admission.md) now connects the
core, native ABI and SDK. Its dedicated19-step SDK gate and12 mapped C++ transfer
directions pass. Full frozen qualification and real Tofu rename/sidecar persistence
remain open. The configured-capacity978 checkpoint is qualified separately and
excludes this later mapping implementation.
