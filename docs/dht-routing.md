# Bounded native DHT routing

The incoming UDP service now learns reachable DHT nodes and returns their compact
contacts. This extends the [incoming peer service](dht-server.md); it does not
silently enable a DHT listener in the Engine or SDK.

To form a small local network, run these commands in three terminals while the
first node remains alive:

```sh
zig-out/bin/zigtorrent dht-serve 127.0.0.1:6900 30000
```

```sh
zig-out/bin/zigtorrent dht-serve 127.0.0.1:6901 30000 127.0.0.1:6900
```

```sh
zig-out/bin/zigtorrent dht-serve 127.0.0.1:6902 30000 127.0.0.1:6900
```

Bootstrap is optional and explicit. Its literal address, nonzero port and family
are validated before binding/readiness. No public bootstrap host is hard-coded.
IPv6 works with a specific IPv6 bind and matching IPv6 bootstrap. The existing
command without bootstrap and its initial readiness line remain supported.

## Flat table and admission

`routing_table.zig` starts with one bucket. Each bucket holds eight indices into
a fixed array of1288node slots; at most161buckets are reserved. Full buckets split
iteratively only when they contain our own ID. No heap tree or recursion exists.
The near-ID exhaustion test reaches1263distinct contacts in158buckets and a157bit
prefix; the larger structural capacities are conservative bounds, not claims of
additional valid IDs in that final range.

A contact becomes GOOD only after a correlated response to our query. Source,
transaction, expected ID, family, framing and public BEP42 identity are checked.
Contacts in a response are candidates to probe, never automatically trusted.
Queries from an already verified node can refresh its recency. After fifteen
minutes without suitable activity a contact is questionable; two consecutive
query failures make it BAD. Nearest-contact replies include only GOOD nodes in
XOR distance order. These rules follow the routing model in
[BEP5](https://www.bittorrent.org/beps/bep_0005.html).

Full GOOD buckets outside our own prefix refuse admission. A questionable
incumbent is probed before replacement; two failed attempts allow a waiting
verified candidate to replace it. Fresh responses preserve a live incumbent.
Identity/address conflicts cannot overwrite GOOD or questionable contacts.

A BAD endpoint may restart with another ID. Its maintenance ping then has no
expected old ID, but still requires the correct source and unpredictable
transaction. Only after a valid response can conflicting BAD entries be removed.
A pre-scan checks every conflict first, so a second live conflict prevents any
partial eviction. An incoming query can request that challenge, not perform the
replacement itself. `ro=1` queries trigger no admission/probe. They cancel pending
work for their source but do not evict an already GOOD route through an
unauthenticated flag; such routes age without these queries refreshing them.

## Probe and refresh state

`routing_session.zig` owns64reusable candidate records and at most three active
queries. Completed/failed slots are reusable, so64is an in-progress limit rather
than a lifetime node limit. Every query has an eight-byte HMAC-SHA256 transaction
from a checked counter and a startup secret. Active collisions have a bounded
retry; source/transaction/deadline/expected ID must all match. Late, forged,
wrong-family and malformed packets cannot admit a node.

A bootstrap contact is pinged, then queried with find_node for our ID. Referrals
are verified and selected by XOR distance to the current target. A round accepts
at most64referrals and terminates cycles. Capacity refusals increment counters
instead of growing memory or stopping query service. Each query has two attempts
of1000ms; remote errors and send failures consume that same budget.

The service checks maintenance at most once per second. Stale buckets select a
prefix-preserving random target, ping a retained contact, then perform a targeted
find_node search. Referrals preserve that target. Failed rounds cool down for
fifteen minutes; BAD contacts can be retried to recover from a partition or
restart. A bucket split during the search is accounted for when marking the
result refreshed. Clock reversal and timer/counter overflow fail explicitly.

`server_protocol.zig` borrows the table only during an encode call. All persistent
protocol state stays flat and caller-owned. Replies remain at most512bytes and
three times the request payload. Contacts are emitted whole; a stored torrent
peer gets space before routing contacts, preventing a full table from hiding
available download peers. Empty/other-family fields remain governed by `want`,
with peer values filtered by request family as in
[BEP32](https://www.bittorrent.org/beps/bep_0032.html).

## Verification and measurement

Seven additional real-process scenarios verify IPv4/IPv6 bootstrap through three
nodes, nearest-contact ordering, read-only exclusion, wrong-source/transaction/ID
responses, dead-candidate exclusion and bootstrap admission errors. The final
transfer first publishes a seeder to A/C, then starts B. B is required to have no
stored peer before the magnet command follows returned contacts and verifies all
40001bytes on disk. Two announcements are correct because the seeder publishes
to both previously discovered nodes. The first fixture assumptions about that
replication are retained as failed checkpoints in [progress](progress.md).

Pure tests exercise deep splits, saturation, independent health/XOR models,
two-failure replacement, source correlation, slot reuse, counter exhaustion,
clock faults, refresh/partition/restart recovery and a256KiBworker with
caller-owned storage. Separate fixed-seed fuzz campaigns cover table, wire and
session. Debug/Safe/global and exact artifact results are recorded in progress;
old pre-restart-fix counts are not silently reused for later source. The final
current graph succeeds17/17steps with1331/1332tests in its combined verified scope
(one macOS cross-IP skip); its last run executes350/351integration tests and
reuses the unchanged957unit,21ABI,1CLI and2simulation results. ReleaseSafe unit
validation passes979/979. The standalone routing target passes9/9 including
actual changed-ID restart at the same UDP endpoint. A separate Linux x86_64-musl
CLI cross-build succeeds4/4; it was not executed on Linux.

Native ARM64 measurements before the restart-only logic correction record
Table110808bytes, Session10608 and routing parserWorkspace13120. The correction
adds no fields. The full service Workspace measures173040bytes and contains these components,
its peer store,13280-byte protocol parser, quotas and datagram buffers; nested
sizes must not be added twice. The updated fixed-budget audit records that total. The shared
I/O task pool, worker stacks, kernel queues and whole-process RSS remain separate.

## Remaining limits

This is a bounded single-family service with one optional literal bootstrap.
An explicit [routing cache](dht-routing-cache.md) adds bounded persistence and
reverification after restart. It has no automatic selection of public bootstrap hosts,
no consensus of observed external IPs, no automatic public-ID changes behind NAT,
no peer-wire PORT bootstrap and no combined dual-family routing process.
The Engine/SDK now has an optional [native listener](native-dht-listener.md).
Transfer discovery/publication still uses explicit-bootstrap outbound paths; the
returned listener address can be supplied explicitly. Browser UDP and full Tofu
integration are absent. Independent
public-network/libtorrent comparison of this routing service and a security audit
remain unverified. No complete BEP5/32/42/43 compliance is declared.
