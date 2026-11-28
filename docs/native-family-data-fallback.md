# Imported v2 data candidate fallback

The reproduced960 failure imports authenticated v2 metadata, then stalls on the
first TCP data peer until the2500ms global deadline. A healthy other-family peer
is already known. The snapshot remains transferring, with72770 total bytes,
zero received/written/verified bytes and two peer errors. The negative diagnostic,
its input mistake and all original logs are retained in
verification/family-data-fallback/.

The working correction reserves initial time for eligible known candidates. The
count includes queued PEX contacts and unconsumed direct discovery addresses,
deduplicates them, excludes active/done endpoints and honors strict uTP hints.
Explicit direct-source promotion/revival is counted without changing the pool.
Active discovery preparation is not read or awaited merely to compute the count.
The fixed candidate/source capacities bound all counting work.

Candidate selection precedes budget calculation. The original configured peer
policy is restored after each candidate. TCP/uTP alternation shares the initial
budget and recalculates remaining candidate time after a data failure. Initial
handshake and pre-data stalls are bounded without replacing the global uTP
connection lifetime. A requested nonduplicate block releases the initial ceiling;
ordinary control traffic and invalid/duplicate blocks do not. Verified pieces
remain committed when changing peer or transport. A temporary local rate wait
also releases the initial ceiling, since local admission is not peer inactivity.
An explicitly unlimited idle policy is restored after initial useful progress.
No worker, workspace or production dependency is added; all state is fixed or
borrowed and no production allocation is introduced.

Focused evidence includes72 native tests covering candidates, discovery work,
v2 download, deadlines, local quotas and the uTP global ceiling. Real Bun TCP and
Node auto imports pass v2/hybrid in both family directions. A real stalled peer
can complete its handshake, advertise pieces and receive requests without serving
data; the other family still completes exact files. In the Node auto prefix
case,32768 bytes are committed by the first peer and only40002 bytes are uploaded
by the healthy source. A globally rate-limited healthy uTP transfer exceeds the
initial5000ms candidate window and still completes exact files within its12000ms
global deadline. These duration assertions are correctness checks, not benchmarks.

Frozen962 now passes format/build, native23/23 (2346 passes/one skip), audit,
SDK auto17/17 and the expanded family target33/33. The family target completes92
real exact-byte transfers across Bun/Node: tracker/metadata and imported data,
TCP/auto, both family directions, pure/hybrid, handshake/data stalls, retained
prefixes and slow progressing TCP/uTP. Its progressing cases exceed5000ms without
being cut off. The final addon SHA256 is
41208e359db0f80be4d32d2c11da636492e2078ecc6ab9d933f58bbc8e4c66a7.
All962 source hashes and source/binary archive readbacks verify. The Engine stays
35633984 bytes; audit reports64 startup-following slot acquisitions/releases,
peak24 and zero slots left in use. Full SDK qualification has observed required-step failures under both Bun and
Node in magnet_drip: a100ms byte-idle policy incorrectly becomes an absolute
first-block ceiling. The completed graph reports102/135 successful steps and2 failures; dependent
steps are not all run and all original logs remain retained. This checkpoint is not full-SDK-qualified; the compatibility refinement
is tracked with the dynamic fallback work. No new package is claimed.

Eight independent Bun/Node cases also pass against the pinned standalone libtorrent
2.1.2.0 C++ uTP source: pure/hybrid, both family directions, an imported metainfo
and a first-family TCP peer that completes handshake but serves no data. Each
C++ report confirms incoming uTP and72770 uploaded bytes; exact destination bytes
are checked. This is functional interoperation, not throughput evidence. Both runtimes pass four cases; cpp-data-result.json pins their scripts, binary
hashes, reports and archive readback. The old preparation/unit-fixture errors and the
960 red reproduction remain archived with their original verdicts.

The preceding960 tracker/metadata-family checkpoint independently passes native
23/23 (2339 passes/one skip), audit, SDK targets17/17 and full SDK119/119. It does
not contain this data correction. The958 generic-auto package is a distinct
qualified75-file artifact; no package is yet qualified for the new data source.

Remaining requirements include PEX/live-injection-only family replacement, wider
WAN and TLS tracker coverage, expanded capacity and product API gaps, simultaneous
hybrid dual-swarm, actual Tofu production migration and the separate browser/native
WebRTC work. Final native/C++ benchmarks and renewed final reconnect stress remain
required before the global replacement goal can be completed.
