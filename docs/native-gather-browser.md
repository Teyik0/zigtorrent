# Native gathering through encrypted browser DataChannels

The native diagnostic now gathers a server-reflexive candidate on its actual UDP
socket before starting ICE checks. A real coturn Binding response supplies the
mapping. The subsequent nominated pair, DTLS1.2, SCTP and reliable ordered DCEP
channel use that mapping. This is a controlled local forwarding proof; public
Internet NAT topologies and native TURN are still unqualified.

## Implementation and limits

`ice_socket_gather.collect` adapts the existing bounded Binding transaction to one
caller-owned native UDP socket. It uses a fresh `Io.random` transaction ID, caller
start time and deadline, fixed packet buffers and a 4096-packet budget including
truncated datagrams. Invalid endpoint/family/timeout configuration rejects before
sending. Server rejection, timeout, cancellation or socket errors propagate; the
caller retains ownership of the socket. The transaction is cleared on every exit.
The profile uses base socket slot zero and the existing server-reflexive candidate
priority/foundation; it is not a multi-interface or multi-server gathering service.

`webrtc-probe` accepts an optional explicit STUN server endpoint after its DTLS role.
It inserts the learned candidate before polling ICE. Gathering consumes the original
operation deadline rather than creating a new timeout allowance. The socket then
continues through authenticated ICE checks and consent, fingerprint-authenticated
DTLS and SCTP/DCEP. Failure exits before announcing an available transport; it does
not silently advertise a host fallback. Existing direct-host operation remains.
The diagnostic reports both the gathered mapping and the actual nominated local
candidate kind/address and remote endpoint.

No production dependency, installed addon, browser socket capability or WASM ABI
was added. Transport metadata remains 8736 bytes and its DTLS workspace remains
230576 bytes on the measured Darwin/arm64 target. The socket adapter uses the
152-byte Binding state and caller-stack packet buffers. Positive scenarios report
zero additional I/O pool allocations from before gathering through final transport
closure. Browser platform allocations remain outside Zig's memory accounting.

## Independent route and payload checks

Evidence is in [verification/native-gather-browser](verification/native-gather-browser).
The test forwarder has separate front F and external E UDP sockets. Native N sends
Binding through F/E to coturn S; coturn reports E as the mapping. Browser B receives
only the E server-reflexive candidate. Its packets travel B→E→F→N and replies
N→F→E→B. The native authenticated peer-reflexive remote is F. The test asserts
native selected local E/remote F and browser selected remote E of type srflx.
A direct N↔B path cannot satisfy those assertions. Related-address SDP metadata is
not advertised as a second host candidate.

Coturn 4.6.3 is the previously archived independent executable; its hash is retained
per case. The browser is the shared T3 preview, Chromium152/Electron44 as recorded
in each report. No second Helium process was launched. The browser verifies the
actual peer certificate fingerprint and its own transport-role statistics.

Fifteen final browser cases pass:

- Three native DTLS server/native-opener transfers through collected candidates.
- Three native DTLS client/browser-opener transfers after dropping a Binding request.
- Three native-server stream close/reuse transfers after dropping a Binding request.
- Three native-server mid-message cancellations through collected candidates.
- Three direct-host native-client regressions.

Every group covers IPv4, IPv6 and IPv4 ICE role conflict. Twelve cases transfer
512 KiB in each direction plus three small messages. Three cancellation cases
instead verify authenticated ABORT, no completed send, cleared association state
and DTLS surviving the cancellation. Stream reuse preserves the association and
uses the same stream after two close cycles.

`verify_cases.py` independently recomputes both payload SHA256 values, decodes
captured coturn XOR mappings, checks request/response fingerprints and exact retry
identity, and checks SCTP ABORT CRC32C, verification tag, ports and reason. The
results distinguish twelve duplex transfers, three cancellations and twelve
collected-candidate paths. Captures, reference logs and all native/browser reports
are retained. These are correctness checks under concurrent work, not benchmarks.

Six native failure scenarios check exact process status/stdout/stderr: timeout,
server rejection, wrong response source, invalid port, incompatible address family
and packet-budget exhaustion using oversized/truncated input. None announces an
available transport. The isolated ICE suite passes 51 tests in Debug and ReleaseSafe.
The underlying Binding parser was unchanged; its prior fuzz evidence remains in
[native-stun-gather.md](native-stun-gather.md).

## Global checks and retained failures

`zig fmt --check build.zig src` and isolated-prefix `zig build` pass. The final
`zig build test` passes all 23 steps: 386 executed tests pass, five skip, and other
results including the root unit runner are reused from Zig's cache. This is not a
claim that all root tests were executed again. An earlier global run failed the
concurrently edited uTP test `rejected local path probe preserves prepared bytes
and sequence`. Its log, executable and source observed at failure are archived;
the source changed in its owner's workstream before the passing relaunch. This
thread did not edit uTP or benchmark files.

SDK checking passes 467 source files and 71 declaration-test files; lint passes
255 files. Initial helper-test compilation and lint failures are retained. The
initial browser run completed two transfers but failed fixture cleanup, so it is
not counted as a passing group. Cleanup is now idempotent and records its own
failure before raising it. A stream-reuse run exposed the fixture's 16-event limit:
gathering adds one event, so gathered runs now allow 17, with the unchanged 64 KiB
output limit. The failed log is retained. A separate run expired while waiting for
manual preview navigation; it performed no browser exchange and is not counted.

Sources, embedded fixtures, binaries and logs are pinned with content hashes and
permission modes. The shared source archive records files as read, not an atomic
snapshot of unrelated concurrent work. No previous checkpoint was modified and no
source, benchmark output, shared cache or installed addon was removed.

## Remaining full-goal gates

Native TURN still needs authenticated allocation, permissions, relay encapsulation,
refresh/release and actual encrypted DataChannel relay tests. Gathering also needs
bounded scheduling across interfaces/servers, mapping maintenance, DNS/mDNS and
trickle lifecycle. Native Engine integration, SDP/WebSocket tracker signaling and
independent WebTorrent/Tofu BitTorrent transfers remain open. Browser selection,
streaming priorities, partial sharing and wider lifecycle remain open. No v2/hybrid
transfer interoperability is enabled by this checkpoint.
