# Bounded DHT seeding announcements

The native seeder now publishes its TCP endpoint with
[BEP 5 announce_peer](https://www.bittorrent.org/beps/bep_0005.html).
This is a client using an explicitly supplied bootstrap, not a complete DHT node.
It runs alongside TCP service and optional UDP tracker announcements. WASM still
provides inspection only. No public-network or third-party interoperability
result is claimed.

## Working entry points

```
zig build -j1
zig-out/bin/zigtorrent seed-dht torrent-file 127.0.0.1:6881 source-file 127.0.0.1:6882 30000 2
```

The last two arguments are the global timeout in milliseconds and total accepted
TCP connections, defaulting to 30000 and 1. The legacy seed/seed-trackers contracts
are preserved. The bootstrap must be a literal UDP endpoint of the same address
family as the TCP listener. IPv4 and IPv6 are tested separately. The CLI prints
final DHT phase, lookup attempts, acknowledged announcements and failures. The exit code follows
the rule of [`seed-v2`](v2-seeding.md): with several connections, a peer error ends that peer only.

The SDK adds dht_bootstrap and dht_timeout_ms to start_seed options. The latter
defaults to 3000, with an admitted range of 1–60000 milliseconds. With no bootstrap,
DHT stays disabled and the old request format is preserved. Persistent SDK seeding,
pause/resume/remove/close and the two-client-per-slot bound still apply.
TransferSnapshot.dht contains enabled, phase, lookups, announces, failures and an
independent typed error. Lookups count attempts; announces count validated ACKs,
not packets sent or distinct public peers. Fields are independent observations,
not a transactional event log. A subsequent successful ACK clears the current
DHT error while retaining its failure count. DHT failures do not terminate TCP
service. Downloads also expose lookup attempts, with no seeding announcements.

## Network decisions

A seed execution keeps one UDP socket and local node ID. Each round performs a
fresh bounded get_peers lookup, copies opaque tokens from validated responses,
then announces to at most eight closest responding nodes. Each token goes back
to its issuing endpoint. The true bound TCP listener port is advertised; the
UDP source port is not substituted and implied_port is omitted.

A round uses at most dht_timeout_ms: approximately half for lookup and half for
announcements. Both stages multiplex at most three outstanding queries. Silent
announcements expire in waves so the first three cannot monopolize the entire
round. Responses must match source address, transaction, known node ID and local
deadline before their ACK is counted. Lookup and announce transactions occupy
disjoint spaces within each round. A new round uses fresh lookup transactions.

After a successful round, the default renewal interval is 900 seconds. This is
local policy, not a prescribed BEP interval. Every round obtains fresh tokens;
a token is never retained for reuse after a scheduled wait. Failed rounds use
bounded exponential backoff from 15 to 3840 seconds. Pause/close cancels pending
I/O and closes the local socket. BEP 5 has no unregister/stopped message: remote
records expire under the remote node's policy. Reachability through NAT or a
firewall is not established by an ACK.

Outgoing get_peers and announce_peer queries carry ro=1 and incoming queries
are ignored. Draft [BEP 43](https://www.bittorrent.org/beps/bep_0043.html) describes
whether a node answers queries or enters remote routing tables; it does not ban
sending announce_peer requests to other nodes.

Known private metainfo is rejected before binding the TCP listener or sending
any DHT packet. Sources are fully verified before publication. The magnet path
can only learn info.private after metadata acquisition; its earlier privacy
limitation remains documented in [DHT lookup](dht-lookup.md). No complete private
tracker provenance/failover policy or full BEP 27 compliance is claimed.

## Bounds and ABI

There are 64 candidate nodes, 64 copied tokens of at most 256 bytes, eight announce
jobs and three outstanding queries. Each stage has a 256 packet/receive-error
budget, a reused 4096-byte receive buffer and fixed parser storage. The announce
workspace is reserved separately from the shared metainfo/peer scratch so it
remains valid while two TCP clients are served. No heap fallback is used.
On macOS aarch64 / Zig 0.17.0, the announce workspace reserves 131,264 bytes
and the entire seed service 3,800,320 bytes. Engine reserves 29,764,800 bytes,
including current native v1 large-piece staging state. The larger magnet workspace
still determines each shared slot capacity; the DHT-only milestone was 15,001,216 bytes. See io-runtime-audit.json for the measured structure sizes; these
are not RSS or browser/JS allocation measurements. Core worker count, requested
stacks and task pool remain 16, 16 × 262,144 and 32 × 4096 bytes respectively.

Legacy seed requests retain operation 10/header 48. With DHT, operation 12 uses a
56-byte header: existing fields through 47, bootstrap UTF-8 length at 48 and
DHT timeout at 52, followed by torrent/path/listen/bootstrap bytes. Reserved bytes
44–47 remain zero. Native decoding normalizes it to operation 10. This operation
is bounded to1,052,984 bytes. At that checkpoint the eight async inputs gained
1088 bytes. The current bridge also supports later operations: its input maximum
is1,069,512 bytes and eight request/result arrays total18,780,448 bytes, separate
from Engine, ABI storage, bridge metadata and runtimes.

The ZTS5 snapshot header is 164 bytes. Existing ZTS4 fields through 135 retain
their offsets. DHT enabled/lookups/announces/failures/error status/phase/error
length occupy offsets 136/140/144/148/152/156/160. Transfer, tracker and DHT error
texts follow in that order, each capped at 128 bytes; maximum snapshot is 548
bytes. The SDK still decodes ZTS1–ZTS4 with disabled default DHT diagnostics.
DhtAnnounceRejected appends error code 123 without renumbering previous errors.
Older addons reject operation 12 rather than silently discarding the bootstrap.
External bindings must account for the new request maximum and snapshot format.

## Verification and remaining work

Independent process fixtures check IPv4/IPv6, binary tokens, exact TCP port,
source/transaction/ID spoofing, explicit rejection, private/corrupt source guards
and two clients transferring metadata and blocks while announcements are pending.
Actual Bun and Node runners check two issuing nodes, ACK recovery, pause/socket
closure, resume and simultaneous seeds across both engine slots. A combined
scenario holds four TCP clients while both seeds publish through DHT and real
UDP trackers, checks equal TCP ports and independent counters, then verifies
tracker stopped and DHT socket closure without a fabricated stopped packet.
These are local
scripted peers, not interoperability tests with third-party clients.

Unit tests cover periodic renewal with changed tokens and stable UDP identity,
cancellation during lookup, deadlines and closest-eight/three-active admission.
The job scheduler has deterministic virtual-time cases and a seeded fuzz target:
zig build test-dht-announcements -j1 --fuzz=10000.

The outbound seeder does not own a query server or K-bucket maintenance. A
[separate incoming DHT service](dht-server.md) now implements ping/find_node and
token-protected peer publication and [verified routing](dht-routing.md), and is
available through an optional [native Engine listener](native-dht-listener.md).
Transfer publication still requires an explicit bootstrap; it is not silently
enabled for private torrents.
Still absent from this seeding path: K-bucket maintenance, routing persistence,
automatic bootstrap, compliant outgoing BEP42 identities and peer-wire PORT
bootstrap. Native v2/hybrid seeding and download-to-seed transitions are available
through their separately documented routes; public PEX and initial explicit-peer
uTP are also separate capabilities. Full BEP5/32 compliance, native WebRTC,
browser UDP/DHT and full Tofu replacement remain unfinished.
Bun FFI, backend dispatch and node_async.zig belong to the external SDK author;
this milestone does not restore or claim validation of the Bun FFI path.

Storage-target selection now also requires the lookup response to pass the
[bounded BEP42 identity policy](dht-security.md). This does not add external-IP
consensus or compliant outgoing identity selection.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
