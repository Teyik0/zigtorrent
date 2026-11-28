# Tracker accounting with file selection

Native v2/hybrid SDK progress describes the selected target. It must not be used
as the size of the whole torrent in tracker announcements. Completing40,001selected
bytes from a105,538-byte torrent leaves65,537unverified bytes globally; the peer
must not send completed merely because its selected target has finished.

`tracker/download_accounting.zig` makes that distinction explicit without changing
the Progress ABI. `progress` preserves the existing v1 calculations. `unknown`
keeps left positive and prevents completed until a complete authenticated catalogue
is available. `known` holds the global real-byte total, subtracts only known
verified selected bytes and requires the selected total to equal the global total
before completed can be emitted. Existing phase, flush and newly-written checks
still apply. Already complete resumes and zero-byte torrents do not generate a
new completed event.

V2/hybrid global size excludes virtual padding. Excluded files are not opened or
verified by the current fixed-selection path, so counting them as remaining is
deliberately conservative. A future dynamic coordinator retaining verified data
outside its current selection will need a separate global verified counter.

The scope is configured before tracker replay and before starting each lifecycle
task, which receives its Service by value. Metadata acquisition tasks remain
unknown even if the resolver has temporarily published an empty selected progress
while still fetching BEP52 piece layers. They are canceled and joined before the
authenticated global scope is installed for data transfer. Cached resume clears
stale verified progress before replay, preserving the SDK's selected totals.

Tests reproduce both defects using the previous pinned native artifact: incorrect
partial left/completed, and left0 while a real hash-response22 is withheld after
parse_info. The corrected artifact passes48tracker cases under Bun FFI and Node-API:
UDP/HTTP, pure BTMH and hybrid BTIH/dual, partial pause/resume, an empty-file
selection with blocked layers, a full transfer and an entirely empty torrent.
Full-transfer fixtures read exact destination contents upon receiving completed,
before replying to the announce. This verifies ordering and contents, not physical
power-loss durability. Bounded native models and fuzzing test the arithmetic
independently. The final regression scope is recorded in [progress](progress.md).

The semantics follow the tracker sections of the official
[BEP3](https://www.bittorrent.org/beps/bep_0003.html) and
[BEP52](https://www.bittorrent.org/beps/bep_0052.html): remaining bytes are independent
of traffic counters, and completed describes the torrent rather than a selection.
This correction does not claim full tracker or v2 protocol conformance.
