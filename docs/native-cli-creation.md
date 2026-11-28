# Shared native CLI and SDK torrent creation

`zt create <source-file-or-directory> <new-torrent-file>
[piece-length-bytes] [announce-url]` now calls `torrent/create_files.zig`, the
same filesystem creator used by `Engine.create_torrent`. The CLI resolves
relative input paths lexically against the current directory, without resolving
source symlinks. Workspace and normalized path allocation are confined to command
startup and are released on every success/error path.

The source creator already checks stable file identity, size, mtime and ctime,
opens source files read-only, rejects symlinks and special files, and emits sorted
multifile metadata including empty files. Piece hashing crosses file boundaries.
Output creation remains exclusive and synced; existing output is never replaced.
The CLI preserves its default 256 KiB piece size and optional single tracker.
It now shares the SDK's explicit bounds: 64 files, 1024 traversed directories,
64 path levels, 16 KiB to 4 MiB power-of-two piece size and nonzero aggregate
payload. Empty aggregate input and formerly accepted smaller piece sizes are
rejected. This is v1 creation; v2/hybrid creation is still open.

Evidence is in `verification/cli-creation-unified`:

- Before implementation, the same two CLI regression tests fail against the
  original command: directory input is rejected, a symlink is followed, and
  both paths leave the old allocated workspace behind. Source and logs are
  retained. The original source is used with a test-only creator alias and the
  unchanged new regression tests against the previous frozen module.
- The shared path passes both tests with the testing allocator. They exercise
  multifile input, cross-file hash, sorted/empty entries, original bytes,
  tracker catalogue preservation, exclusive output, symlink rejection and
  invalid arguments. No unit success is presented as external C++ interop.
- One initial after-test expected a flat announce span. The existing parser
  uses the announce-list catalogue when present, so that assertion failed.
  Its source/logs remain; the corrected test checks the actual catalogue URL.
- TypeScript, targeted final SDK style and Zig format checks pass. SDK creation
  tests now invoke the real CLI from a fixture directory and require exact byte
  equality with SDK output for single, directory, default and tracker cases,
  plus non-overwrite and no symlink output. This new runtime coverage is added
  but has not yet executed against a newly built full CLI/addon.

A new combined source snapshot at `/tmp/zt-native-cli-creation-snapshot` contains
990 pinned files, including standalone native v2/hybrid inspection. Its archive
has been read back and verified. This replaces the inspector-only qualification
while that process was still waiting, before any qualification step ran; its
SIGTERM outcome and original archives are preserved in
`verification/native-inspection-formats/superseded-before-execution.json`.
No currently running remapping qualification or package test was interrupted.
File counts are not version identifiers: both snapshots contain990 files but
have different source hashes and roots.

The combined qualifier waits for the exact earlier remapping full SDK/package
processes, then runs format/build, both native probes, SDK creation/native
inspection unit gates, full native, audit and full SDK. Its verifier and three
reference binaries are pinned and archived. Full build/native/SDK success for
this combined source, consumable package, production Tofu and final performance
are not yet established.


The frozen source now passes native2423/one skip and real creation gates under
Bun/Node. Their outcome.json files explicitly set cli_exact_sdk and cpp_interop
true. The first pipeline stops before audit at QualificationSpaceBelowMargin;
that failed status remains. after-margin.py resumes only audit/full SDK after
source and verifier checks. Audit passes; full SDK remains live. Its initial
warm-source disk guard equals the existing2GiB per-stage guard, because the
build/native/creation stages already completed. No outgoing prototype changes
are present in this frozen source.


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
