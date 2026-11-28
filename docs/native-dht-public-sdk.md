# Explicit DHT listener options

The 2026-11-07 source delta exposes the existing listener configuration through
the native ABI and SDK: `read_only`, `public_bootstrap` with an explicit numeric
resolver and a1..1000ms DNS timeout, and an explicit public-address endpoint.
All options remain disabled or absent by default. No implicit DNS is introduced.
Public addresses must be public unicast and match the listener family. They are
explicit configuration, not a cryptographic assertion from a NAT gateway.

The40-byte request header retains its previous default encoding. Offset8 contains
the read-only bit; offsets24/28 contain resolver/public-address payload lengths;
offset32 contains the public-bootstrap timeout. Optional payloads follow the
existing listen/bootstrap/cache fields. Snapshot/stop reject all start settings.
Old addons reject the new fields rather than silently enabling a partial mode.

The independent SDK fixture sends a positive-control KRPC ping, checks silence
with read-only mode, supplies an explicit loopback DNS NXDOMAIN responder, checks
that discovery stops with the listener, rejects a nonpublic configured identity,
and restarts normally. It does not contact public DNS or the public DHT network.
The build step is `zig build test-public-dht-sdk`; both Bun and Node are required.

The immutable source is `/tmp/zt-dht-public-sdk-20261107`. Its1023-file manifest
and source archive are in `docs/verification/dht-public-sdk`; archive SHA256 is
b3950a758d18dd4167a6e2c93d5ed45e66fc9a3bd9c912b56bf25892b6db72f1.
Focused qualification now passes15 Zig tests (seven behavioral, eight import
sentinels) and seven SDK codec tests, with unchanged snapshot source hashes.
It has not passed the new addon/network or full build/SDK graph. The sealed
focused archive SHA256 is00c37a4c0e73d4d08e6c95128bf24a0ced3526109b2130906e95bda70d3dfa88.
The snapshot contains the TCP restart
baseline plus the DHT handoff and these SDK changes, excluding other mutable
worker modules. Formatting the changed files does not qualify its full graph.

Transfer-level public bootstrap, private-tracker provenance/failover, mapping
lease publication and address withdrawal remain integration work. The listener
options do not establish those behaviors. Three-network address consensus and
its collusion limitation remain documented in `native-dht-completion.md`.
