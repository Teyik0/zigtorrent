# Bounded read-only DHT lookup

The native core now resolves v1 peer addresses through KRPC get_peers, following
[BEP 5](https://www.bittorrent.org/beps/bep_0005.html), with bounded format support
for the Draft [BEP 32](https://www.bittorrent.org/beps/bep_0032.html) IPv6 extension
and Draft [BEP 43](https://www.bittorrent.org/beps/bep_0043.html) read-only behavior.
It is a working lookup client, not a complete DHT node or full compliance claim.

## CLI and SDK

```
zig-out/bin/zigtorrent dht-peers <40-hex-info-hash> <bootstrap-ip:udp-port> [timeout-ms]
zig-out/bin/zigtorrent magnet-dht <magnet-uri> <bootstrap-ip:udp-port> <output> [timeout-ms]
zig-out/bin/zigtorrent magnet-dht-resume <magnet-uri> <bootstrap-ip:udp-port> <output> [timeout-ms]
```

The first command prints peers: N followed by peer: address records. The others
resolve metadata, download/revalidate the data and sync before completion using
the existing native engine. Existing commands and default discovery behavior are
unchanged. No Internet bootstrap address is hardcoded or contacted automatically.
The supplied bootstrap is a literal DHT UDP endpoint, not a TCP peer endpoint.

The unified @zigtorrent/sdk package exposes optional DownloadOptions.dht_bootstrap
as a string containing that endpoint. Engine.start otherwise retains its API,
Promise<Result<T>> behavior and options. Explicit peers and trackers are tried
before the optional DHT source. Both native slots may perform independent searches.
Pause closes the lookup socket; resume starts a fresh search and identity. WASM
still exposes inspection only and does not gain browser UDP/DHT capabilities.

The complete search uses source_timeout_ms, clipped by the execution's timeout_ms,
so silent DHT nodes cannot consume all time reserved for BEP 9 and data transfer.
Individual query deadlines are clipped by that search deadline. A search can wait
for silent contacts until this source budget even if it already has some peers.
Without peers it returns NoPeers, or Timeout at its deadline. Previously collected
validated peers may be returned when the source budget expires.

## Network and admission

A single socket serves a lookup's address family. get_peers queries advertise
ro=1 and want=[n4] or [n6]; outgoing packets fit below the 1024-byte Draft BEP 32
limit. IPv4 and IPv6 searches work independently. Hybrid compact values parse
both families, while node referrals from the other family are not followed.
There are no dual persistent routing tables or global IPv6 source selection;
scoped IPv6 endpoints are rejected explicitly.

Candidates are fixed flat records with indices and queued/active/done/failed
states. Selection uses XOR distance to the infohash. Addresses and known node IDs
are deduplicated; each candidate is queried at most once. The bootstrap ID starts
unknown, then replies must match any known ID. Each lookup has a random local
20-byte ID and a random transaction seed; its four-byte transactions are unique
within that lookup. Incoming query messages are ignored.

A response can affect candidates only after its source IP/port, transaction,
20-byte identity and deadline pass validation. Self IDs and wrong known IDs are
rejected. KRPC errors or malformed matching response bodies retire the node;
unmatched sources/transactions are ignored within the global receive budget.
Malformed envelopes cannot provide a trustworthy transaction and are ignored.
Unspecified, multicast, broadcast and invalid compact addresses are rejected.
Receive-side ICMP errors are not attributed blindly to another active query.

Only decoded peer endpoints feed the existing BEP 9 and TCP download paths.
Metadata still requires the expected SHA-1 infohash, and data pieces are hashed
before being written. A DHT reply is not proof that a peer has correct data.

## Privacy and remaining protocol scope

The parser retains info.private as integer 0/1 and rejects invalid field types
or values. When DHT is configured, verified private metadata returns
PrivateTorrentDhtForbidden before publishing storage, creating files or opening
a data connection. A bare magnet does not reveal that flag before metadata;
therefore an initial hash lookup or metadata connection can precede learning it.
Low-level hash-only lookup callers must apply their own known-metainfo policy.

This guard is partial support for [BEP 27](https://www.bittorrent.org/beps/bep_0027.html).
It does not establish full private-tracker provenance, tier switching or peer
disconnect policy for other download paths. Complete BEP 27 compliance is not
claimed. The typed metadata record does not add a public private flag yet.

The lookup-only entry points do not announce peers or retain tokens after the
search. The separate [seeding announcer](dht-seeding.md) now copies tokens and
publishes the TCP endpoint with periodic renewal. Neither path answers KRPC
queries, maintains K-buckets, refreshes routing state, implements ping/find_node,
uses peer-wire PORT bootstrap or chooses public bootstrap hosts. A separate
[incoming service](dht-server.md) now answers KRPC queries without
changing these outbound entry points. Its [standalone routing table](dht-routing.md)
now verifies, refreshes and returns reachable contacts.
[Partial BEP42 enforcement](dht-security.md) now checks public response identities
before accepting storage tokens or successful candidates. Reliable external-IP
discovery and generation of compliant outgoing IDs remain absent. There is no public-network interoperability result
or browser transport. The entire project and Tofu gate remain incomplete.

## Bounds and measured structure budget

| Resource | Bound |
| --- | --- |
| Candidate nodes / queries per lookup | 64 / 64 |
| Collected peers | 64 |
| Simultaneous queries | 3 |
| UDP sockets | 1 per lookup, at most 2 across both Engine slots |
| Received packets or unattributed receive errors | 256 |
| Receive buffer | 4096 bytes |
| Bencode nodes | 2049 preallocated records |
| Opaque token | At most 256 bytes |
| DHT workspace per Engine slot | 114,488 bytes |
| Magnet workspace per slot | 10,087,376 bytes |
| Entire Engine structure | 29,764,800 bytes |

Node/peer/receive-budget exhaustion returns explicit errors; it never grows a
pool or silently overwrites entries. Capacity exhaustion remains fatal to that
lookup even if some peers were collected earlier. The source's combined explicit,
tracker and DHT candidate list also retains its separate 64-peer admission cap.
Core workers and the 32 × 4096-byte task pool are unchanged. One event loop
multiplexes the three outstanding UDP requests without one thread per request.

At the lookup-only milestone, the DHT workspace and bootstrap configuration
added 229,056 Engine bytes relative to concurrent seeding. The current total
also includes later DHT announcement monitors and PEX candidate/parser storage. These figures are macOS aarch64 /
Zig 0.17.0 structure sizes, not RSS or process-wide allocation measurements.
Bindings reserve their own queues, and JS heaps/GC and kernel socket allocations
remain separate. No CPU, latency or throughput improvement is claimed.

## ABI, verification and ownership

Legacy start requests keep their 40-byte ZTE1 header. With an explicit bootstrap,
the SDK sends operation 11 and a 48-byte header: the old fields through byte 39,
bootstrap length at 40, reserved-zero at 44, then URI/path/bootstrap bytes. Native
decoding normalizes it to Engine.start. C exports and async bridge signatures,
op11 request capacity is unchanged. The current seeding milestone adds op12
and ZTS5 diagnostics; see dht-seeding.md. Old addons lacking op11
reject that operation rather than silently dropping DHT. Appended typed error
codes preserve old numeric values and expose bootstrap/privacy/capacity failures.

Ten independent process cases cover three simultaneous referrals before any
response, silent/bad-ID/malformed nodes, spoofed source/transaction, IPv6,
trackerless metadata plus exact download, sparse and complete resume, private
metadata rejection, caller timeout, and 65-node/65-peer replies. A 65-node reply is
dropped without sending a referral; a 65-peer reply is truncated to 64 contacts and the
surplus peer is never contacted. Neither ends the lookup with a capacity error.
Actual Bun/Node SDK runners also cover two hops, pause/resume, two slots,
NoPeers/private errors and a valid peer plus three silent contacts with a short
source budget. The SDK tests assert both typed error codes and diagnostic names.

The candidate queue has virtual-clock state tests and a separate seeded fuzz
target; the KRPC codec has vectors, truncations, resource limits and hostile-input
fuzzing. Reproduce with zig build test-dht -j1 --fuzz=10000 and
zig build test-dht-candidates -j1 --fuzz=10000. Global Zig and SDK suites retain all
existing tracker, streaming, seeding and multi-file scenarios.

Bun FFI, backend dispatch and node_async.zig remain owned by the external SDK
author. Current Bun tests exercise the shared Node-API bridge. Tofu and its
retained benchmark references are not modified or declared ready here.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
