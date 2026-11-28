# File remapping in shared storage

The initial shared-storage prototype and its45 focused passes are preserved in
verification/file-remap-storage/focused-sources.tar.gz and focused-artifacts.tar.gz.
Those checks did not expose the later native worker stack overflow caused by
copying an owned65536-byte path arena in every reselection workspace.

The [admission delivery](native-file-remap-admission.md) supersedes that ownership
layout: each Engine slot owns the fixed mapping and storage borrows it immutably.
Low-level callers keep their supplied Mapping alive/unchanged until close; its
prepare method still owns raw caller path bytes. The frame reduction, original
Bun/Node crashes, isolated namespace failure and corrected tests are archived.
No worker/stack limit was increased to make the case pass.

Current focused native tests pass51 including existing storage tests/import roots,
Engine input ownership and ABI cases. They cover mapped exact bytes, offsets,
zero-length files, single/multifile materialization, v2 dynamic reopen, mixed path
collisions, reserved sidecars, symlinks, bounded arenas and invalid metadata indices.
The dedicated SDK passes19/19 and real TCP C++ transfers under both runtimes.
Current Workspace2360/Engine87230976/binding91470336 bytes and balanced24-worker
audit supersede the earlier inline-map measurements. No new fuzz campaign,
whole-process allocation trace, RSS result or mapped uTP pass is claimed.

A deferred pipeline captures its actual current source only after targeted SDK
checks settle, then runs frozen format/build/focused/full native/audit/full SDK.
It was held explicitly before source capture while the worker-stack regression
was repaired. Its final source manifest and terminal result are separate from the
older prototype archive. Production Tofu, general Inspector v2/hybrid, durable
capacity and final native/C++ performance remain open.
