# Native TURN wire and UDP relay checkpoint

This adds real native TURN control and relayed UDP exchanges against independent
coturn. It does not yet connect TURN to ICE/DTLS/SCTP, native Engine or WebTorrent.
A successful allocation or UDP echo is not an encrypted DataChannel proof. The
complete goal and remaining browser capabilities remain open.

## Implemented interfaces

`stun_packet.parse` and `encode` retain their Binding-only contract and unchanged
Header/Message layout. New typed `Method`, `parse_method`, `encode_method` and
`message_method` support the assigned TURN method codes. ICE/gathering callers
continue using the strict Binding facade. Tests reject authenticated cross-method
input both at that facade and in TURN permission/refresh/allocation decoders.

`turn_wire` provides bounded Allocate, CreatePermission, Refresh, release through
Refresh lifetime zero, Send indication and Data indication codecs. Successful
control replies require verified integrity before their attributes can be used.
Addresses, lifetimes, mandatory attribute presence/uniqueness and unknown required
attributes reject explicitly. Data payloads borrow the input buffer. Send/Data
indications rely on the allocation/permission and UDP endpoint; future WebRTC
payloads must still be protected by DTLS. They are not authenticated control
messages in this protocol.

The implemented credential profile is legacy MD5 long-term key derivation with
HMAC-SHA1 MESSAGE-INTEGRITY and optional-but-checked FINGERPRINT. Credentials are
printable ASCII, with username/realm bounded to 128 bytes, password/nonce to 256.
A decoded challenge owns its realm/nonce buffers. Unsupported Unicode preparation,
modern password-algorithm negotiation/nonce cookie and SHA256 integrity fail
explicitly; there is no silent algorithm downgrade. The implementation is not
full RFC8489/RFC8656 authentication conformance. The supported classic profile
interoperates with the archived coturn reference.

The wire buffers retain the 2048-byte STUN limit and 32 attributes. TURN payloads
are limited to 1900 bytes, with zero-length payloads supported. This is an encoding
capacity, not a safe Internet MTU guarantee. No heap allocation, recursion or new
production dependency was introduced. Native and browser SDK capabilities and the
WASM ABI are unchanged; a browser still cannot open arbitrary UDP sockets.

## Real reference exchanges

`turn-probe` uses one native UDP socket and startup-warmed existing I/O workers.
Configuration and credentials are validated before network allocation. It obtains
a 401 challenge, authenticates Allocate, creates a permission, exchanges empty,
1024-byte and 1900-byte datagrams with an independent UDP peer through coturn,
refreshes the allocation and explicitly releases it. Transactions use fresh random
IDs, identical retransmissions, a bounded retry count, 4096 received packets and
one 20-second operation deadline. A stale-nonce response can update the owned
challenge and retry, bounded to three attempts per control operation; realm changes
reject. The diagnostic does not implement an asynchronous multiplexing controller.

Evidence is in [verification/native-turn-wire](verification/native-turn-wire).
The independent fixture uses the existing coturn4.6.3 binary/source/license evidence
from [browser-turn.md](browser-turn.md). A UDP proxy records requests/responses and
makes the native mapped address differ from its bound socket. The peer must observe
the allocated relay address as the source of every payload. Node independently
recomputes MD5/HMAC-SHA1 tags on control messages, checks exact payload hashes and
confirms refresh/release. Requests asking for 120 seconds are observed granting
600 seconds on this reference; the client uses the authenticated granted value.

Fourteen final cases cover IPv4 and IPv6 with each of:

- Complete successful allocation/permission/relay/refresh/release.
- Dropped first request and recovery with the same transaction bytes.
- A real coturn stale nonce, induced by delaying permission after nonce expiry.
- Wrong credentials, with no allocation success or peer data.
- Unsupported credential encoding, rejected before any request.
- Invalid peer port, rejected before any request.
- A password-algorithm advertisement without the modern nonce cookie, rejected
  without sending authenticated credentials.

All six positive cases report zero additional I/O pool allocations. These are
correctness checks during concurrent work, not performance measurements. Both
normal and empty UDP datagrams traverse the reference; no browser or DataChannel
is involved in these TURN tests. Earlier native/browser encrypted direct and
collected-candidate proofs remain in [native-gather-browser.md](native-gather-browser.md).

The final test fixture also records probe/server process results and cleanup
errors; forced cleanup is a failed run, not silently counted as a pass. Captures,
raw logs, emitted immutable binaries, sources and permission/content hashes are
retained. Existing checkpoints and benchmark reports were not modified.

## Verification and limitations

The isolated TURN suite passes 24 tests in Debug and ReleaseSafe. Binding/ICE and
combined WebRTC regressions pass 53 and 125 tests respectively. The final structured
fuzz target records 2047 executions and 19 unique inputs, without panic or failed
command. It exercises valid authenticated response layouts and owned challenges as
well as malformed datagrams. Earlier raw-only fuzz and intermediate compile failure
logs remain separate; counts are not combined across changed target identifiers.
The compile failure was a usize/u32 mismatch in the fuzz helper and was corrected
before final qualification. The old failing helper source is retained.

The required global formatting checks and isolated-prefix builds pass. An earlier
full `zig build test` passed 2153 of 2158 tests, and a later pre-guard run passed
2169 of 2174 tests, each with five explicit skips. The latest run after the
algorithm-advertisement guard fails two tests in the concurrently owned uTP
connection module: reopening capacity expects 1200 but reads 1400, and idle pacing
expects no packet but produces one. The failing root runner reports 1726 passes
and two failures. Its executable and uTP source observed at failure are archived.
This thread does not modify those uTP sources. Earlier green results are not a
qualification of the later failing workspace. SDK checks pass 467 source and 71
declaration-test files; lint passes 255 files. No installed addon was rebuilt.

One strict reference run failed its five-second server-stop deadline after a
successful relay exchange. Its raw logs and process status are retained. The
bounded stop wait is now ten seconds; the passing run records clean probe/server
termination and no cleanup error for every case. This is a fixture cleanup bound,
not a network performance result. The reference harness was also split into bounded
functions without changing its assertions; its final build target passes.

Production completion still requires a bounded asynchronous TURN allocation and
permission lifecycle, concurrent control/data demultiplexing, renewal deadlines,
release on cancellation/failure, logical relay ICE sockets and consent, MTU budgets,
then actual fingerprint-authenticated DataChannels through TURN. The diagnostic's
successful path releases its allocation; a failure after allocation may leave it
until server expiry. TURN/TCP/TLS, ChannelData, broader credentials/algorithms and
public NAT topologies are not qualified here. Native signaling/Engine/WebTorrent/
Tofu and browser selection/priorities/partial sharing also remain open.

The protocol references are [TURN RFC8656](https://www.rfc-editor.org/rfc/rfc8656.html)
and [STUN RFC8489](https://www.rfc-editor.org/rfc/rfc8489.html), with the explicitly
restricted authentication profile described above. Source archives reflect files
as read in the shared workspace, not an atomic snapshot of unrelated native edits.
