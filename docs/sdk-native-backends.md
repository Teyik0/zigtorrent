# Native SDK backends

The single `@zigtorrent/sdk` package selects Bun FFI under Bun and Node-API under
Node. Explicit entry points are `@zigtorrent/sdk/bun`, `/node` and `/wasm`.
`zig build sdk` builds and packages the native addon, WASM inspector and JavaScript
bundles. The native artifact exports both Node-API and the direct C ABI; Bun loads
`sdk/native/zigtorrent.node` using `dlopen`, without calling Node-API.

The inspector passes unshared `Uint8Array` inputs through Bun's paired `buffer`
and `buffer_length` arguments. Empty inputs use a separate native entry point.
It borrows the `ZT01` output with `toArrayBuffer`, copies error text with `CString`,
and finishes decoding into owned immutable JavaScript values before releasing
the native workspace. Shared, detached and oversized inputs are rejected.
Reentrant inspection while that lease is held returns `EngineBusy`.

Engine methods keep the same `Promise<Result<T>>` interface on both runtimes.
The Bun actor copies submitted request bytes into one of eight fixed native slots
before returning to JavaScript. A prewarmed worker executes commands and copies
the native response into its leased result slot. JavaScript borrows that result
only during decoding. Seven ordinary submissions are allowed, reserving one slot
for close; saturation returns `QueueFull`. Thus engine requests have bounded
native copies; the inspector avoids an intermediate result copy.

The JavaScript adapter polls every1ms only while commands or cleanup are pending.
Only the native worker performs engine shutdown. A successful close resolves
after cleanup and result release. Session identities protect engines opened by
another backend. Low-level C ABI users must release borrowed workspaces before
shutdown; Bun retains its library/token while release or abort returns `EngineBusy`.
Node environment teardown cannot report cleanup errors: a held raw ABI lease can
leave its engine open, and the raw caller remains responsible for releasing and
closing that session. Teardown never closes an unowned replacement session.

Core, bindings and transport reservations are separate. Each backend reserves
eight request/result slots; Bun's payload arrays total19,583,464bytes, plus its
slot metadata, fixed task pool and `Io.Threaded` state. Each complete native bridge
measures19,716,864bytes in the current macOS aarch64 audit. The worker's requested
stack is256KiB. Node-API retains its own independent slots. `zig build audit-io`
reports both native bridge sizes. These are reserved structure sizes, not RSS;
JavaScript objects, JIT/GC, runtime internals and browser allocations are separate.
Both bridge globals are present in the unified native artifact. Selecting Bun or
Node changes the active command path; it does not remove the other reservation
from that artifact's native address space.
The increase accompanies the larger bounded metadata-import request; its
[checkpoint verification and limitations](native-metadata-persistence.md) are recorded separately.

Targeted verification used Bun1.4.4 and Node24.4.0 on macOS aarch64. Inspector
parity, malformed buffers, native queue exhaustion, cross-backend ownership,
shutdown, stale generations, retained raw leases and the Node bundle are tested.
Network regressions and the exact final artifact checks are recorded in
[progress](progress.md). No FFI performance improvement is claimed without a
reproducible comparison.

Reference: [official Bun FFI documentation](https://bun.com/docs/runtime/ffi).

Public sdk/types declarations are maintained manually. Source/public parity and
consumer checks in bun run check guard their correspondence; the bundle build
does not emit declarations. The [global-availability API](native-global-availability.md)
uses the same generic actor/Node command path, preserving native lease ownership.
