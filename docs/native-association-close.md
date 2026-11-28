# Native SCTP association shutdown and cancellation

This checkpoint adds graceful SCTP association shutdown and abortive cancellation.
It is a transport diagnostic checkpoint. It does not enable native WebRTC in Engine,
NAPI, tracker signaling or Tofu, and changes no browser capability flags.

## Implemented contract

`src/net/sctp/shutdown.zig` provides a caller-driven bounded controller for
SHUTDOWN (7), SHUTDOWN ACK (8) and SHUTDOWN COMPLETE (14). Its inputs are already
validated SCTP chunks from the authenticated association; CRC, ports, DTLS and
verification tags remain the enclosing transport's responsibility. The caller stops
admitting application messages when `accepts_user_data()` becomes false, continues
reliable transmission of admitted data and supplies actual sender/application drain
status. Received data still requires normal receiver processing and SACKs.

Closing waits for retained output and input loans. Cumulative SHUTDOWN acknowledgments
use the sender's existing validated acknowledgment path while preserving previously
reported gaps and the advertised receive window. A missing SACK gap list in SHUTDOWN
must not falsely renege earlier acknowledgments. Impossible and ambiguous cumulative
acknowledgments reject explicitly before committing a closing phase.

T2 uses the caller's bounded RTO (1–60 seconds), exponential timeout backoff and ten
consecutive timeout retries. Valid peer activity while SHUTDOWN is sent restarts T2;
DATA also schedules an immediate updated cumulative acknowledgment. A separate
absolute deadline defaults to 300 seconds. Output and input each stop at 65,536
control chunks. Clock reversal, overflow, malformed lengths, aliasing, buffer
exhaustion, retry exhaustion and cancellation are explicit errors. The controller
is 80 bytes on the tested target, uses no allocator, and adds no runtime worker.

`Handshake.finish()` erases cookie authentication and negotiated state without an
ABORT. The diagnostic does this immediately after emitting COMPLETE, then clears
the sender/receiver workspaces and channel state. DTLS remains authenticated for a
bounded four-second diagnostic observation interval. A repeated ACK after state
removal receives a stateless COMPLETE with the reflected tag and T bit set, through
the same ICE source and DTLS authentication. There is no retained association key.
The standalone controller marks a COMPLETE generated after CLOSED as reflected;
its caller must select the reflected header tag accordingly.

`Handshake.abort_with_reason()` encodes a bounded User-Initiated Abort cause (12,
maximum 64 reason bytes), then erases its state. The cancellation diagnostic admits
one 64 KiB message, emits only its first bounded burst and cancels before cumulative
completion. It sends the authenticated ABORT, clears SCTP workspaces and the cookie
key, and closes DTLS after a one-second observer interval. Browser cancellation is
observed before DTLS close. This is abortive cancellation, not graceful completion.

The implementation follows the relevant wire/state requirements in
[RFC9260](verification/native-stream-reset/references/rfc9260.txt), especially
3.3.8, 3.3.9, 3.3.13, 8.4, 8.5.1 and 9.2. This bounded single-path profile does not
claim complete RFC9260 conformance, restart/multihoming or general endpoint routing.

## Independent browser behavior

The actual shared preview browser identifies as Chromium152/Electron44. It executes
real local UDP ICE, fingerprint-authenticated DTLS1.2, SCTP and in-band DCEP. No
browser internals are included in Zig's allocation budget. The pinned binary is
`verification/native-association-close/artifacts-pinned/bin/webrtc-probe`.

Fifteen final cases pass:

- Graceful association close over IPv4, IPv6 and an ICE controlling-role conflict.
- Lost DATA in the last admitted message, lost SHUTDOWN, and lost first COMPLETE.
- Abortive mid-message cancellation over IPv4, IPv6 and the role conflict.
- Existing channel reset/same-stream reuse over those three configurations.
- Existing native-initiated DCEP duplex over those three configurations.

Each non-cancellation case exchanges independently checked exact 512 KiB payloads
in both directions plus empty/text/binary messages. The close request is recorded
with 58 retained chunks; SHUTDOWN is emitted only after all eight payload messages
are cumulatively acknowledged. Lost last-message DATA actually retransmits before
shutdown. Lost SHUTDOWN retransmits. Lost COMPLETE causes Chromium to retransmit
ACK, and a reflected COMPLETE is sent after the native association state is erased.
Cancellation records one admitted message and zero completed payloads. An independent
Python CRC32c/header/cause check verifies all three transmitted ABORT packets.

Chromium's JavaScript SCTP and DataChannel states remain `connected`/`open` after
its graceful SCTP protocol exchange, until DTLS closes. The test records these
states explicitly rather than requiring an unsupported browser event. Its pinned
[WebRTC source](verification/native-association-close/references/chromium-sctp-transport.cc)
has an `OnClosed` callback that disables sending without notifying the channel sink;
`OnAborted` does notify the sink. Therefore the graceful evidence is the real
SHUTDOWN ACK/retry exchange, exact bytes and still-connected DTLS, not a JavaScript
channel-close event. The first two incorrect observer assumptions failed; both logs
remain archived and are excluded from final qualification.

## Verification and remaining work

Evidence is in `verification/native-association-close`: sources before the change,
final source archive, pinned and intermediate binaries, original failed logs,
reference sources/license, final case logs, check results and SHA256 manifest.
No source/checkpoint or benchmark report was removed. These are correctness runs
under concurrent native activity, not performance measurements.

The isolated SCTP graph passes 96 tests in Debug and ReleaseSafe. The dedicated
shutdown fuzzer reports 4,672 runs and 118 unique runs from a fresh target cache,
with no panic or failed command. SDK checks pass465+71 files; global SDK lint passes.
The mandatory Zig formatting/build/test results are recorded in `checks.json`.

Real browser-initiated graceful association shutdown is not claimed: the browser
API does not expose an SCTP shutdown primitive. Responder and simultaneous closing
are covered by deterministic core tests. Native DTLS server, server-reflexive
candidate gathering, TURN, signaling, Engine integration and the actual WebTorrent/
Tofu peer-wire gate remain open. Browser file selection, priorities/stream leases,
partial seeding and wider peer lifecycle also remain open. No v2/hybrid transfer
interoperability is inferred from this work.
