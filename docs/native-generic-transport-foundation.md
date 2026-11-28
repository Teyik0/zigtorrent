# Generic transport fallback foundation

The v1 swarm and v2 proof fetcher now accept an optional transport_fallback flag.
Defaults and explicit transports remain strict. Generic Engine/SDK starts are
not yet wired; this checkpoint is a native foundation, not product completion.

The swarm retries connectivity failures once with its existing worker and uTP
workspace. The failed connection is closed before retry; scheduler leases,
availability and outgoing PEX publication are released. Verified pieces remain
committed. Actual established transport determines PEX flags, even when the
initial preference differs. Authentication, storage, cancellation and resource
failures are not alternate-transport triggers. Original total deadline remains
binding; peer timeout applies to each attempt.

Metadata and layer hydration share the same bounded transport-attempt budget:
initial attempt gets at most half remaining total time and3000ms; alternate gets
at most remaining time and3000ms. Both use the same identity and original global
deadline. Layer proofs remain authenticated before hash publication. Required
nonoverlapping uTP buffers are checked before opening either transport. Cleanup
has a bounded25ms grace within the original deadline, including after an attempt
has timed out. No additional production worker, workspace or allocation is added.

Evidence is in verification/v1-transport-fallback/. A refused-TCP proof fetch
fails before the change, then passes with exact authenticated hashes. IPv4/IPv6,
corruption isolation and invalid buffers are covered. A TCP peer completes the
handshake and receives a hash request before stalling; it observes EOF before
the alternate uTP handshake, which uses the same identity.32 focused tests pass.
Two test-only compilation errors (local declaration shadow and missing optional
handshake argument) are retained separately from runtime results.

Eight v1 UDP integration cases pass, including refused-TCP fallback and a valid
TCP prefix followed by stalled remaining data. The latter verifies exact final
bytes, completion only after flush, one32KiB piece from TCP and only the remaining
piece from uTP. No stale lease prevents progress. The original negative v1
integration result is retained. Focused mutation cases run during unit tests;
this is not a new full fuzz campaign or a performance comparison.

Full frozen format/build/native/audit and explicit SDK transport regression pass:
native23/23,2331 passes/one skip, audit and SDK19/19 steps. All956 source hashes
and archived artifacts verify unchanged. See verification/v1-transport-fallback/result.json. This source includes the earlier metadata snapshot's concurrent uTP
ACK-close changes, preserved unchanged. The previously qualified953-source
SDK package does not include this new work. Generic magnets/SDK auto, automatic
family switching, capacity, production Tofu, WebRTC/browser and final independent
native/C++ benchmarks remain open.
