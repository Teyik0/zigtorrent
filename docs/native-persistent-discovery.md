# Managed native discovery waiting

Status: qualified native checkpoint. Format/build, native21/21 with1965 passes
and one host-alias skip, audit and SDK99/99 pass. The focused graph passes24 exact
native/two C++ transfers; eight additional imported-magnet transfers pass on
unchanged production code. This is later than the HTTP minimum-interval checkpoint
and does not establish complete Tofu/browser or performance readiness.

## Contract

Native start/start_v2 accept keep_discovering:true. The default remains false.
Start can admit a public source-less magnet for later connect_peer calls, including
v1, v2 and hybrid metadata. Imported metadata and direct v2 starts can wait after
available peers are exhausted. start_v2 still requires its initial literal peer.
A healthy or pending connection is not preempted merely because another address
arrives; the existing peer-attempt budget still applies.

Waiting preserves the execution's absolute deadline and fails Timeout when it
expires. Pause/remove/close cancel it. Pause/resume retains the option and known
contacts; resume keeps its existing new-execution deadline semantics. This does
not resurrect a failed handle. Without the option, existing immediate NoPeers/
source errors remain available and their regression tests are unchanged.

The existing metadata/data workers poll at most once per25ms while idle, capped
by the remaining deadline. They consume the existing bounded inbox. An inactive
tracker service can refresh due records/manual requests during metadata waiting;
its shared workspace stays serialized and an active worker retains ownership.
No worker, queue, allocator or production dependency is added. The pool/structure
audit measures unchanged Engine31554432, Live13720 and download tracker workspace
515376 bytes;64 balanced task-slot operations, peak24 and zero denials/in-use.
This is not a complete transfer heap trace.

The v2 candidate loop consumes late inbox changes on each iteration, including
when no discovery Work exists. A known completed endpoint can therefore be
rearmed by an explicit update. Hybrid discovery respects the returned retry
batch start. Private-source checks and explicit64 metadata/128 candidate/inbox
bounds remain in force. Exhaustion/recycling policy is not changed.

## Wire and tests

The native start flag is32 for basic, DHT/TLS, imported, auto-seed and direct-v2
variants. Unrelated reserved bits and control payloads remain rejected. SDK
booleans are validated before native submission. Tests extend the complete legal
flag combinations and retain truncation, private, handle and old-mode checks.

The qualified older package reproduces NoPeers on a managed source-less v2 start.
The new native tests cover delayed delivery, absolute expiry, cancellation and
source-less pause/resume without storage. Each runtime then executes12 exact
native scenarios: TCP/uTP x v1/v2/hybrid x fetched/imported metadata, all paused
and resumed before late peer injection. Each also checks expiry without output
and an exact27-byte transfer from the standalone C++ libtorrent/uTP seeder.
These are correctness/interoperability cases, not performance measurements.

Sources, ordered supplements, RED/compile-failure logs and statuses are under
verification/persistent-discovery/. The initial native compile caught local
now_ms shadowing the existing clock helper; the corrected58-test run passes.
A disk-reserve preflight prevented an earlier qualification start; no tests ran
in that attempt. No prior failure is converted into success.

Shared SDK lint initially catches test braces, key order, numeric separators and
a bitwise assertion. Safe formatting fixes and an assertion of the complete flag value32
pass lint and all41 codec tests. These test-only corrections are archived
separately until the running graph terminates; their application is recorded below.

## Qualified package and additional import coverage

The complete SDK graph finishes99/99,854.29 seconds. After it terminates, only
test formatting, the stronger flag-value assertion and README are updated. The
snapshot passes the41 codec tests and lint again. An additional eight exact
transfers exercise source-less imported v2/hybrid magnets through start, across
TCP/uTP and Bun/Node, with pause/resume before injection. Their separate logs
extend the original24 native cases to32; the two C++ cases remain separate.
No production source or binary is changed after the99-step graph.

/tmp/zt-persistent-discovery-sdk contains70 archived files and is qualified within
this native checkpoint's scope. The package and archive match all per-file hashes.
Default Bun/Node loading, operations34/33/32, source-less managed start,
pause/resume/remove and close pass from that package. Its addon SHA256 is
78071799420bf899363a1f1c59484deee15ee95f473853ac9c2f9b8c49ec7aba.
The native CLI/addon, complete source and ordered supplements are archived.
Later shared SCTP/WebRTC work remains outside this checkpoint.

## Remaining requirements

This does not add repeated read-only DHT lookups, forced read-only DHT reannounce,
outgoing seed connections, automatic retries of every failed endpoint, peer-slot
recycling, transport/family fallback or simultaneous hybrid dual-swarm. It does
not eliminate all pause races, make the two-slot Engine sufficient for arbitrary
Tofu workloads, or complete product/browser integration. See tofu-readiness.md.
