# Explicit bounded PEM trust

`tls-get-pem` reads a caller-selected PEM certificate bundle before opening any
network connection:

```sh
zig-out/bin/zigtorrent tls-get-pem https://localhost:8443/probe roots.pem 3000
```

`tls-get` retains its single-DER input contract. Native tracker/SDK
`tls_root_der` also remains one DER root; PEM bundles are currently a CLI option,
not a new SDK option or an automatic operating-system trust store.

## Decoding and validation

`certificate_pem.decode(.{ .source, .output, .spans })` accepts caller-owned
buffers and returns a `certificate_chain.Certificates` view borrowing the decoded
output and flat spans. It performs no allocation, I/O, recursive traversal or
certificate authorization. The parser walks base64 quartets with three bytes of
scratch. Input and output must remain valid for their consumers. Reusing or mutating
the output/spans invalidates any earlier borrowed result.

Only matching uppercase CERTIFICATE boundaries are admitted. CRLF, CR, LF and
ASCII whitespace around/between blocks and within base64 are accepted. Multiple
blocks retain their input order. Unexpected labels, arbitrary preamble/trailing
text, incomplete quartets, non-base64 bytes, noncanonical padding bits, empty
certificates and truncation fail explicitly. This is a bounded certificate-only
profile informed by [RFC7468](https://www.rfc-editor.org/rfc/rfc7468.html), not a
claim to accept every format or lax-parser behavior described there.

Source/output/span overlap fails before mutation. Errors after decoding begins
clear only the bytes and spans actually written by that call, preserving caller
sentinels outside those prefixes. Oversized input is rejected before parsing.
No output view is returned on failure.

The CLI validates every decoded certificate using the existing restricted X509
parser before resolving the host or connecting. It then passes all roots to the
unchanged chain validator. Unsupported algorithms or constraints in any supplied
root cause rejection; they are neither filtered nor silently trusted. Unknown
roots do not trigger a system-store fallback. Successful stdout is only the
fully authenticated HTTP response body, as with the DER command.

## Resource limits

| Resource | Bound |
| --- | ---: |
| PEM source | 2097152 bytes |
| Certificates | 64 |
| DER per certificate | 16384 bytes |
| Aggregate decoded DER | 1048576 bytes |
| Flat root spans | 512 bytes on the recorded target |
| Decoder scratch | One base64 quartet and one three-byte output chunk |

The CLI reserves 2097153 input bytes (including one oversize-detection byte),
1048576 decoded bytes and 512 span bytes before file/network work. These
3146241 bytes are additional startup arena storage for PEM mode; the arena
retains them until process teardown. The alternate DER path retains16385 input bytes and one8-byte span on
the CLI stack, plus normal struct padding.
Existing DNS/TLS/HTTP workspaces are separate. Core Engine and SDK reservations
are unchanged. Kernel, allocator overhead and total process RSS are not bounded
by this table.

## Verification

The module contains tests for exact PEM/DER identity across36 independent
certificate fixtures, input order and whitespace, every truncation, strict
padding,64/65certificates,16KiB/+1per certificate and exact1MiBaggregate quota,
capacity/sentinels/overlap, a256KiBworker and bounded fuzzing.
The real-process Zig TLS suite adds a two-root PEM download with the correct
signing root second, and malformed/unsupported/truncated/noncertificate rejection
before network output. The required Debug graph passes1238/1238tests, including both new real-process
scenarios. Isolated PEM tests pass13/13 in Debug and ReleaseSafe; seed0 fuzz
completes10101executions without a finding. Instrumentation reaches124/10000
points in the isolated binary (1.24%, not module line coverage). See
[progress](progress.md) for exact commands, logs and the initial classification
failure corrected by those tests.

This does not implement macOS Keychain policy, Linux/system bundle selection,
public PKI path building, AIA, revocation, certificate policies or name constraints.
The observed local system bundle has128roots and unsupported profiles, so loading
it into this64root strict profile is intentionally not advertised as supported.
See [certificate limitations](certificate-validation.md) and [TLS](tls-client.md).
