# Automatic authenticated-layer transport fallback

An automatic v2/hybrid metadata acquisition may obtain authentic metadata from a
TCP peer which rejects the subsequent BEP52 hash request, while the same endpoint
has a useful uTP peer. Previously HashRequestRejected ended acquisition without
trying that alternate transport. The phase-local correction in
src/session/v2_layers.zig permits that one additional rejection class; global peer
failure classification remains unchanged. Explicit transport remains explicit.

The alternate uses the existing absolute deadline and bounded two-attempt path.
Malformed proof and Merkle root mismatch are not treated as successful metadata,
and proof hashes are not published before authentication. No dependency, heap
allocation or new retry loop is introduced.

Evidence in verification/hash-reject-transport includes a native regression which
fails before the change,16 targeted native passes and a SDK regression which fails
against the old addon. The newer candidate passes20 actual SDK cases (ten per
runtime): pure/hybrid, v4/v6, BTMH/dual/BTIH automatic routes and explicit TCP
negative cases, with exact output or zero writes respectively. Corrupt alternate
proofs remain negative native cases.

The earlier ready991 full SDK generic hybrid IPv6 HashRequestRejected is retained
as failed evidence. Its exact network topology was not preserved by the original
cleanup helper; ten later diagnostic matrices did not reproduce it. The controlled
regression demonstrates and fixes a reachable failure, without proving identity
with every possible cause of that historical failure.

The final994-file source/archive and pinned C++ references are immutable. Format
and build pass. Its first full native attempt fails on NoSpaceLeft during
compilation, not a passing qualification. After exact-byte artifact compression,
the unchanged-source recovery passes native23/23 (2374 executed passes/one skip
plus cached groups), I/O audit and full SDK171/171. Source/archive, references,
runner hashes, terminal logs and binaries are independently verified in
verification/hash-reject-transport/independent-recovered-integrity.json. Later
super-seed controller changes are a distinct source and are not included in this
SDK qualification. This is functional evidence, not a
performance benchmark or production Tofu migration.
