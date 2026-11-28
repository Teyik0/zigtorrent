# Native DHT completion work — 2026-11-06

Status: native listener integration implemented and focused checks passed; not
an engine/SDK or frozen-source qualification certificate. Existing dirty files,
logs and artifacts retained. No commits or global builds started by this worker.

## Implemented paths

- `src/dht/bootstrap.zig`: optional explicit DNS resolver contract, no implicit
  resolver discovery or public network enablement. IPv4/IPv6 queries follow the
  listener family. Three built-in bootstrap names rotate at a fixed 60-second
  retry interval while the routing table has no good nodes. Each resolution has
  a configurable maximum of 1000 ms and 16 returned endpoints, with local,
  unspecified, shared-address and multicast destinations rejected. No hardcoded
  numeric fallback; fallback is the next hostname. DNS answers remain hints:
  existing ping/correlation/BEP42 validation gates admission.
- `src/dht/listener.zig`, `server.zig`: optional `public_bootstrap` and
  `public_address` pass through listener configuration into the running service.
  Explicit public address controls BEP42 identity at startup and takes priority
  over observations. Caller must supply only an authorized, validated address,
  including a future correlated configured-gateway NAT-PMP result.
- `src/dht/routing_wire.zig`, `routing_session.zig`, `public_identity.zig`:
  compact top-level response `ip` is used only after outstanding endpoint,
  transaction, expected identity and BEP42 checks. Eight fixed evidence slots,
  five-minute windows, one vote per IPv4 /24 or IPv6 /48, three agreeing networks.
  Ports do not affect agreement. Private/local observations and cross-family
  votes are refused. A single host or subnet cannot select identity by port or
  address churn. Consensus rekeys the live server and rebuilds routing state;
  observers are requeued for fresh checks, status publishes the new identity.
- Tests remain reachable through the existing server import; the dedicated
  `src/dht_completion_test.zig` provides an isolated root without shared build edits.

## Privacy boundaries inspected

`src/session/discovery.zig` already rejects DHT and explicit peer hints for cached
private torrents and rejects magnet tracker URLs absent from the metainfo
catalog. `src/session/engine.zig` has private-DHT rejection paths and assigns inbox
privacy after metadata. These checks do not prove complete BEP27 compliance:
unknown-metadata discovery, tracker catalog provenance, active-tracker failover
and disconnection of old-tracker peers require core review and integration.
No changes to these shared files or to privacy policy were made here. Requests
were sent directly to core, Fast and webseed owners. Webseed URL provenance must
remain separate from peer-discovery admission and must not enable DHT/PEX/LSD.

## Verification and preserved failures

- Initial attempted direct `zig test` rooted in `src/dht/bootstrap.zig` failed:
  sibling imports outside the Zig module root. Corrected with dedicated src root.
- Public bootstrap filter: 2 tests passed (including root test).
- Evidence/subnet churn/expiry: 3 tests passed (including import tests).
- Listener lifecycle, real local UDP, cache teardown, cancellation: 10 passed.
- Existing routing/session/wire/cache suite: 49 passed before final new response
  observation test; four ordinary fuzz seed tests, not a fuzz campaign.
- `zig fmt --check build.zig src`: exit 0 at the intermediate checkpoint.
- Final focused run/log and hashes recorded below after completion.
- `zig build`, `zig build test`: not run; global build lane reserved to core.
  No public Internet probe, SDK qualification, large fuzz or benchmarks run.

## Remaining completion work and limits

Engine native callers already receive the extended listener Config type, but SDK
bindings expose neither new option yet. Transfer lookup/announcer paths still
use their existing explicit single endpoint; automatic service bootstrap does
not automatically turn those transfer paths into shared-routing lookups.
Core must integrate NAT-PMP address/gateway trust and address changes, SDK config,
and BEP27 provenance/failover before claiming the full requested scope complete.

Three colluding networks can still influence observed identity; this is a bounded
multi-observer policy, not authenticated global-address proof. Votes expire only
on new observation; a chosen explicit address is fixed until listener restart.
Bootstrap DNS can pause the service for up to one second; cancellation propagates.
DNS TTL is not retained; fixed retry applies only to empty-good-node recovery.
Reserved documentation/benchmark address ranges are not comprehensively filtered.
No assertion of full public DHT interoperability or zero post-start allocation
qualification is made from these targeted tests.

BEP5/BEP32 existing codec/routing behavior is extended here. BEP42 has live service
identity selection, but transfer announce identity and NAT integration remain
open. BEP43 outgoing lookup/announce already uses read-only signaling. Listener Config
now also exposes explicit `read_only`: routing queries carry top-level ro=1 and
the server does not answer incoming queries (real local UDP test). BEP44, BEP46 and BEP51 remain separately
unsupported; this transfer-discovery work adds no arbitrary-item or sampling API.

## Official references reviewed

- https://www.bittorrent.org/beps/bep_0005.html
- https://www.bittorrent.org/beps/bep_0027.html
- https://www.bittorrent.org/beps/bep_0032.html
- https://www.bittorrent.org/beps/bep_0042.html
- https://www.bittorrent.org/beps/bep_0043.html

## Final local evidence

`docs/evidence/dht-20261106/focused.log`: 165 tests passed, exit 0.
`focused-final.log`: 166 passed, exit 0, after read-only wire/service implementation.
`readonly.log`: 4 passed, exit 0, including newly added real-UDP silence test.
`fmt-final.log`: empty, exit 0. `sources.sha256` records the final changed Zig
sources; the 166-test run precedes the additional listener test and formatting,
so no frozen full-suite certification is implied. Eleven ordinary fuzz seed
tests ran; no extended fuzz worker campaign was requested or claimed.

The first failed invocation was:
`zig test -O Debug --dep zigtorrent -Mroot=src/dht/bootstrap.zig -Mzigtorrent=src/root.zig -fno-emit-bin`.
It exited 1 with outside-module-path errors for sibling imports, not a parser
failure. Subsequent commands use `zig test src/dht_completion_test.zig -O Debug`.
No `src/root.zig`, build, binding, SDK, session, NAT-PMP or inventory document was
edited by this worker. Remaining scope is explicitly open, not marked complete.
