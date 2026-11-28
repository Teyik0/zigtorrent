# STUN packet handoff

Ownership passes to the dedicated WASM/browser/native-WebRTC thread on 3 November
2026. The goal thread no longer modifies this scope. This is a packet codec,
not ICE, DTLS, SCTP, DCEP, a DataChannel, or a native WebRTC capability.

src/net/stun/packet.zig exports bounded Binding packet parsing/encoding and a
separate integrity check. Datagram max2048bytes; attributes max32; prepared key
max256bytes. Caller-supplied attribute storage uses u32 spans into borrowed input;
no allocator, socket, worker, recursion or runtime resource acquisition exists.
Input bytes and attribute storage must remain exclusive and unchanged while
Message/Checked borrows live. verify requires a Message returned by parse.
Checked exposes only attributes preceding MESSAGE-INTEGRITY. A fingerprint alone
is not authentication; integrity_verified distinguishes explicitly unsigned mode.
Unknown required-attribute policy and semantic ICE validation belong to the agent.

HMAC-SHA1 uses a locally adjusted header length; CRC32 includes the full wire
length. Special duplicates/order/length failures reject explicitly. SHA256 integrity
is explicitly unsupported by this profile; there is no algorithm downgrade.
XOR address IPv4/IPv6 decoding accepts reserved bits as specified. Semantic peer
address policy belongs to the future agent. Encoder preflight checks sizes,
reserved integrity attributes and output aliases before any output write.

Eleven tests pass in Debug and ReleaseSafe on the final u32-span version. They
include the three official RFC5769 short-term vectors, arbitrary padding,
borrowed spans, all truncated prefixes, output capacities, tampering, wrong keys,
missing authentication, special duplicates/order, trailing unprotected attributes,
attribute/datagram/key limits, all Binding classes and malformed/scoped addresses.
A canonical zero-padding encoding is compared with an independently computed
Python hashlib/hmac/binascii golden value; no external production dependency or
RFC C implementation is copied.

A pre-u32/pre-golden-test fuzz campaign records10104runs,104unique,119/10225linked
regions(1.16%). It mixes arbitrary datagrams and mutated official vectors. This
is not final-version fuzz evidence or whole-engine coverage. A malformed-integrity
fixture first failed because changing its length also broke structural parsing;
that fixture was replaced with a structurally valid zero-length integrity value.
Both failure and success logs are retained.

Measured macOS arm64 layouts: Attribute12bytes, caller array384, Message48,
Checked72, Hmac160. These are structure sizes, not total stack peak or RSS. Input/
output buffers remain caller-owned; no Engine reservation is added. All code
functions stay below70lines and lines below100columns, without code comments.
The module is imported by root tests and has a separate zig build test-stun target.

[Source snapshot and logs](verification/stun-packet-handoff/) preserve this handoff.
Required format/default build pass. Broad native/SDK graphs are tracked separately
under /tmp/zt-stun-native.log and /tmp/zt-stun-sdk.log, not claimed green here.
Standards: https://www.rfc-editor.org/rfc/rfc8489.html and
https://www.rfc-editor.org/rfc/rfc5769.html. Test hex values derive from the RFC;
no RFC C source is incorporated.
