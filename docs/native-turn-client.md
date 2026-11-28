# Native TURN lifecycle and encrypted browser relay

This checkpoint connects actual native TURN/UDP allocations to ICE, DTLS, SCTP
and DCEP. It is an encrypted DataChannel relay proof, not native Engine/WebTorrent
or Tofu completion. Browser transfer capability flags and the WASM ABI are unchanged.

## Implemented behavior

`turn_client.Client` is a pure caller-driven state machine with 1960 bytes of
fixed state and sixteen permissions indexed by peer IP. It owns its bounded
credential/challenge storage, borrows received payloads and writes datagrams into
caller buffers. It contains no heap allocation or persistent self-referencing views.
Each initialization requires a fresh unpredictable caller-supplied seed.

Allocate, permission creation, automatic renewal, stale-nonce recovery, control
retransmission, data demultiplexing and release share one UDP endpoint. Data can
flow while a control transaction is pending. Permissions are IP based as required
by TURN; ports remain validated for individual datagrams. A denied permission
does not authorize that peer or invalidate other admitted permissions.

Control transactions have seven attempts at most and a deadline. Connection
admission is bounded to at most 60 seconds. Grant expiry starts at the first send,
not a delayed acknowledgment; allocation and permission renewals start halfway
through their granted lifetimes. Sequence and receive budgets are each 8388608.
The release transaction has a separate identifier namespace so ordinary sequence
exhaustion cannot prevent cleanup. Authentication and method/transaction/source
checks precede successful control admission. An unsigned allocation-mismatch
error cannot acknowledge release.

Closing revokes data immediately and allows at most five seconds of authenticated
Refresh lifetime zero cleanup. Fatal errors retain their original reason while
allowing this best-effort cleanup, including an allocation whose acknowledgment
may have been lost. Credentials and transaction secrets are erased at termination;
the password is erased immediately after initial key derivation. Callers must
continue pumping close, or explicitly abort when no I/O is possible. Release
failure does not mean the server removed the allocation; server expiry remains
the fallback. Lost allocations require a new allocation/ICE generation.

ICE now accepts real relay candidates as distinct logical sockets with their own
pairs. Peer-reflexive children keep the relay socket route. The diagnostic exposes
only the allocated relay when TURN is selected and sends every inner ICE/DTLS
datagram through it. It never substitutes a host candidate. Native DTLS output
is capped at 1152 bytes with SCTP chunks budgeted for the actual record overhead,
keeping captured outgoing IPv6 TURN datagrams within a 1280-byte IP packet budget.
The wire codec's 1900-byte capacity is not an Internet MTU guarantee.

The supported authentication profile remains explicitly restricted to printable
ASCII, legacy MD5 long-term keys and HMAC-SHA1, as documented in
[the wire checkpoint](native-turn-wire.md). No production dependency was added.
Browser-internal memory is outside Zig's allocation control.

## Executed verification

Evidence is in [verification/native-turn-client](verification/native-turn-client).
The final native WebRTC diagnostic SHA256 is
`c135c4efabbf74c3daca744ec9ae7bffec9fef2d4fa920dc80785b43b9d89d86`;
the asynchronous TURN diagnostic is
`4d1c063a42efd97b8c3141a8c7cc92579a083e06518e1eb06a3a637f76c9c8c9`.

Twenty-five final Chromium152 browser cases use that WebRTC binary:

- Nine relayed duplex cases cover IPv4, IPv6 and controlling-role conflict, both
  DTLS roles, browser/native DCEP opening, first-request loss, stream close/reuse,
  real automatic allocation renewal and authenticated release.
- Six direct/collected-candidate regressions exchange the same exact payloads.
- Three relay cancellation cases verify SCTP ABORT, immediate application revoke,
  independent packet CRC/tag checks and subsequent TURN release.
- Six wrong-password/denied-permission cases reject before candidate admission,
  with exact stderr and no peer Send indications.
- One wrong-fingerprint case rejects before encrypted application admission and
  releases the allocation.

Each duplex case verifies 512 KiB and three small messages in each direction,
with independently generated SHA256 hashes. Browser stats must identify the actual
allocated relay address, nominated ICE and connected DTLS. A proxy makes the
mapped endpoint differ from the native bind endpoint. Independent Python checks
also recompute captured control HMAC/CRC, decode relay/mapped addresses and verify
the outgoing DTLS/IPv6 packet budgets. They verify all 25 reports. These are
correctness checks under concurrent work, with no performance comparison.

Fourteen final independent coturn4.6.3 network cases cover both address families,
normal traffic, lost request, real stale nonce, wrong password, unsupported
encoding, invalid peer and unsupported password negotiation. Six successful
cases each relay empty/1024/1900-byte datagrams, automatically renew a four-second
allocation and release it. Eight negative cases check exact errors and absence
of unauthorized data. A separate Python verifier checks the captures and reports.
The reference binary/source/license remain pinned by the earlier browser TURN
checkpoint; server termination and cleanup errors are recorded.

TURN passes 35 tests in Debug and ReleaseSafe. ICE and combined WebRTC regressions
pass 55 and 127 tests. The final lifecycle fuzz campaign executes 2049 inputs,
33 unique, without panic or failed command; the earlier 2129/129 campaign has a
different target identifier and is retained separately. Formatting and isolated
CLI builds pass. The latest full Zig graph passes 2211 of 2216 tests with five
explicit skips. SDK type checks pass 471 source and 71 declaration-test files.
The three owned browser fixture files pass lint; global lint has two unrelated
ordering errors in concurrently modified `types/node.d.ts` and `types/types.d.ts`.
No installed addon was rebuilt.

Intermediate compile, undersized-DTLS-MTU and verifier-expectation failures are
retained. Two gathering harness invocations failed before qualification: an
unattended browser deadline and a missing evidence parent directory. The final
matrix creates its directories explicitly and passes. Sources, logs, binaries and
content/mode hashes are archived; the shared-source archive is not an atomic
snapshot of unrelated concurrent edits. Existing checkpoints and benchmarks were
not rewritten or deleted.

## Remaining gates

Production SDP, WebSocket tracker signaling, Engine peer-wire integration and
Tofu's WebTorrent 512 KiB gate remain open. The browser/native proof uses a local
HTTP signaling fixture and application payloads, not BitTorrent messages. TURN/TCP,
TURN/TLS, ChannelData, broader authentication, public NAT topologies, DNS/mDNS and
wider gathering/restart behavior are not qualified. No v2/hybrid WebTorrent
interoperability is claimed. Browser file selection/priorities, streaming leases,
partial sharing and wider lifecycle requirements retain their acceptance gates in
[browser-rtc-completion.md](browser-rtc-completion.md).
