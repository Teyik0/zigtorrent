# Native global availability

The shared Bun FFI / Node-API SDK now exposes availability(handle), independently
of the selected-download counters in snapshot(handle). Twelve real TCP/uTP SDK
cases pass across Bun/Node and v1/v2/hybrid magnets. Native Debug/ReleaseSafe units
pass1,397/1,397; the full native graph passes1,786/1,787 with one unavailable
host-alias skip. The final SDK graph passes16/16 steps with187Bun units,6Node units and12network
cases. The audit and Linux cross-build also pass within the scopes below.

## API and scope

```ts
const result = await engine.availability(handle);
if (result.error !== null) throw new Error(result.error.message);
const current = result.data;
console.log(current.verified_bytes, current.total_bytes);
```

The result contains format(v1 or v2_native), piece_count, total_bytes(bigint),
verified_piece_count, verified_bytes(bigint), piece_bits and storage_ready.
It is an outer frozen object with a caller-owned mutable Uint8Array<ArrayBuffer>.
Changing that array does not change the engine or any later result. It remains
valid after other commands, pause, removal and engine close. MetadataNotReady is
explicit; invalid sessions/handles are rejected.

Bits use MSB order, one bit per global piece, with unused low tail bits zero.
Both verified counters are computed exclusively from the returned bitmap copy and
authenticated metadata geometry. V1 uses its linear piece layout; v2_native uses
per-file piece_start and piece_count, including hybrids handled through the native
v2 layout. V2 totals exclude virtual hybrid padding and count each real file tail
at its actual length. Empty files contribute no pieces. SDK indices remain real
file indices. Existing ZTS6 counters keep their prior meanings; in particular,
controlled-v2 transfer progress can describe the selected target rather than the
whole torrent. This operation does not silently change those fields.

This is an observation of cached verification state, loaded atomically per byte.
It does not rehash disk on every call, provide a single transactional instant across
all bytes, promise a global generation, or establish that data is durably flushed.
Storage_ready means current storage access has been published; it is distinct from
application readiness and from a generation's durable completion. Use file-policy
completion and read fences for flush guarantees, and verified read APIs for data.

Tofu already polls its native backend every100ms. Its adapter can compare successive
bitmaps, derive grouped piece changes, and use snapshot payload-counter deltas for
download/upload notifications, with only one poll request in flight. No new native
event-history ring or worker is necessary for that contract. Adapting Tofu remains
its migration owner's work; no Tofu file is changed here.

## Bounds and implementation

Opcode29 uses the existing40-byte ZTE1 request. Its six reserved words are zero;
the session stays at offset36. ZTA1 responses have a48-byte little-endian header
and at most8192bitmap bytes, maximum8240bytes. Header fields are magic, session,
handle, format, piece_count, bitmap_length, verified_piece_count, flags(bit0
storage_ready), total_bytes and verified_bytes. All other flags are rejected.
The codec validates lengths, tail padding, popcount, UInt64 bounds and the relations
between empty/full counts and bytes. Native output after error is invalidated.

The response borrows State.output already reserved by the bindings, and JS copies
the bitmap before releasing its native lease. No permanent Engine/State field,
large workspace, queue, worker or production dependency was added. Core traversal
is O(files+pieces), bounded by65536pieces; the pure v2 helper accepts at most4096
metadata files, while Engine admission retains its narrower existing file limit.
Overlapping output/Engine/Live/metadata buffers and malformed geometry fail explicitly.
The existing peer-availability rarest-first module is preserved: the new module is
src/session/local_availability.zig, exported as local_availability.

## Verification

The real matrix covers TCP/uTP ×v1/v2/hybrid, empty/partial selection, a one-byte
reservation at a file tail, priority changes, offline resume with per-run written
bytes zero, global counters against an independent fixture-data oracle, exact MSB
padding, and owned-result lifetime after calls/remove/close. Its uTPv2 fixture uses
one seed and one download slot; it does not prove two simultaneous downloads.

Targeted native15/15 Debug and15/15 ReleaseSafe include geometry, maximum65536
pieces, empty files, aliases, short buffers, sessions/handles and result invalidation.
The pure model checks256deterministic cases. The dedicated fuzz campaign executes
10,038runs/38unique, covering105/32,861regions of the linked instrumented binary
(0.32%); it is a v1 bitmap/count/retention model with at most256pieces per generated
case, not whole-engine coverage. The target reports11tests, including imported
anonymous tests; there are seven named local-availability cases.

Genuine red evidence first rejects opcode29 on the old addon. Subsequent real
admission caught SDK defaults writing nonzero reserved timeouts; the encoder was
fixed without relaxing native validation, and a unit now checks every reserved word.
The first network runner incorrectly used reservation-relative read offsets;
only that test was corrected to file offsets. Public declarations are maintained
manually in this repository; their parity checks caught and verified the new API
addition. SDK codec tests are explicitly included in test-sdk-unit.

Native WebRTC, full browser Engine parity, v1 metadata export/import across
processes, wider transfer capacity, detailed peer statistics and actual Tofu
migration remain separate open work. No performance gain or complete Tofu
replacement is claimed by these observations.


## Reproduction and pinned evidence

[504-file source manifest](verification/2026-11-03-global-availability-source.sha256),
SHA256`279a7ba850ea663f15e9248b59e7d16d16e8d670d0257f907aabf3d847acb2be`;
[normalized source archive](verification/2026-11-03-global-availability-source.tar.gz),
1,394,085bytes, SHA256
`ed7f4f2b047d2947b3da9f33cd9842ea03b316f8737a314592919e6decaa897d`.
Members and the live source tree were verified against the manifest. Documentation
is excluded so later progress notes cannot alter the preserved code checkpoint.

[Exact checks](verification/2026-11-03-global-availability-checks.json),
[23 preserved logs](verification/2026-11-03-global-availability-logs.tar.gz),
[17 artifact hashes](verification/2026-11-03-global-availability-artifacts.json),
[toolchain fingerprints](verification/2026-11-03-global-availability-toolchain.json)
and [memory fields](verification/2026-11-03-global-availability-io-audit.json)
accompany the checkpoint.

The first full native graph executes1,786/1,787 tests. After adding the codec to the
explicit SDK unit list, the required native graph passes19/19 again:387/388 tests
execute, while1,397units and2simulation tests are cached from identical production
sources. The one skip is the unavailable127.0.0.2 alias. Do not count cached tests
as newly executed tests. Debug/ReleaseSafe units are1,397 each.

The final SDK unit/network graph passes16/16:187Bun tests across24files,6Node tests,
and12availability cases. An earlier graph omitted the new codec from its explicit
unit list; it ran178old units plus the12new network cases. The wiring was corrected
and rerun. Source type checks430files, declaration-consumer checks69files and
lint218files pass. The entire historical SDK network graph was last run at the
separate DHT checkpoint (85/85), before this localized additive API.

The audit passes3/3. Engine31,457,856bytes, bridges18,913,856bytes each,24workers,
32task slots and6,291,456requested stack bytes remain unchanged. Snapshot48bytes
is a temporary value; its caller-provided bitmap reuses the existing ABI output.
The32-exchange audit has64balanced leases, peak24including startup, zero held and
zero denied. These are structural budgets and task leases, not RSS or proof about
all allocators in every workload. JS-owned results and browser/runtime internals
remain outside the core reservation.

Reproduce sequentially on macOS arm64 with Zig0.17.0, Bun1.4.4 and Node24.4.0:

```sh
zig fmt --check build.zig src bench/io_runtime/main.zig
zig build -j1 --summary all
zig build test -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1 --summary all
zig build test-unit -Doptimize=ReleaseSafe -j1 --summary all
zig build test-sdk-unit test-availability-sdk -j1 --summary all
zig build test-local-availability --fuzz=10000 -j1 --summary all
zig build audit-io -j1
cd sdk
bun run check
bun run lint
```

Linux x86_64-musl CLI/addon cross-build passes7/7 in the retained prefix
.zig-cache/checkpoints/global-availability-linux-x86_64, using isolated local/global
caches and --cache-poison=poisoned. ELF architecture, complete program/section file
extents, alias equality and hashes were checked. The artifacts were not executed.
Browser/WASM bytes and the independent reference helpers remain unchanged; browser
RTC was not rerun. Native byte reproducibility across build paths is not proven.
No Tofu integration-ready signal or performance claim is issued.
