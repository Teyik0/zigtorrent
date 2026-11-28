# Bounded DHT identity checks

The Draft [BEP 42](https://www.bittorrent.org/beps/bep_0042.html), official version
9c5c1dd1b372016e05af84fb34fccac6752ef54a, binds the most significant 21 node-ID
bits to a masked external address and CRC32C Castagnoli. IPv4 uses four bytes;
IPv6 uses its high eight bytes. The remaining ID bits stay caller supplied.
The last ID byte supplies the random selector. Ports do not affect the prefix.

`src/dht/identity.zig` provides bounded, allocation-free `create` and `validate`
operations. It contains the five official IPv4 vectors, an independent bitwise
CRC reference for IPv6, prefix mutations, suffix/port preservation, exemption
boundaries, deterministic hostile inputs and a `std.testing.fuzz` entry point.
`zig build test-dht-identity` reaches the identity tests; `zig build test-dht`
reaches actual lookup decisions. The full test graph includes both modules.

The live lookup applies identity checks after matching source address, transaction,
deadline and any previously known node ID. A noncompliant public response cannot
supply an announcement token or count as a successful candidate. Its decoded peer
and contact referrals remain usable to continue discovery. This follows the BEP's
storage/lookup enforcement distinction rather than disconnecting arbitrary peers.
The existing announcement job selection requires both a successful candidate and
a valid token, so these responses do not become announce_peer storage targets.

The official IPv4 local ranges are exempt. Our explicit interpretation of the
BEP's broader local-network exemption also includes IPv6 loopback, unique-local
fc00::/7 and link-local fe80::/10. Those IPv6 ranges are a documented project
policy, not an enumerated IPv6 list or vector supplied by the BEP. Endpoint
admission still separately rejects unspecified/multicast/scoped-invalid addresses.
The identity codec alone is not an endpoint-admission API.

Tests exercise the actual response handler with public IPv4/IPv6 identities,
including tokens invalidated despite retained peer referrals, known-ID guards,
and legacy local IPv4/IPv6 tokens. They do not establish Internet interoperability.

The API can generate a matching ID when a caller already knows its external IP.
Current CLI/SDK lookup and seeding still use a random outgoing ID. Reliable external
IP observations/consensus and automatic public identity replacement remain
absent. Outbound lookup still uses explicit bootstrap; an optional
[Engine listener](native-dht-listener.md) owns its bounded routing/cache. A
[separate incoming DHT service](dht-server.md)
now returns observed top-level IP fields and derives its ID from its explicit bind
address. It now has a [bounded verified routing table](dht-routing.md) and an
explicit [restart cache](dht-routing-cache.md), but still
has no NAT identity consensus. Full BEP42 support is not
claimed. No operating-system networking, allocation or external dependency was
added to the identity algorithm, and no third-party implementation was copied.
