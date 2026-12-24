# Bounded UDP seeder announcements

The native seeder now registers with UDP trackers, remains registered through
periodic announcements and attempts a final stopped notification on graceful
termination. This is a seeding lifecycle, not complete tracker/swarm compliance.

## Entry points and policy

SDK start_seed accepts announce_trackers (default true) and tracker_timeout_ms
(default 3000, range 1–60000). Trackerless metainfo still works. Setting
announce_trackers false disables both catalogue parsing and tracker networking.
The existing seed CLI is unchanged. The new finite CLI command enables trackers
and prints its final phase/counters/error, including on timeout:

```
zig-out/bin/zigtorrent seed-trackers file.torrent 0.0.0.0:6881 source 30000 2
```

The listener opens only after all source pieces verify. Announcements use its
actual port and the same peer ID as TCP handshakes; the per-execution key remains
stable across tracker failover. Resume creates a new execution and identity.
The default SDK listener remains loopback: public reachability/NAT mapping is
not inferred from a successful announce.

The BEP 12 catalogue borrows URLs from retained metainfo. It has at most 64 URLs
in 64 nonempty tiers, URL lengths at most 2048 bytes and 32768 bytes in total. An
announce-list overrides announce. Invalid lists return explicit errors; entries past
the capacity are validated and dropped, keeping the first ones in tier order. URL order is
shuffled once per execution inside each tier; the first successful candidate
is promoted within its tier. Each round begins at the highest tier and tries
candidates until one succeeds. Unsupported schemes are visible failures, never
silently treated as implemented. HTTPS/WS(S) transports remain absent.

## Timing, identity and shutdown

A separate task runs alongside the listener and active TCP peer. It sends
started until a tracker confirms registration, then regular announcements at
that tracker's interval. A zero interval is raised to one second. A complete
source never sends completed. Entire failed rounds back off from 15 seconds to
3840 seconds, capped without overflow. The pure schedule is tested with a virtual
clock, recovery and hostile integer arithmetic.

Each tracker session retains its UDP socket/source port and connection ID for
strictly less than 60 seconds, reconnecting after expiration. Adjacent transaction
IDs are distinct; replies require the expected remote address and transaction.
Each exchange is bounded by its operation deadline and 128 received packets.
Tracker/DNS/unsupported-protocol failures keep the direct seeder available and
are exposed separately from fatal source or transfer failures.

On pause, remove, finite service completion, CLI timeout or close, the task
attempts stopped with final fully-sent data-block bytes. Confirmed trackers have
priority. Trackers whose started response was lost are attempted afterwards;
an explicit rejection is not treated as registration. All stop attempts share a
1000 ms network budget and do not retry indefinitely. The cancellation-protected
cleanup then closes every UDP socket. A lost datagram, exhausted budget or abrupt
process termination can still leave a stale remote registration until expiry.
Arbitrary OS stalls are outside the wall-clock guarantee.

## API diagnostics and memory

TransferSnapshot.tracker is immutable and contains enabled, phase, announces,
failures and error. Phase is disabled, announcing, waiting or stopped. Announces
counts successful replies including stopped; failures counts failed attempts.
A successful later reply clears the last error while preserving its count.
Known errors retain their numeric ABI code and diagnostic text; unknown errors
use NativeFailure. Transfer failure remains the separate snapshot.error field.
The current ZTS5 header is 164 bytes, retaining tracker fields at their ZTS4
offsets and adding independent DHT diagnostics. Transfer/tracker/DHT texts are
each limited to 128 bytes. See [DHT seeding](dht-seeding.md) for offsets. Old
snapshot formats decode with disabled trackers where those fields are absent.

Two native slots share the existing fixed I/O worker/task pool. DNS resolution
and the following UDP exchange reuse the same packet/peer scratch sequentially;
no operation retains it across the next phase. Each seeding
slot reserves a 771,296-byte tracker workspace inside its startup workspace and
at most 64 UDP sockets, opened only for trackers that answered; at most one tracker task runs per seed. No allocator
fallback, recursion or unbounded request queue was introduced. A saturation test
fills all prewarmed workers, verifies ConcurrencyUnavailable and stopped status,
then checks that every task slot is released without pool denial. The recorded
macOS aarch64/Zig 0.17.0 Engine size is 29,764,800 bytes, excluding the separately
budgeted binding buffers, stacks, JS runtime and kernel socket storage. This is
not RSS or a performance comparison.

## Evidence and remaining limits

Six independent Zig integration cases cover IPv4, IPv6, periodic announcements
while serving data, exact upload counters, idle timeout cleanup, lower-tier
fallback a lost started response followed by stopped, and explicit CLI diagnostics for unsupported schemes. They validate URLData,
identity, port, key, source port, connection reuse and transactions. The SDK's
actual Bun/Node runners additionally validate default announcements, disabled
mode, typed unsupported-scheme errors, periodic state and pause cleanup.

Current DNS selection takes the first address matching the listener family and
retains it for the session. Address rotation/refresh and dual-family listeners
are not delivered. Downloads now have their own bounded UDP lifecycle; see
[download trackers](download-trackers.md). Network scrape, HTTPS/WS(S), PEX and complete
browser/WebTorrent integration remain absent. No third-party tracker
interoperability or comparative performance result is claimed.

References: [BEP 3](https://www.bittorrent.org/beps/bep_0003.html),
[BEP 12](https://www.bittorrent.org/beps/bep_0012.html),
[BEP 15](https://www.bittorrent.org/beps/bep_0015.html).

Explicit-bootstrap DHT seeding publication is now available; see [DHT seeding](dht-seeding.md).

Plain HTTP trackers were subsequently implemented for native discovery and
download/seeding lifecycle; see [HTTP tracker capabilities](http-trackers.md).

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
