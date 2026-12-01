# Native SDK default TLS trust

Status: implemented and qualified as a distinct native SDK checkpoint. Bun and
Node factories load their bundled public roots during Engine creation. The
943-file adapted snapshot passes the complete SDK graph103/103, native23/23,
format, default build and I/O audit. All source hashes remain unchanged.

The local75-file package is `/tmp/zt-native-default-tls-sdk`, macOS aarch64.
Package-name imports without an explicit addon path pass lifecycle/control and
exact public HTTPS transfer tests in Bun and Node, including private-CA override
rejection. The addon SHA256 is
34afaec9b4b0de42c35a38061c78e59ae9b80b78bb9f48ec5e18495a51c790b6.
The older sealed package is preserved. The later worktree admission-cache overlay
and concurrent uTP changes are not included in this package.

The factories read node:tls.rootCertificates and convert PEM to DER using the
runtime's built-in X509Certificate. A native admission command validates the
bounded concatenated input and returns per-certificate spans and errors. Only
records admitted by the native parser enter the owned default bundle. A rejected
record carries an error status offset by one, so NativeFailure cannot be confused
with successful admission. Malformed overall framing fails the startup attempt;
an attempt admitting no roots fails and closes its already opened session.

The native factory result exposes readonly tls_trust diagnostics: source,
certificate_count, admitted_count, bundle_sha256 and rejected certificate
hash/error pairs. The observed Node runtime admits150/150 roots. Bun admits117/118
and explicitly reports its unsupported P-521 root. This limitation is not hidden
or treated as complete public-PKI equivalence.

Root data is copied into private SDK session storage at startup. TLS-capable
downloads, imports, seeds and automatic seeds use the default when tls_root_der
is absent. An explicit nonempty root bundle replaces that default; it is never
appended to it. An explicit empty array still fails. Control commands do not
acquire a root payload, and direct v2 peer transfers retain their existing API.
Generic/browser transports receive no native defaults unless their creator
explicitly supplies the internal startup initializer.

The source is the runtime-bundled store, not the OS store or NODE_EXTRA_CA_CERTS.
This distinction follows the [Node rootCertificates contract](https://nodejs.org/api/tls.html#tlsrootcertificates).
The native factories require a paired addon supporting admission operation37.
The standalone Zig CLI continues to use explicit roots.

The256KiB/256-root store and16KiB individual-certificate bounds are unchanged.
Admission uses an existing ABI output buffer and2048 bytes of bounded stack spans.
No persistent Engine field, core allocator or production dependency is added.
The current audit still measures Engine35624960 bytes,64 balanced I/O task
acquisitions/releases, peak24, zero denied and zero left in use. This does not
measure all host-runtime heap allocations; PEM conversion allocates at SDK startup.

## Current verification

- Format, default build, SDK build and I/O audit pass. Shared native23/23 passes
  2283 tests with five skips; optional independent uTP reference cases are not
  enabled in that default run.
- All234 SDK unit tests, type checks and changed-file lint pass. Security tests
  cover rejected status decoding, hostile spans and headers, private-root
  replacement, startup ownership, and closing the correct session after failure.
- The native admission tests cover mixed supported/P-521 anchors, truncation,
  overlap, reserved fields, session mismatch and stale-output suppression.
- Sixty encrypted private tracker cases pass per runtime on the copied addon,
  including wrong root/host and changed certificate/CertificateVerify signatures.
  A private tracker without its CA explicitly supplied rejects under default
  public trust in both runtimes.
- Rootless SDK transfers use the [public HTTPBingo base64 endpoint](https://httpbingo.org/)
  as an authenticated HTTPS tracker-response source and a local scripted data
  peer. Bun and Node both transfer exact40001-byte multifile contents. Replacing
  public trust with an unrelated private CA rejects the same public endpoint,
  writes zero bytes and does not contact the data peer again.

The Node public-transfer log records a Timeout during best-effort final tracker
events despite exact completed data and an authenticated initial announce.
Bun records three announces with zero failures in its observed run. The public
test asserts data/authentication and private-override behavior; it does not assert
that every final tracker event completed. That lifecycle limitation remains open.

The first public attempts reach HTTP but fail with HttpStatusRejected. Independent
Node requests reproduce HTTP402 without User-Agent and HTTP200 with one. Native
tracker requests now identify themselves with User-Agent: ZigTorrent, covered by
the request regression. This follows [RFC9110 section10.1.5](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.1.5)
without adding OS or user-identifying details. The initial binaries, failed
commands, raw diagnostics and corrected binaries remain separate.

Sources, binaries, logs, hashes and package scope are recorded in
[verification/native-default-trust/qualified-package.json](verification/native-default-trust/qualified-package.json).
P-521, OS/user trust policy, production Tofu migration, WSS/WebRTC and reliable
final-event delivery across the observed public-network conditions remain open.
No new performance result is claimed.

## Roots embedded in the addon

The default roots now ship inside the addon as `src/crypto/roots/bundled.der`.
The SDK no longer imports `node:tls`, and Bun and Node therefore share one
root set. Under Bun, importing `node:tls` kept about 2 MB of JavaScript heap
alive for the life of the process. The startup command sends operation37 with
flag1 and no payload. The engine runs the same per-certificate admission over
the embedded bytes. When every root is admitted, it uses the read-only embedded
slice directly, with no copy into the trust store. A partial admission falls
back to the existing joined copy of the admitted roots. The result appends the
SHA-256 of the admitted roots, then one digest per rejected root, so `tls_trust`
keeps its counts, bundle hash and rejection list. `source` is now
`addon-bundled`.

The current file holds the 150 roots of Node 24.4.0's `tls.rootCertificates`
(159591 bytes, SHA-256
2119e1ecc52a7d716fbd0b00e0f2c771568e455cb967ef8ca7faa96f2d9ef0e2). The native
parser admits all 150. To regenerate it from a PEM bundle:

```sh
node -e "process.stdout.write(require('tls').rootCertificates.join('\n'))" > roots.pem
bun sdk/scripts/generate_trust_roots.ts zig-out/lib/zigtorrent.node roots.pem
```

The script writes only the roots that the addon admits. Updating the roots
therefore requires a new addon release, not a runtime update.

## Frozen SDK qualification boundary

The first943-file frozen source completes with60/103 successful build steps and
three failed commands. Reannounce Bun and engine-network Bun/Node still expect
HTTPS without explicit roots to fail as UnsupportedTrackerScheme. Actual default
trust now attempts HTTPS and rejects either the untrusted private CA or the
closed loopback port. The original snapshot hashes remain unchanged throughout
that failed run; its source archive, addon and logs are retained.

A test-only overlay replaces the closed fixed-port scenario with a controlled
private HTTPS server. It requires CertificateUntrusted, zero HTTP callbacks and
continued seed listening. The download fixture requires CertificateUntrusted
when its private CA is absent. The corrected engine and reannounce commands pass
under both runtimes on the unchanged worktree addon. The new trust unit tests
are also registered in the standard SDK build target. The distinct adapted-source
archive subsequently passes all103 SDK steps. Its unit subcommand executes228
tests; the broader worktree unit invocation separately passes234. Frozen native
checks execute384 tests with five skips and additional unit groups cached; the
earlier worktree run executes2283 passes with five skips. The logs retain those
different scopes. No test totals are pooled. The final addon hash is unchanged
from the earlier copied worktree addon, and package tests recheck every file hash.
