# Native proxy foundation, updated 2026-11-09

## Current focused evidence, 2026-11-09

The explicitly granted single command `zig test src/proxy_test.zig` completed
naturally with exit0,25/25 tests passing, PID16104, no signals sent. Lane returned.
This applies only to the frozen import/embed closure and toolchain recorded in
[r3 result](verification/proxy-single-gate-20261109-r3/result.json),
[before](verification/proxy-single-gate-20261109-r3/before.json) and
[after](verification/proxy-single-gate-20261109-r3/after.json): both unchanged.
Admission20827414528 bytes, no conflicting compiler; final20770430976 bytes.
Complete [stdout](verification/proxy-single-gate-20261109-r3/stdout.log) is empty;
[stderr](verification/proxy-single-gate-20261109-r3/stderr.log) is2303 bytes.

The dedicated root exercises literal-wire TCP fake proxies for CONNECT,
SOCKS4a and SOCKS5, including authentication, refused/truncated replies and
bidirectional payload; deadline/cancellation closure and pre-dial policy refusal
also pass. Imported tcp_deadline tests and pure UDP framing checks are included
in the25 total; this is not25 independent proxy interoperability scenarios.
No TLS-helper or independent TLS pilot was exercised. Actual UDP association,
external proxy/libtorrent, no-leak captures, Engine/SDK integration and global
gates remain open. Capability stays OFF. No fmt, second test, probe or benchmark
was run in this lane.

Retained failures: the first collector failed before Popen on a binary embed;
[r2](verification/proxy-single-gate-20261109-r2/result.json) then failed compilation
on two discarded cancellation error unions, before any runtime test. The narrowly
authorized [source correction](verification/proxy-cancel-source-fix-20261109.json)
retains explicit worker.await and cancellation assertions. Neither failure was
deleted or retroactively promoted.

## Historical source-only handoff, 2026-11-07

The following unrun/source-only statements describe the earlier handoff, before
r3 above. The still-open integration and qualification limits continue to apply.

Owner: proxy p0-wave:0. Source-only revision; no capability enabled.
No compilation or network fixture has been run by this worker. Core currently
owns the exclusive lane. The previous disk stop and interrupted document write
are retained as history; no source or evidence was deleted by this worker.

## Policy before network

`policy.plan` returns route and resolution: direct/tunnel/udp_relay/deny and
none/local/proxy/deny. `require_proxy=true` never returns direct. Setting it false
allows direct only for explicitly bypassed usages, never after a proxy failure.

| Usage | Active proxy route | Additional restriction |
| --- | --- | --- |
| Peer TCP | tunnel | peers enabled |
| HTTP tracker | tunnel | trackers enabled |
| HTTP webseed | tunnel | webseeds enabled |
| HTTPS tracker/webseed | tunnel policy only | TLS socket adoption remains open |
| uTP / UDP tracker | UDP relay | SOCKS5 association explicitly enabled |
| DHT | UDP relay | public privacy and discovery enabled, SOCKS5 only |
| LSD | deny | no LAN multicast exception |
| NAT / publication | deny | proxy relay never becomes BEP42 local identity |
| Bootstrap DNS | deny | existing direct UDP resolver cannot start |

Private/unknown discovery is denied. Core and feature owners still validate
provenance, active private tracker, authenticated metadata, bind/family and opt-in.
This route table alone does not authorize peers/webseeds/trackers for private or
unknown metadata. Reapply before DNS/socket, retry, redirect and transitions.
Transitions must cancel prohibited DNS/DHT/announces/retries, close direct
sockets and discard unauthorized hints before restarting. No implicit public
opt-in on private-to-public transition. STUN and holepunch direct UDP likewise
require admission outside this module; no proxy support for them is claimed.

Proxy DNS retains hostname on wire. SOCKS4 cannot resolve remote names, so plan
returns deny. Explicit local DNS mode requires caller-resolved numeric target
before negotiation. No resolver or destination socket creation exists in client.

## Proposed Core seam

`client.dial(io, DialOptions)` validates plan before connecting to the numeric
proxy address with existing tcp_deadline.connect, then negotiates and returns
the established Io.net.Stream. Provenance admission remains Core-owned.

`client.negotiate(io, stream, Options)` takes an already connected proxy socket,
absolute deadline and destination. Success keeps that socket; failure closes it.
No retries/fallback exist. CONNECT authority derives from admitted destination.
CONNECT reads through the header delimiter one byte at a time, SOCKS exact reply
lengths, so target bytes remain in the socket. Core dial returns established
Io.net.Stream, wraps standard Reader/Writer for tcp.Channel, then MSE above it.
No Channel abstraction is added. Core added TLS Connection.adopt_stream as a source-only seam. Proxy now offers
client.dial_tls(io, DialOptions, tls.Options, workspace): checks awake clock,
trust roots and hostname agreement for named destinations before dialing,
then transfers the tunnel to adopt_stream under the unchanged absolute deadline.
The TLS adopter owns the stream on entry, including failure: no second close
is registered in the proxy helper and no TLS connect call can open a new socket.
Numeric destination versus certificate-name provenance remains caller admission.
Webseed still rejects tunnel routes; retain that gate until independent proxy/TLS
pilots and Core integration pass. This helper is NOT compiled or exercised.

SOCKS5 credentials offer only method2 when configured; no anonymous downgrade.
SOCKS4 user ID is bounded, password authentication refused. HTTP Basic bounded
scratch and client exchange scratch are cleared; credentials never logged.
Domain-valued SOCKS5 bound endpoint currently fails without local resolution.
SOCKS UDP framing pins relay source address/port and rejects fragments; runtime
control-channel lifetime, relay setup and per-target admission remain unfinished.

## Independent driver and open gates

src/proxy_test.zig contains an independent literal-wire loopback proxy oracle
for CONNECT, SOCKS4a and SOCKS5, auth, fragmented replies, refused requests,
truncated replies and bidirectional target payload preservation. Separate
timeout/caller-cancellation tests check control socket closure. It does not use
production serializers to validate requests. It is written, NOT compiled/run.
SOCKS4 numeric, UDP real association, credential rejection,
DNS/socket leak capture and independent real proxy/libtorrent remain open.

Inline policy/codec tests also remain unrun. Required fmt/build/build test and
root test reachability are pending Core lane/integration. No focused pass or
source/package qualification is claimed. The Engine/SDK integration follows the
independent pilot; it has not been completed by writing this foundation.

Primary sources consulted:
[RFC1928](https://www.rfc-editor.org/rfc/rfc1928),
[RFC1929](https://www.rfc-editor.org/rfc/rfc1929),
[RFC9110 CONNECT](https://www.rfc-editor.org/rfc/rfc9110#section-9.3.6),
[libtorrent settings](https://libtorrent.org/reference-Settings.html).
[SOCKS4 original protocol](https://www.openssh.org/txt/socks4.protocol) and
[SOCKS4a original extension](https://www.openssh.org/txt/socks4a.protocol)
were checked: CONNECT request/reply and 0.0.0.1 plus NUL hostname framing.
BIND is outside this outbound dialer and is not implemented.


## TLS seam follow-up under renewed disk stop

Core reported source-only adopt_stream plus unrun closure tests; this does not
qualify the helper or HTTPS. SDK scheduler25974 remains stopped at reserve below
1GiB. No compiler, network fixture or format invocation was started here.
Next authorized pilot must verify correct target SNI/certificate roots through
CONNECT and SOCKS, mismatched/untrusted certificates, truncated TLS, timeout and
cancellation, and one close on adoption error. Webseed/capabilities remain off.

Core explicitly authorized format-only repair after the renewed disk stop.
`zig fmt src/net/proxy src/proxy_test.zig` exited0 and formatted seven files;
`zig fmt --check src/net/proxy src/proxy_test.zig` exited0. These checks do not
compile or qualify the code. All builds, tests and network pilots remain unrun.
