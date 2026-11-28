# Initial file selection for native v2 and hybrid downloads

Native v2 downloads now select files before opening storage. The SDK's existing
start_v2 accepts selected_files as a readonly list of real catalogue indices;
omitting it preserves the original all-file behavior. An explicit empty list
selects nothing. Magnets use the existing select-only so syntax. This is initial,
fixed selection, not dynamic priority changes or an existing-torrent merge.

```ts
const result = await engine.start_v2({
    torrent,
    peer_address: "127.0.0.1:6881",
    output_path: "download",
    selected_files: [1, 2],
});
```

## Index namespaces

The official [BEP53](https://www.bittorrent.org/beps/bep_0053.html) defines
zero-based file indices for BTIH links. A hybrid's v1 list includes padding
entries while our SDK catalogue contains real files only. To preserve those
links, BTIH and dual BTIH+BTMH magnets interpret so in their original v1 list;
the authenticated parser retains each real file's original index and total v1
entry count. Selecting padding alone selects no real file and never writes a
padding file. Unknown indices fail InvalidFileIndex after authenticated raw info
and before layer/output IO.

For the generated hybrid fixture the v1 list is a, padding, nested/c, nested/empty.
Thus BTIH/dual so=2 selects c and so=3 selects the empty file. SDK selected_files:[1]
selects c, because its real catalogue is a, c, empty. Pure BTMH links use that
canonical real-file tree order too; this is our explicit v2 extension, not an
extra rule stated by the original BTIH-only BEP53. BTMH-only hybrids also use real
catalogue indices. Native APIs do not silently switch the SDK's index namespace.

The optional installed libtorrent2.1.2.0 reference parses the fixture and BTIH
so=0/1/2/3, confirming the original indices and padding flag. Its source is
[selection_libtorrent.cc](../tests/reference/selection_libtorrent.cc), using public
headers and no copied implementation code. This is an index/query check, not a
network transfer or performance benchmark. The reference library is not a
production dependency.

## Storage, integrity and progress

A bounded plan validates geometry, source/index capacities and sums selected
bytes/pieces without requiring missing external layers. Raw info is authenticated
before selection validation; the complete catalogue and all required layers are
still hydrated and authenticated before publication. Excluding a file does not
allow malformed paths, collisions or unauthenticated layers to be ignored.

V2 pieces belong to single files. The existing flat storage table therefore omits
unselected paths and keeps full-catalogue packed offsets without a sidecar. It
neither creates nor probes excluded files, including existing excluded symlinks.
A read/write touching an omitted range fails FileNotSelected in preflight, before
a partial mutation or dereferencing an unopened handle. V1 defaults retain their
existing sparse sidecar for pieces crossing selected/unselected files.

The metadata API remains the complete catalogue. Snapshot total_bytes/piece_count
and verified/written progress describe only the selection; received_bytes remains
actual received payload. Initial bitfields and HAVEs contain only genuinely
verified pieces. Skipped pieces are never marked as present to drive scheduling.
Only selected files are opened, scanned on resume, synced and closed. A selection
of no data, or just empty files, flushes before success without a data connection.
Magnet metadata/layer discovery can still require network operations.

Read/prioritize reject excluded files with FileNotSelected. Selected ranges keep
the16MiB file-clamped lookahead and whole-piece integrity checks. Pause/resume
retains the initial mask and authenticated catalogue; cached tracker replay uses
the global real-byte total before rescan. Later tracker left subtracts only known
verified selected bytes; partial target completion never sends global completed.
See [tracker selection accounting](tracker-selection.md). Complete selected resume can finish without peers.
This does not mean excluded files or the entire torrent are complete. Persistent
automatic download-to-seed remains separate incomplete work.

Uploads and leaf proofs use verified selected data. If roots are duplicated,
the service can use another selected, verified copy with matching geometry;
it does not open an omitted copy. Count/padding/root and hybrid SHA1 checks remain
mandatory. A root with no selected provider receives rejection. The current
[upload quotas and protocol refusals](v2-download-upload.md) remain unchanged.

## ABI and bounds

StartV2Options adds an optional selected_files array of at most64indices0..63.
The SDK snapshots bounded values and revalidates the torrent after hostile getters;
duplicate indices are idempotent. Bit63 is encoded exactly as bigint. The48byte
ZTE1 operation15 header is unchanged: flagbit0 is resume, flagbit1 is explicit
selection, and previously reserved bytes16..24 hold its little-endian u64 mask.
Without flagbit1 those bytes must remain zero. Unknown flags/reserved fields are
rejected. Old commands retain byte-identical layout; an older backend rejects
the new flag explicitly rather than downloading the wrong files.

The core uses one64bit file mask and the existing verified bitmap, flat file table
and atomic Live selection mask. There is no new heap allocation, wanted bitmap,
persistent queue or browser allocation claim. Sources stay1MiB, native files64,
wire pieces65536, native piece size16KiB..64MiB on macOS/Linux, paths4096spans.
Legacy portable helper admissions and browser transfers remain1MiB. The URI parser's0..63index
limit also applies to the v1 list, so some later real hybrid files require the
explicit SDK selection rather than a larger legacy so index. Core Engine now reserves
29764800bytes; the additional internal legacy indices grow resolver workspace by
512bytes to6382328; current v2 driver9043024 includes native large-piece state
and still fits the10087376byte union.
Hybrid hydration is3668128bytes/alignment8, below its4515864byte overlay capacity.
These are structural reservations, not RSS or measured speed improvements.

Native browser transfers, dynamic exclusion/multiple priority classes, merging
so into a running duplicate torrent, broader v2 swarm scheduling/recovery and
complete Tofu integration remain open. No full BEP53 or BEP52 conformity is claimed.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
