# DHT publication for mutable native downloads

The persistent incoming listener now owns one optional DHT publisher, alongside
its peer service. Both use the same authenticated torrent and actual listening
port. This covers dynamic v1/v2/hybrid magnets and direct v2/hybrid admission;
it does not create a second listener or a second tracker lifecycle.

Verified checkpoint: 26 DHT SDK cases pass, 13 under Bun FFI and 13 under
Node-API. Required native regressions pass 19/19 steps, 1,772/1,773 tests with one
host-alias skip. Debug/ReleaseSafe units pass 1,383/1,383 each; the full SDK
regression graph passes 85/85 steps. This document does not declare full Tofu readiness or BEP5 compliance.

## Network decisions

A DHT lookup only discovers peers. Publication separately obtains a recent token
and sends announce_peer to the responding node. The publisher uses an explicit
peer port: its own UDP DHT socket has an ephemeral port, which is different from
the TCP/uTP listener. Using implied_port would advertise that wrong port. These
are the distinct operations specified by [BEP5](https://www.bittorrent.org/beps/bep_0005.html).

Manager creates its node ID once, before metadata discovery. Source peer lookups
receive that same identity. The publisher starts only after metadata has been
authenticated and the prepared listener has attached to its existing socket.
File-priority and range epochs stop and join incoming data workers before changing
storage, while leaving this publisher running. Pause, failure and cancellation
join publication before publishing worker completion; resume restarts one publisher
with the retained node ID and listener port. Its UDP source port may change.
Removal and engine shutdown finally close the retained listener.

Private metadata is rejected by Manager before publisher startup, in addition to
caller checks. No private announcement is permitted under
[BEP27](https://www.bittorrent.org/beps/bep_0027.html). An unresolved magnet does
not yet disclose whether metadata is private; the SDK exclusion test resolves
its v1 metadata from an explicit origin and verifies no DHT query or publication.
It does not establish that every unresolved private magnet avoids an initial lookup.

Hybrid publication retains the selected bootstrap namespace: BTIH or the first
20 bytes of the authenticated SHA256 hash. It does not announce both swarms.
See [BEP52](https://www.bittorrent.org/beps/bep_0052.html) for the two identities.
No native WebRTC, automatic public bootstrap, external-address consensus, NAT
mapping or automatic TCP/uTP fallback is introduced by this change.

## Memory and concurrency

The publisher borrows Prepared.session.workspace.dht, outside the storage scratch
and uTP multiplexer overlay. The previous direct-v2 publisher and scratch borrowing
are removed. There is one publisher future per handle and no new large workspace.
Worker and task-pool limits stay at 24 and 32 respectively. The measured Engine
reservation is 31,457,856 bytes (+192 from the preceding checkpoint); Manager
is 880 bytes (+80). Both seeder workspaces are unchanged and each native bridge
remains 18,913,856 bytes. The 32-exchange audit has 64 balanced leases, peak24
including startup, zero held and zero denied; it is not an RSS bound.

The conservative POSIX call-site count for one active v1 uTP handle is ten:
main, tracker, two outgoing peers, one reservation-expiry timer, incoming manager,
at most two incoming peer/accept tasks combined, DHT publisher and incoming Mux.
V2 uses one outgoing data worker, reducing this count to nine. TCP removes the Mux.
Two v1 uTP handles plus a global DHT service and checkpoint task therefore give
22 workers. This is a source-based budget, not a measured workload peak. Transient
join overlap and other platforms remain unmeasured.

The bounded test holds 22 simulated tasks, occupies the two remaining workers,
requires the next publisher start to return ConcurrencyUnavailable, then releases
all tasks and successfully retries. It checks quiescence, balanced leases and no
pool allocation denial. It does not run two real downloads with four live clients.

DHT diagnostics now increment counters with at most 64 CAS attempts and explicit
CounterExhausted. Publisher phase takes priority over concurrent peer lookup phase.
The public SDK shape stays unchanged: each field is atomic, but the fields do not
form a globally transactional snapshot. A publisher round records its own failures;
a concurrent lookup error can no longer hide that round's Timeout. Deterministic
red/green evidence covers this interleaving. Counter exhaustion terminates the task
with a diagnostic instead of wrapping or retrying an exhausted counter forever.

## Tested API

Existing options suffice, with no new SDK opcode or dependency:

```ts
const result = await engine.start({
    magnet,
    output_path,
    dynamic_selection: true,
    seed_after_download: { listen_address: "127.0.0.1:0" },
    dht_bootstrap: "127.0.0.1:6881",
    transport: "tcp",
});
```

The bootstrap above is an explicitly supplied local DHT node. Match its address
family to listen_address. Tracker discovery, selection, reservations and read
fences retain their existing APIs. Snapshot.dht exposes phase and bounded counters.

The isolated runner is zig build test-dynamic-seed-dht-sdk. Its ten public routes
per runtime cover TCP/uTP with v1/v2/hybrid magnets and direct pure/hybrid v2.
A real UDP fixture validates hash, ID, binary token, transaction and advertised
port; it rejects duplicates across priority/range epochs, requires silence while
paused and requires one new publication after offline resume with the same ID/port.
Remove/close must permit rebinding. Three private cases cover v1 magnet metadata
and direct v2/hybrid rejection. All 26 SDK cases execute IPv4 loopback on macOS
arm64. Separate native Manager tests exercise TCP/uTP with IPv4/IPv6, and existing
announcer tests exercise token renewal, hostile ACK validation and cancellation.
The new SDK matrix does not wait 900 seconds or exercise two downloads at once.

The preceding [dynamic incoming seeding checkpoint](native-dynamic-seeding.md)
remains archived independently. Full browser Engine parity, native WebRTC,
persisted verification state, SDK event adaptation, actual Tofu
migration and fair final benchmarks remain open. No Tofu files are modified and
no integration-ready message is sent at this stage.


## Reproduce and inspect evidence

The [498-file manifest](verification/2026-11-03-dynamic-seeding-dht-source.sha256)
hashes to `5f56657f5f80e944b589a56fdee72f4b25549ddab0be604b49cb09626513fa98`.
The normalized [source archive](verification/2026-11-03-dynamic-seeding-dht-source.tar.gz)
is 1,382,596 bytes, SHA256
`46a2b988ed114d91c5421a92cbe2cf8d6b6c039ab224f326337dc5c88fa7a8e4`.
All members and the live tree were verified against the manifest before the next
implementation milestone. Documentation is outside the source archive.

[Check details](verification/2026-11-03-dynamic-seeding-dht-checks.json),
[16 preserved logs](verification/2026-11-03-dynamic-seeding-dht-logs.tar.gz),
[artifact hashes](verification/2026-11-03-dynamic-seeding-dht-artifacts.json),
[toolchain hashes](verification/2026-11-03-dynamic-seeding-dht-toolchain.json) and
[the memory audit](verification/2026-11-03-dynamic-seeding-dht-io-audit.json)
retain the evidence. The log archive includes the genuine deterministic RED and
an earlier test-only compile error; they are not reported as successful runs.

On macOS arm64, Zig0.17.0, Bun1.4.4 and Node24.4.0, run sequentially:

```sh
zig fmt --check build.zig src
zig build -j1 --summary all
zig build test -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1 --summary all
zig build test-unit -Doptimize=ReleaseSafe -j1 --summary all
zig build test-dynamic-seed-dht-sdk -j1 --summary all
zig build test-sdk test-partial-seed-sdk-reference test-dynamic-seed-sdk-reference -Dpartial-seed-reference=/tmp/zt-partial-seed-libtorrent-20261102 -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1 --summary all
zig build audit-io -j1
cd sdk
bun run check
bun run lint
```

The complete SDK graph includes 178 Bun and 6 Node units, 20 incoming mutable
cases, 26 new DHT cases, 36 static partial cases and 16 static plus 16 dynamic
independent libtorrent cases. Types426source/69declaration and lint214files pass.
Existing deterministic simulation2 and swarm6 pass in the native graph. No new
whole-engine fuzz coverage is claimed from the DHT monitor tests.

Linux x86_64-musl CLI/addon cross-build passes7/7 with isolated local/global caches
and --cache-poison=poisoned, retained under
.zig-cache/checkpoints/dynamic-seeding-dht-linux-x86_64. ELF architecture and full
program/section file extents, alias equality and hashes were validated; artifacts
were not executed. Native bit reproducibility across paths is not proven. Browser
bundle/WASM hashes remain unchanged; browser RTC was not rerun for this native lot.

The later [global-availability checkpoint](native-global-availability.md) exposes
the native bitmap and derived counters, without adding a native history ring.
