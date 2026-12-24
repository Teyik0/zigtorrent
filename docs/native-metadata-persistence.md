# Native metadata export and v1 import

Verified on November3,2026, macOS arm64 with Zig0.17.0, Bun1.4.4 and Node24.4.0.
The complete SDK graph passes89/89steps, including201Bun unit tests,6Node tests
and eight real persistence scenarios. Debug and ReleaseSafe pass1419unit tests
each. This checkpoint does not complete the project or establish Tofu readiness.

## Contract

Native Engine.export_torrent(handle) returns Promise<Result<Uint8Array<ArrayBuffer>>>.
The byte array belongs to the caller and survives other commands, pause, removal
and engine close. It is available after authenticated metadata, independently of
data completion. The SDK does not write or fsync a metadata file for the caller.
Applications must persist the bytes atomically and durably according to their own
storage contract; saved metadata does not certify that downloaded data was flushed.

V1 export builds a canonical .torrent envelope containing the original info bytes
without reencoding them, plus known tracker URLs and tiers. It is not a byte copy
of the original outer metainfo file: unknown outside-info fields are not retained.
V2/hybrid export uses the authenticated existing bundle and preserves its layers.
Hydrated v2/hybrid bundles do not necessarily retain the discovery URI's tracker
catalogue; reconstructing that catalogue is part of the remaining v2 import work.
The older metadata(handle) projection may still have an empty announce field on
info-only paths; the exported .torrent is the retained tracker representation.

Native start accepts torrent?:Uint8Array alongside its existing magnet and other
options. This admission supports pure v1 only. It verifies the BTIH synchronously
before launching the worker, touching output files or sending network requests.
V2/hybrid admission through this new parameter is explicitly unsupported; the
existing start_v2(torrent,...) API remains separate.

The supplied catalogue is the authorized tracker set for private metainfo. Private
DHT, explicit peer sources and tracker substitutions are rejected before transfer.
Trackers outside info are not cryptographically authenticated by the BTIH; their
authorization comes from the document supplied by the application. Public sources
can combine the supplied catalogue with supported magnet discovery parameters.

Cached metadata is usable for finite and dynamic downloads, including a fresh
process and a fully local selected target with no peer source. Resume still rehashes
disk and sidecar data; no persisted verified bitmap is trusted. Applications retain
file-priority policy separately, and handles/reservations/fences are process-local.

After metadata becomes available, an application can obtain the document with:

```ts
const exported = await engine.export_torrent(handle);
if (exported.error !== null) throw exported.error;
const torrent = exported.data;
```

After durably saving those bytes and restarting, the same application can use:

```ts
const resumed = await engine.start({
    magnet,
    torrent,
    output_path,
    resume_existing: true,
    dynamic_selection: true,
});
if (resumed.error !== null) throw resumed.error;
```

The magnet must contain the matching v1 BTIH. Discovery sources are optional only
when the selected data is already present and passes rehash; repairing missing
bytes still needs a usable peer or discovery source. A metadata document alone
does not contain payload data. The tests cover this example's command shape under
both native backends, including a second process without the original source.

## Bounds and ownership

Raw info remains limited to1,048,576bytes. The largest canonical v1 envelope is
1,083,881bytes: info plus64URLs in64tiers, at most32,768URL bytes in total. The metadata client
workspace stores only info in its existing bytes array; the imported path, which
never runs BEP9, reuses its32,774-byte frame for at most32,768URL bytes. The Slot
keeps a small flat catalogue. No full-envelope buffer is added per transfer.

The outside dictionary is traversed iteratively with fixed limits. Each value
reuses caller-supplied Bencode nodes, preserving the info node budget instead of
spending it on the envelope. Maximum subtree depth is64, plus one explicit outer
dictionary level, giving65. Sorted keys, duplicates and exact input termination
remain validated. Raw info is copied and parsed into stable workspace storage;
borrowed URI/catalogue strings are not reparsed concurrently while workers use them.

Opcode30 uses a strict40-byte ZTE1 request, zero reserved words and the existing
session/handle positions. ZTT1 output has24bytes: magic, session, handle, format,
payload length and zero reserved word, then the .torrent bytes. Format0 means v1,
format1 the existing native v2/hybrid bundle. Maximum export payload is1,083,881.

Opcode31 has a72-byte request header: the existing operation/handle/timeouts/flags/
URI length/path length/session prefix, followed by torrent/listen/bootstrap/root
lengths, seed-peer and seed-tracker timeouts, then two zero reserved words. Payload
order is URI,torrent,path,listen,bootstrap,root. Flags resume1,uTP2,dynamic4,auto8
are explicit; without auto-seed its listen length and seed timeouts are zero.
Maximum request is1,169,889bytes, up from1,069,512. This grows each bridge's eight
input slots and must be measured separately from the Engine reservation.

The macOS arm64 audit measures Engine31,459,648bytes, up1,792bytes from the
global-availability checkpoint. Each native bridge reserves19,716,864bytes,
up803,008bytes, with eight slots. This is reserved native structure memory,
not process RSS, JavaScript heap usage or browser transport allocation. The
32-exchange audit balances64task leases, peaks at24slots and leaves none held;
it does not establish the peak of two complete simultaneous downloads.

On the JS side, an encoded request is at most1,169,889bytes and one exported
owned result at most1,083,881bytes. The actor admits seven ordinary commands plus
one close command; a submitted native input is copied synchronously before the
caller can detach it. Encoding allocates a JS request before queue admission,
and decoded results belong to callers. Consequently the queue bound is not a
JavaScript heap bound: retained results, concurrent callers, GC and runtime
internals need an application-level budget. No browser transport budget is
claimed by this native-only feature.

Cached downloads with an incoming listener prepare tracker announcements in one
bounded concurrent task so a closed tracker cannot prevent local scan, flush and
listening. That task is joined before stopping tracker work or reusing discovery.
Its announcement-only request asks for zero peers and ignores unsolicited peers,
preserving the slice used by the downloader. Other replay/discovery paths keep
prior semantics. A primary data error wins; a late fatal preparation error wins
over cancellation, while retryable network errors do not invalidate good data.
The source-based peak becomes24workers when both slots prepare concurrently;
transient overlap and a real two-download peak still need measurement.

## Regression findings

Keeping authenticated metadata across a finite pause changes the resumed tracker
session: the initial left field now contains the known total instead of the
unknown-magnet sentinel1. The tracker test checks the first session's sentinel
and the resumed session's exact24-byte fixture separately, plus exactly one BEP9
request across both sessions. Production accounting retains the known total.
This follows the left semantics in [BEP3](https://www.bittorrent.org/beps/bep_0003.html)
and the [BEP15 packet layout](https://www.bittorrent.org/beps/bep_0015.html).

The resumed DHT fixture must also track data-session identities separately from
metadata-acquisition identities: the second session has a fresh peer identity,
but uses cached authenticated metadata and makes no second BEP9 request.

The full SDK graph also exposed a real publication race: metadata could become
visible before the dynamic stream controller was initialized. A deterministic
test reaches metadata publication, fails before storage opens and then admits a
reservation; the old order returned StreamNotReady. V1 initialization now enables
streams before publishing metadata. Corresponding direct-v2 and v2/hybrid paths
pass two additional deterministic Debug/ReleaseSafe tests. This does not promise
readable data before
verification and the required physical flush.

An independent SDK review found that an overridden torrent.byteLength getter could
corrupt import payload offsets after intrinsic validation. Serialization now uses
the captured intrinsic length; a test supplies hostile byteLength/buffer/byteOffset
getters and verifies none is invoked. No extra payload copy is introduced.

## Verification and reproducible evidence

Required format and the default4/4build pass. The default native19/19graph runs
1804/1809tests successfully, with four optional-reference tests skipped and one
unavailable127.0.0.2alias test skipped. With both reference paths configured,
the19/19graph executes381/382integration cases and six swarm cases, retaining
the already verified1419units and two simulation cases from cache. Only the
host-alias skip remains; all four independent-reference tests execute.

SDK89/89 includes the complete existing TCP/uTP regression graph and fixed
libtorrent2.1.2.0 reference clients. The eight new persistence cases run under
Bun and Node on IPv4 loopback: hostile admission, TCP offline restart, TCP
data-only static download/dynamic repair, and uTP offline restart. Each offline
case uses distinct processes, stops the origin, rehashes retained files/sidecars,
reports zero newly written bytes and serves an incoming peer after flush.
Data-only repair covers corrupt and truncated data without BEP9.

Types436+69 and lint224 pass. The final envelope fuzz campaign completes10053runs,
40unique,114/34535linked regions(0.33%), with21target tests:17named tests and four
import tests. Generated input is bounded to2048bytes/128nodes; full-size limits
are separate deterministic tests. This is not whole-engine fuzz coverage.

The Linux x86_64-musl CLI/addon cross-build passes7/7. All program and section
extents in the three ELF files validate, including identical CLI aliases. Linux
execution is not tested. Browser JS and WASM match the prior checkpoint hashes;
browser RTC is not rerun for this native-only feature.

The source manifest and normalized archive pin512files. All19artifact hashes,
tool versions, memory audit and91archived logs were verified against the frozen
tree. Failed graphs and test-only expectation mistakes remain in the log archive.
No native guard or network timeout was weakened. Evidence:

- [Source manifest](verification/2026-11-03-metadata-persistence-source.sha256)
  and [source archive](verification/2026-11-03-metadata-persistence-source.tar.gz).
- [Exact checks and limitations](verification/2026-11-03-metadata-persistence-checks.json),
  [artifacts](verification/2026-11-03-metadata-persistence-artifacts.json),
  [tools](verification/2026-11-03-metadata-persistence-toolchain.json)
  and [Linux ELF validation](verification/2026-11-03-metadata-persistence-linux-elf.json).
- [Memory audit](verification/2026-11-03-metadata-persistence-io-audit.json)
  and [logs, including failures](verification/2026-11-03-metadata-persistence-logs.tar.gz).

A separately preserved macOS arm64 package remains at
`.zig-cache/checkpoints/metadata-persistence-macos-arm64/sdk`, with its original
native artifact, all five JS bundles, WASM and runtime source/type files. Both
automatic Bun and Node factories still open and close successfully from that
package. The [frozen-path mapping](verification/2026-11-03-metadata-persistence-frozen-macos.json)
relates these independent copies to the recorded artifact hashes while the live
SDK advances to the next milestone.

No Tofu file is modified and no integration-ready notification is sent.
At this frozen v1 checkpoint, native WebRTC, full browser Engine parity,
generic v2 metainfo admission, wider
capacity, v2 data-path PEX, actual Tofu migration and fair final comparisons remain
open. No performance gain is claimed. Metadata does not persist a trusted bitmap;
restart still rehashes data. A real two-download worker/transient peak remains
unmeasured, and HTTPS still requires an explicit trust root.

The subsequent [v2/hybrid persistence checkpoint](native-v2-metadata-persistence.md)
is now verified separately. It is not included in this older frozen source
archive or its counts and artifacts.

Targeted commands are available independently of the complete SDK graph:

```sh
zig build sdk
zig build test-metadata-persistence-sdk -j1
zig build test-torrent-envelope --fuzz=10000 -j1
zig build audit-io -j1
```

The SDK process test starts local TCP/uTP endpoints and requires loopback access.
It uses no public tracker or public DHT server. Its process restart is graceful;
neither a forced power loss nor filesystem durability after such a loss is tested.
