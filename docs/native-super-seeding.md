# Native super-seeding

Status: native/SDK routing and local package qualified; product gates remain. Native standalone seed options and
[live Engine/SDK control](native-super-seed-live.md) are implemented. The latest
996-file routing snapshot passes format/build,53 focused native tests,
SDK unit13/13 (255 Bun/eight Node tests) and36 independent C++ mode-change cases.
Complete native23/23 passes2460 tests/one skip, audit passes and full SDK
passes171/171. The80-file local package passes40/40 public-name consumer groups;
production Tofu migration and performance improvement remain unqualified.

## Protocol and bounds

The policy follows draft [BEP16](https://www.bittorrent.org/beps/bep_0016.html):
empty initial bitfield, individual HAVE offers, preference for unissued then rare
pieces, and different-peer evidence before advancing an uploaded offer. A peer
identity cannot witness itself. Generation leases reject stale work. Evidence
survives witness disconnection; completed peers release final assignments.
Pending offers can be reused by another peer only after actual seed upload.
Repeated receive polls do not repeat an unchanged HAVE.

When the remote advertises `lt_donthave`, draft
[BEP54](https://www.bittorrent.org/beps/bep_0054.html) withdrawals prevent an
accumulated advertisement from exposing a complete seed. Negotiation is
directional; local receiver support is not advertised. These sessions do not
negotiate Fast. Outstanding and future requests for a withdrawn piece are
silently dropped, including queued requests under zero upload credit. Never-
offered data requests are rejected. Hash service uses actual verified data.

The controller has two fixed peer records, bounded65536-piece bitsets, scalar
state and a mutex. Retraction needs one optional index per connection. Queue
cancellation compacts at most512 requests in place, preserving FIFO under wrap
without spending upload credit. No production dependency, recursion or runtime
allocation is introduced in these paths. Whole-process allocation tracing and
final performance comparisons remain separate requirements.

Nonempty fully verified storage is required for activation, including ignored
pieces. Initial partial/empty admission and partial replacement of an explicitly
prepared superseed fail with typed error `SuperSeedingRequiresComplete` (code373,
append-only). Dynamic mode waits for complete verification after resume. A
one-piece torrent uses normal seeding; the earlier synthetic super-seed policy
reproduced a Node TCP stall and has no distribution benefit for that geometry.

## Checkpoint boundaries

- The proof-fallback source passes native23/23,2374 executed passes/one skip plus
  cached groups, audit and full SDK171/171. It predates these super-seed changes.
- The later redistribute source passes native23/23 (2446 passes/one skip) and
  audit, but fails the C++ mesh. Captured libtorrent alerts identify native-source
  disconnection as `uninteresting upload-only peer`; this is separate from the
  SDK command-channel pause/reconnect EndOfStream investigation.
- The994-file withdrawal source fixes that advertisement trigger. Format/build,
  36 focused native tests,40 actual C++ transfer cases, two negative admissions
  and12 valid wire cases pass under Bun/Node. The same wire probe fails on the
  older unchanged admission addon by receiving a withdrawn piece. Complete
  native23/23 passes2453 tests/one skip, and audit passes. Full SDK is FAILED:
  168/171, one paced uTP Bun group with client ConnectionReset. It is not running
  or qualified. The isolated same-binary pass and eight diagnostic repetitions
  do not resolve its cause. See `withdrawal-sdk-failed-integrity.json`.
- The newer996-file live routing source adds strict get/set ABI/SDK control,
  dynamic upload routing and verification-aware reactivation. Its36 real C++
  mode cases and other focused gates are detailed in native-super-seed-live.md.
  Its complete native2460/one skip, audit and full SDK171/171 pass. The80-file
  package passes40/40 consumer groups. Product and final stress gates remain.

All evidence is under verification/super-seeding and verification/super-seed-live.
The1435-file recent-mesh archive preserves masked/admission/withdrawal artifacts,
retained complete/partial fixtures and terminal statuses, including nine failed
captures, with independent readback verification. Older590-file archives cover
four earlier checkpoints. Later complete SDK logs remain separately retained.
The original failed full-SDK helper deleted its failed payload directory; this
absence is documented rather than reconstructed as original evidence.

Earlier diagnostic logging, shorter reference choke intervals and isolated
old-binary passes did not prove a fix and remain separate. Later fixtures correct
an overstrict preowned-peer exchange assertion and an invalid one-byte v2 request;
original sources and statuses stay failed. Reserved uTP connection and benchmark
files were not modified by this work. Final Tofu acceptance, browser/WebRTC,
reconnect stress, remaining APIs and benchmarks are still open global gates.
