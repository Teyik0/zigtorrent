# @zigtorrent/sdk

BitTorrent engine written in Zig, with a typed API for Bun and Node.js.

```sh
bun add @zigtorrent/sdk
npm install @zigtorrent/sdk
```

```ts
import { create_engine } from "@zigtorrent/sdk";

const { data: engine, error } = await create_engine();
if (error) {
    throw new Error(error.code);
}
const { data: handle, error: start_error } = await engine.start({
    magnet: "magnet:?xt=urn:btih:...",
    output_path: "/absolute/path/to/output",
});
if (start_error) {
    throw new Error(start_error.code);
}
const { data: snapshot } = await engine.snapshot(handle);
console.log(snapshot?.state, snapshot?.verified_bytes, snapshot?.total_bytes);
await engine.close();
```

Every call returns `{ data, error }` instead of throwing. The full download loop is in
[examples/download.ts](examples/download.ts). The package includes the native addon for
macOS, Linux and Windows on x64, and macOS and Linux on arm64. CI tests macOS arm64,
Linux x64 and Windows x64 with Bun 1.4.5 and Node.js 24. The API can change before 1.0.

One typed package selects direct `bun:ffi` on Bun and Node-API on Node.js.
Explicit entry points are `@zigtorrent/sdk/bun`, `@zigtorrent/sdk/node` and
`@zigtorrent/sdk/wasm`. Browser WASM uses its own network/storage adapters and
a narrower API; see [the capability matrix](../docs/bep-matrix.md).

Runtime selection and memory ownership are documented in
[native backends](../docs/sdk-native-backends.md). Native v1 downloads can also
opt into [dynamic file priorities](../docs/native-dynamic-selection.md). The same
generation API is tested for [native v2/hybrid downloads](../docs/native-v2-dynamic-selection.md).
Native dynamic downloads also support independent `reserve_range` readers and
per-reader flush tickets through both backends; see
[API, budgets and tested transports](../docs/native-stream-reservations.md).
Static selections can also continue into incoming seeding on the same handle;
[partial-seeding tests and limitations](../docs/native-partial-seeding.md) include
an independent libtorrent2.1.2.0 client over TCP/uTP. Mutable selection and streaming reservations can also coexist with incoming
seeding through `dynamic_selection: true` and `seed_after_download: {}`; see
[verified cases, budgets and remaining limits](../docs/native-dynamic-seeding.md).
An explicit DHT bootstrap now also publishes that listener; see
[publication tests and privacy/platform limits](../docs/native-dynamic-seeding-dht.md).

Native `availability(handle)` exposes a caller-owned global bitmap and exact
`bigint` counters, independently of selected completion. See
[verified API, bounds and flush distinction](../docs/native-global-availability.md).

Native `export_torrent(handle)` returns owned metainfo bytes. `start({magnet,
torrent,...})` accepts matching v1/v2/hybrid metadata for rehash and repair in a
new process without repeating BEP9. See [v1 examples](../docs/native-metadata-persistence.md)
and [complete v2/hybrid layers, process tests and limits](../docs/native-v2-metadata-persistence.md).
`start_v2` retains its separate direct-peer contract.

Native `create_torrent({path, piece_length_bytes?, comment?, created_by?, trackers?,
private_torrent?})` returns owned v1 metainfo for an absolute regular file or a
directory. Hashing uses one task from the warmed pool; other Engine commands
remain available and `close()` cancels the job. One creation may be outstanding;
another returns `CreationBusy`. Tracker strings become ordered tiers, at most 64
(see [tracker limits](#tracker-limits)). The
source is read-only, paths are sorted, symbolic links are rejected and changed
files fail validation. The64-file/1024-directory/depth64 limits and smaller
native metadata admission bound still apply. See
[creation API, lifecycle and evidence](../docs/native-creation-sdk.md).

Native `start` and `start_v2` accept `defer_storage: true` to expose metadata before
opening output files. After validating paths, call `admit_storage(handle)`.
Pause/resume preserves the permission; removal cancels a pending admission.
See [storage admission](../docs/native-storage-admission.md).

Native `rate_limits()` and `set_rate_limits(limits)` read or replace global
payload limits. Pass a torrent handle as the final argument for its local limits:
`rate_limits(handle)` and `set_rate_limits(limits, handle)`. Explicit handle0
is invalid in the SDK. Both `download_limit_bytes_s` and `upload_limit_bytes_s`
are required; values are-1 for unlimited,0 for blocked, or positive bytes/second
up to2147483647. A partial product setting must be merged with the other desired
direction before calling the setter.

Global and local budgets both apply, with a bounded burst of one second or16KiB,
whichever is larger. Metadata and control traffic are outside payload limits.
Limits persist across pause/resume. Reusing a removed slot resets local limits.
To block a new download before its first payload request, set global limits
before start, or use deferred storage admission and set local limits before
`admit_storage(handle)`. Already requested or transmitted bytes cannot be retracted.
See [control tests and qualification boundaries](../docs/native-transfer-rates.md).

Native Bun/Node factories admit the public roots embedded in the addon at startup.
Their result exposes `tls_trust` admission counts, bundle hash and per-root rejection
diagnostics. Explicit `tls_root_der` replaces
the default trust set. Neither OS roots nor `NODE_EXTRA_CA_CERTS` are inherited.
See [default trust and validation boundaries](../docs/native-default-tls-trust.md).
The current worktree accepts concatenated DER certificates, with a262144-byte total and256-root limit.
Each certificate remains limited to16384 bytes; see
[store bounds, tests and artifact boundaries](../docs/native-tls-store-capacity.md).
The older sealed SDK package contains the single-root implementation.
Supported certificate profiles, public-chain tests and remaining trust-store
work are tracked in [public TLS trust](../docs/native-public-tls-trust.md).

Native `reannounce(handle)` queues a grouped tracker/DHT publisher refresh and returns a snapshot.
Observe tracker and DHT counters/errors for its result. The call requires an active publisher.
Registered downloads forward newly returned contacts to their existing workers.
Read-only DHT forcing still requires separate support.
See [manual tracker control](../docs/native-tracker-reannounce.md).

Native `connect_peer(handle, address)` queues a numeric endpoint in an active download.
Contacts survive metadata resolution and pause/resume. Seed initiation and peer-slot
recycling remain separate; see [live download peers](../docs/native-live-peers.md).

Native `lsd_start()` starts local multicast discovery for known public torrents
using interfaces captured during Engine startup on macOS. Selection requires an
active multicast interface and excludes loopback and point-to-point links; it
keeps one IPv4 and one preferred link-local IPv6 address per interface. Enumeration
uses fixed64KiB/128-link/16-network storage and performs no background rescan.
Other platforms return `LsdInterfaceEnumerationUnsupported` for automatic selection;
explicit interfaces remain available on the native macOS/Linux socket backend.

`lsd_start({interfaces, enabled?})` supplies an explicit list instead. Supply each
assigned numeric address with port0 and its
`prefix_bits`; IPv6 also requires the OS `interface_index`. For example, an IPv4
entry is `{listen_address: "192.0.2.10:0", prefix_bits: 24}` with the example address
replaced by the host's actual interface address. This does not open a BitTorrent
listener: seeding advertises its existing bound port, while receive-only downloads
consume contacts without announcing. Use `keep_discovering: true` when waiting for
late contacts and pass known matching `torrent` metadata to `start`.

`lsd_snapshot()` reports state, active memberships, seven bigint counters and
separate service/send/contact errors. `lsd_stop()` joins the worker and closes its
memberships. Pause/removal retires torrent subscriptions; close stops the service.
Private and unknown metadata are excluded. A listener bound to a specific address
only announces on that address; a wildcard listener announces on eligible interfaces
of its address family. Start with `{enabled: false}`
to disable without opening sockets. The first successful interface list is fixed
for the Engine lifetime. Interface changes, Linux enumeration, Tofu default settings
and proxy integration remain open; see [qualification and limits](../docs/native-lsd-plan.md).

Native `start` and `start_v2` accept optional `keep_discovering: true` to wait for
late peers until the execution deadline. Public source-less magnets can be
admitted by `start`; `start_v2` still requires an initial literal peer. Pause,
resume, remove and close retain their existing lifecycle semantics. The default
is false. See [managed discovery](../docs/native-persistent-discovery.md) for the
qualified scope and remaining discovery limits.

## Native automatic transport

Native `start_v2` accepts `transport: "auto"`: prefer TCP, then try uTP on the same
endpoint after a connectivity failure, including a stall after the handshake.
It retains the original global deadline and peer identity. Explicit `tcp`, `utp`
and omitted choices keep their existing behavior. Auto-seeding uses the initial
TCP listener configuration. Generic `start` now also accepts auto for v1/v2/hybrid
magnets and imported metadata, including metadata/proof fetch and data transfer.
Its final frozen regression is tracked separately from the previously qualified
direct-v2 package. Automatic address-family switching remains separate. See
[generic behavior and validation](../docs/native-generic-transport-fallback.md)
and the [qualified direct-v2 checkpoint](../docs/native-v2-transport-fallback.md).

## Native uTP transport

The native Zig core implements a bounded uTP v1 byte stream over UDP, with explicit
IPv4 v1 download, resume and read-only seeding commands. This is partial BEP29 support,
not a full compliance or performance claim. TCP is not used as a fallback by these commands.

```sh
zig build -j1
zig-out/bin/zigtorrent fetch-utp data.torrent 127.0.0.1:6881 download 30000
zig-out/bin/zigtorrent resume-utp data.torrent 127.0.0.1:6881 download 30000
zig-out/bin/zigtorrent seed-utp data.torrent 127.0.0.1:0 data 30000
```

The seeder prints `listening: 127.0.0.1:<port>` only after authenticating metadata and
verifying the complete source. By default it accepts one peer; an optional
connections-limit now supports two simultaneous peers on the same port. See
[shared-port seeding](utp-multiplexing.md) for limits0..128 and shutdown semantics. Both paths reuse
the existing BitTorrent handshake, piece validation and confined single/multi-file storage.
The seeder also reuses the bounded BEP9 responder. Download success requires all SHA1
checks, disk flush and the bidirectional FIN/ACK exchange; the socket stays open until
the final peer FIN has been acknowledged. Source data is opened read-only.

The deadline is 1..60000 ms, default 30000, anchored inside the session before opening
or verifying data. Checks after verification and sync retain that deadline, including
complete offline resume. Metadata file parsing and workspace allocation in the CLI precede
the session. Filesystem calls are not forcibly preempted; a late return can produce Timeout
even when verified data has already reached disk. Resume reauthenticates existing bytes.
Failed fresh downloads can leave partial output for a later explicit resume.

## Protocol and bounds

`net/utp/packet.zig` validates the 20-byte network-order header, packet type/version,
payload shape and at most 32 extension headers. Unknown extensions are skipped iteratively.
SACK lengths are 4..252 bytes in multiples of 4; duplicate SACK extensions fail explicitly.
Payload and SACK decoding borrow the input. Encoding supports overlapping buffers.

`connection.zig` keeps 256 outgoing and 2048 reordered packets in indexed pools, plus a 2 MiB
application receive ring (512 packets and 512 KiB on Windows, where a session commits its
memory up front). In-order data goes straight to the ring. Packet buffers are taken from a
pool that reuses the ones already touched, so resident memory follows what is in flight.
The advertised window starts at 512 KiB and grows to twice the bytes a path carries in one
minimum round trip, measured over two consecutive round trips, up to the ring size. A slow
or buffered link keeps a small window. A selective ACK covers up to 1984 packets in a STATE
packet and 64 in a DATA packet. The UDP socket asks for a 4 MiB receive buffer; the system
can grant less. Full packets received in order share one ACK per 32 packets or 2 ms; a gap, a
duplicate, a FIN, a short packet or a half-full window is acknowledged at once. Writes accept
a prefix or return zero for backpressure. Outgoing
datagrams remain borrowed until `sent`; mutating operations reject a live borrow. The
machine handles sequence wrap, cumulative ACK/SACK, duplicate suppression, retransmission,
out-of-order FIN, zero/small-window probes and bounded retry exhaustion. Packet work and scans
are bounded by fixed capacities. No dynamic allocation, recursion or pointer graph is used.

SYN selects receive ID c and subsequent initiator traffic usesc+1. The passive peer uses
the inverse IDs. STATE does not consume a sequence number. Lost SYN-ACK with early passive
data preserves the initial passive sequence on retry; early data does not abort a connecting
client. Invalid ACK ranges cannot authenticate SACK entries or discard otherwise valid
received data. Repeated identical SACKs do not repeatedly trigger fast retransmission.

`congestion.zig` estimates RTT/RTO with Karn's retransmission rule, a 500 ms minimum RTO,
exponential timeout backoff and a half-window loss response. It uses a 100 ms delay target,
three recent delay samples and 13 one-minute base-delay buckets, following the inspected
libutp history choice. These differ from the BEP's two-minute baseline description.
Payload emission is capped at 1200 bytes, with a 76800-byte maximum congestion window and
a 10-byte minimum for delay-based control and fast loss. RTO recovery restores one packet.
Below a packet-sized window, a Q32 credit bucket caps a burst at 1200 bytes and refills at
window/RTT. All reliable DATA sizes share the credit: a small packet cannot erase the cost
of a preceding large one. Idle time cannot accumulate an unbounded burst. Credit settles
at the old rate before RTT/window changes, and is charged only after actual send completion.
Normal packet-sized windows retain ordinary in-flight admission; STATE/ACK are not paced.
For constant RTT/window in the subpacket regime, tests check payload <=1200+t*window/RTT,
including mixed sizes. This is a model invariant, not measured congestion fairness.
Production fairness validation, advanced clock-skew compensation and path-MTU discovery
are not implemented. Feedback 0 and legacy INT_MAX mean no delay measurement: RTT is still
updated, but no fictitious zero baseline or congestion gain is inserted. Timestamp 0 also
produces an absent delay reply. Nonzero clock offsets are handled by the relative baseline.
Congestion accounting uses payload bytes rather than full UDP/IP datagram overhead.
Initial RTO is 1 s, bounded above by 60 s, with at most 8 transmissions per packet.
Persist probes require at least 15 s with no data in flight and sufficient congestion
credit. They bypass only the distant receive window; a very small congestion window can
space probes farther apart. Tests check 1200 bytes per 120 s for window10/RTT1s, including
ACKs with zero-window feedback. Probes are not one-byte packets. Fast retransmission runs
once per packet before RTO recovery.

`stream.zig` binds one UDP socket, checks source endpoint and connection ID, and drives
the pure machine with the awake clock. Reads poll at most 25 ms at a time; flushes emit at
most 64 datagrams per turn. The receive scratch has 1501 bytes so an oversized 1500-byte packet
cannot silently become a valid prefix. Truncated/malformed/irrelevant packets are ignored
up to an explicit 1024-packet budget per stream; listener admission is also bounded 1024.
UDP socket/kernel buffers and standard I/O runtime memory are outside the pure-machine
reservation. The adapter cannot make UDP confidential or authenticate the remote endpoint.

After both FIN directions complete, the adapter keeps the same socket/buffers for up to
1.5 s, capped by the original global deadline, to reacknowledge repeated FINs. The grace
deadline is fixed: packets cannot extend it. Both sends and receives are bounded by it;
cancellation is checked each turn and propagated. Expiry or remote reset after `.closed`
ends the optional grace normally; errors before the completed close remain errors. Disk
flush precedes this grace, so CLI return can intentionally wait another 1.5 s. This is
bounded recovery of the tested final-ACK loss, not a general TIME_WAIT guarantee.

Measured macOS aarch64 Debug type sizes. The four connection and stream rows are current and
are address space, touched only as data needs it; the others predate the 2 MiB window:

| Reservation | Bytes | Scope |
| --- | ---: | --- |
| Connection workspace | 5514984 | Reliable send/reorder pools, receive ring and datagram scratch |
| Connection state | 712 | Includes controller, Q32 pacing and one borrowed caller workspace pointer |
| Stream workspace | 5526992 | Connection workspace plus native receive scratch and alignment |
| Stream value | 888 | Socket, shared endpoint handle, deadline, connection and workspace borrow |
| Download workspace | 1473720 | Existing v1 transfer/storage workspace plus transport |
| Seed workspace | 3403208 | Two peer/transport workspaces, shared storage and UDP dispatcher |
| Shared UDP dispatcher | 195616 | Two endpoints, initial SYNs and 64 datagrams per endpoint |
| Native Engine | 31130432 | Includes reserved swarm uTP buffers; SDK supports explicit v1 uTP |

The shared-port seeder increases its structural reservation by 1798368 bytes; the
Stream value grows by 48 bytes relative to the original408-byte single-socket value. These are published capacity costs, not performance gains.

These are fixed Zig type reservations, not measured peak RSS, stack usage, OS buffering
or a claim that every allocation inside the host I/O runtime has been traced. CLI metadata,
file catalogue and initialization nodes are separately allocated during startup. The seeder
borrows the caller's initialization nodes only while constructing the metadata service;
the service retains source bytes, not that parsed tree.

## Reproduction and independent interoperability

```sh
zig build test-utp -j1
zig build test-utp --fuzz=100000 -j1
caffeinate -is zig build test-utp-cli -j1
c++ -std=c++17 -I/opt/homebrew/opt/boost/include \
  tests/integration/utp_reference.cc -o /tmp/zt-utp-reference-drain \
  $(pkg-config --cflags --libs libtorrent-rasterbar)
caffeinate -is zig build test-utp-network \
  -Dutp-reference=/tmp/zt-utp-reference-drain -j1
```

The C++ command describes the tested Homebrew installation. Libtorrent 2.1.2/runtime 2.1.2.0
is an existing independent test reference, not a production dependency or vendored library.
Its fixture disables incoming/outgoing TCP, DHT/LSD/UPnP/NATPMP and trackers. Incoming alerts
confirm the actual uTP socket type. Download-mode success follows `cache_flushed_alert` and bounded uTP disconnect drainage.
No reference installation or Tofu modification is performed by the Zig build.

The original external graph covers 40001 exact bytes in both directions, partial and complete
resume, absent endpoint, a real UDP relay dropping a data packet and duplicating another,
and truncated/wrong-ID/spoofed traffic. The original nine CLI tests cover admission before
file creation, a real silent UDP peer receiving SYN, corrupt source refusal before listening,
and two independent Zig processes transferring after malformed SYNs with clean shutdown.
A relay drops exactly the final ACK and proves retransmitted FIN recovery. Another replays
FIN every 20 ms and proves grace does not keep extending. Native stream tests separately
exercise cancellation during grace and the shorter remaining global deadline.
Those default tests are included in `zig build test`; external-reference tests are explicit.

Portable tests cover ID/sequence rollover, bidirectional data, SACK recovery, invalid ACKs,
backpressure/borrow lifetime, loss exhaustion, zero-window probing, reordered FIN, lost
SYN-ACK and final ACKs after local close. A 300000-byte deterministic simulation introduces
loss, duplicates and reordering while reusing the fixed queues, with a minimum 1 us virtual
delivery delay so valid samples are distinct from absent feedback. A separate 9600-byte
zero-delay/zero-feedback stream remains reliable without inventing congestion growth.
Pacing tests cover constant/mixed sizes, growth/shrink, remote credit, clock extremes,
borrows, probes and absent feedback. Fuzzing exercises hostile
packet decoding and connection transitions. These are functional checks, not a WAN,
congestion fairness, throughput, CPU, peak memory or time-to-play benchmark.

## Remaining platform and integration limits

Native Engine/SDK downloads and seeding support explicit TCP/uTP for v1, v2 and
hybrid torrents, including metadata, trackers/DHT/PEX and IPv4/IPv6 paths in their
documented scopes. Native `start` and `start_v2` additionally support automatic
TCP-to-uTP fallback; the generic source has its own qualification boundary.
Automatic family switching and simultaneous hybrid dual-swarm remain open.
The bounded shared-port uTP listener has separate peer and capacity limits.

Hole punching, MSE, complete TIME_WAIT behavior, arbitrary WAN fairness and
Linux/Windows uTP qualification are not established by these macOS aarch64 tests.
The bounded close grace cannot guarantee arbitrarily late FINs or exhausted
remaining global time. Production Tofu/WebRTC integration remains a separate gate.
Browsers cannot open UDP sockets: their existing WebRTC DataChannel path is separate.

The protocol is implemented independently in Zig from the
[official BEP29](https://www.bittorrent.org/beps/bep_0029.html), with handshake and timing
behavior checked against [official libutp at 2b364cbb0650bdab64a5de2abb4518f9f228ec44](https://github.com/bittorrent/libutp/tree/2b364cbb0650bdab64a5de2abb4518f9f228ec44).
Libutp's [MIT license](https://github.com/bittorrent/libutp/blob/2b364cbb0650bdab64a5de2abb4518f9f228ec44/LICENSE)
was inspected; none of its implementation is vendored or linked. Its dynamic allocations
and pointer collections were not adopted. The external reference is
[libtorrent 2.1.2](https://github.com/arvidn/libtorrent/tree/v2.1.2), under its own license.

### Shared Engine DHT node

`engine.dht_start({ listen_address, listen_address_ip6?, bootstrap?, read_only? })` starts one
shared DHT node per Engine (IPv4 and/or IPv6 listeners with separate BEP32 routing tables).
Every non-private torrent without its own `dht_bootstrap` registers with that node:
downloads started while it listens run `get_peers` lookups through it and may complete without
any tracker; seeds (and downloads once they listen) announce with `announce_peer`, switching to
`seed` when the download completes. `reannounce(handle)` forces an immediate DHT announce.
The torrent's `dht` snapshot reports the shared node's lookups, announces and failures, and
`dht_snapshot()` reports `torrents`, `routing_nodes` (both families) and `bound_address_ip6`.
Private torrents never register. A torrent that passes an explicit `dht_bootstrap` keeps the
older per-torrent lookup path instead. When a tracker-elected external address changes, the
node regenerates its BEP42 node id.

DHT behaviour is configured through libtorrent-named session settings (see below):

| Setting | Default | Meaning |
| --- | --- | --- |
| `enable_dht` | `true` | `false` stops the node; `dht_start` then fails with `DhtDisabled` |
| `dht_bootstrap_nodes` | libtorrent's four routers | `host:port,host:port` list (at most 8) |
| `dht_upload_rate_limit` | `8000` | reply bytes per second, `0` unlimited |
| `dht_max_peers_reply` | `100` | peers per `get_peers` reply |
| `dht_max_torrents` | `256` | stored announce info-hashes (fixed capacity 256) |
| `dht_max_dht_items` | `64` | stored BEP44 items (fixed capacity 64) |
| `dht_block_ratelimit` | `16` | queries per second per source before blocking |
| `dht_read_only` | `false` | BEP43 read-only node |
| `dht_announce_interval` | `900` | seconds between lookups and announces per torrent |

Settings apply on the next `dht_start`. Router names need an explicit
`public_bootstrap.resolver`; without one only IP-literal routers (or `bootstrap`) are queried.
`save_state()` stores the node ids and routing tables under the libtorrent `"dht state"` key
(`node-id`, `nodes`, `node-id6`, `nodes6`); `load_state()` restores them for the next
`dht_start`, which keeps the saved node id. The former `cache_directory` option is removed.

The Engine total above includes the current fixed DHT listener reservation.
Native `dht_start` accepts `read_only: true`, an opt-in
`public_bootstrap: { resolver: "127.0.0.1:53", timeout_ms: 1000 }`, and an
explicit `public_address` endpoint. The resolver is required; public discovery
does not enable implicit DNS. Its DNS deadline must be1..1000ms. Public addresses
must be public unicast and match the listener family. Supplying one is an explicit
configuration decision, not proof that a NAT gateway authenticated the address.
These new options require an addon implementing the matching request fields.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).

The shared-port milestone adds two independent libtorrent paired cases and two
CLI argument cases: the current external/CLI graph passes20/20. Five new default
process scenarios cover concurrent same-ID flows,4MiB staging, isolation, reuse
and resume. Original checkpoint counts above remain historical; see
[shared-port seeding](utp-multiplexing.md).


The shared `Channel` now supplies partial reads and bounded operation deadlines
for the existing native swarm, which accepts an explicit uTP transport without
replacing its scheduler or storage. See [streaming swarm integration](utp-swarm.md)
for the six real UDP cases and the remaining metadata/Engine/SDK boundary.


The [native v1 magnet SDK](native-utp-download.md) now selects uTP through
metadata and the shared swarm. Completed shared-port streams release large slots
using bounded final-ACK records, and interrupted cleanup reserves5ms for RESET
within its original25ms. Direct-stream grace and the original hard global limits
remain unchanged. automatic
transport choice remains outside this milestone. The later [IPv6 uTP](../docs/native-ipv6-utp.md)
checkpoint adds unscoped native IPv6 transfer and seeding.


Native `Engine.start` accepts `transport: "utp"` for IPv4 v1 magnets, covering
metadata and data with the usual selection, prioritization, reads, pause/resume
and disk-flush completion. The default is `"tcp"`. Unknown values return
`InvalidTransport`; Btmh/dual/BTIH hybrid uTP is now supported. v1 `start_seed` and automatic seeding support explicit uTP;
`start_v2` accepts uTP too; see [v2 transport](../docs/native-v2-utp.md). This is a native
peer choice; browser networking remains WebRTC. Bun now selects the direct C ABI
backend through `bun:ffi`; Node selects Node-API. Both share the same Zig engine
and typed asynchronous interface. The C symbols are exported alongside Node-API
inside `native/zigtorrent.node`, loaded directly by Bun with `dlopen`.

The examples retain TCP unless the final transport argument is supplied:

```sh
bun sdk/examples/download.ts "$MAGNET" output "" utp
bun sdk/examples/stream.ts "$MAGNET" output 0 utp > streamed-file
bun sdk/examples/seed.ts example.torrent source 127.0.0.1:0 utp
```

`zig build test-utp-sdk-network -j1` exercises real UDP metadata/data and immediate
pause/resume with default peer timeouts under Bun and Node. This is not a Bun FFI
performance measurement or a claim of complete Tofu replacement readiness.


Persistent native v1 uTP seeding and download-to-seed use the same transport
option. `zig build test-utp-seed-sdk-network -j1` checks concurrent clients,
operation timeouts, lifecycle, counters and tracker/DHT ports under both runtimes.
The optional `test-utp-seed-sdk-reference -Dutp-reference=PATH` verifies upload to
an independent libtorrent uTP-only client. See
[the exact seeding scope and limits](../docs/native-utp-seed.md).


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](../docs/native-v2-utp.md). Earlier checkpoint counts are historical.

Native startup can opt into `create_engine({ transfers_limit: 5 })` (range1..5,
default2); direct Bun/Node factories accept the limit as their second argument.
The candidate reserves fixed storage for five slots and retains24 startup workers.
Paused/completed transfers still occupy slots until removed. This option does
not establish production capacity, unbounded active torrents or lower memory;
see ../docs/native-configured-capacity.md for qualification and remaining work.

Native starts and seeds accept `file_paths: [{ file_index: 0, path: "renamed/video.mkv" }]`.
Use the immutable SDK metadata file order (v2/hybrid excludes virtual padding).
Multifile paths are relative to output/source root; single-file paths are relative
to the original path's parent. The engine copies inputs at admission and preserves
them through pause/resume. Metadata and exported metainfo retain their original
component paths and hash. Persist the local mapping separately, and stop/remove
before applying a journaled physical rename and re-admitting changed mappings.

Mapped v1 multifile sidecars are named by infohash, allowing disjoint mapped
payloads in an existing common parent with resume_existing. Preserve the sidecar
when moving storage. Omitted/empty mapping retains the legacy protocol and names.
The limits remain64 files,65536 mapping bytes,4096 per path and64 components.
See ../docs/native-file-remap-admission.md for ownership, the retained stack-crash
investigation, TCP interoperability and remaining product/Unicode/Inspector gates.
`zig build test-file-paths-sdk -Dfile-paths-reference=PATH -j1` uses an independent
C++ client with virtual padding-aware flush; without it cpp_interop=false and the
same script uses Zig peers. Production Tofu and mapped uTP are not yet qualified.


Native super-seeding is available through `start_seed({ super_seeding: true, ... })`,
`set_super_seeding(handle, enabled)` and `super_seeding(handle)`. These methods
select/query requested mode. Enabling requires fully verified nonempty storage
and a configured seed listener; selected completion alone is insufficient.
Changes renew peer connections while retaining the handle and data. Requested
mode survives pause/resume, and one-piece torrents use normal seeding. The
[current live-mode evidence and remaining qualification](../docs/native-super-seed-live.md)
cover Bun/Node; no production Tofu or browser/WebRTC parity is implied.


### Native Webseed sources

Native Bun/Node `start` with an imported `torrent`, and `start_v2`, accept:

```ts
webseeds: [
    { url: "http://seed.example/f" },
    { url: "http://localhost:8080/f", address: "127.0.0.1:8080" },
]
```

Supply at most 32 sources with URL length at most 2048 UTF-8 bytes. URLs with
credentials, queries or fragments are rejected. `address` is optional. Without it
the Engine routes by the URL host when it connects: with no proxy (or with
`proxy_hostnames: false`) it resolves the host itself; with a proxy and
`proxy_hostnames: true` (the default) it sends the hostname to the proxy for
remote DNS and never resolves locally. A numeric `address` (IPv6 in brackets,
nonzero port) overrides resolution. Every source, explicit or automatic, goes
through the configured proxy using the same policy as the rest of the session.
With `zt_proxy_require` (the default) this fails closed: an unreachable proxy
fails the request with no direct fallback, and when the policy denies webseeds
(`zt_proxy_webseeds: false`) the source stays listed with `resolved: false` and
is never contacted. HTTPS uses the configured TLS trust and verifies the URL
hostname, also through proxy tunnels; do not replace the URL hostname with the
numeric address.

Each source may set `kind: "http_seed"` for a BEP 17 Hoffman-style HTTP seed;
the default `kind: "url_list"` keeps BEP 19 semantics. The Engine also adds
`url-list` and `httpseeds` from imported metainfo, and magnet `ws=` sources, on
every start path (v1, v2 and hybrid). For a magnet without `torrent`, the `ws=`
sources start once metadata arrives. Magnet `xs=`/`as=` (BEP 9) `.torrent` URLs
are fetched over HTTP(S) through the same proxy policy before peer metadata
exchange. The body is bounded by `max_metadata_size` and must match the magnet
`btih`, and its `url-list`/`httpseeds` are adopted. Exact sources currently
apply only to v1 `btih` magnets. Validating the info hash authenticates torrent
identity and layout, not outer-metainfo webseed URLs.

Webseed transfers can start without peer sources. Direct `start_v2` permits
`peer_address: "127.0.0.1:0"` when webseeds are supplied. Sources compose with
`file_paths`; remapping changes local storage, not the HTTP source path. Engine
startup copies URL bytes into the bounded slot catalogue. Integrity failures ban
the source for that transfer, and no piece becomes available before verification
and commit checks succeed. Export/remove/reimport can rehash existing data with
`resume_existing: true` while the HTTP source is offline.

The dedicated `zig build test-webseed-sdk` covers real HTTP-only transfers under
Bun/Node, exact reads, remapping and offline reimport. The first fixture attempts
and their path-assumption failures are retained in the verification records.
It also covers hostname-only sources directly and through a SOCKS5 fixture with
remote DNS, and the fail-closed case with an unreachable proxy. These targeted
checks do not qualify the whole SDK, production Tofu, browser webseeds, public
TLS default trust or hybrid dual-swarm behavior.

### Native DHT data operations

With a listening `dht_start` node, Bun/Node engines expose BEP44/33/51 queries:

```ts
await engine.dht_put_item({ value: bencoded });
await engine.dht_get_item({ target: sha1_hex, mutable: false });
await engine.dht_put_item({ value, signing: { key, signature, seq: 1n, salt } });
await engine.dht_scrape({ info_hash: hex });
await engine.dht_sample_infohashes({ target: hex, queries_max: 16, reset: false });
```

Each call accepts `timeout_ms` (1..60000, default 10000), `query_timeout_ms` and an
optional `bootstrap`. Operations reuse the listener node ID and known contacts, run in
one startup-allocated Engine job, and are serialized per Engine. `dht_put_item` performs
the required lookup itself; mutable values are signed by the caller and verified natively.
Sampling returns only infohashes newly collected by that call; `reset: true` forgets the
bounded crawl history. Closing the Engine cancels a running operation. `sdk/tests/
dht_operations_network.ts` exercises the Bun FFI path against two native `dht-serve` nodes.

Transfer snapshots also report tracker `scrapes`, `scrape_failures` and the latest
`swarm` (`complete`, `incomplete`, `downloaded`) when a tracker scrape succeeded.

### Mutable torrents (BEP46)

```ts
const resolved = await engine.dht_resolve_mutable_torrent({ uri, known: { info_hash, seq } });
const added = await engine.add_magnet(uri, { output_path, resolve: { timeout_ms: 5000 } });
const watch = await engine.watch_mutable_torrent(uri, {
    interval_ms: 300_000,
    on_update: ({ info_hash, seq }) => replace_download(info_hash, seq),
});
watch.data?.stop();
```

`dht_resolve_mutable_torrent` sends only the `xs=urn:btpk:` key and `s` salt (at most
1000 bytes) to native code, verifies the BEP44 signature and returns
`{ update: "changed" | "republished" | "unchanged", info_hash, seq }` relative to `known`.
`add_magnet` resolves magnets that carry `xs=urn:btpk:` and no `xt`, rebuilds
`magnet:?xt=urn:btih:<hex>` keeping `tr`, `tr.N`, `dn`, `x.pe` and `ws`, then calls
`start`; it returns `{ handle, snapshot, magnet, mutable }` (`mutable` is `null` for
classic magnets). `watch_mutable_torrent` polls every `interval_ms` (1000..86400000),
calls `on_update` only for `changed` (the first poll reports the current hash when no
`known` is given), reports failures through `on_error` and stops on `EngineClosed`.

```ts
const publisher = await engine.publish_mutable_torrent({
    seed, salt: new TextEncoder().encode("channel"), info_hash, interval_ms: 1_800_000,
});
const link = publisher.data?.uri;
await publisher.data?.update(next_info_hash);
publisher.data?.stop();
```

`publish_mutable_torrent` publishes an owned mutable torrent: the app passes its 32-byte
ed25519 `seed` and optional `salt`; native code derives the key, signs the BEP46 value and
stores it, taking `seq` as one more than the item already on the DHT (CAS on that `seq`).
The result carries `uri` (`magnet:?xs=urn:btpk:<key>&s=<salt>`), `key`, `info_hash`, `seq`
and the put counters. `update(info_hash)` publishes `seq + 1` with CAS on the current `seq`
(`DhtItemCasMismatch` when another writer got there first), `republish()` re-puts the
current item, and a timer re-puts it every `interval_ms` (default 30 minutes) until `stop()`,
which also zeroes the SDK's copy of the seed. `dht_publish_mutable_torrent` is the one-shot
form and accepts an explicit `seq` and `cas`.

### Torrent update feeds (BEP39) and RSS (BEP36)

```ts
const { url, request_url, info_hash } = (await engine.torrent_update_url(torrent)).data;
const outcome = await engine.evaluate_torrent_update(torrent, body, { status: 200 });
const feed = (await engine.parse_rss_feed(rss_bytes)).data;
const interval = torrent_update_poll_interval_ms({ ttl_sec: feed?.ttl_sec ?? undefined });
```

These are stateless native engine operations (80..82) that need an open Engine but no
transfer. Inputs are capped at 1 MiB (an originator certificate at 16 KiB). The SDK does
not fetch URLs: fetch `request_url` yourself and pass the HTTP status and body.
`evaluate_torrent_update` returns `no_update` for non-200 responses, `unchanged` for the
same info hash, or `update` with `automatic` (true only when the current torrent's
`originator` certificate signed the replacement), `signer` and `next_update_url`.
`torrent_update_poll_interval_ms` clamps to 60 s..7 days (default 1 hour).
`parse_rss_feed` returns `{ title, ttl_sec, items, items_total, items_skipped }`; each item
has `title`, `guid`, `link`, `enclosure_url`, `media_url`, `magnet_uri`, `file_name`,
`torrent_link`, `link_source`, `info_hash` and optional byte sizes. At most 4096 items are
parsed; items that do not fit the native output buffer are dropped from `items`
(`items_total - items.length`).

## Native session settings, encryption, proxies, SSL and I2P

`engine.session_settings()`, `engine.apply_settings(partial)`, `engine.save_state()` and
`engine.load_state(bytes)` mirror libtorrent `session::save_state`/`load_state`. The state is a
bencoded `{"settings": {...}}` dictionary using libtorrent setting names where they exist
(`out_enc_policy`, `in_enc_policy`, `allowed_enc_level`, `prefer_rc4`, `proxy_type`,
`proxy_hostname`, `proxy_port`, `proxy_username`, `proxy_password`, `proxy_hostnames`,
`proxy_peer_connections`, `proxy_tracker_connections`, `i2p_hostname`, `i2p_port`,
`allow_i2p_mixed`, `i2p_{inbound,outbound}_{quantity,length}`, `ssl_listen`, `active_checking`,
`enable_natpmp`, `enable_upnp`, `enable_dht` and the `dht_*` settings listed above;
`save_state()` also carries `"dht state"`) and `zt_proxy_{webseeds,dht,udp_associate,require}`,
`zt_enable_pcp` and `zt_port_mapping_ipv6` for zigtorrent-only policy. Unknown keys are
ignored; malformed values fail with `InvalidSessionState`. Defaults match libtorrent 2.x: MSE/PE
`enabled`/`enabled`/`both`, `prefer_rc4: false`, `ssl_listen: 4433`, `active_checking: 1`.

Encryption and the proxy apply to transfers started afterwards (v1, v2 and hybrid magnets,
metadata and v2 hash-layer fetches, incoming listener `in_enc_policy`, tracker HTTP/UDP). A proxy
with `zt_proxy_require` (default `true`) fails closed with `ProxyExposureDenied` before the
incoming TCP listener, DHT, LSD, NAT-PMP/port mapping, uTP transfers, DHT bootstrap or seeding
start, and refuses to be enabled while one of those is running. Proxy hostnames must be IP
literals or `localhost`; changing the proxy while transfers exist fails with `EngineBusy`.

`engine.set_ssl_certificate(handle, certificate_pem, private_key_pem)` registers the user
certificate for a v1 torrent whose info dictionary has `ssl-cert`; it starts the TLS peer
listener on `ssl_listen` (requires `listen_tcp`) and later announces carry `ssl_port`.
`connect_peer` on such a torrent dials through mutual TLS. Keys must be PKCS#8 Ed25519.

I2P uses the SAM bridge from `i2p_hostname`/`i2p_port`. `engine.i2p_start(nickname)` opens a SAM
session (it needs `listen_tcp`, because accepted I2P streams are relayed to the TCP listener).
`engine.i2p_snapshot()` and `engine.i2p_stop()` return `{ active, accepted, failure, relays }`,
where `relays` counts the fixed relay pool (`reserved`, `establishing`, `piping`, bigint
`started`/`failed`/`completed`/`expired`/`bytes_outbound`/`bytes_inbound`, `last_failure`).
`engine.connect_i2p_peer(handle, destination)` dials a `.b32.i2p` name or base64 destination and
feeds the stream to the torrent through a loopback relay. `engine.torrent_is_i2p(handle)` is
`true` when the torrent's trackers are `.i2p` hosts (libtorrent `torrent_flags::i2p_torrent`).
Mixing clearnet peers into I2P torrents follows `allow_i2p_mixed`, and violations fail with
`I2pMixedPeerDenied`.

### Inbound peers, upload mode, sequential start and DHT autostart

While `listen_tcp` runs, every downloading torrent is reachable through the shared listener
(and the Engine uTP ingress relay, which keeps a startup-allocated region of 128 endpoints
and 16 relay bridges). Dynamic-selection downloads get a routed incoming manager with or
without `seed_after_download`; static `start_v2` downloads get a routed inbound queue. A
download started before `listen_tcp` is paused and resumed once so it attaches. Static v1
and v2 magnet downloads attach once the swarm options carry the inbound route.

`set_upload_mode(handle, enabled)` / `upload_mode(handle)` mirror libtorrent
`torrent_flags::upload_mode`: v2 swarms stop requesting blocks and announce upload-only,
the flag is written to and restored from resume data (`upload_mode`). `start` and `start_v2`
accept `sequential_download: true`. The settings `allow_multiple_connections_per_ip`
(default `false`) and `apply_ip_filter_to_trackers` (default `true`) use libtorrent names;
the IP filter also drops DHT queries and replies from blocked node addresses.
`ssrf_mitigation` (default `true`) refuses HTTP tracker requests to local addresses whose
path does not end in `/announce`, and
`allow_local_web_seeds` (default `false`) lets web seeds from metainfo or magnet links reach
loopback and private addresses. Web seeds added by the caller (`webseeds`, `add_web_seed`)
may always be local. Both apply to torrents started after the change.

`create_engine({ dht_autostart: "host:port" })` starts the shared DHT node at Engine
open, like libtorrent `enable_dht`, using `dht_bootstrap_nodes`. It is opt-in: the DHT
listener rejects wildcard addresses, so no default endpoint exists, and SDK test engines
must not contact public routers implicitly. Failures post a `listen_failed` alert.

## Native WebRTC peers

`engine.set_rtc_trackers({ trackers, bind_address, stun_server })` sets up to 4 WebTorrent
signaling trackers (`ws://` or `wss://` URLs with a literal IP host). Without one,
`RtcTrackerAddressRequired` is returned. `bind_address` (default `127.0.0.1:0`) is the UDP
address advertised as the ICE host candidate, so it must not be unspecified
(`RtcBindAddressRequired`). The optional `stun_server` adds a server-reflexive candidate.
Torrents started afterwards get a fixed pool of two WebRTC discovery slots each. This applies
to public v1 TCP-capable downloads and to TCP seeds, but not to proxied or private torrents.
Download slots offer through the tracker. Each connected DataChannel is relayed into the
swarm's peer-wire path over a loopback TCP relay. Seed slots answer offers and relay the
DataChannel into `listen_tcp`, which seeds therefore require. Each DataChannel session is
bounded to 60 s by the native WebRTC deadline and then reconnects. `engine.rtc_snapshot()`
returns `{ enabled, trackers, active_slots, sessions_started, sessions_connected,
sessions_failed, bytes_inbound, bytes_outbound, last_failure }`. Passing `{}` disables RTC.
TLS trust for `wss://` and DNS hostnames are not wired yet.

## Native NAT-PMP control

Native engines expose `natpmp_start`, `natpmp_snapshot` and `natpmp_stop`. Start
requires a caller-selected numeric IPv4 `gateway` endpoint and at least one
already-owned `tcp_port` or `udp_port`. Optional `local_address` binds the control
socket; `lifetime_seconds` defaults to7200. No DNS or gateway discovery is implicit.

Start schedules mapping work. Inspect `phase`, `error`, `gateway_result`,
`cleanup_error` and `cleanup_gateway_result` independently. Mappings contain
protocol, internal/external ports and bigint `expires_at_boot_ms`; counters also
remain bigint. Stop withdraws active mappings before remote cleanup, preserving
cleanup diagnostics. A stopped state does not guarantee successful remote deletion.

The native addon and JS bundle must both include this API. Local UDP tests cover
Bun/Node lifecycle and refusal diagnostics; full qualification of this newest
source is pending. These methods do not enable DHT/tracker address publication,
UPnP/PCP arbitration or browser NAT-PMP support. See
[the scoped integration report](../docs/native-natpmp-sdk.md).

## Native port mapping, filters, peer classes, checks and resume data

`port_mapping_start({ gateway?, local_address?, gateway6?, local_address6?, tcp_port,
udp_port, enable_natpmp, enable_pcp, enable_upnp, enable_ipv6, strategy,
upnp_description_url?, lifetime_seconds, probe_timeout_ms, retry_interval_ms })` runs the
Engine-owned port mapping service (libtorrent `enable_natpmp`/`enable_upnp`). Omitting
`gateway` and `local_address` selects auto mode: the default IPv4 gateway and the local
address toward it are discovered from the routing table (`GatewayNotFound` when none
exists). `strategy: "fallback"` (default) tries PCP, then NAT-PMP, then UPnP, moving on
after `probe_timeout_ms` (default `12000`) or a refusal such as `PcpVersionUnsupported`;
`"parallel"` runs every enabled provider. Without `upnp_description_url`, UPnP locates the
gateway through SSDP. When `enable_ipv6` is set (default) and PCP is enabled, an IPv6 PCP
lane maps beside the IPv4 chain toward `gateway6` (`[addr]:port`, discovered in auto mode).
All three providers and `enable_ipv6` default to `true`; failed chains retry after
`retry_interval_ms` (default `60000`). A background worker renews leases.
`port_mapping_snapshot()` reports per-provider phase, mappings, gateway codes and errors,
`strategy`, the `active` fallback provider, the resolved `gateway`, `local_address`,
`gateway6` and `upnp_gateway` endpoints, the IPv6 lane as `ipv6` (provider `pcp6`) and
`external_address6`. External addresses are voted into the shared tracker external-address
tally. `port_mapping_stop()` (and Engine close) deletes the owned mappings.

The session settings `enable_natpmp`, `enable_upnp`, `zt_enable_pcp` and
`zt_port_mapping_ipv6` make the Engine map its own listen ports automatically, like
libtorrent: when `listen_tcp`, the uTP ingress or the shared DHT socket starts (and the
proxy exposure allows port mapping) the Engine starts auto-mode mapping for the TCP
listen port and the UDP port (uTP ingress, else DHT). Listen port changes remap the new
ports, disabling the settings or closing the Engine deletes the mappings, and failures
post `portmap_error` alerts; IPv6 lane mappings post `portmap` alerts as `pcp`. Unlike
libtorrent, `enable_natpmp` and `enable_upnp` default to `false`, so library and test
engines never contact the real gateway unless asked; `zt_port_mapping_ipv6` defaults to
`true`. A manual `port_mapping_start` keeps ownership until `port_mapping_stop`.

`set_ip_filter([{ first, last, flags }])` mirrors libtorrent `ip_filter`: rules
apply in order, `flags: 1` blocks and `flags: 0` allows, IPv4 and IPv6 are
separate. `set_port_filter([{ first, last, flags }])` blocks outgoing peer ports.
Both apply to TCP admission (outgoing dials, shared listener and seeds). They also apply to uTP:
outgoing uTP dials are checked before the SYN, and inbound uTP SYNs are dropped by the
multiplexer filter (download incoming listeners, the Engine uTP ingress and `seed_server`).
v1/v2 uTP seeding with an active filter still fails with `IpFilterTransportUnsupported`.
The cause is a guard in `seed.zig`/`v2_download.zig`, which the swarm owner is removing.
`set_peer_class(name, info)` / `peer_class(name)` configure the `global`, `tcp`,
`utp` and `local` classes; `global` limits drive the session rate limits.

`force_recheck(handle, priority)`, `check_position`, `set_check_paused`,
`cancel_check` and `set_active_checking(limit)` manage the ordered recheck queue
(libtorrent `active_checking`). `active_checking` (1 to 16, default 1) sets how many queued
checks run at once; none needs a free active slot. A torrent added while a slot is free checks
its files at once, without waiting for this limit. Until its check ends, a torrent reads
`checking_files` in `torrent_status(handle).state`, and `check_position(handle)` tells
`queued` from `checking`.

`save_resume_data(handle)` returns a libtorrent-format fast-resume file
(`file-format: libtorrent resume file`, `info-hash`, `info-hash2`, `pieces`,
`file_priority`, `trackers`, `file sizes`, totals, times and flags).
`set_resume_directory(path)` writes `<info-hash>.resume` files on Engine close.
`start`, `start_v2` and `start_seed` accept `resume_data`; a complete v1 seed whose
recorded file sizes and mtimes match skips the full hash check (seed mode). A partial
resume whose `pieces` count and `file sizes`/mtimes match is passed to the swarm, seed
and v2 download as a trusted bitfield, so restarted partial downloads skip the rehash.

### Tracker limits

A torrent keeps at most 64 trackers whose URLs total at most 32,768 bytes; one URL has at
most 2,048 bytes. The limits are the same for downloads, seeds, magnets and resume data.

| Input | Above a limit |
| --- | --- |
| `torrent` in `start`, `start_v2` and `start_seed` | Starts with the first trackers in tier order |
| Magnet `tr=` parameters | Starts with the first trackers |
| `torrent` with magnet `tr=` parameters | Metainfo trackers first, then the magnet's |
| `resume_data` | Starts with the first trackers in tier order |
| `replace_trackers` | Keeps the first trackers in tier order |
| `add_tracker` | Returns `TooManyTrackers` and keeps the current list |
| `create_torrent` | Returns an error |

A malformed `announce-list` is still rejected with `InvalidTrackerList`,
`InvalidTrackerUrl` or `TrackerUrlTooLarge`, even when the bad entry is past the limit.
`trackers(handle)` and `replace_trackers` return the trackers that were kept, so a caller can
pass a full list without cutting it.

The SDK cuts the `replace_trackers` list before the native call. A program that calls the C ABI
directly must cut the list itself: a request over a limit can return `InvalidEngineRequest`.

Start options also accept `tracker` (`scrape_interval_ms`, `announce_to_all_tiers`,
`announce_to_all_trackers`, `dns_policy`, `dns_policy_server`); v1 downloads accept
`swarm` (`choking`, `request_queue_time_ms`, `max_out_request_queue`,
`send_redundant_have`, `share_mode`, `peers_max`, `enable_holepunch`); `max_out_request_queue`
accepts 2 to 2048 and defaults to 2000 (a peer that announces no `reqq` gets at most 500), and a lower `request_queue_time_ms` shortens the wait
of an urgent piece behind requests already sent; seeds accept
`seed_mode` and `choking`. `peers_max` is the per-torrent connection limit (libtorrent
`connections_limit`), default 8 and at most 32; anything else fails with
`InvalidPeerLimit`. `enable_holepunch` (default `true`) enables BEP55 `ut_holepunch`
for uTP-capable, non-private, non-proxied torrents. Peer class limits set with
`set_peer_class` (`tcp`, `utp`, `local`, `global`) are enforced per connection by a
shared Engine limiter in every v1 swarm and seed.
