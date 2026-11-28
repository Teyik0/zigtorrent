# Native DCEP opening and data checkpoint

This adds actual in-band DataChannel opening to the previous
[SCTP duplex checkpoint](native-sctp-send.md). It does not complete native
WebRTC, WebTorrent signaling, stream reset or the Tofu replacement gate.
Evidence is in [verification/native-datachannel](verification/native-datachannel).

## Implemented channel contract

`sctp.channel.Channel` consumes complete, validated SCTP user messages from the
bounded receiver and produces DCEP controls and typed user messages for the
bounded sender. It owns one channel, not an unbounded channel registry. Stream
IDs must fit both negotiated stream counts (at most 32). Local opening enforces
even IDs for a DTLS client and odd IDs for a DTLS server; received OPEN enforces
the opposite parity. Labels/protocol remain borrowed on received OPEN events.
Existing codec bounds are 1024 label bytes and 256 protocol bytes. These are
explicit resource limits, not complete DCEP specification coverage.

Local OPEN waits for the real peer ACK or valid peer data. A delayed ACK after
implicit opening is accepted. Remote OPEN queues an ordered/reliable PPID50 ACK;
the application cannot send user data until the parent has admitted that control
to the reliable sender. The pending control remains borrowed until admission.
The parent must enqueue/copy it before calling `admit_control`, which erases the
control workspace. A saturated sender therefore delays admission rather than
silently losing a control. Early ordered peer data after OPEN is accepted.

Reliable ordered and reliable unordered types are accepted; partial reliability
fails explicitly. Text/binary PPIDs51/53, empty text/binary PPIDs56/57, UTF-8 and
the 65536-byte user message limit are checked. Empty messages send one ignored
SCTP payload byte and deliver an empty application slice. Deprecated/unknown
PPIDs, invalid text, unordered DCEP and duplicate OPEN require closure. The
1316-byte arm64 channel state uses fixed storage, with no runtime allocation.
Browser/process allocations are outside that core budget.

Cancellation erases pending control and prevents reopening the canceled state.
The first close reason is retained. Incoming/outgoing reset callbacks only consume
events that the parent must obtain from actual SCTP reset processing; they do not
implement the wire extension or reset the sender/receiver SSNs. Tests of those
callbacks are state tests, not network closure evidence. Additional-stream or
out-of-range errors that this single-channel profile cannot close safely mark
`abort_required`, so callers cannot pretend that resetting the owned stream has
closed the offending stream. A multi-channel service is not claimed.

## Real Chromium opening and payloads

Chromium152 and native exchange actual ICE checks, DTLS fingerprints/certificates,
SCTP cookies and DCEP messages. Eight final scenarios execute:

- Browser opens stream1 over IPv4, IPv6 and an ICE role conflict. Native receives
  OPEN and sends its ACK through the reliable SCTP sender.
- Native opens stream0 over IPv4, IPv6 and an ICE role conflict. Chromium emits
  its actual `datachannel` event, checks the native label and ACKs the OPEN.
- The first native DCEP ACK is dropped after sender admission.
- The first native DCEP OPEN is dropped after sender admission.

Both payload channels have `negotiated: false`, no partial-reliability options and
ordered delivery. In the native-opening fixture, a separate unused negotiated
browser channel on ID15 only creates the application's SDP offer. It carries no
test payload and does not establish the channel under test. Received native
OPEN, browser `datachannel`, stream0 and native receipt of ACK are all required.

Every final case transfers exactly 524288 binary bytes (eight 65536-byte messages)
in each direction, plus empty text, UTF-8 `café / 漢`, and empty binary in each
direction. Browser checks every received payload byte, message size and small
message. Native reassembles/hashes the payload and checks all three small-message
forms. Python hashlib independently reconstructs both sources and verifies the
opposite endpoint reports. Browser-to-native SHA-256 is
`4ac39b78ae38e582cda1af683bec035ac1e4b44cad1db24684c3621fb37d3b18`;
native-to-browser SHA-256 is
`9b0da97ac30b9ed2dc5caacd87026a26de4dae54064af1c9b105b06060899e69`.

Both control-loss cases recover with one retransmitted fragment and an observed
peak of one SCTP timeout error, recorded before subsequent ACKs clear the error
counter. With that isolated control still outstanding, the sender cannot admit
later user messages, so this exercises T3 timeout recovery rather than gap-based
fast retransmission. Fault injection occurs before DTLS serialization; peer
cryptography and SCTP remain real. ICE consent renews before test teardown.
Three legacy out-of-band duplex cases also pass after the fixture changes.

The diagnostic reports `datachannel: true` only after DCEP readiness and retains
the final ready flag. Earlier ICE/DTLS/association events remain false until a
channel exists. This qualifies actual opening and data, not a general Engine
transport service. No installed addon, SDK generic contract or browser transfer
capability flag was changed.

## Closure and remaining gates

The diagnostic still terminates with SCTP ABORT and DTLS close. It does not
advertise or implement the RE-CONFIG extension, and it does not claim graceful
DataChannel closure or stream reuse on the network. RFC6525 was read and archived:
its extension negotiation, reset TSN barrier, request sequences, retransmission,
two-direction completion and SSN reset must all be implemented before these
callbacks can be connected to a real closing service. See
[RFC6525](https://www.rfc-editor.org/rfc/rfc6525.html) and
[RFC8831 section6.7](https://www.rfc-editor.org/rfc/rfc8831.html#section-6.7).

Reliable unordered channels have targeted state tests but no independent browser
transfer qualification here. Partial reliability, I-DATA, multi-channel service,
heartbeat/PMTU management, native DTLS server, native relay and WebTorrent
signaling/Engine integration remain open. No v2/hybrid browser interoperability
is inferred. The raw fixture does not perform BitTorrent peer-wire exchange via
a WebSocket tracker and therefore does not satisfy Tofu's RTC gate.

## Qualification and evidence

Targeted SCTP tests pass 68 cases in Debug and ReleaseSafe, including ten new
channel tests. Hostile state/control/PPID/cancellation fuzzing executes 2207 runs
and 207 unique cases; its source and executable are pinned. The complete fuzz
log is inspected for failed commands/panics, not just its success summary.
SDK types pass in 464/71 files; lint passes in 252 files after correcting initial
formatting and forbidden JavaScript bitwise operators. That initial lint failure
is retained separately. Format and ordinary build pass. The global graph is
red: 18/21 steps succeed, 2033/2038 executed tests pass with five skipped, but
`integration utp swarm` cannot compile because `src/session/v2_download.zig:555`
declares `now_ms` shadowing the function at line1424. That shared native file was
not edited here. All 1599 root unit tests and 377 native integration tests pass;
the failing compile target is not hidden or treated as qualified. `checks.json`
records the complete result and the captured source hash.

All final browser modes use the pinned `artifacts-final` binary. Its production
channel code matches the final source; subsequent source formatting only splits
one test assertion. Sources, generated artifacts, logs and hashes are archived.
Concurrent native SDK tests are preserved and no installed addon is rebuilt.
No source, checkpoint or benchmark report is removed in this milestone.
These are correctness checks; no performance measurements are reported.
