# Native initial DataChannel SDP negotiation

This checkpoint moves SDP parsing and generation into native Zig. Actual browser
offers are parsed natively and native answers are accepted by Chromium before
encrypted duplex DataChannel traffic. Native-generated offers also pass browser
offer/answer negotiation separately. HTTP remains the diagnostic signaling path;
native WebSocket tracker, Engine peer-wire and Tofu integration remain open.

## Bounded contract

`webrtc_sdp` exports the single-application initial offer/answer profile for
`UDP/DTLS/SCTP webrtc-datachannel`. `parse`, `encode`, `validate_answer`,
`Description.ice_candidate` and `Description.send_limit` are allocation-free pure
interfaces. A description has 2192 bytes of fixed state. It owns bounded ICE
credentials and the SHA256 fingerprint; its source bytes remain borrowed, with
candidate foundations, names and media identifiers represented by u32 spans.
Callers retain immutable source storage and erase retained credential copies at
the end of their lifecycle. No persistent self-referencing views are stored.

The codec bounds source size to 32768 bytes, lines to 1024 bytes, line count to
256, candidate count to sixteen, and candidate fields/extensions to forty tokens.
ICE credentials retain the existing core's 64-byte fragment and 256-byte password
limits. All traversals are iterative. Unknown optional attributes and candidate
extension pairs are ignored within those bounds. Unsupported critical profiles,
duplicate security attributes, malformed/truncated text, invalid numbers, excess
resources and inconsistent candidate generations fail explicitly.

Session security fields can be inherited or overridden by media fields. Initial
offers require actpass; answers require active/passive. The answer validator binds
the original media identifier and rejects a pair of ICE-lite descriptions.
SCTP port presence is mandatory. An omitted maximum message size means 65536;
zero represents no remote size ceiling, while `send_limit` still enforces the
caller's bounded local sender capacity. Large remote limits remain exact u64
values in the native codec. The diagnostic currently uses SCTP port 5000 and
64 KiB messages; the browser fixture explicitly checks that contract.

UDP IP candidates admit through the existing unicast/scope policy. Foundations
are mapped without hash collisions into the ICE agent's bounded numeric domain.
TCP, other components, unknown candidate types and DNS/mDNS names retain typed
admission errors instead of being represented as working UDP endpoints. Parsing
a hostname does not resolve it or contact the network. Related addresses include
the actual TURN mapped endpoint and can use a different address family.

Generation validates credentials, candidate addresses and related endpoints before
publishing output. Caller buffers and explicit alias checks preserve fixed memory
bounds. Browser internals remain outside Zig's allocation control. There is no new
production dependency and no new WASM ABI or browser transfer capability flag.

## Executed browser interoperation

Evidence is in [verification/native-sdp](verification/native-sdp). The final
ReleaseSafe `sdp-probe` SHA256 is
`e57c21cc34b91ad8a2529d861dc4a482a32d5790e59d951d502d5f37cd8242bc`.
The build-target offer tests use an independently retained Debug executable with
SHA256 `8afb576714c6b78cb711d50ce16fe7a62e7ca32373cde72f85b1221a68b4b2a1`.
The unchanged RTC binary is pinned by the preceding
[TURN DataChannel checkpoint](native-turn-client.md).

The final browser DataChannel matrix has nineteen cases:

- Fifteen duplex cases use native SDP extraction, generation and answer binding.
  They cover IPv4/IPv6, an ICE role conflict, both DTLS roles, native/browser DCEP
  opening, TURN renewal/release, lost TURN request, STUN collection and stream reuse.
- Three existing JavaScript-answer regressions preserve the earlier diagnostic path.
- One native-SDP case rejects a wrong remote certificate fingerprint through TURN
  before admitting encrypted application data, then releases the allocation.

All eighteen duplex cases exchange exact independently hashed 512 KiB payloads and
empty/text/binary small messages in each direction. Selected ICE addresses, actual
DTLS roles, DCEP establishment, consent renewal and zero additional I/O pool calls
are checked. An independent Python verifier also checks captured TURN HMAC/CRC,
mapped/relay addresses, outgoing packet budgets, SDP fields and media binding.
Raw offers, answers, native parsed metadata and validation results are retained.

Four additional `test-sdp-browser` cases generate native offers for IPv4, IPv6,
server-reflexive and relayed candidates, including a cross-family related address.
Chromium accepts them, completes local candidate gathering and produces answers
that the native parser/validator accepts. The collected answers contain actual
mDNS candidates. These four cases use a fixture fingerprint without a listening
DTLS peer: they prove SDP negotiation only, explicitly not a connected DataChannel.
The build target uses the shared browser with `-Drtc-external-browser=true`; no
installed addon or Helium process was started.

## Checks and remaining scope

Twelve SDP tests pass in Debug and ReleaseSafe; all 139 combined WebRTC regressions
pass. Twenty-four subprocess error cases check exit code 1, empty stdout and exact
stderr, including every resource quota, missing/duplicate security fields,
unsupported profiles, candidate generation, malformed UTF8 and answer binding.
Three numeric cases independently check zero, a small limit and the exact maximum
u64 value. The structured fuzz campaign executes 3223 inputs, 223 unique, without
panic or failed command. A separate raw-input campaign executes 2188 inputs,
188 unique, without failure. Their target identifiers, executables and reports
remain separate; counts are not combined.

Global formatting and isolated-prefix CLI builds pass. The full Zig graph passes
2223 of 2228 tests with five explicit skips. The isolated WASM build target passes
using its cached ReleaseSafe core; no new browser transfer execution is attributed
to that build. SDK checks pass 474 source and 71 declaration-test files. All five
owned browser fixture files pass lint. Global lint retains two unrelated ordering
errors in the other work stream's `types/node.d.ts` and `types/types.d.ts`.

Early compile/type/lint failures and a browser fixture failure caused by a favicon
request are retained separately from the passing matrix. The favicon route is
handled without rejecting the active scenario. Earlier partial runs and their
binaries are not combined with final qualification counts. Sources, binaries,
raw results, hashes and modes are archived; the shared-source archive is a set of
files as read, not an atomic snapshot of unrelated concurrent changes. Existing
checkpoints and benchmark reports were not rewritten or deleted. These are
correctness tests, not performance measurements.

This is an initial single-application SHA256/UDP DataChannel SDP profile, not a
general multimedia SDP implementation. Multiple media sections, legacy sctpmap,
DTLS renegotiation/reuse profiles, broader fingerprint algorithms, DNS/mDNS
resolution, a complete trickle signaling lifecycle and ICE-TCP remain open.
Native offerer transport staging and production WebSocket tracker signaling still
need to connect these interfaces to the existing ICE/DTLS/SCTP controllers and
BitTorrent Engine. The actual WebTorrent/Tofu peer-wire gate and remaining browser
selection/priorities/streaming/partial-sharing requirements remain unfinished.
No v2/hybrid swarm interoperability follows from these SDP results.

The relevant format and negotiation references are
[RFC8841](https://www.rfc-editor.org/rfc/rfc8841.html),
[RFC8839](https://www.rfc-editor.org/rfc/rfc8839.html),
[RFC8122](https://www.rfc-editor.org/rfc/rfc8122.html) and
[JSEP RFC8829](https://www.rfc-editor.org/rfc/rfc8829.html), within the explicit
profile and limits above.
