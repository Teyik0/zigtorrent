# Native SDK reconnect investigation

Status: the data-socket cleanup fix passes the targeted immediate-resume stress.
Later native/SDK checkpoints are qualified as linked below; complete Tofu
replacement and elimination of every intermittent race remain unproven.

## Reproduction and discarded hypotheses

The original 64 MiB SDK control harness reproduced libtorrent duplicate peer-id
followed by SDK EndOfStream on Node round seven. TCP metadata half-close alone
passed eight ordinary rounds per runtime, then failed immediate-resume stress.
Giving metadata a separate random peer ID also failed and was reverted.
Temporary handshake/context traces show distinct full peer IDs on successive data
connections. Those traces are removed from runtime sources and archived separately.

The upstream [peer list implementation](https://raw.githubusercontent.com/arvidn/libtorrent/master/src/peer_list.cpp)
uses the same duplicate-peer error for an existing connection associated with an
address. This inspected upstream branch is explanatory evidence, not an assertion
that it is byte-identical to the installed libtorrent2.1.2 library. The executable
and its hash are retained. Distinct IDs and before/after interop point to teardown
ordering rather than an RNG collision; no dependency is patched or relaxed.

## Implemented cleanup

Channel.finish_or_abort previously finished only uTP. It now half-closes TCP sends
and drains until reciprocal EOF, with at most 64 reads of 1024 bytes and a 25 ms
absolute deadline bounded also by caller/channel deadlines. Exhaustion returns
CloseDrainLimit; timeout and network errors remain explicit to the caller. Cleanup
callers preserve the original transfer/authentication error. Non-network test
channels retain the no-op behavior; uTP FIN/abort logic is unchanged.

The shared path covers v1 swarm workers, metadata, v2 transfer cleanup and failed
v2 handshakes, and v2 piece-layer sockets. Existing v2 guards that excluded TCP
are removed. No struct field, allocator, worker or queue was added. The temporary
drain buffer is 1024 bytes on the existing worker stack, not permanent Engine
storage. A finite wait cannot force arbitrary remote application progress.

The socket tests check remote EOF observation and the silent-remote timeout.
The metadata regression originally failed with the old implementation and passed
after the first cleanup change. The v2 BtihGate fixture had assumed EOF immediately
after pause. It now permits a cancellation only when it exactly matches the pending
request, then requires EOF within two receives; failed assertions are retained.

## Validation so far

A frozen 66-file runtime package is preserved with per-file SHA256. Using it,
Node and Bun each complete eight 64 MiB transfers against the independent C++
source, with eight zero-hold pauses per transfer: 128 immediate resume cycles
across sixteen exact SHA256-validated outputs. These stress runs overlap build/
test activity and are not performance measurements. The ordinary control defaults
remain one pause and a 100 ms hold. BENCH_PAUSE_CYCLES accepts1..8;
BENCH_PAUSE_HOLD_MS accepts0..1000. Multi-cycle latency fields describe the last
cycle, not a per-cycle distribution. Missing requested cycles fail explicitly.

Fmt/default build/SDK build and SDK type/lint checks pass at the recorded snapshot.
The focused socket graph passes6tests including4import tests; the hybrid pause
regression passes5including4imports. Complete final native/SDK checks are in
progress and must not be claimed green from these focused results.

An earlier full SDK run was contaminated when the installed addon was rebuilt
during execution. Its removed TCP-only diagnostic trace panicked on a uTP channel;
other cases also failed. The 55/88-step result and the unrelated identity-experiment
native failures are retained as failed diagnostic campaigns. The later validation
uses no concurrent source/artifact rebuilds. Runtime stress reads its independent
frozen copy. Only explicit final logs may establish broad success.

[Evidence](verification/goal-reconnect-shared/) contains source and runtime
archives/manifests, trace/failure logs, targeted checks, and stress reports.
Earlier [investigation evidence](verification/goal-reconnect/) remains unchanged.
Inactive diagnostic cache objects were archived and hash/mode-verified before
reclamation; no source, fixture or earlier checkpoint was removed.

Native WebRTC, browser Engine parity, outgoing v2 PEX, transport/family fallback,
hybrid dual-swarm, public TLS trust, actual Tofu integration and the final fair
native/reference benchmark campaign remain required work.

## Later qualified checkpoints

The [managed discovery checkpoint](native-persistent-discovery.md) passes full
native21/21 (1965 pass/one host-alias skip) and SDK99/99, with a separate frozen
package. It includes this cleanup path and additional discovery/cancellation
changes. Those broad results do not rerun or enlarge the original128-cycle C++
control stress described above. Final integrated-artifact stress remains a gate.
