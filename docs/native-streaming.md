# Native verified reads and range priority

The Bun/Node SDK now exposes resolved v1 metadata, a replaceable file-range
priority and verified reads while a transfer continues. This is a working native
streaming primitive, not the completed Tofu streaming integration. Initial magnet
[file selection](file-selection.md) now excludes files and guards reads/priorities.
Dynamic selection, multiple priority classes and browser networking remain pending.

## SDK API

```ts
const { data: metadata, error: metadata_error } = await engine.metadata(handle);
const { error: priority_error } = await engine.prioritize(handle, {
    file_index: 0,
    offset_bytes: 1048576n,
    length_bytes: 65536n,
});
const { data: chunk, error: read_error } = await engine.read(handle, {
    file_index: 0,
    offset_bytes: 1048576n,
    length_bytes: 65536,
});
```

`metadata` returns deeply frozen metainfo with `multi_file` and ordered file
lengths/offsets. It returns `MetadataNotReady` until the verified info dictionary
has been published. A JS result remains valid after resume/remove and later
native calls. The underlying Zig `Engine.metadata` result is borrowed and expires
on resume/removal/close/slot reuse; native callers must serialize controls and respect
that lifetime.

`prioritize` requires a running transfer and a nonempty range within one file.
It publishes one atomic piece window covering the range plus 16 MiB after its
end, clipped to the file. New priority replaces old priority without a queue.
Whole-piece rounding can include bytes in an adjacent file. The worker finishes
its current piece, requests unverified window pieces first, then continues the
remaining torrent in order. It does not exclude other files or preempt an
outstanding block. Paused/complete/failed transfers return `TransferNotRunning`.
The get/magnet transport now uses two data peers and one exclusive piece lease per worker;
an unavailable priority piece can wait until its peer deadline/fallback.

`read` accepts a file-relative bigint offset and integer size of 1–65,536 bytes.
It returns exactly that size in a JS-owned Uint8Array, or an error. Before
metadata/storage publication it returns `MetadataNotReady`/`StorageNotReady`;
unverified pieces return `RangeNotReady`. File indices, ranges and u64 overflow
are checked explicitly. Each touched piece is read and SHA-1 checked in full,
even if only a small slice was requested. The copied result therefore detects
changed/corrupt disk content and does not expose a native memory view. A failed
later piece invalidates the entire response, including any earlier partial copy.

Reads execute on the native control worker and return promises to JavaScript.
The worker can wait for disk I/O and hashing, delaying later commands in its queue. There is no promised
wall-clock latency under OS stalls. Rehashing whole pieces for each read adds
work; no throughput/CPU/latency improvement is claimed or measured here.

## Ownership and publication

The worker publishes the immutable torrent header and immutable open-file table
with release stores. An atomic verified bit is published only after the complete
piece was validated and written. A separate fixed read buffer prevents a control
read from racing with the worker's piece-assembly buffer. Positional disk I/O
avoids sharing a mutable file cursor.

The Engine retains storage on pause, completion or a post-open failure. This
permits verified reads while paused or after completion and retains the file
locks and bounded descriptors. Resume joins the worker, closes the old storage,
clears metadata/verified state and priority, then resolves/reopens/revalidates.
Remove/close join and release the storage; stale handles are rejected. Partial
opening failures still close their own descriptors. The binding lease serializes
all control/read calls; workers never acquire that lease. No read may escape as
a borrowed native view.

## Binary boundary and budgets

The shared C ABI adds ZTE1 operations 7/8/9 to the existing command endpoint.
Metadata returns ZTM1 with the raw info source and caller-encoded ZT01 records.
Read returns ZTR1 with identity/range fields and bounded bytes. The existing
inspector format remains unchanged. The common Node-API binding copies each response
into its preallocated completion slot before releasing the C ABI lease. Completion
then copies bytes into JS ownership before slot reuse; metadata becomes frozen JS
values. Bun uses this same transport, with no separate FFI reader.

Current macOS aarch64 structure sizes, including the eight-request pipeline,
from `zig build audit-io -j1`:

| Resource | Bytes / limit |
| --- | --- |
| Engine, including two slots and the existing I/O runtime | 29,764,800 bytes |
| Live metadata/bitmap/priority state, included per slot | 8536 bytes |
| Read-piece scratch, included once per Engine | 1,048,576 bytes |
| Binding response buffer, separate from Engine | 1,278,044 bytes |
| Owned JS byte chunk per successful read | At most 65,536 payload bytes |
| Active priority windows | One per transfer |

Native v1 reads of pieces above1MiB rescan the entire piece with a16KiB scratch
and capture the requested range during that same SHA1 scan. There is no Stage
or persistent read cache, so mutation in another file sharing the piece is checked
on every call. Read output stays at most64KiB; native v1 pieces are bounded to64MiB.
Native v2/hybrid reads now use the same bounded full-piece scan/capture approach
for pieces up to64MiB, authenticating Merkle roots and hybrid SHA1 padding.
Browser transfers and legacy portable helpers remain1MiB. The read scratch stays
1MiB, of which16KiB is used by large-piece scans. See [large pieces](native-large-pieces.md).

The response buffer is reused and only the 164-byte ZTS5 snapshot header is cleared
for polling. The read scratch and Live arrays are preallocated. The command bridge
adds eight fixed slots, each containing request_bytes_max input bytes,
output_bytes_max result bytes, a 128-byte diagnostic buffer and bookkeeping.
The SDK reserves one slot for closing. No heap fallback or unbounded queue is used. Existing
worker stacks, inspector globals, JS objects and kernel resources remain separate
budgets. These sizes are not RSS. JS stream/runtime/browser internals are not
claimed to be controlled by this core.
Each metadata response bounds source bytes to 1 MiB and fixed records to 229,444
bytes, with at most 4096 file records and 16,384 path spans. The JS engine's
string/object overhead is runtime-dependent. Callers may retain arbitrary
numbers of snapshots/chunks; the SDK does not bound that application retention.

## Verification

`zig build test-stream -j1 --fuzz=10000` uses separate binaries for the pure
range validator and piece picker, so each fuzzer has an independent report.
`test-native-abi` fuzzes the extended request decoder. Unit tests cover 16 MiB
clipping, piece boundaries, invalid/overflowing ranges, bitmap publication/reset,
window replacement, resumed pieces, packet truncation and caller buffer limits.

`zig build test-sdk -j1` runs actual Bun and Node processes using the common N-API addon with a local
scripted multi-file peer. It blocks piece 0, prioritizes piece 4, then verifies
that piece 4 can be read while piece 1 remains blocked. It checks metadata and
byte-result ownership, unverified reads, pause/restart, cross-file hash failure
after disk corruption, repair without fetching piece 4 again, complete reads and
stale handles. The same runner executes `sdk/examples/stream.ts` as a Bun
subprocess and compares its stdout with the selected file bytes. The example
handles completion racing with a priority update, polls readiness and follows
ReadableStream pull backpressure.

These are local functional and hostile-input checks. Third-party WebTorrent
interoperability, HTTP serving/range semantics in Tofu, long-running swarm
behavior and reproducible time-to-play/performance comparisons are still pending.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
