# Native SCTP sender checkpoint

This adds actual native SCTP transmission to the previous
[receive checkpoint](native-sctp-receive.md). It remains a diagnostic association
without general DataChannel negotiation or WebTorrent/Engine integration.
Evidence, retained failures and source archives are in
[verification/native-sctp-send](verification/native-sctp-send).

## Bounded reliable sender

`sctp.send.Sender` borrows a caller-owned 65536-byte workspace initialized before
networking. Metadata measures 1800 bytes on arm64. A single admitted user message
is fragmented into at most 64 DATA chunks; the next enqueue fails explicitly
until cumulative acknowledgement releases the current message. The message
limit is 65536 bytes. The caller may use up to 32 streams with independent ordered
SSNs, or send unordered messages. No runtime allocation, socket or worker is
added to the core.

Outgoing SCTP packet MTU is caller-configured from 1052 through 1200 bytes in
multiples of four, default 1160. This includes the SCTP common header and DATA
chunk; the lower layer must separately reserve its DTLS/UDP/IP overhead. One
DATA chunk per output packet is intentional; the parent serializes the common
header, ports, verification tag and CRC. Fragment output is borrowed from the
caller's output buffer. Poll commits a transmission, so a local send failure
must terminate the association rather than pretend the packet was uncommitted.

The sender retains gap-acknowledged data until cumulative acknowledgement,
supports receiver reneging and validates SACK ranges against actually sent TSNs.
The existing codec bounds both SACK gap blocks and duplicate-TSN lists to 32.
Old cumulative SACKs are ignored, half-range ambiguity and acknowledgements of
unsent data fail explicitly. Missing reports use highest-newly-acknowledged TSNs,
with three indications before fast retransmission. Identical SACKs do not invent
new loss or congestion credit. A positive acknowledgement resets the consecutive
miss count. A withdrawn gap acknowledgement counts at most once per SACK.

Flow control subtracts outstanding payload bytes from the peer's advertised
window. Slow start, congestion avoidance, fast recovery and timeout reduction
count padded DATA chunk bytes separately. Initial windows use the RFC9260
IPv4/IPv6 values. A poll timestamp allows at most four packets; a full congestion
window stops new output. Retransmissions take precedence. Idle window decay when
admitting the next message and
a conservative one-MiB congestion-window ceiling bound state growth.

T3 starts on first outstanding output and restarts when the earliest outstanding
data is acknowledged or retransmitted. RTT sampling uses one candidate at a time,
invalidated on retransmission, with smoothed RTT/variation and RTO clamped from
one to sixty seconds. Expiry doubles RTO, reduces the congestion window to one
maximum DATA chunk and retries the earliest outstanding data first. Silent
timeout errors are bounded to ten, and each retained fragment to 32 transmissions.

Zero-window probes wait one RTO and only start with no outstanding DATA. A peer
that keeps answering with a closed window does not accrue silent-timeout errors
from those probe retries. Probe acknowledgement grants no congestion growth;
an audit caught this corner case and added a deterministic regression. The
message deadline remains explicit (120 seconds by default, at most one hour),
even if the peer keeps its window closed. There are lifetime budgets of 16777216
transmitted chunks and SACK admissions. Cancellation, terminal budget exhaustion
and deadline failure erase retained payloads and preserve the first error.

This is a single DTLS path. The parent must reinitialize congestion state if
ICE changes paths. There is no multihoming, PMTU discovery, heartbeat manager,
partial reliability, I-DATA, SCTP graceful shutdown or stream reset yet. A small
nonzero receive window that cannot admit the next fixed fragment causes the
sender to wait; bounded deadline failure remains possible. It does not advertise
unbounded streaming or arbitrary message sizes.

## Actual browser interoperation

The diagnostic uses Chromium 152's independent SCTP implementation over actual
mutually authenticated ICE/DTLS. Both endpoints use an ordered, out-of-band
negotiated channel with ID1; no DCEP OPEN/ACK is fabricated. The browser sends
eight 65536-byte messages while native independently generates and sends another
eight. Each endpoint validates the opposite direction. The native sender only
reports success after cumulative SACK acknowledgement of all eight messages.

The browser checks every received byte and message size, then hashes the complete
524288-byte result. Native reassembles and hashes the opposite stream. Native
to browser uses `(index * 53 + 7) % 251` and SHA-256
`9b0da97ac30b9ed2dc5caacd87026a26de4dae54064af1c9b105b06060899e69`.
Browser to native uses `(index * 73 + 19) % 251` and SHA-256
`4ac39b78ae38e582cda1af683bec035ac1e4b44cad1db24684c3621fb37d3b18`.
Python hashlib independently reconstructs both sources and checks endpoint logs.

Five qualified cases execute: IPv4, IPv6, IPv4 ICE role conflict, loss of the
first native DATA packet and reversal of the first two native DATA packets.
Every case transfers 512 KiB in each direction. The loss case retransmits one
native fragment. The reorder case recovers without retransmission. Faults are
injected after the sender commits DATA output and before DTLS serialization;
DTLS authentication/replay processing remains real. ICE consent renews before
the existing diagnostic SCTP ABORT/DTLS close terminates the fixture.

`datachannel: false` in older diagnostic fields means no general native
DataChannel service. The browser does open a real channel; `out-of-band-duplex`
identifies the exercised sender. DCEP negotiation, native DTLS server, native
TURN/signaling, stream reset and Engine/NAPI peer integration remain open.
This is not WebTorrent peer-wire traffic through a WebSocket tracker and does
not satisfy Tofu's RTC gate. Browser transfer capability flags are unchanged;
native v2/hybrid browser interoperability is not inferred.

## Qualification

Targeted tests cover exact fragmentation, TSN/SSN wrap, alias/queue/deadline
errors, duplicate and hostile SACKs, receiver reneging, timers, congestion credit,
zero-window probes and a maximum-message loss/duplicate simulation. Hostile SACK
fuzzing exercises caller clocks, window changes, gaps, output exhaustion and
bounded storage. Final counts and commands are pinned in `checks.json`.

Final qualification passes: 58 targeted tests in Debug and ReleaseSafe; format
and ordinary build; 21/21 global steps, 2029 tests passed and five skipped
(2034 total); SDK types in 464/71 files and lint in 252 files. The corrected
hostile-SACK fuzz campaign executes 2358 runs/26 unique cases. The earlier
pre-correction campaign executes 3265/172 and remains separately pinned. These
totals include concurrent native work, not only changes introduced here.

Initial compilation failed because Zig rejects discarding an error-set value;
cancellation now uses the common stop transition. The first fuzz invocation used
an unsupported build argument and did not run; the corrected invocation uses the
existing `sctp-filter` build option. All failed logs remain separate from passes.
The first global graph failed with `NoSpaceLeft` in native storage reselection
while concurrent builds were active. Its failed executable/object are archived.
That result is not presented as a code failure corrected by changing storage.
An intermediate retry passes 21/21 steps, 2023 tests with five skipped. It
precedes the zero-probe congestion-credit correction. The next graph, including
that correction, fails with one `NoSpaceLeft` stack and many `FileNotFound`
stacks plus an undiagnosed unit compilation failure. Its full log and failed
integration executable are retained; it is not a passing qualification. The
subsequent graph after disk recovery is green in `test-global-qualified.log`,
with all 1589 root unit tests and 377 native integration tests passing; five
native integration cases are skipped. Earlier failures remain unchanged.

The qualified source archive differs from the corrected browser/fuzz source
only by renaming a fuzz-local variable to fit the 100-column rule. The production
source prefix is byte-identical and its separate hash is pinned; targeted Debug
tests and the final full graph run after that cleanup. The browser tests use the
corrected production binary, whose bytes and mode are retained in the manifest.

Independent browser loss exercises fast retransmission. Timeout/backoff,
zero-window probing, silent-peer exhaustion and cancellation currently have
targeted tests rather than independent network fault scenarios. Wider network
fault qualification remains part of the full transport completion criteria.

Only owned inactive derived cache outputs were removed after archive byte/hash/
mode verification and open-file checks. The original sources, checkpoints and
benchmark reports are preserved. Sources include concurrent shared native edits;
their snapshot does not assign authorship here. No installed addon was rebuilt,
no production dependency added, and no performance measurements claimed. Zero
existing-pool calls after startup do not measure every process allocation or
browser internals; the probe also uses bounded stack space for source generation.
