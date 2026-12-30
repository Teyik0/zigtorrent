# Native select-only downloads

Native v1 magnet downloads now accept the select-only syntax from
[BEP 53](https://www.bittorrent.org/beps/bep_0053.html):

```text
magnet:?xt=urn:btih:HASH&x.pe=127.0.0.1:6881&so=0,2,4-6
```

File indices are zero-based, ranges are inclusive, and repeated so parameters
are unioned within one URI. Missing so selects every file. Empty elements, signs,
whitespace, malformed/descending ranges and integer overflow are rejected.
Indices at least 64 exceed the native file limit; indices beyond the verified
metadata's actual file list fail before output creation. An empty so is an error;
selecting a valid zero-length file requires no data pieces.

This works through the existing magnet/magnet-resume CLI and SDK Engine.start
magnet field, including explicit-bootstrap DHT variants. There is no new binary
command, backend or dependency. The proposal remains Draft and this initial
selection is partial support, not complete BEP 53 compliance.

## Pieces, integrity and scheduling

A fixed 8192-byte bitmap marks every piece overlapping a nonempty selected file.
Unwanted pieces are excluded by the sequential, strict rarest and observed rarest
paths, including their streaming priority windows. The verified bitmap continues
to represent actual SHA-1-verified pieces; excluded pieces are never marked as
verified merely to stop the scheduler. Selection completion compares only wanted
pieces against verified pieces. Existing leases remain exclusive.

A v1 piece can span selected and excluded files. The entire piece is requested,
assembled and checked before any write, so network bytes may exceed the selected
file lengths. Resume hashes only wanted pieces and repairs missing/corrupt pieces,
including their excluded boundary bytes. Selected reads rehash complete pieces
through the same storage mapping. Reads and priorities targeting excluded files
return FileNotSelected, even if a boundary piece is locally verified.

## Storage and the boundary sidecar

Only selected file paths are opened or created. Existing excluded files remain
untouched, even when their contents differ from the torrent. Full metadata path
validation still includes excluded paths before creating any output.

Partial multi-file downloads retain excluded bytes of wanted pieces in the sparse
root file .zigtorrent.parts. The first 32 bytes contain ZTP1, the 20-byte v1
infohash and unsigned big-endian 64-bit total torrent length. Excluded bytes use
positions 32 + their absolute torrent offset. Reads combine selected files and
this sidecar so crossing pieces remain independently verifiable. Selected bytes
are not duplicated in the sidecar. All-selected downloads use the legacy layout
and create no sidecar.

The sidecar is opened without following symlinks and with a nonblocking exclusive
lock; writable hard links are rejected. A reserved first path component matching
.zigtorrent.parts case-insensitively fails before output creation in partial mode.
Resume validates header identity and length before opening selected children.
Truncated payload after a valid header is recoverable by rehash/refetch; a bad or
truncated header is an explicit admission failure. A missing sidecar can be
created during resume, with missing boundary data fetched again.

The sidecar logical size cannot exceed torrent length + 32 (checked for overflow).
The native transfer writes only excluded fragments of selected pieces; disk
allocation depends on filesystem sparse-file/block behavior and available space.
No filesystem allocation bound or disk quota is inferred from Zig buffer sizes.
All selected files and the sidecar must sync before selected completion. Removing
a handle preserves both output and sidecar, as existing remove preserves data.

## SDK state and trackers

```ts
const started = await engine.start({
    magnet: `${magnet}&so=1`,
    output_path: "/downloads/chosen",
});
```

The existing immutable Result/Promise contract is unchanged. Error code 133 adds
FileNotSelected without renumbering prior codes. Metadata still describes every
file. total_bytes and piece_count describe the whole torrent; verified_bytes and
written_bytes count verified/newly written full pieces, including boundary bytes.
State complete and phase complete mean that the chosen pieces were flushed.
A partial selection may therefore be complete with verified_bytes < total_bytes.
`torrent_status` counts the selected files only, for v1 and v2: total_wanted_bytes,
total_wanted_done_bytes and progress. A piece shared with an unselected file counts
only the bytes of the selected one.

Tracker left counts total torrent bytes minus the pieces actually verified in
this transfer. Resume checks only wanted pieces, so this is conservative when
other complete bytes happen to exist on disk. Completing a partial
selection must not send completed if any torrent piece remains unverified. The
existing completed gate requires both flushing completion and full verified bytes;
stopped still reports remaining bytes and bounded cleanup runs. A selected file
whose crossing pieces cover the entire torrent can legitimately make left zero.

## Resource budgets and checks

At the file-selection checkpoint on macOS aarch64/Zig 0.17.0, Engine reserved
17,781,568 bytes:17,472 more than the previous structure. The current Engine
reserves29,764,800 bytes, including later TLS, automatic seeding and native v1
large-piece state; see [current budgets](native-sdk-engine.md). Each swarm gains one 8192-byte wanted
bitmap and a storage table that grows from 1560 to 2088 bytes. Live gains eight
bytes per slot, and the scheduler grows from 72 to 88 stack bytes. Runtime workers,
network buffers, caches, ABI result/request sizes and JS bridge queues retain
their previous capacities. These are structural sizes, not RSS or proof of every
allocation inside the runtime, bindings, JS, filesystem or transport.

Tests cover parser bounds, independent overlap models, hostile metadata, selected
scheduler leases and priority, sidecar reconstruction/identity/confinement, actual
CLI selective requests and resume/repair, and actual Bun/Node selection with
pause, owned reads, excluded-file errors and sidecar corruption. Targeted fuzz
commands are zig build test-file-selection --fuzz=10000 and
zig build test-selected-scheduler --fuzz=10000. The hostile URI campaign has
its own target, zig build test-selection-uri --fuzz=10000, so it is not silently
missed when the build runner chooses one fuzz function per artifact.

## Remaining work

Default transfers retain their initial selection. Native v1 magnets can now opt
into a persistent dynamic coordinator with full priority vectors and explicit
selection counters; see [dynamic v1 selection](native-dynamic-selection.md).
Dynamic v2/hybrid selection remains absent. Starting another
handle for the same infohash does not implement BEP 53's existing-torrent merge
rule; repeated selectors are only unioned inside the submitted URI. A restarted
transfer with changed selection safely rehashes/refetches. The opt-in v1 coordinator
can authenticate and materialize old sidecar data into newly selected paths.
The persistent seed API still expects
a complete ordinary file layout and does not seed a selected-only sidecar tree.
No browser selection transport or complete Tofu integration is claimed.

The sizes above record the file-selection milestone. The later HTTP tracker
milestone increases total reservation; current sizes are in
[HTTP tracker budgets](http-trackers.md) and io-runtime-audit.json.


Native v2/hybrid initial selection is now implemented too, using omitted file
entries rather than the v1 crossing-piece sidecar. SDK indices remain real files;
BTIH/dual links retain original v1 indices including padding. The exact bounds,
namespace conversion and new selected-progress semantics are documented in
[v2 file selection](v2-file-selection.md).

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
