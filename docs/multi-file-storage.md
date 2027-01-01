# Native v1 multi-file storage

CLI download/resume/seeding and native SDK magnet downloads now share
`src/storage/files.zig`. The transfer pipeline treats the files as one byte
sequence in metainfo order, as required by
[BEP 3](https://www.bittorrent.org/beps/bep_0003.html). A verified piece can
therefore span several files and skip zero-length files. Hash verification still
happens over the complete piece before any of its bytes are written.

## Output and API

For a single-file torrent, the explicit output/source path is the file itself.
For a multi-file torrent it is the directory itself; the engine does not append
the advisory `info.name`. This includes a `files` list containing only one file.
The parser retains that distinction in `Torrent.multi_file`.

Fresh downloads create the root directory exclusively. Resume opens the existing
root and creates missing child files/directories without truncating existing
files. Missing or corrupt ranges are requested again after SHA-1 revalidation.
Seeding opens all expected files read-only, checks their lengths and verifies
every piece before listening. A one-piece cache serves arbitrary valid block
requests, including blocks crossing file boundaries.

The SDK API is unchanged: `engine.start({ magnet, output_path })` uses a directory
for multi-file metadata. The later native streaming Engine retains descriptors
on pause/completion for verified reads; resume closes/reopens them and rehashes
disk content. Remove leaves files in place and releases their handles.
Resolved metadata and one range-priority window are available through the SDK;
native SDK seeding is available. Initial [file selection](file-selection.md)
adds sidecar mapping while preserving excluded paths. See also
[native streaming](native-streaming.md).

Zig callers can use `storage_files.open` with a caller-owned `Workspace` and
receive a `Storage` value. Its `read`, `write`, `sync`, `validate_lengths` and
`close` methods provide the contiguous torrent byte space. Existing
`tcp.fetch_with_file` and `resume_download.scan` remain single-handle adapters;
the shared implementations are `fetch_with_storage` and `scan_storage`.
Keep Workspace at a stable address and close its Storage before reusing it.

## Resource and path bounds

| Resource | Bound |
| --- | --- |
| Open data files per transfer | 64, including empty files |
| Storage workspace | 2088 bytes on verified macOS aarch64 |
| Metadata path depth | 64 components |
| Component size | 255 UTF-8 bytes |
| Relative metadata path size | 4096 bytes, separators counted conservatively |
| Temporary directory handles | Root plus at most two traversal handles |

All file handles/offsets/lengths occupy a flat preallocated table. There is no
path tree, heap allocation, descriptor cache or unbounded fallback. More than 64
files returns `TooManyFiles` before output creation. The inspector's larger
4096-file metadata capacity remains separate from native storage admission.

Before filesystem changes, storage validates component spans, indices, depth,
summed lengths and path collisions. It refuses traversal, separators, control
characters, ambiguous trailing dots/spaces, duplicate paths, file/directory
prefix collisions and ASCII case aliases. These restrictions apply to actual
multi-file paths; an advisory single-file name does not restrict the explicitly
chosen output filename. Components are never truncated or renamed silently.

The root is opened without following its final symlink. Child traversal opens
one validated component at a time relative to directory handles, also without
following symlinks. Existing file kind and hard-link count are checked before
opening and again afterward; writes refuse hard-linked files. A selected file with a
second hard link is opened read-only: it is served once the check finds it complete, and
the torrent stops with `HardLinkUnsupported` when a piece that lies entirely in it is missing
or damaged. A linked file shorter than expected is refused before the check.

A v1 piece can be shared between a linked file and its neighbors. Such a piece stays in memory
until its hash is right. Then every linked part is compared with the bytes on disk, before any
part of the piece is written. Same bytes: only the other files are written. Different bytes:
the torrent stops with `HardLinkUnsupported`, a `file_error` alert gives the file index, and the
piece stays unverified. Pieces that arrived before it are already on disk by then. With a file
pool, a linked file that is reopened must have the same file number, or the torrent stops with
`SourceChanged`. Existing data
files use nonblocking exclusive advisory locks, read-only seeding uses shared
locks. Fresh file creation is exclusive. The user-supplied parent path remains
trusted; these checks are not a sandbox against a hostile process concurrently
renaming directories or replacing filesystem objects. Windows and other native
platforms remain unverified; ASCII alias checks are not a complete Unicode
normalization or platform filename compatibility layer.

## Failure, interruption and flush

An opening failure closes every handle already acquired. Already-created files
and directories remain for diagnosis/recovery; there is no destructive rollback.
The ownership marker is published immediately after root creation, so cancellation
before the next directory open can still resume that partial output. A failed
transfer can be restarted with explicit `resume_existing: true`; automatic
resume of a failed SDK handle is not implemented.

A short read stops at the truncated file; later files are not incorrectly shifted
into its position. The whole overlapping piece remains unverified. A partial
write failure leaves the piece unmarked and propagates the error. Successful
completion requires syncing every data file. A disk-full/canceled sync on the
second file does not publish completion even if the first sync succeeded.
Directory entries are not explicitly fsynced, so machine-crash durability of
new directories/files is not claimed. Process interruption and restart are
tested separately from a machine crash.

## File locks

On Linux and macOS every selected file has its own `flock`:

- exclusive while pieces of the file are missing;
- shared once every piece of the file is verified, so other programs can read or copy it;
- exclusive again before any repair of the file.

The conversion is not atomic. When another program still reads the file, the claim is
refused, the shared lock is taken back and the claim is tried again every 250 ms. The
torrent stays in the `transferring` phase meanwhile and writes nothing. A file that got a
hard link after completion keeps serving, and its repair fails with `HardLinkUnsupported`.
With a file pool, a complete file is reopened read-only and shared.

A new file is created, then locked. When another program locks it in between, the download
waits for that program in the same way.

The sidecar and the part file stay exclusive. A v1 single file without dynamic selection
becomes shared when the whole torrent completes. On Windows the lock is a byte claim
outside the file content, which does not stop other programs from copying the file, so no
conversion happens.

## Reproducible checks

```sh
zig build test-storage -j1
zig build test-storage -j1 --fuzz=10000
zig build test-storage-network test-sdk -j1
zig build test test-storage-network test-sdk -Doptimize=ReleaseSafe -j1
```

Nine storage tests cover mapping, empty files, truncation, missing files, bounds,
path conflicts, symlinks and cancellation immediately after directory creation,
including structural metadata fuzzing. TCP tests additionally inject failures during
multi-file flush. Fourteen local CLI scenarios cover cross-file download,
repair/restart, a one-entry multi-file torrent, 64 empty files, path rejection,
arbitrary seed ranges, Zig-to-Zig transfers and forced process termination.
Native SDK scenarios run in real Bun and Node processes and verify cross-file
pause/resume, selective repair after corruption, byte
counters and file contents. These tests use local scripted peers; third-party
interoperability and comparative performance have not been measured.
