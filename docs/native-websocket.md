# Native WebSocket transport for tracker signaling

This implements an actual native `ws`/`wss` client for the next WebTorrent
signaling stage. It does not yet connect the existing tracker JSON/SDP codecs to
Engine peer-wire or satisfy Tofu's native WebTorrent transfer gate. Previously
qualified ICE/DTLS/SCTP/DCEP and browser transfer capabilities remain unchanged.

## Implemented interfaces and limits

`websocket_client.Connection` opens a pre-resolved endpoint, validates the HTTP
Upgrade and provides typed text/binary messages, application loans, ping/pong,
graceful close and immediate cancellation. Callers supply a startup workspace and
serialize operations. A received message remains borrowed until `release`, close
or cancellation; another read rejects while the application holds the loan. Sending
an echo can borrow that message without copying it into a new allocation.

`wire` provides caller-buffer request generation, response validation, fresh-nonce
accept verification, unmasked server frame views, masked client frame encoding and
a bounded fragmented-message receiver. UTF8 is checked across completed fragments.
Ping/pong can interleave with fragments. Reserved bits/opcodes, masked server
frames, nonminimal/invalid lengths, unexpected continuations, invalid close codes,
unrequested extensions/subprotocols and malformed or duplicate critical headers
reject explicitly. Upgrade requires the complete case-insensitive `websocket`
value; Connection uses token matching. Client masks come from the supplied I/O
implementation's random source for each frame.

The current limits are 8192 header bytes, 1024 bytes per header/status line,
64 headers, 65536 message bytes, 256 fragments, 512 frame-processing iterations
per receive operation, 8388608 frames and 16 GiB of transport bytes per direction.
Outgoing application messages are fragmented into at most 16384-byte payloads.
Malformed syntax closes with 1002, invalid UTF8 with 1007, excessive message sizes
with 1009, and fragment/control policies with 1008. A normal peer close is distinct
from an unexpected TCP/TLS termination. Close timeout or I/O failure remains an
error; callers can always abort with `cancel`.

The measured native state is 856 bytes plus a 471304-byte caller workspace, including
the existing TLS workspace. Unfragmented payloads borrow the input buffer;
fragmented payloads use the fixed assembly buffer. No heap graph, recursion or new
production dependency was added. The API itself performs no dynamic allocation;
operating-system buffers and the independent Node reference are not part of the
fixed Zig memory budget. Real positive cases report zero additional allocations
from the existing bounded I/O pool after startup.

Every operation requires a live monotonic deadline of at most 60 seconds. The
macOS/Linux writer uses nonblocking sends and bounded writable polling, preserving
socket flags. WSS selects the same writer through a small optional
`tls_client.Options.write_transport` hook. The hook delegates complete TLS records
and preserves errors; other TLS callers retain their default writer. This checkpoint
does not qualify their blocked-write behavior. The hook has its own unit test.
Transport acquisition finishes before the outer connection owns cleanup, so a
refused certificate cannot trigger cleanup on a partially initialized transport.
Cancellation closes the owned socket, clears stored transport state and erases
the input/output/message buffers. Existing TLS close clears its retained secrets.

WSS uses the existing authenticated TLS1.3 client and requires caller-provided
trust anchors. There is no plaintext fallback for WSS failure. IPv4 and IPv6 use
matching IP SAN fixtures signed by the existing test issuer; the IPv6 fixture is
generated with the existing bounded certificate helper. URL validation reuses the
existing tracker URL policy, including its reserved-query restrictions. URL/root
storage must outlive the connection. Redirects, proxy/authentication flows, cookies,
compression, application subprotocols and TLS1.2 are not implemented here. The
writer explicitly rejects platforms other than macOS/Linux; Linux is compiled,
while actual network execution in this checkpoint is macOS only.

## Executed independent interoperation

Evidence is in [verification/native-websocket](verification/native-websocket).
The independent server is `ws` 8.18.3 running under Node 24.4.0, with compression and
optional native accelerators absent. Its npm tarball, registry integrity metadata,
all 19 package files and MIT license are retained and hash/mode checked. This is a
test reference, not an installed production dependency.

The final ReleaseSafe diagnostic SHA256 is
`2f827e519c2737089050ed97264168921ab2a8a91906c8a701cb1be5e818722f`.
The Debug executable used by `test-websocket-network` is
`4eb6a450c921fa6dac5d8649da314e77b1eaf18fc1d9936308c3094580d09487`.
Each executes the same 114-case matrix: 16 positive and 98 negative cases over both
address families and both schemes.

Eight positive cases per matrix exchange an exact 64 KiB binary message, a UTF8
message fragmented inside a multibyte character and an empty message. They check
both directions through echo, client masking, continuation frames, both ping/pong
directions and closing initiated by either endpoint. Four cases cancel immediately;
four cancel while holding a received fragmented-message loan. Aborted connections
are explicitly recorded as abnormal peer closure, not graceful completion.

The negative matrix checks exact exit code 1, error names and stdout stage for
handshake rejection, every supported malformed-frame category, resource exhaustion,
read/write deadlines and missing/wrong trust or host identity. Malformed messages
never become application messages. Post-admission failures check closed state and
erased buffers. The blocked-reader case fills the transport while the server stops
reading; the native writer must terminate with Timeout without a fixture kill.
The matrix is 114 cases in each build mode; historical partial runs are not added.

The Python verifier independently recomputes the accept digest, decodes/unmasks
captured client frames, assembles messages, checks exact hashes, close flags,
error output, TLS protocol/cipher/ALPN, cleanup results and all matrix counts.
For WSS the WebSocket captures are taken after decryption by the reference's TLS
socket; encryption is established separately by its authenticated TLS state. The
checks are correctness evidence under concurrent work, not performance measurements.

`zig build test-websocket-network` builds immutable emitted executables and its
IPv6 certificate prerequisite without an installed SDK addon dependency. The
reference driver also accepts explicit `--probe`, `--leaf6`, `--case` and `--output`
arguments. Default evidence uses a unique temporary directory. Cleanup errors,
process signals, forced kills and raw peer errors remain recorded.

## Regressions found and retained

The first blocked-reader test stalled despite the previous I/O timeout and the
fixture killed it after its outer deadline. The nonblocking writer fixes that
actual regression for WS and WSS. A later wrong-host test crashed during cleanup
of a partially initialized optional TLS transport; the acquisition/cleanup ordering
is now corrected, and both wrong-host and wrong-root cases reject cleanly.

Those original executables, logs and the failing compiled object are retained.
One flattened source copy collided on the two files named `client.zig`; the lost
WS source variant was reconstructed by reversing only the subsequent initialization
change in an isolated copied tree. That reconstruction reproduces the same crash,
but its executable is not byte-identical to the original. The provenance records
both hashes and this limitation; it is not labeled an original byte snapshot.
No shared source was reverted to obtain the reproduction.

A reference fixture initially failed on an unhandled expected TLS socket reset.
It now records raw socket errors and awaits actual close events. An earlier Debug
run failed because implicit Zig main error handling appended stack traces to the
expected one-line error. The diagnostic now returns an explicit exit status with
stable stderr; panics still fail as process signals. These failures and intermediate
compile/missing-binary logs remain separate from final qualification.

## Other checks and remaining gates

Eleven WebSocket tests pass in Debug and ReleaseSafe; the TLS transport-hook test
passes separately. The structured hostile-input fuzz target executes 3575 inputs,
575 unique, without panic or failed command. Its normal and fuzz executables are
retained. Formatting, isolated CLI builds and the required full Zig graph pass.
The earlier complete run reports 2242 of 2247 passes with five skips; the final run
reports 383 of 388 with five skips and the unchanged unit runners cached. SDK unit
validation passes its thirteen build steps, 225 Bun tests and six Node tests, plus
its compatibility runners. SDK types pass 474 source and 71 declaration-test files;
global lint passes 262 files. The SDK unit target rebuilt its local addon/WASM
prerequisites and then ran the immutable addon copies defined by the shared build.
No benchmark outputs were modified.

The Linux executable cross-build passes but was not executed. The isolated WASM
target passes using its cached ReleaseSafe core; no new browser transfer execution
or browser TCP/UDP capability follows from that build. Sources, reference materials,
certificates, artifacts, raw failures and content/mode hashes are archived. The
shared-source archive reflects files as read, not an atomic unrelated-work snapshot.

Production tracker announce/offer/answer lifecycle, native offerer transport staging,
Engine peer-wire and Tofu's real WebTorrent 512 KiB gate remain open. Browser file
selection/priorities, streaming leases, partial sharing and broader lifecycle gates
also remain open. No v2/hybrid WebTorrent transfer capability is enabled.
The protocol reference is [RFC6455](https://www.rfc-editor.org/rfc/rfc6455.html);
the bounded profile and executed scope above do not claim full WebSocket/TLS or
cross-platform conformance.
