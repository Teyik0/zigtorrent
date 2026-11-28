# Native SCTP receive checkpoint

This advances native WebRTC reception; it does not complete native WebRTC or the
Tofu replacement gate. Sources and evidence are in
[verification/native-sctp-data](verification/native-sctp-data).

## Implemented contract

`sctp.receive.Receiver` accepts validated association DATA chunks, retains receipt
independently from application delivery, reassembles contiguous B/E fragments and
delivers ordered messages per stream or unordered messages. It emits cumulative
and gap SACKs, duplicate TSNs and receive-window updates. TSN/SSN wrapping, held
application loans and missing earlier messages have explicit handling. Releasing
a loan can uncover a deferred protocol error; callers must handle that error.

The caller owns a 393216-byte workspace, initializes it before networking and
changes the nonzero generation when reusing it. Receiver metadata measures 1368
bytes on this arm64 build. There is no runtime allocator in this module. These
numbers exclude ICE/DTLS, sockets, the process and browser-internal allocations.
Cancellation or a terminal protocol failure invalidates the loan and erases the
workspace. Buffer aliases and stale release tokens fail explicitly.

Bounds are 32 streams, 64 TSNs of forward receipt, 64 raw fragment slots, four
message buffers, 2048 bytes per DATA payload, 65536 bytes per user message and a
65536-byte advertised receive window. A missing lowest TSN may use reserved
storage while a gap exists at zero advertised credit; newer data is dropped.
Accepted receipt is never reneged. Incomplete messages that reach the message
limit fail explicitly. There is no partial-delivery API. A per-association budget
of 16777216 receive calls bounds retained work over its lifetime.

The parent validates CRC, ports, verification tag and association state before
calling this module. It feeds all chunks from an input packet, then polls SACK
once, keeping at most one SACK per packet. An `invalid_stream` result acknowledges
receipt but requires the parent to send SCTP Invalid Stream Identifier ERROR.
The diagnostic permits only its fixed test stream and instead terminates on that
result; it is not a general association adapter.

The existing establishment decoder now accepts packets up to the packet codec's
16384-byte limit. Its configured outbound MTU still bounds output only. Chromium
sends 1200-byte SCTP packets even when the native outbound MTU is 1160 bytes;
conflating those independent bounds would reject valid peer traffic.

## Independently executed transfer

Chromium 152 uses a real ordered RTCDataChannel with `negotiated: true, id: 1`.
This standard out-of-band negotiation deliberately bypasses DCEP. Browser and
native exchange authenticated ICE, mutual-fingerprint DTLS and SCTP cookies.
Chromium then sends eight 65536-byte binary messages, applying bufferedAmount
backpressure. Native reassembles them, hashes their actual delivered bytes and
sends encrypted SCTP SACKs. ICE consent renews before the fixture terminates with
SCTP ABORT and DTLS close; this is not graceful SCTP shutdown.

Five final cases pass: IPv4, IPv6, IPv4 ICE role conflict, a dropped first DATA
chunk, and reversal of the first two DATA chunks. Every case delivers exactly
524288 bytes and eight messages with SHA-256
`4ac39b78ae38e582cda1af683bec035ac1e4b44cad1db24684c3621fb37d3b18`.
Python hashlib independently reconstructs the source pattern and checks both
endpoint reports in `independent-output-check.json`. The loss case records 12
gap SACKs and two duplicate admissions; Chromium supplies the retransmission
engine. The reorder case restores both chunks before its packet SACK, so its
zero gap-SACK count is expected.

The browser reports an open channel in these receive cases. Historical native
diagnostic fields `datachannel: false` continue to mean that a general native
DataChannel implementation is absent. `channel_mode: out-of-band-receive-only`
identifies the narrow exercised behavior. There is no DCEP ACK/state machine,
native user-message sender, congestion/retransmission engine, stream reset,
I-DATA/partial reliability or general close yet. Native DTLS server, relay,
WebTorrent signaling and Engine integration remain open. No browser v2/hybrid
capability changes or transfer-interoperability claim follow from this work.

This raw receive diagnostic is not Tofu's bidirectional BitTorrent transfer via
a WebSocket tracker. Matching its 512 KiB payload size does not satisfy that gate.

## Verification and retained failures

Forty-six targeted SCTP tests pass in Debug and ReleaseSafe, including receipt
after cross-stream delivery, zero-window recovery, bounds, aliasing, stale loans,
deferred failures and independent shuffled-message expectations. Corrected hostile
fuzzing executes 12879 runs/76 unique cases; the ordered-message model executes
15567 runs/26 unique cases. These are correctness campaigns, not performance data.

The first hostile fuzz harness incorrectly assumed release could not fail on
previously queued hostile metadata. Its failure, executable and source are
retained under `fuzz-hostile-failure`; the harness now checks the terminal error
and a deterministic regression covers erasure on release failure. The compiler's
fuzz summary misleadingly reported success after the failed command. The full
logs, rather than the last summary or exit status alone, qualify the campaigns.
Initial compile/type/lint failures are retained beside their corrected passes.

The first browser run completed two cases before the third navigation timed out;
the first reorder attempt also timed out without navigation. Both logs remain.
The final three-case run and the final loss/reorder runs complete successfully.
SDK types pass (464 checks, 71 files), and lint passes (252 files). The installed
addon was not rebuilt. `zig fmt --check build.zig src` and `zig build -j1`
pass. The complete `zig build test -j1 --summary all` graph passes 21/21 steps,
2014 tests passed and five skipped (2019 total), including all 46 SCTP tests.
The shared tree includes concurrent native changes; this total is not a count
of tests introduced here. The final subsequent formatting only splits long
lines/shortens test names; targeted Debug/ReleaseSafe, format and build pass
again after that cleanup. The global log qualifies the preceding source form.

Only four inactive derived files from two previously owned failed test-cache
directories were reclaimed. Their bytes, modes and hashes were verified in an
archive before removal; `reclaimed-caches.json` records the operation. No source,
checkpoint or benchmark result was removed. The final source archive includes
the concurrently changing shared tree and records file hashes/modes; it is a
checkpoint, not a claim that unrelated changes were authored here.
