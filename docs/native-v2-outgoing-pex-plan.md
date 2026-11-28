# Useful outgoing v2 PEX completion gates

Implementation and focused evidence are now recorded in
[native outgoing PEX](native-v2-outgoing-pex.md). The948-file frozen global
qualification now passes native23/23 and complete SDK107/107 on its protected
retry. Both frozen minute-cadence checks pass and the75-file local package is
sealed; the first SDK failure and the package public-network retry remain
archived. This checklist remains the acceptance scope.

Incoming v2/hybrid PEX remains implemented. The
[listen-port prerequisite](native-v2-pex-listen-port.md) enables correct endpoint
identification; it does not complete outgoing publication.

The data downloader currently has one outgoing connection while its optional
incoming manager serves two peers. A bounded shared contact registry can connect
these paths without adding workers, dynamic allocation or a discovered-peer
pointer graph. Existing `peer/pex_publish.zig` supplies transactional snapshots,
adds/drops, the full-write commit and the sixty-second cadence.

A qualifying implementation must satisfy these concrete checks:

1. Register a candidate only after its BitTorrent handshake succeeds. Remove it
   on every completion, failure and cancellation path. Discovered but unconnected
   tracker/DHT/PEX candidates must never become published contacts.
2. Retain the actual wire handshake info hash. Hybrid v1 and v2 peers must not
   receive contacts belonging only to the other swarm. Metadata identity alone
   cannot establish the connection's swarm.
3. Keep a verified outgoing endpoint. An incoming TCP peer's observed ephemeral
   source port is not publishable; its optional BEP10 listen port may identify a
   different endpoint without claiming the outgoing/reachable flag. Do not infer
   a UDP listener from a TCP `p` field.
4. Exclude the recipient, duplicate endpoints, private torrents and local-address
   contacts sent to public recipients, including mapped-address canonicalization.
5. Use the recipient's current negotiated PEX ID. Honor remapping and zero;
   update the published snapshot only after the entire network write succeeds.
6. Observe disconnects while the recipient is idle. Batch the corresponding
   drops at the minute boundary, without extending bounded peer/overall deadlines.
7. Demonstrate utility with a real three-party transfer: the recipient knows only
   Zig, learns the sole useful provider from Zig's outgoing PEX, then retrieves
   exact selected bytes. Include v2/hybrid, TCP/uTP, private exclusion, directional
   remapping/zero and bounded lifecycle regression tests.

An empty message, a list of unconnected candidates, an ephemeral port or a
successful incoming-only relay test cannot satisfy this gate. Pure-seed and
browser/WebRTC integration remain explicit parts of the global readiness review;
this plan does not transfer ownership of the dedicated browser/RTC work.
