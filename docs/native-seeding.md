# Native SDK v1 seeding

`start_seed` now runs the real verified TCP or explicit IPv4 uTP seeder through the shared native Engine
and both asynchronous SDK backends. This is a working local seeder, not a complete
swarm implementation or a Tofu readiness claim.

## API and lifetime

The input is a v1 `.torrent` Uint8Array, up to 1 MiB. The engine copies it into the
selected preallocated slot before starting its worker. Single-file sources use an
exact file path; multi-file sources use an exact root directory, up to 64 files.
The seeder revalidates every piece before opening its listener. Port zero selects
an ephemeral port; the default is loopback, never automatic public exposure.
TCP accepts literal IPv4/IPv6 addresses; uTP accepts literal IPv4 and unscoped IPv6; see [IPv6 uTP](native-ipv6-utp.md).
Scoped IPv6 is explicitly rejected.

Poll snapshot until `listening` is true and use `bound_address`. Metadata and
verified reads use the same APIs as downloads. Source storage remains owned by
the slot after pause, completion or failure, until resume/remove/close. Resume
reopens and rehashes the source and may choose a new ephemeral port.

The default connections_limit of zero accepts connections until
cancellation. Values 1–128 stop after that many accepted connections, including
failed ones. A completed bounded service means its connection quota ended, not
that any peer downloaded the whole torrent. There are at most two active peers, each with private buffers and BEP 9 state.
See [concurrent seeding](concurrent-seeding.md) for admission and shutdown.
Each persistent client has an operation timeout of 1–60,000ms, renewed for each
operation. Active connections may outlive one window; silent peers expire. Malformed,
disconnected and expired clients are isolated in persistent mode; source
corruption, disk errors, resource failures and cancellation end the service.

Pause cancels the pending accept and both clients, then joins every worker. Remove/close additionally
release source handles. The CLI retains its original finite timeout and default
one-connection contract; persistent behavior is an explicit SDK configuration.

## Counters and bounds

Snapshots distinguish download/seed mode and add listening, accepted connections,
active connections, peer errors and uploaded_bytes. Uploaded bytes count fully
sent data-block payloads only, excluding protocol/metainfo/partial sends. Atomic
observations are not an event history. Counters return CounterExhausted rather
than wrapping. Counters reset on resume. Downloads now expose uploaded payload bytes, active
data connections and peer errors too; only listener accepts remain seed-only.

The slot reuses the larger download workspace through aligned byte storage and
typed pointer views. No multi-megabyte union projection is placed on a worker's
256 KiB stack. Source verification and per-peer piece caches/BEP 9 buffers use preallocated
storage. The startup parser and active peer workspaces share the same aligned
byte region, used in separate phases. The Engine structure is 31,130,432 bytes on the recorded
macOS aarch64/Zig 0.17.0 audit; binding and JS budgets are separate. Each v1
peer workspace now reserves 1,360,768 bytes, while the complete seed service
reserves4,058,968bytes. Its runtime overlay now includes two private uTP
workspaces and the shared dispatcher; the runtime phase determines its size. Large
v1 pieces use one anonymous Stage per active client: four descriptors/256 MiB
maximum temporary payload across both Engine slots, on macOS/Linux. Native v2/hybrid now also supports64MiB
pieces with a1,622,912-byte peer and4,584,280-byte server workspace. Both versions
have the same four retained Stage descriptor/256MiB seeding bound. Browser
transfers and legacy portable helper admissions remain1MiB. These are structural and logical disk
capacity bounds, not RSS or reserved physical disk space.

## Verification and remaining work

`sdk/tests/seeding_network.ts` runs in actual Bun and Node processes. It tests
metadata serving, cross-file data blocks, malformed and timed-out clients,
pause/resume/listener cleanup, finite IPv4/IPv6 sessions, source corruption,
exact 1 MiB metainfo, seed-to-magnet native transfer, and the SIGTERM example.
Core tests cover option bounds, failure classification and atomic monitor state;
ABI/codec tests cover truncation, capacity and source-buffer ownership.

Verified automatic download-to-seed and explicit persistent v1 uTP are available;
see [uTP seeding](native-utp-seed.md). Direct partial-source seed admission,
seeder PEX and native WebRTC remain absent. Browser WebRTC seeding uses its own
SDK API and JS network adapter. Native WS(S) tracker transport is not implemented.
UDP seeder registration is now available; see [seeder trackers](seed-trackers.md).
An independent libtorrent uTP-only client receives exact data from the persistent
SDK server under Bun and Node. This is not a comparative benchmark.

Explicit-bootstrap DHT seeding publication is now available; see [DHT seeding](dht-seeding.md).

Plain HTTP trackers were subsequently implemented for native discovery and
download/seeding lifecycle; see [HTTP tracker capabilities](http-trackers.md).

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](native-v2-utp.md). Earlier checkpoint counts are historical.
