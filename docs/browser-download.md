# Browser WASM download

The browser adapter exposes a direct v1 download through an already negotiated, reliable,
ordered `RTCDataChannel`. It uses the same Zig request/assembly machine as the explicit native
TCP downloader. JavaScript supplies browser transport, a monotonic clock and asynchronous
storage; it does not parse peer messages or verify pieces.

This is a deliberately narrower API than the native Engine. The direct API does not itself supply
seeding, v2/hybrid transfer, pause/resume,
file selection, streaming priorities or verified reads. It cannot yet replace Tofu's engine.
The separate [WebTorrent tracker factory](webtorrent-signaling.md) supplies bounded signaling and ICE negotiation; [v1 browser magnets](browser-magnets.md) add authenticated BEP9 on the same channel. An independent RTC peer test is not a claim of complete WebTorrent interoperability.

## Build and API

`zig build sdk` builds the native addon, the fixed-memory WASM artifact and the browser bundle.
The package subpath `@zigtorrent/sdk/wasm` selects `sdk/dist/browser.js` under the `browser`
export condition. For a direct browser module import, serve that bundle and
`zig-out/lib/zigtorrent.wasm` from the application's origin.

```ts
import { create_wasm_download } from "@zigtorrent/sdk/wasm";

const binary = await (await fetch("/zigtorrent.wasm")).arrayBuffer();
const started = await create_wasm_download(binary, {
    torrent,
    channel,
    timeout_ms: 30_000,
    storage: {
        async write(offset_bytes, bytes) {
            await destination.write(offset_bytes, bytes);
        },
        async flush() {
            await destination.flush();
        },
    },
});
if (started.error) throw started.error;
const finished = await started.data.completion;
if (finished.error) throw finished.error;
```

`torrent` is complete v1 metainfo and `channel` belongs exclusively to this download. The
application negotiates it first with `RTCPeerConnection`; connecting channels are accepted.
Storage offsets address the concatenation of files in metadata order, including empty files.
The application must map these offsets to its storage and preserve the validated catalogue.
The SDK provides no default durable browser store and opens no filesystem paths itself.

`metadata` and `snapshot()` results own their JavaScript values and are frozen. Counters are
bigints. `completion` resolves a `Result` rather than rejecting. `close()` is idempotent,
cancels unfinished work and closes the owned channel. Success requires every SHA-1-verified
piece to be acknowledged by storage and the final `flush()` Promise to resolve successfully.
Durability is only as strong as the supplied store's actual flush implementation.

## Ownership, deadlines and backpressure

The source and peer ID are validated and copied once before asynchronous compilation.
Shared and detached source buffers are rejected. A store receives a borrowed view of Zig
memory, with no intermediate JavaScript piece copy. It must finish reading that view before
its returned Promise settles and must not retain it afterward. Only one store operation runs
at a time. Cancellation, failure and timeout do not overwrite a pending borrowed piece; its
late acknowledgement releases the borrow without restarting the transfer. Cancellation does
not roll back writes already performed by application storage.

Outgoing views are acknowledged after `RTCDataChannel.send()` synchronously snapshots them.
The adapter stops submitting data at `bufferedAmount >= 262144`, waking on
`bufferedamountlow` with threshold 65536 or the bounded timer. SCTP congestion and retransmission
remain browser responsibilities. Incoming application queues are bounded to 262144 bytes and
32 nonempty messages; overflow fails explicitly with `InputTooLarge`. This cannot bound the
browser's own internal message queue. A pump processes at most 64 steps before yielding.

The timeout is an overall transfer deadline, including storage and flush, from Zig session
initialization; it is not an idle timeout. Accepted values are 1–60000 ms. Compilation is
outside that deadline. Timer delivery can be delayed by browser scheduling or a blocked event
loop. Peer request expiration is separate and bounded by the shared Zig machine.

EOF before complete piece integrity fails with `EndOfStream`. If the peer closes after the
last piece was verified, a pending final write remains borrowed until its acknowledgement;
the core then requests flush without sending an unnecessary final HAVE. A queued final HAVE
can also be retired on EOF. Neither path skips storage or flush confirmation. Catalogue
totals remain available in failed/cancelled snapshots alongside the retained byte counters.

## Separate memory budgets

| Boundary | Bound and ownership |
| --- | --- |
| WASM linear memory | Initial and maximum 16 MiB; no growth; 1 MiB stack; inspector and browser globals share this fixed address space. |
| Browser Zig session | One torrent, one peer, source 1 MiB, 64 files, 4096 path components, 65536 pieces, piece 1 MiB, eight pending requests. Parsing nodes and transfer buffers reuse one scratch region. No heap allocation after initialization. |
| Wire input / work | 65536-byte feed buffer; bounded frame receiver; at most 8388608 accepted messages per session. |
| JS adapter | One source copy, 20-byte peer ID, owned metadata objects bounded by catalogue capacities, at most 32 queued message references / 262144 payload bytes, one pending storage Promise. JS engine object overhead is not numerically controlled. |
| Browser transport | Submission thresholds above; ICE/DTLS/SCTP/JIT/internal networking allocations are outside Zig's control. |
| Application storage | Supplied by caller; its allocations, copies, durability and cancellation behavior require a separate budget. |

Each factory call instantiates a separate 16 MiB module. The application must bound the number
of instances; the SDK does not impose an aggregate process memory cap.

Target-specific `@sizeOf` measurements give a 4326464-byte Workspace and 99928 bytes of
ABI byte arrays on both wasm32 and native arm64. Session state is 528 bytes on wasm32.
The wasm32 component sum is 4426920 bytes, excluding small global control
fields and alignment; it is not the module's total linear-memory use or process RSS.

## Reproducible verification

`zig build test-browser-download test-download-machine` checks portable state transitions,
fragmentation, malicious inputs, resource limits, borrow acknowledgement and failed I/O.
The modules are also reached by `zig build test`.

`zig build test-browser-network -Dbrowser=/absolute/path/to/chromium` builds the shipped SDK
and WASM before launching a headless browser with a temporary profile. The harness uses an
independent local RTC peer and SHA-1 fixture generator, real SDP/ICE/DataChannels, and actual
WASM. It has explicit process deadlines and cleanup. No public STUN server is required.
This optional target requires a preinstalled compatible browser; it does not install one.
It runs the memory/transport probe before the full transfer suite.

Helium 0.20.2.1 / Chromium 156.0.8078.73 is the local reference. Its
[WebRTC default policy patch](https://github.com/imputnet/helium/blob/main/patches/helium/core/webrtc-default-handling-policy.patch)
sets `default_public_interface_only`, which supplies no host candidate in this local setup.
The harness changes `webrtc.ip_handling_policy` to `default` only inside its temporary test
profile. It does not modify the user's browser profile or contact a public ICE service.

The final reference run passes 13 scenarios: complete multi-file data, corrupt piece,
oversized frame, suspended write, suspended flush, failed write, failed flush, deadline,
immediate cancellation, cancellation with a borrowed write, cancellation after a committed
piece, EOF during the final write, and premature transport close. Write/flush failure causes
retain their original JavaScript identity. The probe verifies zero WASM imports, a real
four-byte RTC exchange, exactly 16777216 memory bytes and rejection of `memory.grow(1)`.

Helium may reload its initial test document once. Each page obtains a run token; events and
the final report must belong to the current token. The final report contains all 13 cases
from one context, and the outer 60-second deadline is not reset by reloads. Abandoned-context
events are not combined with a later suite. Temporary profiles, browser processes and the
local server are closed and reaped on success or failure.

Direct-download milestone SHA-256 values (before the additional signaling exports):

| Artifact | SHA-256 |
| --- | --- |
| Helium executable | `2c72df9b2129c137762c05fbedbcf59d37ecdefda1e6fe7ded6670a05ef70ec4` |
| Generated torrent | `4cd52ed32174b2fafd50bbf90a69c8c32725aabc680cc68f59bccad7e25abc9e` |
| Generated payload, 99019 bytes | `d4b0b63c95ac97f1030859236afe776ba39451931ff84be900f9c800748a9f39` |
| WASM | `bfd3bfd3a0ee38a3928ff1935fb258d9b7305ec66b756eccece563e614e74d0b` |
| Browser bundle | `4f788e5498723a4191b862d9e760c2dc8ff1ddfc72f71f7d9c20d9208fd8a202` |

These identify the local correctness run, not a comparative performance baseline. The
native shared machine also completes a real fuzz campaign with 15320 runs and no crash;
the browser framing/state campaign completes 10020 runs and retains 13 corpus files.
Reported instrumentation coverage is 610/22260 and 449/22039 points respectively across
the native test binaries, not a percentage of source-line coverage for these modules.

No throughput, CPU, peak-memory or time-to-play improvement is claimed by these correctness
tests. Frozen WebTorrent/native-reference comparative benchmarks remain separate work.
