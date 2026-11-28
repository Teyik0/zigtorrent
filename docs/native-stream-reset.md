# Native DataChannel stream reset checkpoint

This implements actual channel closing and stream reuse after the
[DCEP opening checkpoint](native-datachannel.md). It does not complete native
WebRTC Engine integration, relay/signaling or Tofu's WebTorrent gate. Evidence is
in [verification/native-stream-reset](verification/native-stream-reset).

## Negotiation and bounded reset controller

INIT and INIT ACK advertise RE-CONFIG chunk130 only when enabled. The negotiated
state requires support from both peers. That capability is authenticated in the
opaque 112-byte cookie: the otherwise unused high bit of its bounded outbound
stream-count field carries the flag, while counts remain limited to 32. Old
no-flag cookie bytes and their Python vector remain unchanged. A separate Python
HMAC vector checks the flagged format. An authenticated COOKIE ECHO cannot enable
a locally disabled capability, and existing-association checks reject a capability
change. SCTP INIT stream counts on the wire remain ordinary counts, not flags.

`sctp.reconfiguration.Controller` handles outgoing SSN resets and their responses,
request sequencing/wrap, duplicate requests, conflicting replays, explicit
result validation, delayed completion and bounded
retransmission/backoff. There is one local request in flight, two replay-cache
entries and at most two queued responses. Stream masks cover up to 32 negotiated
streams. The controller measures 272 bytes on arm64, with no runtime allocator.
RE-CONFIG bodies are limited to 160 bytes. Unknown combinations/parameters fail
explicitly; valid requests for incoming reset, SSN/TSN reset or stream growth are
denied rather than pretending to implement them. This is a bounded profile, not
complete RFC6525 feature coverage.

Outgoing requests use the initial local TSN as the initial request sequence and
the last assigned DATA TSN as their barrier. The driver stops admitting new user
messages for closing streams and drains the retained sender before requesting
its reset. Replies must refer to a transmitted request. In-progress responses
restart the retry timer and suppress timeout-error increments; absolute deadlines
still apply. Limits are ten silent timeout errors, 32 transmissions per request,
65536 received RE-CONFIG chunks and a default 120-second reset deadline (at most
one hour). Cancellation preserves the first failure and clears pending state.

The receiver retains DATA after a deferred reset boundary without applying the
new SSNs early. It waits for the barrier and outstanding affected application
loans, resets only the requested streams and then drains retained future DATA.
Unchanged streams and cumulative TSNs are preserved. Its metadata grows from
1368 to 1376 bytes; the existing 393216-byte workspace stays fixed. Sender reset
similarly waits for retained data and changes SSNs without reusing TSNs. Channel
closing accepts already-assigned incoming user data but rejects new outgoing
admission. A channel becomes closed only after both reset directions complete.

An audit caught a late-completion corner case before final qualification:
completing an incoming reset must advance/check the actual caller clock, not
only check its TSN barrier. The final API includes that timestamp, and a
deterministic regression rejects completion at the deadline. Earlier positive
diagnostic binaries are retained; final qualification uses `artifacts-result-audit`.

A separate final review corrected a cross-direction result confusion. A peer's
Outgoing SSN Reset request is not a successful Result response to our own
outgoing reset. This profile never originates Incoming SSN Reset requests, so
implicit responses to those requests do not authorize outgoing SSN changes.
Only an explicit positive response parameter16 commits a local outgoing reset.
A regression supplies a matching peer-request response-sequence field followed
by an actual Denied response and verifies that no outgoing reset is committed.
This was found by protocol/source review, not by the state-bounds fuzzer. The
pre-result-audit sources, binaries, logs and intermediate qualifications remain
preserved separately. Reference inputs include RFC6525 and the independently
maintained Chromium reset handler; that reference code is not linked or used as
a production dependency.

## Independent Chromium closing and reuse

Eleven final close scenarios execute actual ICE/DTLS/SCTP/DCEP and RE-CONFIG:

- Chromium initiates closing over IPv4, IPv6 and an ICE role conflict.
- Native initiates closing over the same three cases.
- Chromium closes, reopens the same stream through a new DCEP exchange, exchanges
  `reuse`/`reuse-ok` and closes again, over the same three cases.
- Two native RE-CONFIG outputs are dropped after native initiates closing.
- Two native RE-CONFIG outputs are dropped after Chromium initiates closing.

Each case first exchanges exactly 524288 bytes in each direction and all three
empty/text/binary small-message forms. Payload hashes are independently checked
with Python hashlib, using the sources and hashes from the preceding checkpoint.
Both loss cases complete: native records two retransmissions for native-initiated
close and one for browser-initiated close in the final runs. Stream SSNs are zero
at both native completion events. Actual peer RE-CONFIG bytes, including
Chromium's unpadded final parameter, are retained for independent decoding.

The browser must observe its channel `close` event while its SCTP association and
DTLS transport are still connected. Reuse requires a second actual in-band DCEP
opening on the same stream and the application exchange, then a second close
event. Native independently waits for its reset callbacks and cumulative ACK of
the reuse reply. A one-second diagnostic grace interval after completion leaves
time to observe closing before association teardown; it is not a performance
measurement. ICE consent also renews before the fixture finishes.

Three legacy in-band opening cases with reset disabled are separately exercised.
The capability remains disabled by default in the standalone handshake options.
No installed addon, SDK generic Engine method or browser transfer capability flag
was changed.

## Qualification and remaining limits

The targeted SCTP graph passes 84 tests in Debug and ReleaseSafe. Python vectors
check exact outgoing/response parameters and the authenticated cookie capability.
Tests cover TSN/SSN/request-sequence wrap, retained loans/future data, conflicting
replay, unsent replies, unsupported stream growth, malformed combinations,
truncation, aliases, deadlines, buffer exhaustion and bounded hostile state.
Before the final result correction, reset fuzzing reports 4393 cumulative runs/
364 unique cases across two invocations. After correction a fresh campaign runs
2167 cases/136 unique cases. Sources and all three executables
are pinned, and the full logs are inspected for failures rather than trusting
only the compiler's last summary. Final global results are recorded separately
in `checks.json`. Format and ordinary build pass. The intermediate full graph
before the final result correction passes 21/21 steps, 2061 tests with five
skipped; it is retained as intermediate evidence. Final post-correction global
qualification also passes 21/21 steps and 2061 tests with five skipped (2066 total),
including all 1621 root unit tests and 377 native integration tests. Totals include
concurrent native work and are not counts of tests introduced here.

The modified browser fixture files pass their scoped lint check, and SDK types
pass in 465/71 files. Full SDK lint is currently red on concurrent native SDK
fixtures (`engine_codec.test.ts` and `persistent_discovery_network.ts`), which were
not edited here. An initial complexity error in this fixture was corrected by
extracting the closing helper; its first failed lint log remains retained.
An intermediate formatter invocation used the SDK working directory with root
paths and failed; formatting was subsequently run from the repository root.

Channel closing is now a real stream reset. The diagnostic's later association
teardown still uses SCTP ABORT and DTLS close; graceful SCTP association shutdown
is not implemented here. Multi-channel application service, partial reliability,
I-DATA, stream growth, SSN/TSN resets, heartbeat/PMTU management, independent
unordered/cancellation scenarios, native DTLS server, native TURN/signaling and
Engine/WebTorrent/Tofu integration remain open. No native/browser v2/hybrid
interoperability is inferred. Browser file selection/priorities and wider sharing
lifecycle also retain their original completion criteria.

Sources, logs, reference inputs, binaries and hashes are archived. This milestone
removes no sources, checkpoints, benchmark reports or derived cache outputs.
Browser/process allocations remain outside the fixed Zig core budgets. Correctness
tests run alongside other work; no performance comparison is claimed.
