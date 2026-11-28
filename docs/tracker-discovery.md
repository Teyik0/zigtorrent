# Bounded native tracker and DNS discovery

The magnet path now accepts x.pe endpoints and tr UDP tracker URLs, including
ASCII/punycode hostnames, without an external resolver or protocol dependency.
References: [BEP 9](https://www.bittorrent.org/beps/bep_0009.html),
[BEP 15](https://www.bittorrent.org/beps/bep_0015.html),
[BEP 41](https://www.bittorrent.org/beps/bep_0041.html),
[DNS message format](https://www.rfc-editor.org/rfc/rfc1035.html),
[AAAA records](https://www.rfc-editor.org/rfc/rfc3596.html) and
[localhost handling](https://www.rfc-editor.org/rfc/rfc6761.html).
BEP 41 remains Draft; implementing its URLData sender is not full BEP compliance.

## Behavior and API

```
zig-out/bin/zigtorrent magnet '<magnet-uri-with-tr-or-x.pe>' new-file [timeout-ms] [dns-ip:port]
zig-out/bin/zigtorrent magnet-resume '<magnet-uri>' existing-file [timeout-ms] [dns-ip:port]
zig build test-dns
zig build test-tracker-url
zig build test-magnet-tracker
```

Tracker/peer URI values containing reserved query characters must be escaped at
the outer magnet level. URLData carries the tracker path plus query without a
second percent-decoding pass. It splits fields into chunks of at most 255 bytes,
followed by an end marker. Empty path/query adds no bytes to legacy announces.
Different access-token queries remain distinct tracker sources. Userinfo,
fragments, malformed authorities/escapes and port zero fail admission explicitly.

The session first tries explicit peers, then UDP tracker sources as needed.
DNS expands a hostname into bounded IP values. Metadata failures advance to new
sources. If data transfer fails, verified disk pieces and metadata remain intact;
new tracker candidates can continue the transfer without rewriting metadata.
The same peer ID and tracker key are used throughout the session. Before metadata,
the total length is unknown: left=1 marks an incomplete client, not an exact
remaining-byte counter. Later tracker queries after a data failure use the exact
remaining bytes from revalidated disk pieces. No completed event is announced by
this one-shot discovery path.

`session/discovery.zig` supplies bounded candidate batches; `session/magnet.zig`
connects them to verified metadata and the existing data downloader. DNS, trackers,
metadata and data attempts share an absolute network deadline, with per-operation
and per-peer caps. Resource/storage failures and cancellation propagate. Source
network/protocol failures can advance to another source. There are no unbounded
retry queues. UDP retransmission uses the existing 15-second exponential slots,
limited by the configured operation window; expiry does not start an extra retry.

The native DNS resolver validates server address/port, random transaction ID,
question name/type/class and response framing. Compressed names and CNAME chains
use flat records/offsets and bounded iterations. A and AAAA share time so an
unanswered IPv4 question cannot consume the entire IPv6 opportunity. Absolute
clock extremes are checked without narrowing overflow. The decoder takes caller
storage; the client accepts an explicit server or loads at most three from
/etc/resolv.conf. Default discovery checks /etc/hosts first; an explicit resolver
selects a deterministic path bypassing that file. localhost is handled locally.

## Separate budgets

| Area | Limit |
| --- | --- |
| Magnet admission | 65,536 URI bytes, 256 parameters, 64 peer endpoints, 16 supported UDP tracker URLs |
| Candidate pool | 64 unique IP peers; saturation fails explicitly |
| Tracker URL | 2048 bytes total, 1024 path/query bytes; borrowed spans |
| UDP request/options | 98-byte base plus at most 1035 option bytes; preallocated stack buffer |
| UDP replies | Shared 4096-byte packet buffer, 128 decoded peers, at most 128 packets per exchange |
| DNS packets/results | 4096-byte packet, 16 addresses, 128 resource records |
| DNS traversal | 253-byte names, 32 compression pointers, 8 aliases; no recursion |
| DNS retries | 64 received packets and 3 attempts per question, under the deadline |
| System text configuration | At most 16 KiB per file and 3 resolvers |
| Native sockets | At most two family-specific TCP listeners plus one active UDP or outgoing TCP operation; query phases are sequential |

All core buffers are fixed or caller-supplied. The existing warmed I/O pool has a
separate budget. File/socket handles and kernel/internal system allocations are
outside this buffer accounting; no claim is made about browser or JS allocations.
A bound TCP port is advertised to trackers, but this downloader does not yet
service inbound peer connections. The listener backlog remains one. This is an
outgoing discovery/transfer milestone, not a complete incoming-peer engine.

## Evidence and limits

Eighteen DNS tests cover known vectors, compression/alias order and loops,
truncation, hostile records, capacities, configuration parsing, provenance,
cancellation, A/AAAA timing and IPv6 UDP transport. DNS fuzzing completed 5143 runs.
URL fuzzing completed 5022 runs. Deterministic option tests exercise every length
through 1024 bytes, including all 255-byte boundaries and pre-write saturation.
Fifteen UDP/TCP discovery tests cover tracker-only magnets, path/query preservation,
multiple option chunks, deduplication, source failure/empty/malformed fallback,
metadata/data fallback, exact verified-left counters, deadline/no premature retry,
peer capacity, DNS tracker/peer names, localhost and IPv6 trackers/peers.

Tests use local scripted peers and DNS servers, not public trackers. Native
macOS aarch64 is verified; other targets remain unverified. No comparative speed,
CPU or peak-memory result is claimed. The SDK still exposes inspection only.

DNS is UDP only: truncation returns TruncatedResponse without TCP fallback. There
is no DNSSEC, DoH, mDNS, search-domain/split-DNS policy, IDNA conversion or cache.
Names are ASCII/punycode. The default configuration path is not equivalent to
macOS's full scoped resolver policy; an explicit resolver is available. Browser
WASM exports gain no native networking from these modules. HTTPS/WS(S) tracker
clients, DHT/PEX/local discovery, tracker tier policy and durable announce/
completion/stopped cycles remain to be implemented.

Plain HTTP trackers were subsequently implemented for native discovery and
download/seeding lifecycle; see [HTTP tracker capabilities](http-trackers.md).

## V2 reuse checkpoint (31 October 2026)

Pure-v2 magnets now use the same bounded DNS, UDP/HTTP(S) and optional explicit
DHT lookup paths through session/v2_magnet.zig. Discovery uses SHA256 truncated
to20bytes; BEP9 still authenticates all32bytes. Queried trackers retain one shared
identity/key/port per worker and run started/periodic/completed/stopped, including
cached resume; completion follows disk sync. Four independent CLI cases cover
localhost, UDP-only, HTTP-only and explicit-bootstrap DHT-only. Bun/Node fixtures
also check fallback, counters, pause/resume identity/cache and private rejection.
Data-peer fallback, full private source policy, full DHT routing and incoming v2
service remain absent. See [current v2 capabilities](v2-magnets.md); the older
inspection-only/no-HTTPS statements above describe the original checkpoint.
