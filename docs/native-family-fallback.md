# Bounded IPv4 and IPv6 discovery fallback

Discovery no longer lets the first silent tracker address consume all remaining
global time when other resolved addresses or trackers remain. Catalog replay uses
only its selected tracker mask when counting alternatives. The same shared
candidate-budget calculation serves v1 and v2 metadata peers, preserving time for
the next address/family in the current discovered batch.

The existing configured operation timeout remains unchanged when the remaining
overall budget can afford all known alternatives. Otherwise the attempt gets at
most its share of that remaining budget. All attempts retain the original overall
deadline, identity, resource bounds and failure classification. A single literal
endpoint remains a single endpoint; no address or alternate family is invented.

Source HTTP/UDP queries now pass their operation deadline to the shared tracker
service. Its temporary Service copy intersects the supplied bound with the current
policy deadline, retaining the original identity and shared records/workspace.
The bound is not stored in the record or written back to the original service or
policy. Periodic announcements retain their original configuration and schedule.
No new task, allocation, workspace or production dependency is introduced.

Evidence: verification/family-fallback/.

- A real localhost UDP tracker first resolves IPv4 and IPv6. The IPv4 socket
  receives a query but remains silent; IPv6 responds within the unchanged global
  deadline. The original source fails with NoPeers. The correction also covers
  managed tracking and catalog replay without mutating the policy deadline.
- A silent IPv6 literal tracker followed by IPv4 also fails before the additional
  tracker-alternative budget is applied. Both direct/managed discovery and replay
  subsequently pass. Tests verify an actual packet reached the silent family.
- Pure candidate-budget tests cover remaining time, preserving configured limits,
  multiple alternatives, overflow and expiry. A tracker-service test proves either
  an expired policy or an expired caller bound prevents opening a UDP session.
-34 initial native tracker/discovery cases pass. The later shared-budget focused
  suite passes too. Earlier tests/binaries are retained with their original scope.
- The original958 addon reproduces SDK Timeout against real HTTP tracker sockets,
  then again with a silent direct metadata peer in the first family. Separate
  failure logs and the pinned addon hash remain available.
- Bun and Node each pass six tracker transfers (v1/v2/hybrid in both family
  directions), checking exact final bytes, received request bytes and closure of
  the silent TCP connection. The metadata-peer fix separately passes six direct
  peer cases per runtime. Final combined TCP/auto coverage is qualified separately
  on the frozen source; the earlier tracker-only addon excludes the peer change.

Frozen960 format/build, native23/23 (2339 passes/one skip), I/O audit and both
auto SDK17/17 and family SDK17/17 targets now pass. The family target checks36
real transfers across Bun/Node, both family directions and v1/v2/hybrid, combining
tracker discovery, direct metadata peers and TCP/uTP auto. Source and binary
archives verify unchanged hashes and readback. Its complete SDK graph now passes119/119 under its separate guard, with unchanged
source and artifact hashes. No package is yet qualified for960.
The preceding958 generic auto checkpoint's complete SDK run is independent and
now passes113/113. No new package or performance comparison is claimed here.

Remaining coverage includes imported-metainfo/data-phase failures, live PEX-only
family replacement, DNS/resolver failure modes beyond the tested locality and
host aliases, and WAN/HTTPS/WSS qualification. These tests are not a complete
Happy Eyeballs implementation or a production Tofu validation. Capacity, hybrid
dual-swarm, product APIs and the dedicated browser/native WebRTC work remain open.


The960-file frozen snapshot also captures concurrent bench/utp README, relay,
relay-test and reserved run.ts updates. They were copied unmodified; their before/
after hashes and diffs are separated in verification/family-fallback/concurrent-inputs.json.
This combined-source regression is not a benchmark qualification or attribution
of those harness changes to this thread. Earlier inherited concurrent runtime
ACK-close changes remain documented separately in the referenced metadata evidence.


Imported-v2 data fallback is now a reproduced remaining failure, not merely
missing coverage: verification/family-data-fallback/imported-observed records
Timeout in phase transferring with complete authenticated metadata,72770 total
bytes and zero received/written/verified bytes. The first TCP candidate is silent
and the healthy other family is not reached before the2500ms total budget. No
runtime fix for that data path is included in960. The retained preliminary
misconfigured diagnostic is explicitly excluded from imported-data success.
