# Bounded shared-port uTP seeding

The CLI uTP seeder can now serve two simultaneous peers on one UDP port:

```sh
zig-out/bin/zigtorrent seed-utp data.torrent 127.0.0.1:6881 data 30000 2
```

The final argument is the total accepted-connection limit,0..128. Omitted means1,
which preserves the original one-peer invocation and peer-error behavior. A finite
limit stops after that many accepted sessions finish, with at most two active.
It does not assert that every remote session downloaded the entire torrent.
If the finite count is not reached before the global deadline, Timeout remains
an error. Limit0 serves until the global deadline, then stops and joins work;
normal duration expiry is success, while local storage/multiplexer errors remain
errors. The existing1..60000ms timeout is still anchored before source opening
and verification. It is not an unlimited background service.

The [native v1 magnet SDK](native-utp-download.md) now uses this transport for
authenticated metadata and data. Incoming persistent v1 SDK seeding now uses this dispatcher too; see
[native persistent seeding](native-utp-seed.md).
Automatic transport choice/fallback, browser UDP and native WebRTC remain absent. Existing v1 storage geometry is
preserved; actual concurrent tests cover40001bytes and two pieces totaling
4MiB+123bytes. They do not establish64MiB uTP interoperability.

## Socket and buffer ownership

`net/utp/multiplexer.zig` owns one UDP socket and one dispatcher task. It routes
packets to two fixed endpoint records. Each has an initial SYN and a64-datagram
FIFO, each datagram at most1500bytes. Keys include the remote IP/port and the
connection ID; an equal ID from another port is a separate flow. Send and receive
IDs differ by one with16-bit wrapping, following the
[official BEP29](https://www.bittorrent.org/beps/bep_0029.html).

Duplicate matching SYNs cannot create another slot or extend an unclaimed slot's
three-second lifetime. Overlapping/ambiguous IDs for the same remote endpoint are
refused. A full table refuses additional admission without replacing a live peer;
queue saturation drops a whole datagram and increments a counter. The connection
machine, not the dispatcher, performs ACK/SACK and reliable retransmission. There
is no premature acknowledgement of a packet merely enqueued in the dispatcher.
Malformed, oversized, wrong-source and wrong-ID traffic cannot consume another
flow's data. Dispatcher work yields after a bounded packet turn.

Handles carry an index and checked generation. Releasing an old handle cannot
release or read a replacement slot; restart preserves the generation epoch.
Generation exhaustion is explicit. Pending expiry and clock reversal are checked
iteratively. Public receive/inspect copy into caller buffers and reject overlap
with dispatcher memory. One acceptor and one receiver/sender per endpoint are
allowed; conflicting calls return UtpMuxBusy.

Shared streams borrow an endpoint, not socket ownership. Their deinit releases
that endpoint without closing the sibling's socket. Send references protect the
file descriptor until the physical UDP send returns; the dispatcher mutex is not
held during that syscall. Stop forbids new operations, wakes readers/acceptor,
joins the dispatcher and waits for those active I/O borrowers before closing the
socket. Callers still must join their own client tasks and keep dispatcher storage
alive until all retained stream/handle values are released. The seeder does so.
The old direct-client adapter and single-connection listener remain available.

## Seeder behavior

`session/utp_seed.zig` keeps two private peer workspaces and two private transport
workspaces, plus the fixed dispatcher. The file catalogue/positional read-only
storage and initialization metadata template are shared; mutable caches, parser
buffers, requests and uTP state are separate. One peer ID identifies the seeder.
The source is authenticated before bind/readiness, with the original global
deadline retained through verification and synchronization.

For limits0or>1, a peer reset, timeout or malformed BitTorrent session can end that
peer while another continues. Local integrity/storage, resource or dispatcher
failure stops all work and is returned after cleanup. Default limit1 retains the
old peer-error contract. Completion/cancellation joins the bounded select jobs,
releases pending handles, closes per-peer staging and then stops the dispatcher.
No client task may outlive its shared storage.

Reservations are fixed at startup; [audit-io](io-runtime-audit.json) records them.
The dispatcher needs one runtime job and accept/client tasks use the existing
bounded pool. OS UDP queues, filesystem page cache, worker stacks and whole-process
RSS are separate. No fair-congestion, throughput or memory-performance gain is
claimed. The existing [uTP congestion and platform limits](utp.md) still apply.

## Actual tests and reference teardown

`zig build test-utp-concurrent-network -j1` runs five independent process scenarios.
Two relays deliberately rewrite both client connection IDs to65535, exercising the
wrapped return ID0 on one server port. The first client's DATA stays gated while
the second completes; this proves simultaneous service. Both40001-byte and
4MiB+123-byte data are checked exactly. Other cases verify spoofed RESET/source/ID
isolation, slot exhaustion/reuse, hostile UDP at duration shutdown/port rebind and
interrupted32768-byte verified prefix with a7233-byte resumed tail.

`zig build test-utp-multiplexer -j1` reaches pure routing and real UDP tests for
wrap, collisions, duplicate SYN, capacity, stale generations, ring recovery,
borrow overlap, expiry, malformed data, stop/read/accept/send lifetime and port
reuse. Explicit seed0 fuzz executes64bounded router actions per input. These are
not a public-network security audit or congestion fairness measurement.

The independent reference driver disables TCP, DHT/LSD/UPnP/NATPMP, encryption and
trackers. Two new paired cases exercise actual libtorrent2.1.2 peers, including
large-piece staging. The old driver exited directly after cache_flushed_alert;
that proved disk completion, not an orderly uTP teardown. Wire traces showed
native FIN retransmissions after its UDP session had already gone away.

The revised driver saves the payload count, requests peer pause/disconnection,
and keeps its session alive for at most five seconds until peer disconnection
and its four live uTP-state gauges reach zero. Those gauges are defined by the
[pinned official stats implementation](https://github.com/arvidn/libtorrent/blob/v2.1.2/src/session_stats.cpp).
The native final FIN receives an actual client ACK before the session exits.
This changes test-driver teardown, not native timeout/congestion rules. Original
source and binary fingerprints remain recorded in [progress](progress.md).

```sh
c++ -std=c++17 -I/opt/homebrew/opt/boost/include \
  tests/integration/utp_reference.cc -o /tmp/zt-utp-reference-drain \
  $(pkg-config --cflags --libs libtorrent-rasterbar)
caffeinate -is zig build test-utp-network \
  -Dutp-reference=/tmp/zt-utp-reference-drain -j1
```

The native server must finish within the original four-second post-client guard;
the temporary twelve-second diagnostic guard was reverted. Control traces are
bounded and printed only on test failure, after relay jobs are joined. The full
reference/CLI graph passes20/20. The optional focused target is
`test-utp-concurrent-reference`; it runs the two paired reference cases.
Exact source/build/test hashes and the remaining SDK work are in progress.md.


The later SDK integration moves completed shared streams into two small bounded
final-ACK records, releasing endpoints before their grace expires. An incomplete
FIN during pause may RESET inside the same25ms budget. Finite seeding drains
those records before stop; see [SDK closure and limits](native-utp-download.md).


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](native-v2-utp.md). Earlier checkpoint counts are historical.

Later ReleaseSafe reference tests exposed a native passive-close race even with
the drained reference driver: a client could acknowledge its own FIN and discard
the socket before receiving the server's FIN. All seeders now opt into the
EOF-triggered FIN/ACK policy described in [native v2 uTP](native-v2-utp.md).
Outstanding data must be acknowledged before the FIN is eligible; no deadline
was extended. Generic streams retain their default half-close behavior.

Endpoint capacity is now startup-configurable, from 1 to 512 per socket. The Engine
listener defaults to 32 endpoints. Routing uses an indexed lookup and a shared
datagram pool. See [native uTP multiplexer capacity](native-utp-multiplexer.md).
The fixed two- and four-endpoint figures above are historical.
