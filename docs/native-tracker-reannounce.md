# Native tracker reannounce control

This page records the original tracker/publisher checkpoint and its retained
failures. Later qualified checkpoints add live peer forwarding, HTTP minimum
intervals and managed waiting. The current read-only DHT extension is tracked
separately in [native-readonly-dht-refresh.md](native-readonly-dht-refresh.md).

Status: implementation, full native and focused SDK checks pass; the full SDK
graph remains red. This is a core/SDK change. Production Tofu remains owned by its thread.

## Contract

Engine.reannounce(handle) returns a transfer snapshot after queuing a manual
tracker/DHT publisher refresh. It is not a network-response barrier: observe tracker.announces,
tracker.failures and tracker.error for the result. Multiple pending requests
coalesce in one inline Io.Event. There is no new worker, task queue or allocator.
The existing seed announcer and download lifecycle worker consume the request.

A job without an active tracker or DHT publisher rejects with InvalidTrackerStatus.
Read-only DHT peer lookup does not count as an active publisher.
Paused or failed transfers reject it with TransferNotRunning, and stale handles
with InvalidTransferHandle. Completed dynamic downloads can request an announce
while their tracker lifecycle still runs. A static completed job with a stopped
tracker cannot. A job without configured/registered trackers is not silently
reported as refreshed. Existing errors retain their numeric ABI values.

Manual requests shorten the normal interval or retry backoff, with a one-second
minimum after the preceding attempt. Repeated requests before that boundary do
not move it earlier or later. Timed waits recheck the absolute awake-clock expiry
and cancellation after spurious wakes. Download policy deadlines retain their
existing bounded rearming poll; a manual refresh never extends the transfer's
absolute deadline. Pause/removal cancels and joins the existing workers.

Seed announces retain their current tier fallback, namespace, listening port,
identity, key and accounting. Download refreshes retain registered URLs and the
current global downloaded/uploaded/left accounting and completion rules. DHT refresh wakes the existing publisher, performs a fresh token lookup and
announces the current listening port with the same identity/socket. Read-only
lookup remains separate. There is no new PEX behavior, transport switch, trust
fallback or private-policy exception. HTTPS uses the existing explicitly supplied trust configuration.

## Required remaining integration

The current download lifecycle refresh asks for zero peers and does not enqueue
returned contacts into active download workers. This command therefore refreshes
registration/accounting; live peer injection and connecting newly returned peers
remain required work for the full Tofu refresh/discovery contract. Per-tracker UI
rows and richer announce state are also separate from the aggregate monitor.
Do not declare the audited Tofu contract gap entirely closed by this command.

The manual action explicitly overrides the normal interval. HTTP `min interval`
is not parsed by the existing HTTP tracker client and is not added here. That
policy gap remains relevant to regular automatic scheduling. Tofu explicitly uses
ignore_min_interval for its manual action, so implementing that policy is not a
prerequisite for this forced action. Tofu also forces DHT announce; the publisher
wake implementation is under validation, separately from the tracker checkpoint. The baseline
[BEP 3 tracker contract](https://www.bittorrent.org/beps/bep_0003.html) distinguishes
regular intervals and unscheduled re-requests; the one-second local throttle is
an implementation resource bound, not a protocol-prescribed interval.
Browser tracker controls and native WebRTC remain in their dedicated scope.

## ABI and SDK

Native operation 33 uses the existing 40-byte ZTE1 header. The handle and session
are populated; fields at offsets 12..32 and any trailing payload are rejected.
Operations 30 export, 31 import and 32 storage admission are unchanged. The old
negative opcode test now uses 34. Old native binaries reject 33 explicitly.
The Bun/Node facade validates handles before sending the command and returns the
existing Result<TransferSnapshot, HandleError> shape.

## Focused evidence

The first tracker-focused native graph passes 131 tests, including coalescing,
manual timer bounds and existing HTTP/UDP lifecycle regressions. A further test
adds deterministic spurious wake/cancellation coverage to the final native run.
All 42 native ABI tests pass with strict controls for both operations 32 and 33.

zig build test-reannounce-sdk passes 13/13 steps. Both Bun and Node exercise:

- A held v1 download with a tracker interval of 3600 seconds, then an actual
  manual announce before data release, exact completion/flush and final events.
- The same download interrupted and resumed, with another manual refresh.
- A v1 seed with an hour-long interval, grouped requests and exact started/none/
  stopped events, stable identity/key/port, plus disabled/paused rejection.
- Pure v2 and hybrid seeds over TCP and uTP, each with the hour-long interval,
  coalescing, exact events, pause and stale-handle rejection.

The peers/trackers are independent JS network fixtures. No libtorrent, WAN or
performance result is inferred. Hybrid seed discovery here uses the existing
v2 namespace and does not establish simultaneous dual-swarm discovery. Existing
natural periodic refresh tests remain in the full SDK graph.

The new runner fails against the frozen pre-feature addon with
InvalidEngineOperation. A new codec test also caught missing pre-native handle
validation for opcode 33; that defect was fixed and the 17 codec tests now pass
with 203 assertions. Source/consumer type checking passes 459/71 files and whole
SDK lint passes 247 files. The initial type/format and handle-validation failures
are preserved, along with the RED old-addon result, in verification/tracker-reannounce/.
Full current native/SDK results and exact memory measurements are still pending.

## Broad validation failure retained

The full native graph passes 21/21 steps: 1,892 tests pass and one host-alias
test is skipped. Format/build pass. Subsequent shared-source SDK qualification
finishes red: 83/93 steps, three failed commands and seven dependent steps not
executed. Bun metadata persistence reports NoSpaceLeft; Node large v1 piece setup
expires with V2SdkDeadline; Bun 64 MiB hybrid uTP fails with Timeout. These are
not converted to passes. The last progress lines hid earlier failures; only the
final complete graph summary is used for qualification. Separate retries with
the same immutable addon are pending. Disk reclamation and concurrent fuzz/build
load are recorded as context, not proof of the causes of the two timeouts.

The frozen-source I/O audit reports Engine 31,544,064 bytes, download tracker
workspace 515,368 bytes, and 64 balanced post-startup task acquisitions/releases
with zero denials/remaining slots. A layout-only baseline using the same frozen
sources with the six changed Zig files restored from the prior admission archive
reports Engine 31,543,808 bytes. The isolated reannounce increase is 256 bytes,
including 128 bytes per download lifecycle workspace. Other uTP changes explain
why earlier admission totals cannot serve as an isolated size baseline. This
is a structure/pool audit, not a full transfer heap-allocation trace.

## Same-addon follow-up and bounded controls

The sequential retries pass for Bun metadata persistence and Node large v1 pieces.
The unchanged default uTP scenario fails again on hybrid64MiB, and a diagnostic
replay fails a third time after the 4MiB cases and the pure64MiB case. At failure
the receiver reports Timeout with zero received/written/verified bytes, while the
source is connected, running and has uploaded zero data bytes. The permanent
fixture now logs both snapshots on failure; its original deadlines and assertions
are unchanged. Types/lint pass after adding this diagnostic.

The earlier admission addon passes all four cases. The current addon passes the
two 64MiB cases when run alone. A separate source control reconstructs the SDK
snapshot and restores only utp/stream.zig to its admission version, keeping the
reannounce code and connection fixes: all four cases pass. This identifies the
stream change as relevant, but is not a production revert or a proof of root cause.
No reserved runtime file or live stream batching implementation was changed.

A temporary diagnostic script changes only the receiver peer budget from the
default3s to10s, leaving the source and global deadlines unchanged; all four cases
pass. Its first data observations are 60/114ms for4MiB and855/1469ms for64MiB.
Those observations do not prove that hash computation exceeded3s, nor do they
qualify default behavior. The global graph remains83/93, with its original failures
and dependent unexecuted cases retained. Further isolation of the stream/deadline
interaction is needed before a new package is considered fully qualified.


## DHT publisher extension under validation

The actual Tofu C++ binding forces both tracker and DHT announcements for its
manual action, using ignore_min_interval and high_priority for trackers. The DHT
extension wakes the existing publisher through one inline Event. It repeats the
normal fresh-token lookup and announce round, preserving the socket, node ID,
listening port, private-torrent gates and retry deadlines. The shared bounded
schedule retains the one-second local throttle. No worker or allocation is added.

A DHT-only active publisher now accepts the command even with trackers disabled.
A read-only peer lookup does not: monitor publisher phase is checked separately
from the aggregate lookup phase. This extension does not itself perform new-peer
injection or force a read-only discovery pass in jobs without a publisher. That
remaining distinction matters for the full Tofu refresh contract.

Six standalone monitor tests pass, including active/inactive gating, concurrent
counters, coalescing, absolute expiry, cancellation and spurious wakes. A new real
UDP SDK scenario fails on the prior addon with InvalidTrackerStatus, as expected.
The new scenario checks DHT-only and combined tracker/DHT rounds, fresh transaction
IDs, stable node/socket/port, grouped requests, stopped workers and stale handles.
Current network/global validation is pending; see verification/dht-reannounce/.


The corrected reconstructed-source tracker-only full SDK graph completes93/93
successfully in622s. It retains the default uTP fixture budgets. This successful
replay does not erase earlier failures or prove their cause corrected. Its exact
source archive, addon and hashes are in timeout-investigation/. The addon SHA256
is16ec6fa83c0f0d255a1272a463b272c2230edf21f532b50a2c41d46cce8ec062.
This graph predates the DHT extension.

After the DHT extension's initial exhaustive-error-switch compile failure was
fixed, format/build and153/153 DHT tests pass. The focused real Bun/Node SDK graph
passes13/13, including both new DHT-only and combined tracker/DHT cases. The
frozen source supplement includes the compile correction and embedded test
fixtures omitted from the initial archive. Native global validation is ongoing;
full SDK results for this extension remain separate from the preceding93/93.


The DHT-extension checkpoint's complete SDK graph finishes93/93. Its native
retry passes21/21 with five skips; an explicit-reference native supplement
passes19/19, including the four missing-reference cases. The host-alias skip
remains. The frozen package at /tmp/zt-dht-reannounce-sdk passes default Bun/Node
loading, native32/33 dispatch and close; its70 files are archived/hash-verified.
A valid pipe-captured audit reports Engine31544064 and Live8552 bytes,64
balanced task-slot operations and zero denials/in-use. The initial malformed
merged-stream audit capture is retained. Later live peer injection is a separate
source version; see native-live-peers.md.

Download contact forwarding and metadata-phase request consumption are implemented
in a later source version, separately qualified in native-rediscovery.md. The
earlier registration-only checkpoint and its failures remain unchanged evidence.
Read-only DHT forcing and seed outgoing connections still require further work.
