# Native transfer and operation deadlines

Native `Engine.start` and `start_v2` accept an overall `timeout_ms` from 1 through
4294967295 milliseconds: at most 49 days, 17 hours, 2 minutes and 47.295 seconds.
The default remains 30000 ms. This extends the execution budget for established large
downloads; it does not lengthen each peer, discovery or tracker operation.

```ts
const started = await engine.start({
    magnet,
    output_path,
    timeout_ms: 6 * 60 * 60 * 1000,
    peer_timeout_ms: 3000,
    source_timeout_ms: 3000,
    seed_after_download: {},
});
if (started.error) throw started.error;
```

| Budget | Maximum | Default and scope |
| --- | --- | --- |
| Native download execution | 4294967295 ms | 30000 ms; applies to v1/v2/hybrid and their automatic-seeding download phase |
| Magnet peer/discovery operation | 60000 ms | 3000 ms; independent from the overall budget |
| Direct Engine v2 connection and handshake | 3000 ms | One shared absolute deadline, including a slow fragmented handshake |
| Direct Engine v2 data inactivity | 3000 ms | Network idle time after handshake |
| Direct Engine v2 useful progress | 3000 ms | Re-armed only after accepting a complete requested block |
| Direct Engine v2 pending request | 3000 ms | Each request keeps its own absolute expiry |
| Tracker/DHT operation | 60000 ms | Existing 3000 ms defaults retained |
| Seeder peer connection | 60000 ms | Existing 30000 ms default retained; persistent serving continues across clients |
| Existing CLI transfer commands | 60000 ms | Their previous admission contracts remain unchanged |
| Browser download/seed APIs | 60000 ms | Separate bounded APIs; this native change does not extend them |

Timeout values remain exact u32 fields at their existing wire offsets. No operation number,
header layout, buffer capacity, worker count or Engine reservation changes. Values above
the maximum, zero, fractional values, NaN and infinity fail explicitly. SDK `global_timeout`
is separate from the short-operation `timeout` validator, so a long download cannot silently
make tracker, source, DHT or seed-peer operations unbounded.

The overall deadline covers network execution. Successful file verification and final flush
are still required before completion; flush and bounded stop cleanup can extend elapsed time.
It does not create an infinite discovery loop or promise new peer availability. Automatic
seeding after a completed download remains persistent until pause/remove/close.

The overall deadline is armed once when a transfer starts and again on each user resume,
force recheck or queue restart. Automatic retries while a transfer awaits peers (backoff,
`connect_peer`, `reannounce`, late web seeds) share that one deadline and are never scheduled
after it. Its expiry is terminal: the failure is `Timeout`, or the last rejected v2 proof
verdict when one was recorded.

## Arithmetic, cancellation and remaining limits

`session/transfer_deadline.zig` checks deadline addition and reports `TimerOverflow` instead
of trapping. Remaining-time subtraction and the operation/global minimum use i96 before
narrowing, including near i64 boundaries. The v2/hybrid data-fetch handoff preserves the
large remaining overall budget; metadata and hash-layer fetches still use short budgets.
The direct v2 connector keeps the same short deadline through connect and handshake.

TCP polling already caps each wait at 25 ms and checks cancellation. Real Node/Bun tests
pause and close active transfers with the maximum overall value without waiting for that
deadline. This does not guarantee preemption of an arbitrary uninterruptible filesystem
or kernel operation.

Native v2 data with a non-null peer timeout now has three independent deadlines: global,
useful progress and the oldest outstanding request. Every read/write uses their minimum,
including a fragmented frame prefix or body. Keepalives, HAVE/choke, uploads and hash requests
do not renew useful progress. Only a complete requested block accepted by the receiver does;
cryptographic verification still happens for the complete piece before writing.

Each request expires independently, even if another block arrived recently. Expiration of a
request, useful-progress or inactivity budget drops that peer with `PeerTimeout`, a peer-scoped
failure: the transfer tries its next peer, then awaits peers with backoff. Only the overall
deadline ends the transfer with `Timeout`. The v1 swarm classifies peer budgets the same way. A choke retains outstanding requests
until acceptance, explicit rejection or expiry. Global time remains fixed across progress.
Direct Engine v2 uses 3000 ms. V2/hybrid magnets retain their configured
`peer_timeout_ms` for inactivity and handshake; useful progress and requests use
`max(3000, peer_timeout_ms)`, still capped by the global deadline. This preserves short
inactivity settings for normally fragmented blocks. The maximum remains 60000 ms. The low-level/CLI `peer_timeout_ms=null` contract retains its
legacy overall deadline. Complete offline resume does not arm a network progress deadline.

Decoded PIECE payload is counted as received before request-age acceptance. Expired or
unsolicited bytes cannot advance verified/written progress. Filesystem/hash/upload work
while waiting also consumes the active budget; it does not artificially renew it. This
is not preemption of arbitrary filesystem calls.

Native execution uses Zig's `.awake` clock, excluding system suspension. An application
deadline based on `Date.now()` counts suspended time differently. Tests reproduced a macOS
Maintenance Sleep of several seconds: the JavaScript gate expired before one second of
native awake time had passed. The test scenario and timing assertions were preserved.
For unattended timing tests on macOS, use a process-scoped assertion:

```sh
caffeinate -is zig build test-sdk -j1
```

The assertion ends with the command and changes no persistent power preference. Benchmark
runs also require a stable, awake host. SDK native network runners now use two dependency
chains, one per runtime, after unit checks: at most two such runners execute together.
Their helpers and browser processes have their own bounds.

## Verification

```sh
zig build test-transfer-deadline
zig build test-transfer-deadline --fuzz=100000 -j1
zig build test-sdk-unit -j1
```

Pure deadline tests cover zero/u32 maximum, signed clock extremes, expiration, checked
addition, wide subtraction and operation limits. SDK tests check exact encoding across
all four native command layouts while preserving short-operation rejection.
`sdk/tests/long_timeout_network.ts` runs five scenarios under each of Node and Bun:
exact v1/v2 data with maximum global timeout, pause/close during a held source, and a valid
v2 peer that receives the actual 68-byte handshake but sends no response. The latter
fails after approximately three seconds. A native trickle test separately proves that
partial handshake bytes do not reset that absolute deadline.

`zig build test-v2-progress-network -j1` runs four additional scenarios per runtime:
keepalive/HAVE every 100 ms, a PIECE frame delivered one byte per 100 ms, an old request retained
while its second block arrives, and regular requested blocks taking more than 3 s overall.
The first three drop the peer around 3 s with exact received/verified/written counters while
the transfer keeps awaiting peers under the maximum overall budget; the positive
case transfers 105538 exact bytes in approximately 6.4 s. The fixture first reproduced the
pre-fix keepalive stall against the maximum overall budget, with its 10 s guard expiring.
Deterministic native tests separately cover oldest-request expiry, control traffic,
nullable legacy behavior and wide clock arithmetic. These timings validate deadlines.

These are deadline/cancellation checks, not a throughput, WAN or memory benchmark.
