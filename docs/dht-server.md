# Bounded incoming DHT service

The CLI now has a separate UDP service, optionally bootstrapped through another
node as described in [routing](dht-routing.md):

```sh
zig-out/bin/zigtorrent dht-serve 127.0.0.1:0 30000
zig-out/bin/zigtorrent dht-serve '[::1]:0' 30000
```

It prints `listening: <address>` after initialization and binding. Port zero asks
the OS for a free port. The global lifetime accepts1..4294967295ms, defaults to
30000ms, and expiration is a normal successful return. Each UDP send has at most
100ms within that global deadline. The Zig API accepts cancellation through its
caller-supplied `std.Io`; abrupt CLI process termination is not a graceful-shutdown
protocol promise.

## Behavior and limits

The service answers ping, find_node, get_peers and announce_peer using the
[BEP5](https://www.bittorrent.org/beps/bep_0005.html) KRPC forms. It echoes1..8byte
binary transactions, returns observed compact source addresses, and maps valid
query errors to203, unknown methods to204 and peer-store saturation to202.
Malformed envelopes, unsolicited replies and invalid transactions are dropped.
Very short malformed queries may be dropped by the reply amplification limit.

Announcement tokens bind a source IP and family, never a supplied IP or port.
They contain an eight-byte epoch and16bytes of HMAC-SHA256. The secret is generated
at startup; current/previous five-minute epochs are accepted. `implied_port`
selects the observed UDP source port. Token-protected announcements can populate
only the observed source address. Time reversal and expiry arithmetic failures
are explicit local errors.

Peer values remain in the request's address family. `want` governs nodes/nodes6
fields and unknown flags are ignored, following
[BEP32](https://www.bittorrent.org/beps/bep_0032.html). No routing contacts are
invented: the [routing table](dht-routing.md) supplies only correlated, verified
GOOD contacts, or empty fields when none are known. Read-only queries are serviced
without routing admission. Nonconforming
CRC-based node IDs still receive service, as required by
[BEP42](https://www.bittorrent.org/beps/bep_0042.html);20byte ID framing is checked.
The reply's top-level `ip` field may support future external-IP observations,
but no observation consensus or automatic identity replacement is implemented.

| Resource or work | Bound |
| --- | ---: |
| Peer entries | 256 total |
| Entries per infohash and family | 16 |
| Peer expiry | 30 minutes after accepted announcement/refresh |
| Parsed datagram | 4096 bytes |
| Reply | 512 bytes and at most3×request length |
| Parser nodes | 256 |
| Token | 24 bytes |
| Global admission | 64 packets/s, burst128 |
| Per-source-IP admission | 16 packets/s, burst32; ports share the quota |
| Source-quota slots | 64; reusable after30s idle |
| Datagram turns before cooperative pause | 32, then1ms |

No live peer is evicted to admit another peer. A full hash/global store returns
an explicit protocol server error; quotas and source-slot saturation drop work
and expose counters. Rate refill uses integer millitokens and a caller-supplied
monotonic clock. Replies contain complete compact contacts only. When all entries
do not fit the amplification budget, successive responses rotate through them.
This is bounded sampling, not a claim of Internet fairness.

`server_store.zig` owns tokens/flat peer entries; `server_protocol.zig` owns KRPC
validation and response encoding; `server_quota.zig` owns admission; `server.zig`
owns one UDP socket and its deadline/cancellation loop. `serve` operates on one
caller-owned Workspace and returns counters. Received-byte counters describe
captured payload bytes, including retained prefixes of oversized datagrams;
sent-byte counters describe complete responses accepted by the local UDP stack. All workspace memory is reserved
before service; the existing warmed I/O task pool is reused. On the measured
macOS ARM64 target the current server Workspace is173040bytes, including the
16432-byte peer store,13280-byte protocol workspace,4152-byte quota,110808-byte
routing table,10608-byte broker and13120-byte routing parser workspace. These nested
components must not be added again to the total. The shared I/O pool separately
reserves131072bytes plus runtime metadata and16requested256KiBworker stacks.
Kernel socket queues and allocator/process overhead are outside these figures;
they are not a process RSS measurement. The current Engine reservation is
unchanged because this service is not embedded in it. Logical queued/active
routing descriptors in the final snapshot describe work pending at the deadline;
no I/O task survives the return and the socket closes on teardown.

## Verification checkpoints

The initial real-process target passes12tests with one explicit skip on macOS:
127.0.0.2 is not assigned, so the cross-IP network token test cannot bind there.
It is not silently counted as a pass. Independent Node HMAC vectors and hostile
store tests verify IP/family binding; corrupted-token network rejection remains
active. The real Zig chain seed-dht → dht-serve → magnet-dht downloads40001bytes
and checks exact files after the transfer command completes. IPv6, transaction
identity, implied ports, noise/truncation recovery and normal expiration also pass.
The original peer-service graph passed1281/1282tests with that same single skip,
including maximal-lifetime start/ping/kill; its Safe unit scope was937/937. The
subsequent routing/restart checkpoint reaches1331/1332 across the current graph
and979/979Safe unit tests. See [routing](dht-routing.md) and
[progress](progress.md) for executed versus cached scope and exact artifacts.

Standalone store tests pass11/11 Debug/Safe; the initial protocol checkpoint
passes52/52 with imported codec/store tests in each mode. Final parent checks
also cover disjoint parser/state buffers, rotating partial replies, quotas and
an actual UDP exchange whose warmed I/O pool returns to zero held/denied slots.
Separate fixed-seed campaigns cover store, protocol and quota state. Exact source
hashes, executed counts, coverage scope and failures are retained in progress.
Instrumentation percentages describe binaries, not module line coverage.

## Remaining work

This service is not a complete BEP5 node. Routing admission, liveness probes,
bucket refresh and one explicit iterative bootstrap are now implemented in the
[standalone routing path](dht-routing.md). Optional
[routing persistence](dht-routing-cache.md) saves bounded hints and verifies them
again after restart. Automatic public bootstrap, peer PORT integration and
external-IP identity consensus remain absent.
The local store is ephemeral and separate from torrent storage. IPv4/IPv6
processes are separate services; there is no combined routing table. Behind NAT,
an identity derived from a private bind address does not establish a valid public
BEP42 identity. There is no independent Internet or libtorrent server comparison
for this new path and no independent security audit.

The native Engine/SDK now owns an optional [listener](native-dht-listener.md)
with live snapshots, persistent routing and graceful close. Transfer lookup and
publication still use their explicit-bootstrap outbound path; callers can point
it at that listener. The CLI remains usable independently.
No browser UDP service is available. These limits prevent a full DHT compliance
or Tofu replacement-readiness claim.
