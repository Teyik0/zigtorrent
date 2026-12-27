# Native uTP transport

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
| Seed workspace | 3406464 | Two peer/transport workspaces, shared storage and UDP dispatcher |
| Shared UDP dispatcher | 198872 | Two endpoints, initial SYNs and 64 datagrams per endpoint |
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

The native Engine and TypeScript SDK can explicitly select uTP for v1 magnet
metadata and data. TCP remains the default; automatic transport racing/fallback
is absent. Literal IPv4 peers are tested; discovered uTP SDK peers still need
tracker/DHT fixtures. The explicit CLI supports full v1 metainfo and two
simultaneous seeding peers, with no tracker/DHT/PEX announcement path.
A bounded shared-port listener demultiplexer is now implemented and tested.
No native v2/hybrid uTP dispatch, metadata-only uTP command,
hole punching, idle keepalive or MSE is claimed. The bounded close grace cannot recover
arbitrarily late FINs, RTOs longer than 1.5 s or insufficient remaining global time; no full
TIME_WAIT or general WAN fairness is claimed. macOS aarch64 is tested;
Linux/Windows uTP remain unverified.
Browsers cannot open UDP sockets: their existing WebRTC DataChannel path is separate.

The protocol is implemented independently in Zig from the
[official BEP29](https://www.bittorrent.org/beps/bep_0029.html), with handshake and timing
behavior checked against [official libutp at 2b364cbb0650bdab64a5de2abb4518f9f228ec44](https://github.com/bittorrent/libutp/tree/2b364cbb0650bdab64a5de2abb4518f9f228ec44).
Libutp's [MIT license](https://github.com/bittorrent/libutp/blob/2b364cbb0650bdab64a5de2abb4518f9f228ec44/LICENSE)
was inspected; none of its implementation is vendored or linked. Its dynamic allocations
and pointer collections were not adopted. The external reference is
[libtorrent 2.1.2](https://github.com/arvidn/libtorrent/tree/v2.1.2), under its own license.

The Engine total above includes the current fixed DHT listener reservation.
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
transport choice remains outside this milestone. The later [IPv6 uTP](native-ipv6-utp.md)
checkpoint adds unscoped native IPv6 transfer and seeding.


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](native-v2-utp.md). Earlier checkpoint counts are historical.
