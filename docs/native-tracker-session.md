# Native WebTorrent tracker signaling lifecycle

The native tracker lifecycle now runs over the qualified native `ws`/`wss`
transport against independent `bittorrent-tracker` 11.2.3. This advances signaling;
it does not connect Engine to WebRTC or qualify a BitTorrent transfer. The network
fixtures use synthetic SDP identities and accounting values, without ICE or DTLS
traffic. Tofu's actual 512 KiB WebTorrent transfer gate remains open.

## Implementation and ownership

`src/tracker/websocket_session.zig` composes the existing tracker JSON and native
SDP codecs. It supports one outgoing offer or one incoming offer/answer per session,
tracker updates, completion, stopped announcements and cancellation. The public
states distinguish idle, offering, seeding, negotiated, stopped and failed.
Negotiated means validated SDP signaling; it does not mean an open DataChannel.
An additional inbound offer while one is pending returns busy, without retaining
another negotiation. Signals for another swarm, unknown outgoing offer, self or
unsupported action are ignored. Replies bind the retained offer's MID and SDP role.

Offer and answer events borrow the decoded buffer until `release`, `cancel`,
`stop` or negotiation expiry. Reading another event while a loan is held rejects.
The retained offer occupies a separate fixed buffer, so releasing an incoming
offer's application loan preserves the information needed to validate its answer.
Answer generation uses the remote peer and offer identities copied from that
offer. Failure events have the same explicit release rule. Stop and cancellation
erase the signaling workspace; expiry erases retained SDP and invalidates its loan.
Temporary parsed ICE credentials are erased after validation.

The session owns no socket, task, allocator or outbound queue. Its caller serializes
operations and supplies buffers and monotonic millisecond timestamps. Encoding an
outbound announcement commits that session operation; the caller must send those
bytes and cancel/close on transport failure. `due` exposes reannounce scheduling;
the caller drives it, rather than an internal worker. The diagnostic demonstrates
that ownership with the existing deadline-bound WebSocket connection.

Outgoing negotiation deadlines accept 1 through 60000 ms; an incoming pending
offer expires after 60000 ms. The default announce interval is 120000 ms. Tracker
intervals remain limited to 1 through 86400 seconds. The codec now honors the
greater of `interval` and `min interval`; its prior implementation could overwrite
the larger minimum. Clock regression/overflow, counter regression, forgotten known
length, repeated completion and counters above JavaScript's exact integer limit
reject explicitly. Unknown download length omits `left` until supplied, avoiding
an accidental seeder announcement. Completion requires zero remaining bytes.

The measured session is 184 bytes and its startup workspace is 68688 bytes,
including the existing 256-token, depth-16 JSON parser and two 32768-byte SDP
buffers. Caller output must also fit the WebSocket transport's 65536-byte message
limit. These budgets exclude operating-system, Node and browser allocations.
No production dependency was added. Every positive network scenario reports zero
additional acquisitions from the already-warmed bounded native I/O allocation pool.

## Executed independent tests

Evidence is in [verification/native-tracker-session](verification/native-tracker-session).
`zig build test-native-tracker` accepts the existing `-Dtracker-reference` option
and an optional `-Dtracker-evidence` directory. It builds immutable emitted native
executables and an IPv6 certificate fixture without an SDK addon dependency.
The Node fixture verifies the independent tracker's version and four existing
pinned source hashes before importing it. All nineteen tracker package files,
including its license, are copied with content and permission-mode verification.
Its existing installed development dependencies are used without modification.

Both Debug and ReleaseSafe execute 56 network scenarios: 16 positive and 40 negative
in each mode. The matrix covers both signaling roles, IPv4/IPv6 and `ws`/`wss`.
An independent WebSocket peer registers with the actual tracker, which routes the
native offer/answer and binary-octet swarm, peer and offer identifiers. Positive
cases verify exact SDP hashes, unknown-length announcement, update/completed/stopped
ordering, accounting values, close handshake and allocation-pool counters. A second
positive mode injects foreign, self, unknown-offer and unrelated-action signals
before the valid routed negotiation. WSS checks actual TLS1.3/AES128-GCM state
for both endpoints with matching IPv4/IPv6 SAN certificates and explicit trust.

Negative cases reject mismatched SDP MID, malformed SDP, binary tracker messages,
tracker refusal and remote closure. They require exit code 1, a null process signal
and the exact error line; a crash or fixture kill cannot pass. The seed's wrong-MID
case reports receipt of the offer before rejecting answer binding; that report is
named `signal`, not a connection-success event. Raw stdout/stderr, process status,
announcements, routed messages and cleanup errors are retained for every case.
An independent Python verifier rechecks both complete matrices from those files.

The dedicated WebSocket test root now explicitly imports the tracker codec and
session: both modes pass 157 tests, including six session tests. An earlier filtered
codec command found zero tests before that explicit import; its log is retained
and is not counted as codec coverage. Structured state/parser fuzzing, formatting,
full build results and SDK checks are recorded in the evidence directory.

The first network attempt rejected the fixture's reserved URL query parameter
before opening a connection; the fixture was corrected without weakening URL
validation. Another attempt expected the wrong error for SDP without a final CRLF;
the retained result is `SdpTruncatedLine`, and the final fixture checks that exact
contract. Partial runs remain separate from the final 56-case matrices.

The hostile-input/state fuzz target totals 3410 executions and 344 unique inputs
across three retained campaigns; the final campaign adds 1113 executions and 78
unique inputs. The final normal/fuzz executables are copied and hash/mode checked.
Formatting and isolated CLI/WASM builds pass. The first global Zig test attempt
failed during compilation with `NoSpaceLeft`; its complete log remains retained.
The serial retry passes all 23 steps with 2250 executed passes and five skips.
The last complete graph also passes all 23 steps, reporting 2241 of 2246 tests
with five skips and some groups cached; its root runner executes 1809 tests.
Shared native sources changed during the checkpoint, so these are separate runs,
not summed coverage. The final Debug/ReleaseSafe probes have different hashes from
the first matrix's artifacts after the final source rebuild. Their exact rebuilt
bytes each execute the complete 56-case matrix again in `network-final-debug`
and `network-final-safe`; historical matrices are not added to those case counts.
The failed byte-equivalence assertion is retained in `process-completion.json`;
it is not treated as an artifact match. The final executed hashes are
`dfb3e8fcf9d53bbfff8f29967879550cb29a7ea849c2bcfe3920e4f91694c7bd`
(Debug) and
`03c8187a005c821af3e4412eeddd033bfab8846c7e619c2ea25634279f0c19fc`
(ReleaseSafe). Sources, binaries, reference files, failures and permission modes
are archived. The shared source snapshot records files as read, without claiming
an atomic snapshot of the other ongoing native work.
The WASM build is a core rebuild, not a new browser transfer execution.

SDK lint passes 262 files and declaration checking passes 71 files. The full SDK
type command fails in the concurrently maintained native fixture
`sdk/tests/large_v2_network.ts:26`: `received_bytes` may be null. That fixture was
not modified here. No SDK unit graph, installed addon rebuild or browser launch
was performed for this signaling checkpoint. Prior checkpoint SDK unit results
are not substituted for a current complete SDK pass.

## Remaining integration

There is no automatic tracker reconnect, persistent multi-peer/swarm controller,
offer refresh, renegotiation or trickle signaling here. Restart requires canceling
the previous session and constructing a new identity/session. Native offerer
transport staging, the reusable ICE/DTLS/SCTP/DataChannel endpoint, peer-wire and
Engine integration still need implementation and transfer-level validation.
Existing component DataChannel proofs remain separate from these signaling proofs.

Browser selection/priorities, streaming leases, partial sharing and wider lifecycle
behavior remain open under the original acceptance contract. Browser transfer
capabilities and the explicit absence of v2/hybrid WebTorrent transfer are unchanged.
No performance result or complete WebTorrent conformance is claimed.
