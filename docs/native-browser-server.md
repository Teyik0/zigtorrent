# Native DTLS server with browser DataChannels

This checkpoint connects the native DTLS server to nominated ICE and exercises
actual reliable ordered SCTP/DCEP DataChannels with Chromium152/Electron44. The
native endpoint can be either DTLS client or server. It remains a supplied-candidate
transport and diagnostic, not an Engine/WebTorrent/Tofu integration. Browser SDK
transfer capabilities and the WASM ABI are unchanged.

## Implemented transport behavior

`net/dtls/connection.zig` stores exactly one client/server state in a tagged union.
It delegates polling, input, encrypted output, plaintext loans, closure and
cancellation to the existing implementations. Wrapper aliases reject explicitly,
including metadata outside the active backend. Stored failures remain observable.
No second handshake, runtime allocation or worker is created for the unused role.

`net/webrtc/transport.zig` keeps the existing DTLS options and client default. A
server requires `dtls_role: server` and a caller-supplied `server_cookie_key`.
Missing server entropy and a cookie key supplied for a client reject explicitly.
An initialization failure also cancels the partially prepared ICE agent.

The server cookie context is the ICE agent's generation seed. Here the endpoint
is the authenticated logical ICE peer: only the currently nominated socket/source
with valid consent may reach DTLS. This differs from the standalone fixed-UDP
probe's physical address binding. It does not open another socket or admit packets
from arbitrary addresses. Reusing a transport across an ICE restart is not exposed;
a new transport/generation requires new startup keys and state.

Both roles retain the same ICE nomination, source checks, consent deadlines and
revocation behavior. Expired/revoked consent or cancellation erase DTLS secrets.
A deterministic encrypted-input test holds a borrowed plaintext loan during
cancellation and verifies that its storage and traffic keys are cleared. Tests also
reject pre-nomination and wrong-source input before the server processes a cookie.

The transport metadata is 8736 bytes on the tested Darwin/arm64 target, compared
with 8672 for the former client-only transport. The DTLS workspace remains 230576
bytes. SCTP sender/receiver storage keeps its existing startup bounds. The diagnostic
adds one 32-byte startup seed for the server cookie key. Browser internals are not
part of Zig's allocation budget. No production dependency was added.

## Negotiation and channel parity

The diagnostic's explicit role parameter selects the actual DTLS implementation.
The browser fixture answers actpass with active for a native client and passive for
a native server. ICE controlling/controlled roles remain independent. Both endpoints
verify the actual certificate fingerprints and the server verifies client
CertificateVerify/Finished through the implemented DTLS state machine.

DCEP role and stream parity now follow DTLS: local client streams are even, local
server streams odd. Browser-initiated channels use stream 0 with a native DTLS server;
native-initiated channels use stream 1. The opposite DTLS role keeps the former
stream 1/stream 0 behavior. The fixture reads Chromium's independent dtlsRole stats
and actual automatically assigned channel IDs. Both endpoints use in-band DCEP,
not an out-of-band channel shortcut.

Reset and same-stream reuse also use the selected role's stream ID. Mid-message
cancellation is now requested by the browser after it observes the negotiated
channel open. The diagnostic holds the first admitted 64 KiB message after its first
bounded burst, then sends authenticated ABORT when that request arrives. This
removes the former 250 ms race without claiming complete delivery. This text trigger
is diagnostic-only, not a new torrent protocol or public SDK method.

## Executed evidence

`verification/native-browser-server/artifacts-pinned/bin/webrtc-probe` is the fixed
binary used for all 35 final cases. Logs and case specifications are separately
pinned. Chromium152 executes real local UDP ICE, fingerprint-authenticated DTLS1.2,
SCTP and DCEP. The matrix contains:

- Native-server opening from either endpoint, stream reuse, native stream close,
  graceful association close and requested cancellation; each over IPv4, IPv6 and
  an ICE role conflict.
- Loss of native DCEP OPEN/ACK, RE-CONFIG, last-message DATA and first COMPLETE.
- Loss of the first native DTLS datagram in a handshake-only scenario.
- Rejected fingerprints on both endpoints while a channel is requested.
- Existing native-client browser opening, cancellation and stream reuse over the
  same three address/ICE configurations.

Twenty-six cases exchange exact 512 KiB payloads in each direction plus empty,
UTF-8 text and empty binary messages. Six cancellations require one admitted,
zero completed native payloads and browser channel close before DTLS close.
The handshake-loss case requires an unopened DataChannel and is not counted as a
transfer. Both fingerprint negatives require rejection before connection/data
admission. Successful cases preserve zero new I/O pool calls after startup and no
occupied tasks at shutdown; cancellation does not pretend to renew consent first.

The separate Python verifier checks every final case, expected payload hashes,
roles, DCEP parity and negative admission. It independently verifies the six ABORT
CRCs, ports, verification tags and User-Initiated Abort causes. Server stream reuse
must finish while SCTP and DTLS remain connected. Association closure retains the
previously documented Chromium API limitation: its protocol exchange completes,
while JavaScript state remains connected until DTLS is closed. Those protocol and
API observations are still recorded separately.

The isolated transport graph passes 123 tests in Debug and ReleaseSafe. A dedicated
combined transport campaign executes 1583 runs/125 unique runs over client/server,
nominated/wrong sources, malformed/structured DTLS input, output limits and cleanup.
It is not a complete state-space proof. SDK checks pass 466+71 files and global lint
passes. Exact full-graph results, commands and hashes are in `checks.json`.

Initial failures remain archived: a wrapper parameter shadowed its workspace
accessor; a manufactured loan fixture omitted received_ccs; type/lint checks found
readonly-state narrowing and excessive fixture complexity; and the old fixture
combination guard prevented a requested fingerprint scenario from starting.
Corrections preserve the original failures and do not relax cryptographic checks.
The crashed test executable is retained. No failed attempt is counted as final
qualification. Source archives include embedded fixtures and concurrent shared
native sources, with owned transport sources and binaries pinned separately.

## Remaining completion gates

There is still no native candidate gathering or TURN allocation/encapsulation,
automatic SDP/WebSocket tracker signaling, native mDNS/ICE-TCP support or Engine
peer-wire integration. The harness exchanges actual SDP with Chromium but provides
its parsed credentials/fingerprint to the diagnostic; it is not native signaling.
No real NAT, native relay or WebTorrent/Tofu transfer is inferred from loopback
DataChannel payloads. Reliable unordered has core tests only, and this change does
not add multiple simultaneous channels per association.

The standalone server's limited DTLS1.2 suite/certificate profile remains unchanged.
The Tofu gate still needs a real 512 KiB WebTorrent transfer with TCP/STUN discovery
disabled and webrtc peers observed at both endpoints. Browser selection/priorities,
stream leases, partial seeding and wider lifecycle remain open. All runs here are
correctness checks under concurrent native work; no benchmark report or performance
comparison was produced or changed.
