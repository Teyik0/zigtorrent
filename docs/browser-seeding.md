# Verified browser v1 seeding

`create_webtorrent_seed` serves an existing public v1 torrent through a WebTorrent
WebSocket tracker and a browser WebRTC DataChannel. Zig parses the metainfo and wire
protocol, serves BEP9 metadata, verifies source pieces and schedules bounded uploads.
JavaScript supplies asynchronous reads and browser networking. No WebTorrent, tracker,
WebRTC or JSON dependency is linked into the SDK.

The supported scope is complete v1 metainfo, including multiple files, one tracker and
one peer for the entire instance lifetime. This is a separate API from the native Engine
and from [browser downloads](browser-download.md) and [magnets](browser-magnets.md).
It does not provide persistent multi-peer seeding, v2/hybrids or Tofu integration.

## API and source ownership

```ts
import { create_webtorrent_seed } from "@zigtorrent/sdk/wasm";

const binary = await (await fetch("/zigtorrent.wasm")).arrayBuffer();
const controller = new AbortController();
const started = await create_webtorrent_seed(binary, {
    torrent,
    tracker_url: application_tracker_url,
    timeout_ms: 30_000,
    ice_servers: [],
    signal: controller.signal,
    storage: {
        async read(offset_bytes, destination) {
            await source.read_into(offset_bytes, destination);
        },
    },
});
if (started.error) throw started.error;
const seed = started.data;
```

`source.read_into` represents the application's reader. The only required storage method is
`read(offset_bytes: bigint, destination: Uint8Array<ArrayBuffer>): Promise<void>`.
Offsets address the concatenation of files in metainfo order; empty files consume no bytes.
The reader must fill the entire destination before resolving. It must not retain or change
that borrowed WASM view after its Promise settles. Only one read is outstanding at a time.
The application owns file handles, path confinement, permissions and reader cleanup.
This read-only API does not call write, flush or an application close method.

The factory copies accepted metainfo and peer identity, validates public v1 admission,
and verifies every source piece before creating a WebSocket or peer connection. It then
submits the tracker registration and waits for a valid announce response before returning.
`signal` can cancel during this preparation, before a handle exists. The default overall
deadline is 30000 ms, with an admitted range of 1–60000 ms. WASM compilation is startup
work; the core deadline starts at initialization, and abort is checked around compilation.

The returned handle exposes deeply frozen, JavaScript-owned `metadata`,
`snapshot(): Result<BrowserSeedSnapshot>`, `completion: Promise<Result<BrowserSeedSnapshot>>`
and `close(): Promise<Result<void>>`. Results report errors instead of rejecting.
The snapshot contains:

| Field | Meaning |
| --- | --- |
| `phase` | `verifying`, `waiting`, `seeding`, `closed` or `failed` |
| `total_bytes`, `verified_bytes` | Bigint payload size and bytes verified during startup |
| `uploaded_bytes` | Bigint data payload accepted by transport acknowledgement; headers and BEP9 excluded |
| `piece_count` | Full v1 catalogue piece count |
| `peers_connected` | Current open peer count, zero or one |
| `close_reason` | `none`, `peer_closed` or `canceled` |
| `error`, `tracker_error` | Separate typed transfer and tracker diagnostics, or null |

A peer finishing its file does not finish the seeder. Normal peer EOF resolves completion
successfully with `phase: "closed"` and `close_reason: "peer_closed"`. User close or abort
resolves unfinished completion with `Canceled`. Close is idempotent, cleans up networking
and normally returns success; a failed final tracker submission can be reported separately.
The application should check each Result and retain responsibility for its reader.

Cancellation does not wait for a pending application read. Its destination remains stable
until that read eventually settles, including after close returns. The late acknowledgement
retires the borrow without restarting uploads or replacing the original cancellation/error.
An application that never settles its read keeps that borrow alive; bound this separately.

## Integrity, signaling and EOF

Startup verification reads all pieces and compares SHA1 before any presence is published.
The one-piece cache is invalidated after startup. Each cache miss reads and verifies the
entire piece before a single requested block is sent; a mismatch fails with `HashMismatch`.
A cached verified piece can serve further blocks without another source read. The reader
must support full-piece reads, including the shorter final piece, up to 1 MiB.

The seeder is a tracker responder. It announces `started` with known `left: 0`, no offers,
then answers the first matching remote offer after local non-trickle ICE gathering. The
Zig codec correlates the infohash, peer and offer identity. One reliable ordered DataChannel
is accepted; later offers do not create additional connections. Periodic updates and a
best-effort explicit `stopped` carry payload `uploaded`, `downloaded: 0` and `left: 0`.
A seed never emits `completed`. Final send/close submission is not an acknowledgement of
tracker receipt. Tracker loss before the channel opens fails startup; after it opens,
the data path may continue with `tracker_error` retained separately.

`tracker_url` is required and must pass the same WS/WSS bounds as
[download signaling](webtorrent-signaling.md). ICE servers default to an empty list;
up to four servers with four URLs each can be supplied explicitly. No public STUN/TURN
or tracker is selected automatically. The actual reference tests use local WS and local
host candidates; WSS and cross-NAT/TURN combinations are not proved by those tests.

WebTorrent 3.0.21 sends extension hello, metadata request, interested, then bitfield
(message IDs `20,20,2,5`). The browser seeder permits one validated delayed bitfield only
after negotiated BEP9 exchange and before HAVE/request/piece/cancel traffic. Duplicate,
malformed or later bitfields still fail. The shared native peer ordering rule is unchanged.
This explicit compatibility rule is not a complete BEP3 or BEP9 compliance claim.

On channel EOF, queued SDK ingress is drained through Zig before `end_input` checks the
handshake and incremental framer. A complete queued keepalive can close normally; a
partial frame still fails with `TruncatedFrame`, even during a pending source read.
Draining does not wait for or mutate the read borrow and cannot restart data output.
Helium reports WebTorrent's normal close as SCTP user-initiated abort before the close
event. Only `RTCErrorEvent` with `errorDetail: "sctp-failure"` and cause code 12 enters
this same EOF validation path; other RTC errors retain their cause and fail. Cause 12 is
defined in [RFC 9260 section 3.3.10.12](https://www.rfc-editor.org/rfc/rfc9260.html#section-3.3.10.12).

## Separate budgets

| Boundary | Bound and ownership |
| --- | --- |
| WASM module | Initial and maximum 16 MiB, no growth, no host imports; shared fixed address space for included browser/inspection components |
| Seed core | One torrent, one peer total, 1 MiB metainfo, 64 files, 4096 path components, 65536 pieces, 1 MiB piece, eight queued upload requests |
| Wire/work | 16 KiB data blocks, 65536-byte ABI feed, bounded framer, 8388608 accepted frames per session |
| Metadata service | Borrowed authenticated info dictionary; directional BEP9 IDs and four responses per metadata block quota |
| JS adapter | One metainfo copy, 20-byte peer ID, bounded owned catalogue, at most 32 ingress chunks/262144 bytes, one pending read, 64 normal pump turns and 36 EOF drain turns |
| Signaling | One WS/PC/DC; JSON 65536 bytes, 256 tokens, depth 16, SDP 32768 bytes, 256 tracker messages, 65536-byte WS submission budget |
| Browser transport | DataChannel high/low submission thresholds 262144/65536 bytes; browser ICE/DTLS/SCTP/congestion and internal allocations remain browser-owned |
| Application | Reader, filesystem handles, source buffers, JS objects and concurrent factory count require an application budget |

The wasm32 seed `Workspace` is 4285448 bytes and its `Session` is 408 bytes.
The seed ABI input/identity/catalogue arrays add 99928 bytes: the component sum is
4385784 bytes, excluding small globals and alignment. It is not total WASM use or process
RSS. The module also contains other bounded components. Each factory instantiates its
own fixed 16 MiB module; there is no aggregate instance or browser process memory cap.
The core allocates no heap memory after initialization. This does not control JavaScript,
JIT, garbage collection, browser networking or the official reference client's memory.

## Reproduction and measured test scope

```sh
zig build test-browser-seed
zig build test-webtorrent-seed-network -j1 \
    -Dbrowser=/Applications/Helium.app/Contents/MacOS/Helium \
    -Dtracker-reference=/absolute/path/to/bittorrent-tracker \
    -Dwebtorrent-reference=/absolute/path/to/package/dist/webtorrent.min.js
```

The opt-in target builds the shipped SDK/WASM and runs four fresh browser contexts through
`sdk/tests/browser_webtorrent_seed_{network,page}.ts`. `--case=transfer`,
`corrupt-startup`, `corrupt-ready` or `cancel-read` selects one case when invoking the Bun
runner directly. Missing reference inputs or SHA/version mismatch fail explicitly.
The pinned MIT WebTorrent 3.0.21 bundle and tracker 11.2.3, source hashes, license and
isolated Helium settings are described in [the reference setup](webtorrent-signaling.md).
Nothing is installed into the SDK or Tofu. Local-only CSP and native constructor checks
reject public WebSocket targets and nonempty ICE server configurations in these tests.

The WebTorrent downloader receives only a BTIH magnet and obtains BEP9 from the SDK.
It requests one offer initially and zero on later announcements, avoiding a new reference
peer connection on each interval despite `maxConns: 1`. A test-owned bounded chunk store
implements get/put/close/destroy without filesystem or package dependencies. After done,
four `file.arrayBuffer()` results are recombined and checked byte-for-byte and through
browser SHA1 against independently generated fixture data. The 99019-byte payload SHA1 is
`1a3a520d81d0dacc50370e93791f74bb80d87727`.

| Real scenario | Verified result |
| --- | --- |
| Transfer and held read | Four source verification reads before networking, four cold piece reads during upload, eight reads total; zero payload before read ACK, periodic seed status, 99019 exact uploaded bytes, four files including an empty file, same BEP9/data connection, client completion keeps seed alive, graceful peer EOF and stopped |
| Corrupt startup | HashMismatch on first source read, no WS/PC created |
| Corrupt source after ready | First byte of every piece changed before the first cold read; HashMismatch after five total reads, zero payload and destination writes |
| Cancel during borrowed read | Canceled within one second without waiting for reader; view stable through late ACK, five total reads, zero payload and no restarted reads |

The reference may request the 715-byte final piece first even with sequential strategy.
Corrupting every piece in the third scenario makes the zero-output assertion independent
of that ordering. Validating only a corrupt first piece would permit an earlier valid
final-piece upload and would test a different property. All real cases enforce two native
PCs/two WS resources across both clients, one DataChannel, and bounded cleanup/reaping.

The recorded milestone passed 1069 Debug tests, 748 ReleaseSafe unit tests and the combined
SDK graph's 45/45 steps: 120 Bun tests, six Node tests, 22 native runner combinations,
13 direct RTC, eight tracker, one complete-client, two magnet-client and four seed-client
scenarios. The real probe reports 16777216 memory bytes and rejects `memory.grow(1)`.
The targeted fuzz build passes6/6steps and28tests:19seed core/ABI and9responder tests.
Seeding regressions include queued partial EOF and pending-read closure; two permanent
JS regressions cover the corresponding queue drain. Fuzz campaigns completed
9981 seed runs/49 unique runs and 5169 responder runs/169 unique runs without crashes.
Instrumentation reached 1032/23420 and 300/23161 points in the respective whole native
instrumented binaries; these are not module line-coverage percentages.

| Milestone artifact | SHA256 |
| --- | --- |
| WASM | `936e6a5b0baa6e3fe3706d3eb5aea688d2b1e801d9cf259118ef5cd33e91e032` |
| Browser bundle | `300c2e4da2165aabc554aae3bf485bcfe443d6500c0515a36162a44b0915f261` |

These correctness tests do not establish performance gains, general WebTorrent parity,
Tofu migration, WAN interoperability, browser v2/private torrents, automatic download-to-seed
transition, resume, DHT/PEX, tracker fallback, repeated discovery or persistent multi-peer
seeding. The application chooses and budgets a durable source store separately.
