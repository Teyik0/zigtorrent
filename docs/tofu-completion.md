# Tofu replacement acceptance

This is an active goal, not a completion certificate. Preserve the dirty working
sources and the earlier frozen evidence. No deployment or publication is authorized.

## Required delivery gates

1. Native lifecycle: repeated real Bun and Node transfers against independent
   libtorrent, immediate and delayed pause/resume, missing-data repair, removal,
   shutdown, exact bytes and flush ordering. Preserve every failed run.
2. Tofu integration: implement against the current native binding/service contract,
   preserve metadata admission before storage, paths, priorities, streaming range
   leases, global availability, persistence and done-after-flush. Run actual Tofu
   transfer/lifecycle/streaming integration and its mandated checks/build.
3. Network replacement: native WebRTC must pass the existing Tofu real-peer test;
   STUN/ICE/DTLS/SCTP/DCEP and signaling need bounded implementations and independent
   interoperability. Browser Engine parity must cover lifecycle, seeding, v2/hybrid,
   selection, streaming, reads and persistence, beyond the existing direct v1 API.
4. Discovery and capability correctness: useful outgoing v2 PEX, transport/family
   fallback, hybrid dual-swarm, private discovery policy and capacity limits need
   explicit implemented contracts and real tests. Unsupported configured Tofu
   network options must fail explicitly rather than silently weaken policy.
5. TLS: validate the actual HTTPS/WSS tracker requirements, hostname, chain,
   validity and trust policy. A pinned custom root is not public Web PKI parity.
6. Evidence: required Zig checks, SDK checks and independent interop; freeze
   source, binaries, hashes, tools and logs. Rerun native-to-bare-C++ benchmarks
   sequentially without build contention, Bun or Tofu in the measured native path.
   Keep SDK/controlled-load results separate. Do not turn skips into passes.

The current Tofu contract includes proxies, blocking, encryption, DHT, LSD,
NAT-PMP/UPnP, rate limits, renames, creation and shared read-only sources. Audit
these against current call sites before choosing the integration switch; the
older audit alone does not establish compatibility. Full replacement cannot be
claimed with those requirements silently dropped or with a percentage estimate.

## First reconnect investigation

Current fmt/build and SDK build passed. The original 64 MiB control harness
passed four Bun rounds, then failed Node on round seven after seven successful
rounds: source duplicate peer-id followed by SDK EndOfStream. Raw reports and
logs are retained in verification/goal-reconnect. This reproduces the old issue
on current sources rather than relying on the earlier frozen benchmark.

Metadata TCP and subsequent data connections use the same peer identity. Local
close alone does not wait for the remote to observe EOF. The candidate change
half-closes sends and drains at most 64 KiB for at most 25 ms, bounded also by the
original deadline, before local close. It adds no runtime allocation and keeps
cleanup errors from masking authentication/transfer errors. Existing uTP cleanup
is unchanged. A real socket test checks reciprocal EOF after remote observation.
This bounded best-effort mechanism does not guarantee remote application cleanup
on arbitrarily delayed networks. Further stress and independent interop remain
necessary; eight successful rounds are not proof of eliminating intermittence.


## Reconnect checkpoint validation

The old implementation fails the new socket regression with Timeout; the changed
implementation passes all five selected/import tests. Node and Bun each pass eight
64 MiB control transfers against the existing C++ reference, including pause and
resume acknowledgements and final file SHA256. The original Node failure remains
archived. The unconfigured baseline graph passes 21/21 steps, with 383 executed
passes, five skips and cached units; it precedes this fix. The changed Debug unit
graph passes 11/11 steps and 1456 tests. The changed full graphs are separate runs;
read their final logs before counting them. Engine/bridge/pool budgets are unchanged.

The next reconnect validation must exercise immediate resume and multiple pauses
per transfer, plus an independent source under delayed teardown. The current
control harness has one 100 ms paused interval per transfer. A finite cleanup
wait is a mitigation, not an unbounded synchronization guarantee.


Immediate-resume stress update: the harness now accepts bounded
BENCH_PAUSE_CYCLES (1..8) and BENCH_PAUSE_HOLD_MS (0..1000), preserving defaults.
With four pauses per transfer and zero hold, Node still fails with duplicate
peer-id / EndOfStream after three completed rounds. A temporary experiment using
an independent metadata peer identity also fails after one completed round and
was reverted. Neither experiment establishes the root cause. The TCP half-close
change and its RED/GREEN regression remain as a bounded cleanup improvement,
not a complete reconnect fix. Pause/resume latencies in multi-cycle stress report
the last cycle; these runs are not performance evidence. Investigate data-worker
connection lifecycles and policy epochs next; preserve all failures.

The half-close-only full native graph passes 21/21 steps, 385/390 executed tests
with five skips (unconfigured references and unavailable host alias), with cached
unit tests. The SDK graph is still running; do not claim its success yet.


## Current core/SDK checkpoint

The TCP cleanup fix was extended from metadata to data workers. The frozen
cleanup runtime passed 16 exact transfers and 128 immediate pause/resume cycles
under Bun/Node. This bounded stress evidence does not establish elimination of
all reconnect races. Read native-sdk-reconnect.md for the retained failures.

Tofu ownership remains in its dedicated thread. Its reported first real milestone
uses a frozen SDK and validates reservations/fences/reads, both transfer directions
and offline import/rehash; production still uses libtorrent. Do not interpret that
milestone as the production migration or mutate Tofu here. Browser/WebRTC and
uTP optimization have separate ownership too.

The native/SDK metadata admission gate is implemented: defer_storage=true keeps
metadata/export available before any storage open; admit_storage grants the job.
Pending and granted permission survive pause/resume, and absolute transfer expiry
does not renew while waiting. Focused native and 24 Bun/Node network cases pass.
Current broad native/SDK qualification remains pending; details and raw evidence
are in native-storage-admission.md. No replacement completion is claimed.
