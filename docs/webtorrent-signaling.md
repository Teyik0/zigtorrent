# Browser WebTorrent tracker signaling

`create_webtorrent_download` adds an actual WebSocket tracker negotiation to the direct
browser v1 downloader. The implementation is from scratch: Zig encodes and validates the
tracker protocol, and a small JavaScript adapter calls browser WebSocket and WebRTC APIs.
No tracker, peer, WebRTC or JSON package is linked into the SDK or Zig engine.

This factory requires complete v1 metainfo. A separate [v1 magnet factory](browser-magnets.md) now resolves authenticated BEP9 on the same channel. It is one initiating peer connection,
one offer and one tracker per factory call, without reconnect or repeated peer discovery.
The complete-metainfo initiator factory does not resolve magnets or serve uploads itself.
A separate [public v1 seeder](browser-seeding.md) accepts one incoming offer. Browser
v2/hybrid, resume, file selection, range priorities and native WebRTC remain absent. This cannot yet replace Tofu's complete engine.
Private metainfo is rejected before any browser network resource is created. The current
browser catalogue does not preserve the complete authorized tracker list, so accepting an
arbitrary override for a private torrent would be incorrect. Supporting that path requires
preserving and enforcing the authenticated metainfo's allowed tracker set first.

## API and ownership

```ts
import { create_webtorrent_download } from "@zigtorrent/sdk/wasm";

const started = await create_webtorrent_download(binary, {
    torrent,
    tracker_url: application_tracker_url,
    storage,
    timeout_ms: 30_000,
    ice_servers: [],
});
if (started.error) throw started.error;
const finished = await started.data.completion;
if (finished.error) throw finished.error;
```

The handle has the same metadata, completion, snapshot and close interface as
[direct browser downloads](browser-download.md). The factory returns with a connecting
channel; completion includes tracker negotiation, ICE and transfer. Input ownership,
piece borrowing, write acknowledgement, final flush and cancellation use the direct
downloader's contracts. The driver is installed before negotiation starts, so an early
peer handshake is queued while the core is ready rather than lost during setup.

The adapter generates a non-trickle offer after local ICE gathering completes. It sends
one `announce/started` with one offer and applies the matching answer. A reliable ordered
DataChannel carries the BitTorrent wire stream; the tracker does not carry file data.
Incoming offers are validated then ignored in this initial initiator-only implementation.
Because the tracker does not retain offers for future arrivals, a peer joining after the
initial offer will not be discovered by this instance. No broader discovery is claimed.

The tracker URL must be `ws:` or `wss:`, at most 2048 characters, without credentials,
fragment or control characters. Browser TLS validates WSS through the browser trust store;
this does not extend native restricted TLS or grant Zig control over browser PKI.
The recorded reference tests use local WS; WSS with a real certificate has not been tested.
No STUN/TURN service is silently selected. The application may supply up to four
`ice_servers`, each with one to four URL strings (2048 characters each), optional username
and credential (256 characters each), and schemes `stun`, `stuns`, `turn` or `turns`.
Without suitable ICE configuration, cross-NAT connectivity may fail even though local
tests succeed. ICE/STUN/TURN/DTLS/SCTP processing and congestion remain browser services.

The transfer has one overall 1–60000 ms deadline. An open tracker is refreshed according
to its validated interval with `numwant:0`, without generating additional offers. After
successful storage flush, the adapter submits explicit `completed` then `stopped`; close
or failure submits stopped when possible. Counters use verified bytes for remaining data
and received data payload for downloaded bytes. Every counter must fit an exact JSON
integer up to 9007199254740991; larger values fail rather than round silently.

A tracker failure before the DataChannel opens fails the transfer. Once it opens,
tracker loss leaves the established data path active. `snapshot().data.tracker_error`
contains a frozen SDK error independently of the transfer error; direct RTC handles use
null. A completed disk transfer remains successful if a final tracker announcement fails,
and its completion snapshot retains that diagnostic. `close()` always cleans up and may
return an announcement error separately. Browser send/close queues the final frames; the
protocol supplies no acknowledgement of completed/stopped receipt.

## Bounded implementation

`src/tracker/json.zig` parses flat indexed nodes with an explicit stack: 65536 input bytes,
256 tokens and depth16, full syntax, strict number grammar, UTF8/UTF16 validation and
explicit exhaustion. `src/tracker/websocket.zig` validates protocol fields, duplicates,
identities and SDP. Its Workspace is 3152 bytes. SDP is limited to 32768 UTF8 bytes;
failure reasons to256. Binary identities contain exactly20 codepoints in0..255 and are
encoded as JSON `\u00xx`, preserving every byte including NUL and non-ASCII.

The separate signal ABI has65536 input,65536 output and32768 decoded bytes plus the
3152-byte Workspace and fixed identities. Results are invalidated on error. The JS wrapper
uses `TextEncoder.encodeInto` and immediately decodes borrowed results into owned strings
before any await. There is no JavaScript protocol JSON parser/stringifier in production.
The shared WASM instance still has initial=max16MiB, without imports or memory growth;
the signal workspace is additional fixed storage inside that same instance.

The JS tracker adapter owns one65536-byte encoding scratch, one WebSocket, one
RTCPeerConnection, one DataChannel, one deadline timer and one refresh timer, with at most
256 tracker messages per instance. It rejects a WebSocket submission if the encoded frame
plus bufferedAmount exceeds65536. There is no application queue of pending answers.
Browser-internal WebSocket message allocation occurs before the JS callback and is not
bounded by this application check. RTC, JS engine, transport and caller storage memory
remain separate from the fixed Zig budget; no process RSS bound is claimed.

## Sources and verification

The wire behavior was studied from MIT-licensed
[bittorrent-tracker v11.2.3](https://github.com/webtorrent/bittorrent-tracker/tree/33fbbc5b9d529650884b1a836dbe1948b56d66a4),
particularly its client websocket tracker, server and parse-websocket code. This is protocol
interoperability work, without importing those implementation modules into production.
Native RTC behavior follows the [WebRTC Recommendation](https://www.w3.org/TR/2025/REC-webrtc-20250313/).

The optional real reference test requires a separately available, pinned official tracker
package; it does not install dependencies or modify that reference:

```sh
zig build test-webtorrent-network -j1 \
  -Dtracker-reference=/absolute/path/to/bittorrent-tracker \
  -Dbrowser=/absolute/path/to/chromium
```

The harness checks package version and four source SHA256 values before importing the
reference server in a separate Node process. `server.js` matches the pinned official tag,
SHA256 `011de1811a1d4136781e297b9bf92eeddc9fdcf2b1b75b7aed236584e2b83522`.
All eight scenarios use real browser RTC, with an independent seeder and generated payload.
They cover99019 exact bytes, identities shared between tracker and BitTorrent handshake,
periodic announce before a held flush, completed/stopped only after flush, borrowed-write
cancellation, original storage error cause, no-peer timeout, and tracker closure before/after
RTC readiness. A controlled fixture injects wrong-hash, self, stale-offer and incoming-offer
messages before the real matching answer. This injection is distinguished from the
unmodified official server interoperability proof.

Tests count native browser constructors: each SDK transfer creates exactly one PC and one
WebSocket, including hostile-response cases. The independent seeder's resources are counted
separately. Raw client announcements distinguish explicit stopped from the reference
server's synthetic cleanup event. Temporary browser profiles, reference children and local
servers have bounded shutdown and are reaped on both success and failure.

## Historical WebTorrent client interoperability

A separate optional test uses the original Tofu reference client, WebTorrent3.0.21,
as the actual browser seeder rather than an independent wire fixture:

```sh
zig build test-webtorrent-client-network -j1 \
  -Dtracker-reference=/absolute/path/to/bittorrent-tracker \
  -Dwebtorrent-reference=/absolute/path/to/webtorrent/dist/webtorrent.min.js \
  -Dbrowser=/absolute/path/to/chromium
```

The official npm archive is
[webtorrent-3.0.21.tgz](https://registry.npmjs.org/webtorrent/-/webtorrent-3.0.21.tgz),
1630778bytes, SHA256`0d4457087237cd9fed0bd5b6db9c0b85e91b4fe037d4c5b007f4066bee595950`.
Its registry integrity is
`sha512-PFgLphma0dsUWmbWrZ016Cja+j+3D3DXuhk09A5u9qVAzH1T4Vj1VZd8j+zb8sDwPv7NA7+qgPtDEN4iFd6wdw==`.
Only the standalone ESM browser bundle and MIT license were extracted to a temporary
reference directory, without installation, scripts, node_modules or project dependencies.
The harness validates the222929-byte bundle SHA256
`db4dca98cd135c732eeffdede3cf5f8febd0585a0eba4dc4d1effa1b901f4c3d` and1101-byte license SHA256
`821ea8b64b4994190b94bd629bbd897ba39cd25f7fb9747b70eec61f73dee44a`.

The reference seeds a single payload.bin file with32768-byte pieces, using its own
generated v1 metainfo (infohash`ecb0556d96887b2e85536d591530b7bbcaed7d13`). Both announce and
announceList are explicitly local, DHT/LSD/uTP are disabled, rtcConfig.iceServers is empty,
and getAnnounceOpts supplies numwant0 so the reference waits for the SDK's single offer.
seedOutgoingConnections stays enabled: disabling it also rejects the incoming offered peer
in this client version. A local-only CSP and wrappers around real native constructors
reject nonlocal WebSocket targets and any unexpected ICE server.

The transfer passes99019 exact bytes and four pieces, a held flush with periodic tracker
refresh, completed/stopped after flush, and idempotent close/client.destroy cleanup.
WebTorrent's Wire.uploaded payload counter is99019; its torrent.uploaded wire counter is
99194 because handshake/control traffic is included. These different semantics are
reported separately, not compared as identical payload counters. Two PC/two WS resources
(one per client) and the SDK's single created DataChannel are closed.

This historical case proves complete-metainfo v1 download against the pinned client.
Separate [BTIH/BEP9 magnet](browser-magnets.md) and [public v1 seeding](browser-seeding.md)
reference tests now cover those API paths. General WebTorrent feature parity, WAN/NAT
combinations, WSS and performance gains remain unproved.

## Verified milestone artifacts

After the private-torrent admission guard, fmt and native build pass, all1025Debug tests
and704ReleaseSafe unit tests pass. The combined SDK/reference build graph passes41/41steps:
108Bun tests,6Node tests,22native network runner combinations,13direct RTC scenarios,
8tracker scenarios and the full reference-client transfer. Typechecking covers333files
and68isolated consumer fixtures; lint covers121files. JSON and tracker reply fuzzing
complete10316 and10283runs without crashes, respectively. Instrumentation reports154/21943
and173/22449points across the native test binaries, not module line coverage.

| Artifact | SHA256 |
| --- | --- |
| WASM with signaling/private guard | `ebbb26009dac60f1facfde590b76d4e5d5883a7827fbb7064edb4940048fa7f6` |
| Browser SDK bundle | `727312b87db34f78129b8240a61c124ea69f4a6ba74a1bb76374c40e7d436169` |
| Zig JSON source | `5843e0711835bc78b64afa2d42fb4c98bdd32c4de1d87d29b576f5323b82a14d` |
| Zig tracker source | `30ddf03bed918a39ac916b32c0f282d895fa7c58c2a30a7bddf1db6b87e44397` |

The optional reference directories are external inputs. Reproduction must obtain the
matching sources/artifacts and keep the license beside the bundle as in the npm archive;
the tests fail on absence or hash mismatch rather than skip silently. Nothing is published.
