# Native tracker and DHT contact forwarding

Status: the corrected frozen candidate passes format/build, native21/21 and
SDK97/97. Its70-file native package is qualified within this checkpoint's scope.
Earlier SDK54/97, preparation-saturation crash and disk/capture failures remain
archived separately below. Later HTTP minimum hints are excluded. This is
core/SDK work; production Tofu remains unchanged.

## Behavior

Registered download tracker refreshes request64 contacts while bytes remain,
including manual reannounce. UDP and HTTP/HTTPS responses use the existing parser,
identity, namespace, accounting, TLS verification and timeout rules. End-of-transfer
events continue to request zero contacts. Accepted contacts enter the bounded
per-download registry and are consumed by the existing metadata/data workers.

Incoming download DHT publishers forward contacts returned by their fresh token
lookups. The exact known listening endpoint is excluded. The existing publisher,
socket, node ID and announce rounds are retained. No dedicated collector worker, production allocator or dependency is introduced.
The retained-peer resume fix additionally uses the existing bounded preparation
task for v1 registration, concurrently with cache verification/data work. Private-torrent checks remain in force.

Before the periodic tracker worker starts, metadata resolution can consume a
pending manual refresh after a peer attempt fails. The operation respects the
original deadline and the one-second local manual-request bound. An active-worker
flag prevents the synchronous path from stealing a request intended for that worker.
The shared tracker workspace is serialized; foreground discovery receives a copy
in its own peer buffer, which remains valid when a periodic response reuses the
service's internal storage. Initial discovery and existing tracker fallback remain
available rather than being disabled to avoid concurrency.

New metadata contacts are preferred. When a response also re-advertises a known
contact, its retry range must be retained for the next batch. Review found the
first implementation dropped this mixed-response retry; a test reproduces
TestMissingRetry and passes after adding one bounded deferred range. There is no
unbounded pending queue, and no growth beyond the existing64 metadata peers and
128 transfer candidates/registry endpoints. Resource exhaustion remains explicit.

## Evidence

verification/automatic-peer-discovery/ preserves the frozen sources, ordered
correction supplements, raw stdout/stderr and combined logs, statuses and hashes.
The prior95/95 SDK package at /tmp/zt-live-peer-sdk reproduces Timeout in the new
metadata rediscovery scenario. The new controller retrieves a different peer and
completes exact files after the first peer stays silent.

The initial and serialized focused graphs each pass13/13 steps. Each runtime
executes24 UDP/HTTP tracker scenarios spanning v1/v2/hybrid, TCP/uTP and fetched/
cached metadata, plus6 dynamic DHT publisher scenarios:60 exact transfers across
Bun and Node. The DHT fixture only releases a contact to the publisher's retained
source port, so a separate read-only fallback lookup cannot make that test pass.

The serialized version passes47 focused Zig tests and the full native graph,
21/21 steps with1960 passes and one unavailable-host-alias skip. Both C++ reference
options are supplied. Format/build pass. The audit reports Engine31554432 bytes,
Live13720 bytes, tracker workspace515376 bytes,64 balanced task-slot operations,
peak24, zero denials and none left in use. This is a structure/pool audit rather
than a complete transfer heap trace. These native/audit results predate the final
two corrections; their replacement results are tracked separately below.

The mixed-response correction is separate from that graph:6 filtered tests pass,
including the added red/green retry assertion. Its first follow-up did not start
because the earlier SDK graph failed. Both corrections are now included in the
final candidate. Do not attribute an earlier graph's result to this later source
version. The initial untyped test byte-array compile failure and SDK fixture
type/lint corrections are retained.

## Remaining requirements

This does not keep a job with no initial source alive indefinitely, revive failed
jobs, force a read-only DHT lookup without a publisher, initiate outgoing seed
connections, recycle exhausted peer slots, provide transport/family fallback or
establish simultaneous hybrid dual-swarm participation. Normal HTTP min-interval
policy, capacities, remaining Tofu commands and the existing intermittent uTP/
pause evidence remain separate. Browser/WebRTC work remains with its dedicated
thread. No benchmark comparison or completed Tofu migration is claimed here.


## Broad SDK failure and retained-peer registration correction

The first complete SDK graph finishes red54/97 with three failed commands and
remaining dependent steps unexecuted. Bun and Node engine_network exceed the
existing maximum of two data requests in the tracker resume fixture; Bun manual
reannounce returns InvalidTrackerStatus after resume. The original logs remain.
A prior follow-up did not start because these prerequisites failed.

Retained contacts could begin a v1 transfer before the URI's configured trackers
were registered again. The correction uses the existing preparation mechanism
concurrently with v1 transfer/cache verification, activates the queued announce
phase before preparation and forwards newly obtained registration contacts.
This keeps offline cache verification from waiting synchronously on trackers.
It preserves final counters/events and the original fixture request assertions.

The three previously failing commands now pass against the corrected candidate:
manual tracker/DHT13/13 plus engine_network Bun and Node. The mixed-contact unit
regression also passes. Full format/build, focused/native/SDK and I/O audit are
running again on /tmp/zt-rediscovery-mixed-retry, with final-* logs and a separate
final-validation-status.json. Do not report the earlier54/97 graph as green.

## Preparation admission ordering correction

The final-native-global graph finishes18/21 steps,1959 pass/1 skip/1 crash.
Its unit test for cached preparation saturation crashes:
fetch_prepared accesses the source to activate the announce phase before
io.concurrent can reject the task with ConcurrencyUnavailable. The existing
regression deliberately leaves the source undefined to enforce the admission
boundary. Its stderr, source and crashing test binary are archived.

Announce activation now occurs inside prepare_cached, after the task is admitted.
No source/storage access is added to the failing-admission path. The ordered
preparation-admission-order source supplement and admitted-* qualification keep
this correction separate from the preceding final-* candidate. The latter full
native graph is allowed to finish; the replacement runs sequentially afterward,
starting with the existing saturation regression, format/build and tracker tests.
No complete SDK result is claimed for either final candidate yet.

The admitted-regression run now passes all6 filtered/import tests, including the
unchanged saturation assertion. The admitted-format and admitted-build checks
pass. The shared workspace's separate shared-admitted-format check also passes;
these build/test results otherwise qualify the frozen candidate. Tracker,
rediscovery, native-global, audit and full SDK checks continue sequentially.

The admitted-reannounce graph passes13/13 and admitted-focused repeats all60 exact
transfers. The admitted-native-global graph then fails15/21 due to two compilation
NoSpaceLeft errors:398 tests pass, one host-alias skip, no test crash observed.
The first space-* repeat loses its capture to ENOSPC before writing a command
status. Its qualification is unavailable, not a passing result; the orchestration
traceback and explicit capture-failure record preserve that distinction.

After further verified archiving/removal of inactive derived caches,3.8GiB was
available. The space-retry-* sequence reruns the same frozen source without code
changes, then audit/full SDK only if prerequisites pass. A separate later HTTP
minimum-interval change in the shared source is excluded from this candidate.

The space-retry-native-global graph passes21/21. It executes1950 passing tests
and one unavailable-host-alias skip; three run-test groups are cached, so this
count is not substituted for the earlier uncached1960-pass result. The complete
1517-test root group executes successfully, including the unchanged preparation
saturation regression. Both C++ reference options are supplied.

The space-retry-io-audit passes: Engine31554432, Live13720 and download tracker
workspace515376 bytes,64 balanced task-slot acquisitions/releases, peak24, zero
denials/in-use. These remain structure/pool measurements rather than a full heap
trace. The97-step SDK graph is now running with addon SHA256
a7b381d6e4bd974cbffb1880c526aa7a189d32b749dc9229aea9d823149045e6.

The70-file native package /tmp/zt-rediscovery-sdk, CLI and addon are frozen and
archived with per-file hashes. frozen-sdk.json explicitly marks qualified:false
until the complete SDK graph passes. Default Bun/Node package loading, operations
34/33/32 with invalid handles and clean close pass. Those smoke checks do not
qualify transfers; the focused60-case graph and full SDK graph cover that scope.

## Qualified automatic-discovery package

space-retry-sdk-global finishes successfully:97/97 build steps,832.03 seconds.
The same candidate has format/build,21/21 native steps and the passing pool audit
described above. The focused matrix retrieves60 exact transfers after replacing
the silent initial source; the full graph repeats native/Bun/Node interoperability
and lifecycle coverage. This is functional qualification, not performance data.

/tmp/zt-rediscovery-sdk is now qualified:true in frozen-sdk.json. Its70 files,
archive and native CLI/addon match their recorded hashes. Default Bun/Node loading
and controls34/33/32/close pass. manifest.json covers332 finalized evidence files,
including the preserved earlier failures. The archive bytes were not replaced
when qualification metadata changed. This package excludes later HTTP minimum
hints, later shared SCTP/WebRTC work and production Tofu integration.
