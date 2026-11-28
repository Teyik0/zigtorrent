# Browser v1 magnets and BEP9

`create_webtorrent_magnet_download` resolves a BTIH magnet, authenticates its raw info
dictionary and downloads v1 data on the same WebRTC DataChannel. It reuses the
[WebTorrent tracker](webtorrent-signaling.md) and [direct download](browser-download.md)
paths. No second peer connection or BitTorrent handshake is used after metadata recovery.

```ts
import { create_webtorrent_magnet_download } from "@zigtorrent/sdk/wasm";

const controller = new AbortController();
const started = await create_webtorrent_magnet_download(binary, {
    magnet,
    tracker_url: application_tracker_url,
    signal: controller.signal,
    timeout_ms: 30_000,
    async create_storage(metadata) {
        return await application_storage_for(metadata);
    },
});
if (started.error) throw started.error;
const finished = await started.data.completion;
if (finished.error) throw finished.error;
```

The factory returns the usual BrowserDownload handle after authenticated metadata and
storage preparation succeed. Its `metadata` is already deeply frozen and JS-owned.
`create_storage` is not called for unverified, private, hybrid, unsupported or over-capacity
catalogues. It receives validated metadata before any file data is requested or written.
The application prepares its offset mapping, quotas and path confinement, then returns
the same BrowserStorage write/flush interface as direct downloads. It owns that store's
resources and cleanup; the SDK does not invent browser filesystem durability or close APIs.

`AbortSignal` permits cancellation before the handle is returned, including while
create_storage is pending. Cancellation resolves the factory with Canceled without waiting
for that application Promise. The late callback is acknowledged only to release the core
borrow; no requests, writes or flush restart. Metadata passed to the callback remains
valid and immutable. The application must also clean up a store it returns after cancellation.
Once the handle exists, close or the same signal cancels it. Compilation remains a startup
browser operation outside the network/storage deadline; abort is checked before and after it.

## Explicit scope

Magnet text is limited to65536 UTF8 bytes and256 parameters. The existing Zig URI parser
accepts BTIH hex or base32, including matching duplicate identifiers. This path admits only
`xt` BTIH, `dn` and `tr`. `dn` is informational and never replaces the authenticated name.
`tr` is informational here: the explicit tracker_url option selects the one WS/WSS tracker;
no embedded URL is contacted automatically. Unknown parameters and unsupported peer/source
paths fail with UnsupportedMagnetParameter, rather than silently imply support.
`so` fails with SelectedFilesUnsupported. BTMH-only, dual/hybrid identities and v2 metadata
are explicitly rejected; private metadata is rejected after authentication, before storage
or file-data requests. The tracker/BEP9 exchange necessarily precedes learning that flag.
There is no browser DHT, PEX, local discovery, webseed, automatic tracker fallback, resume,
seeding, selection or streaming-priority implementation in this path yet.

The initial tracker announce omits `left` while total payload length is unknown. The
official WebSocket tracker treats an absent value as unknown rather than a completed seed.
The implementation sends neither a made-up byte count nor JSON null (which that server
converts to zero). Once the catalogue is admitted, updates use actual total-minus-verified
bytes and received data payload. Metadata traffic is excluded from these payload counters.
completed remains forbidden before final data writes and storage flush are acknowledged.

## Portable state and memory

`peer/metadata_machine.zig` reuses extension.State and the existing metadata codec/assembler.
It sends one BEP9 request at a time, at most64blocks for a1MiB dictionary, advertises local
ut_metadata ID1 and uses the current remote ID for outgoing requests. Additive remapping,
disable, conflicting sizes, rejection, unsolicited or conflicting responses, backward clocks,
expiration and4096-frame exhaustion are explicit. Raw info is published only after SHA1
authentication and canonical dictionary validation. Incoming metadata requests are rejected
through one bounded response slot before authentication.

The browser session uses one raw frame receiver for metadata and data. Before the catalogue,
it retains a bounded bitfield/HAVE inventory and choke state, then validates its length,
padding and indices against the authenticated layout. A concatenated feed stops exactly
after the final metadata frame. Remaining bytes stay queued until metadata preparation ACK;
the transfer then continues from saved peer state without another handshake.

Input frames, early availability, metadata receipt flags and small post-admission parser
nodes live outside the scratch region reused for data pieces. Large parsing nodes share
scratch only during startup/metadata. This prevents parsing from overwriting a pending
frame or verified piece. Cancellation retains the metadata borrow until the correct late
ACK. The separate signal codec and metadata codec have independent fixed workspaces.

Current Workspace is4326464bytes on native arm64 and wasm32; Session is656bytes native,
528bytes wasm32. Browser ABI byte arrays add99928bytes, for a4426920-byte wasm32 component
sum excluding small globals/padding and the separate inspector/signal workspaces. The
module's actual initial and maximum memory remain16MiB with a1MiB stack. JS queues, promises,
owned catalogues, transport internals and caller storage remain separately bounded or
application/browser-owned as documented in the direct and signaling APIs.

## Reproduce

```sh
zig build test-metadata-machine test-browser-download test-browser-tracker
zig build test-webtorrent-magnet-network -j1 \
  -Dtracker-reference=/absolute/path/to/bittorrent-tracker \
  -Dwebtorrent-reference=/absolute/path/to/webtorrent/dist/webtorrent.min.js \
  -Dbrowser=/absolute/path/to/chromium
```

The browser reference uses official WebTorrent3.0.21 and tracker11.2.3 pinned in the
signaling document. The SDK receives only a BTIH magnet; no torrentFile is passed to it.
Two real contexts pass: BEP9 followed by99019 exact data bytes/four pieces and held
storage/flush gates, then AbortSignal during storage preparation with a stable late callback
and zero data writes. One SDK PC/WS/DC and one reference PC/WS are used per context.
The raw tracker request really omits initial left and later emits exact counters.
WebTorrent reports99019 uploaded payload bytes and99461 wire bytes in this magnet case;
the difference is reported rather than confused with payload throughput.

The complete-metainfo test remains green. Zig tests also cover multi-block info with more
than700nodes, early availability, concatenation, malformed frames, corruption/rejection,
private/v2 admission, exhaustion, cancellation and empty-data EOF while metadata is borrowed.
Fuzzing and seeded mutation cover both complete-metainfo and hash-only initialization.
These are correctness results, not a speed advantage or full browser-engine parity.

The final milestone passes1047Debug tests,726ReleaseSafe unit tests and43/43combined
SDK/reference steps (112Bun/6Node,22native network runner combinations,13directRTC,
8tracker,1complete-reference-client and2magnet-reference scenarios). Typecheck336files
plus68isolated consumer fixtures and lint124files pass. Final real fuzz campaigns run
5070metadata-machine,5107browser-session and5126tracker-reply inputs without crashes;
coverage380/22790,749/23174 and180/22796 describes whole native instrumented test binaries,
not module line coverage. The browser session also runs10000deterministic mutations.

Milestone SHA256: WASM`ed68050e0bef0aad994433805c803fcb2ad05d880bed8e7545376b39f0aba8f6`,
browser bundle`5f4759cc8b57c9b6e73df111424a4ee70ef2d74c183e383935081d2968d9fee7`,
metadata machine`d74fc1724c4b898390c75ce1b39469e5bf907a45c0ac5604679164bbc83a42ab`.
