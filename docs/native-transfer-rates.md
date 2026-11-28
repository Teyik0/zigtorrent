# Native transfer rate foundation

Global/local download and upload budgets are wired through native Engine paths
and SDK controls. The later [public-chain SDK checkpoint](native-public-chain-sdk.md)
passes native23/23, SDK103/103 and final-package128-cycle reconnect stress. Its
local72-file package is sealed. Earlier failures below remain retained; production
Tofu validation remains open. No native/C++ performance
comparison is qualified by this document.

The following foundation and integration entries describe successive earlier
states. Their pending gates are superseded only by explicitly recorded later
results, not by the passing selected probes alone.

src/session/transfer_rates.zig keeps 64 fixed scopes, including the shared global
scope. Each has separate download/upload credit. Limits use the audited native
contract: -1 unlimited, zero blocked, positive bytes per second. A request must
fit both its torrent and global quota; a denied local reservation never spends
global credit. Credit uses milli-bytes for fractional refill and saturates after
long idle periods. Burst credit is bounded to one second or one 16KiB block,
whichever is larger. The controller adds no heap allocation or dependency.

Clock sampling occurs after acquiring the mutex, avoiding false backwards-time
errors from concurrent callers. Retry is an absolute monotonic deadline, or
absent while a scope is blocked. The integration below uses nonblocking scheduling that keeps receiving control
traffic and pumping uTP while download quota is denied.
Upload/download paths for v1, v2, imported metadata and post-download seeding,
pause/remove cancellation and live SDK controls all remain to be integrated and
verified before this feature can be advertised.

The first three focused commands compiled only unnamed imports: the root test
block did not reference the new module. Their successful statuses are retained
but do not count as rate tests. The explicit root reference now makes all six
named rate tests reachable. reached-tests passes 12 total tests, including those
six: global/local blocking, exact/fractional refill, shared credits, transactional
errors/overflow, configuration and four concurrent scopes.

The admission deadline API already uses Io.Timestamp.fromNanoseconds in the
observed shared source, matching Zig 0.17. A new regression actually waits for
pending permission to expire, in addition to expired/admitted checks. The focused
admission command passes all 12 selected/import tests. Formatting and default
build pass. The full shared native graph passes23/23:2149 passes and5 skips in300 seconds,
without optional independent uTP reference flags. Its exact command/status is in
verification/transfer-rates/current-native-full-status.json. Final changes to
rate test layout/local names are covered by another12-test focused pass; final
format/default build also pass. The frozen buffered-control SDK qualification
is separate and does not qualify all later shared changes.

Sources and logs are retained in verification/transfer-rates, with admission
logs in verification/buffered-choke/admission-api-current.*. This source overlay
is later than the sealed buffered-control package and is not included in it.


## Download path integration in progress

The later transfer-rates-download overlay binds one Controller scope to each
Engine slot and carries the borrowed scope through Live. Resume retains scope
and configured limits. A new torrent in a reused slot resets local limits and
credit without resetting the global budget. Engine initialization owns all
controller storage; no new task, queue, heap allocation or dependency is added.
There is still no SDK rate API, and upload limits are not enforced.

Memory and staged request windows now admit block payload credit before leaving
requests pending. Protocol/state validation runs first; denied/error admissions
remove only the attempted request. Downloaders continue polling input while
local/global credit prevents requesting data. Useful/idle timeouts are waived
only without outstanding requests, retaining absolute transfer and actual
pending-request deadlines. v2 uses the existing bounded polling frame receiver;
poll timeouts do not spend its packet counter.

Eight real local Engine transfers pass: v1/v2 over TCP/uTP, each in memory and
with a configured4MiB piece size forcing staging on a three-byte payload. These
are control/path tests, not large-payload throughput or positive-rate shaping
benchmarks. Global zero stalls for3.3 seconds without payload or peer error;
local zero survives pause/resume after global credit reopens; opening the local
quota completes exact authenticated abc and exactly three source payload bytes.
A separate slot-lifetime test passes. The15-test focused command includes these
nine named cases and six import tests.

Thirty focused tests cover request windows, memory/staged shared credits,
validation and denial rollback, existing stage verification and old pending
request expiry, buffered-control regression and new rate-wait deadlines. The
first rate-wait deadline regression fails before correction and passes after.
One fuzz entry point is discovered, with no sustained fuzz campaign claimed.

The I/O audit passes64 balanced acquisitions/releases, peak24, zero denial and
zero in use. Engine struct size is31625024 bytes on this macos/aarch64 Debug
source. These are structure/pool measurements, not whole-process allocation
traces. Exact before/source overlays and logs are in
verification/transfer-rates-download/. A complete reference-enabled native
graph is running; the earlier sealed SDK package does not contain this overlay.


Review also reproduces a stale local-wait flag after a remote choke. Without
clearing it, a formerly quota-stalled connection could retain the useful-timeout
exemption after the peer became the reason for blocking. That RED is retained.
Both download paths now clear the local-wait state on choke; when the previous
wait had no outstanding requests, a fresh bounded peer budget starts. Existing
pending deadlines and ordinary control-message non-renewal stay enforced.
The earlier full graph started before this final adjustment; its outcome will
be recorded separately from the final graph.


Final format/default build pass. The initial reference-enabled native graph
passes23/23 with2172 executed passes and one skip. After the remote-choke reset
adjustment, the final full graph also passes23/23:2173 executed passes, one skip,
313.37 seconds. Both independent-uTP reference flags are supplied. The19-test
focused choke/useful-deadline/swarm command passes. The final source overlay is
checked unchanged after validation; CLI and reference binaries/library have
archives and SHA-256 records. This is shared-tree native qualification, not a
new frozen SDK package, product integration or performance qualification.

The next required integration is upload credit for swarm sharing and v2 download
uploads, standalone v1/v2 seeding and the incoming/post-download services.
These loops currently serve piece requests synchronously; they must queue bounded
validated requests while continuing to receive controls, cancellation and uTP.
The seed source must inherit options.live.rate_scope even when dynamic_live is
absent. Metadata/proof traffic must remain available while payload quota is zero.
Queue capacity must be advertised with reqq for extended peers, with explicit
saturation and integrity revalidation before serving. Neither a sleep around
write_all nor silently dropping valid requests supplies the required behavior.
The SDK rate controls should be added and qualified together with these upload
paths, using the same global/torrent budget and pause/remove lifecycle.


## Native upload and SDK integration

All four native upload paths now use bounded pending requests when attached to
an Engine rate scope: standalone v1/v2 seeds, sharing from a v1 swarm worker and
sharing from a v2 downloader. Each queue has512 fixed request tuples, a ring head
and count, exact duplicate suppression and cancellation, explicit saturation and
no payload allocation. The512 capacity accommodates the documented500 default
outgoing request bound of libtorrent; extended peers receive the matching reqq
value. See [libtorrent extension protocol](https://www.libtorrent.org/extension_protocol.html)
and [settings](https://www.libtorrent.org/reference-Settings.html). Non-extended
peers are still subject to the fixed queue bound. No larger-capacity claim follows.

Queue credit uses the upload direction of the same global/local Controller.
Blocked requests remain queued while polling receives controls, metadata and
hash proofs. An uninterested peer clears queued payload; cancel removes the
exact tuple without spending credit. Payload bytes are authenticated before
serving, including after a queued wait. The seed source inherits the rate scope
from options.live even for static seeding, with dynamic_live as a fallback.
Metadata and protocol traffic do not consume payload credit. The extra storage
is fixed queue memory on existing task stacks; no task or dependency is added.

The Engine API now provides rate_limits(handle) and set_rate_limits(handle,
limits), where native handle0 is the global scope. SDK rate_limits(handle?)
and set_rate_limits(limits, handle?) use omitted handle for global settings and
validate explicitly supplied handles. RateLimits has download_limit_bytes_s and
upload_limit_bytes_s, both signed32-bit values: -1 unlimited,0 blocked, positive
bytes per second. There are no implicit partial updates: callers supply both.
For local limits before any payload, use deferred storage, set the limits after
metadata admission, then admit_storage. Pause/resume retains local limits;
slot reuse resets them. Engine reinitialization resets global configuration.

Native operations35/36 get/set an exact40-byte ZTE1 request. The handle is at8,
signed limits at12/16 for the setter, session at36; all other fields must be zero.
The getter requires zero payload fields. Responses are24-byte ZTL1: session at4,
handle at8, signed limits at12/16 and four zero reserved bytes. Source and public
SDK declarations expose RateLimits; generated errors append codes355..359
without changing existing codes. Codec tests, declaration parity and SDK lint
pass. The first native ABI compile failed on a test-local name shadow; it is
retained and corrected. The first queue test used the wrong expected range-error
name; its failure is retained and corrected to the existing InvalidBlockRange.

Eight real native Engine upload cases pass across v1/v2, TCP/uTP and the
memory/staged download paths. Three queue tests cover wrap, saturation,
duplicates, validation and cancellation. Two v2 sharing tests check cancellation
and post-queue corruption. ReqQ encoding and malformed native command tests pass.
The initial real upload test demonstrates that zero upload was ignored before
these changes; the RED is retained.

The first frozen SDK attempt passes v1 TCP/uTP, then stops at the helper's8s
deadline on the512KiB v2 fixture. At32KiB/s its payload needs at least15s after
the initial one-second burst. Its sources, failing logs and CLI/addon/WASM
binaries are archived separately. The next fixture uses a payload-derived bound,
a30s transfer deadline and10s peer request budget, with a minimum completion-time
assertion started before releasing storage/data credit. Both runtimes pass all
six v1/v2/hybrid TCP/uTP scenarios on that frozen addon. Exact output bytes,
source payload counts, metadata under upload zero, global/local changes,
pause/resume, retained local limits and stale-handle rejection all pass.

The second full native graph then exposes the same old unknown-opcode test in
two groups: its sentinel35 is now the valid getter. Both failures remain in the
calculated-window logs. The test now uses maxu32; its targeted checks pass. A
third frozen source copy changes only that test marker, with an exact source
comparison proving production code unchanged. Its full native/audit/SDK checks
are running; the new native SDK package is not sealed yet.

An external positive-pacing probe runs against the second addon without changing
its frozen sources. It isolates upload-global, upload-local, download-global and
download-local caps on128KiB v1 data, then exercises actual2MiB stage data at a
positive local cap. Deferred storage ensures no uncapped initial payload. Each
probe checks a minimum duration from the configured one-second burst, exact file
bytes and exact uploaded totals. These are functional bounds under host load,
not quiet throughput/CPU/RSS/latency comparisons. Results and sources are in
verification/transfer-rates-upload/positive-pacing*; consult statuses before
promoting a runtime to passed. The preceding sealed5c8a4f69... SDK is unchanged
and contains none of this upload/SDK integration.


The third graph fails at main unit compilation with NoSpaceLeft; its other
executed groups report446 passes/one skip, not a passing full suite. Exact source
remains unchanged. Further inactive derived cache is archived/hash/mode-verified
before reclamation, increasing the disk reserve before resuming this same frozen
source. Both external pacing runtimes finish six exact cases each, including
2MiB real stage uploads and downloads. None is a native/C++ performance cohort.


The first post-NoSpace reservation reclaims only eight eligible large objects
and leaves less than the required4GiB reserve. Its coordinator records
not-started-insufficient-reserve. A second pass includes smaller inactive
derived objects, still preserving archives, hashes and modes, and a coordinator
verifies that exact live reserve process before waiting. A collection detector
initially matched its own shell/controller text; its refined executable filter
observes no active uTP collection and resumes only the verified own cache job.
No benchmark overlap is claimed to have been proven by that initial detector.
Consult opcode-sentinel/after-small-object-state.json for the actual resumed
qualification state; previous failed/not-started statuses are preserved.


## Full SDK paced-seed regression remains open

The opcode-sentinel frozen checkpoint passes native23/23 (2203 tests, one skip),
audit and SDK build. Its full SDK graph fails100/103: Bun utp_seed_network fails,
with the dependent Node command unrun. The archive retains the original failure.
An intentional relay pause cuts a BitTorrent frame; TruncatedFrame is an expected
strict framing outcome for that forced disconnect. The fixture now admits it only
there, requiring nonzero exit and ready-only output. This test-only overlay leaves
normal transfers requiring successful exact completion.

The corrected fixture exposes another failure in the paced-success case. A
diagnostic source snapshot reports one peer error after32768 uploaded bytes,
while the client fails TruncatedFrame. The same corrected fixture passes on the
earlier buffered-control package. This regression is not qualified or hidden by
the targeted rate tests. No final rate package or reconnect stress has run. Logs
and temporary diagnostic source overlays are retained under
verification/transfer-rates-upload/opcode-sentinel/.


The later controlled probes refine this diagnosis. Disabling the seed's rate
scope in the diagnostic copy still fails the paced500ms case with Timeout.
Disabling only that diagnostic seed's PMTU probing as well makes the500ms case
pass. The fixed checkpoint starts with512-byte PMTU payloads; the relay emits
one DATA datagram every10ms. A32KiB piece alone therefore needs at least640ms
in that initial state, excluding framing and handshake. The old500ms application
wait is shorter than the fixture's own delivery schedule. Renewing receive idle
after enqueueing payload is insufficient and was not applied to production.

The shared fixture now uses1000ms for that paced peer while retaining the
strict transfer-duration assertion above1500ms, zero source peer errors and exact
client output. The unchanged original70cabf77... addon passes the complete
uTP-seed fixture independently in Bun and Node with this one timing adjustment
and the forced-pause TruncatedFrame expectation. No runtime Zig source was
changed for these probes. A first unscoped diagnostic print incorrectly unwrapped
an absent receiver and panicked; its exit-6 is preserved and a corrected probe
was rerun, without that print in production.

Evidence: opcode-sentinel/utp-paced-timeout-probe-{bun,node}-status.json,
utp-paced-unscoped-safe-status.json and utp-paced-unscoped-no-pmtu-status.json.
Diagnostic addon archives and SHA256 records remain separate from qualified
artifacts. The new paced-fixture snapshot preserves890 source files and changes
only sdk/tests/utp_seed_network.ts relative to opcode-sentinel. Its complete
qualification has not started: an independent uTP collector was observed before
resource reclamation. Existing frozen native passes do not imply a new full SDK
pass or a sealed package.


The paced-fixture native graph passes23/23:2203 executed passes and one skip.
Its first audit command fails before startup because the Zig cache remembers a
removed derived executable (FileNotFound). That failure remains in audit-status.
The exact archived object is hash/mode verified and restored; audit-restored
passes with Engine31625088 bytes,64 balanced I/O slot acquisitions/releases,
peak24, zero denial and no occupied slots. No native source change is involved.

Two declaration-only lint errors from the rate additions are fixed in the shared
SDK: merging node type re-exports and sorting Engine methods. The delivery uses
a separately archived declaration-format-overlay, whose checks require the same
exported names, unchanged method signatures and exact Engine interface agreement
with src/types.ts. Runtime sources in the890-file checkpoint stay unchanged; the
package manifest records this formatting-only overlay explicitly.


The resumed paced graph after restoring the bridge ends99/103, with a real
Timeout in the64MiB pure-v2 download case. The earlier uTP-seed failures are
resolved in the fixture and both runtime commands pass. No new SDK-wide green
result is claimed. The same64MiB case passes alone on the unchanged6c54826d...
addon. A test-only diagnostic also completes exact67092481 payload bytes in
1873ms from start to complete; it captures64 progress transitions and source
statistics. That selected pass does not resolve the failed whole-graph run.
The next action is deadline/stall diagnosis, without widening the fixture budget.

An explicitly unqualified72-file preview is sealed at
/tmp/zt-rate-limits-preview-sdk with per-file hashes and preview-sdk.tar.gz.
Package-name/default-factory consumption in Bun/Node passes global/local limits,
validation and pause/resume/remove/close. Its metadata keeps qualified=false and
records the full-SDK Timeout and formatting-only declaration overlay. It contains
the rate checkpoint6c54826daa1a9e7b87645583837f3f158a5038ca23a69a0c680d44269bd02f11;
the later public TLS serial correction is not included. It is an integration
preview, not a replacement for the final SDK/stress/Tofu/performance gates.

Disk reserve is recovered without further removing cache paths: a copy-only
APFS compression probe preserves binary SHA256 and expected execution, then12
inactive test executables retain their paths, logical bytes, modes and mtimes
while reducing allocated storage by1182797824 bytes. SDK/CLI/source/fixture and
measured binaries are untouched. Exact records are in
verification/public-tls-roots/serial/compressed-test-cache/.

## Later targeted SDK observations

The large-v2 fixture now records bounded progress transitions on failure or its
unchanged eight-second observation deadline. It also preserves independent source
statistics and stderr. The complete thirteen-case sequence passes separately in
Bun and Node on the unchanged6c54826d... addon, including the4/16/64MiB sequence,
hybrid cases and expected corruption failures. These selected runs do not replace
the failed whole SDK graph or establish its Timeout cause. No deadline was widened.

The same unqualified preview subsequently passes a new pause/reconnect campaign:
sixteen exact64MiB transfers, eight in each runtime, with eight immediate
pause/resume cycles per transfer. All128 cycles pass; sixteen complete independent
C++ source stderr logs are retained and checked without duplicate-peer markers.
This is a separate campaign from the older reconnect checkpoint, and is not pooled
with it into a single result. Package qualification remains false.

Sources, per-runtime output hashes, raw logs and stress verification are in
verification/transfer-rates-upload/observed-sdk/. Its prepared896-file candidate
adds test diagnostics, declaration formatting and the authenticated zero-serial
chain regression to the earlier TLS snapshot; it has not been qualified. The later
empty-subject/public-chain TLS work is outside that candidate. No new comparative
performance result or production Tofu migration is established here.
