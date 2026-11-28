# Native explicit TLS bundles

Status: implemented and validated on the shared worktree. This is later than the
sealed rate/public-chain package and is not included in that package. Default
public/system trust loading and full Tofu/WSS integration remain open.
The later [configured-anchor policy](native-trusted-anchor-admission.md) supersedes
the strict root-signature admission described below, with separate validation.
The subsequent [store-capacity overlay](native-tls-store-capacity.md) raises the
DER store bounds; the limits below describe this earlier overlay.

## Behavior and bounds

Native tls_root_der accepts either one DER certificate or a concatenated DER
bundle. The whole input remains limited to16384 bytes and at most64 certificates.
The SDK request layout and size limits are unchanged. No runtime heap allocation,
new production dependency, recursion, worker or persistent Engine field is added.

crypto/trust_bundle.zig borrows certificate bytes and fills caller-owned spans.
It validates every certificate, rejects overlapping output, excessive counts,
insufficient span capacity and truncated/trailing malformed inputs. Failure clears
spans already prepared by that attempt. Unrelated supported roots may precede a
matching authority. An invalid or unsupported certificate anywhere in an explicit
bundle rejects the bundle rather than silently dropping it.

The Engine validates and copies the complete bundle into its existing owned slot
storage. The copy survives changes to the caller's buffer. The HTTPS tracker client
recreates at most64 spans on its existing worker stack; that array is512 bytes,
instead of the previous single8-byte span. CLI magnet/seed trust loading and
tls-get DER loading use the same validator. The separate PEM CLI remains available.
Certificate signatures, hostname, time, purpose, authority and unsupported critical
constraints remain enforced by the existing chain verifier.

## Evidence

- Six named parser tests pass, including a real public chain with an unrelated
  preceding authority, wrong hostname, truncated tail, overlap without mutation,
  exact64-root admission/65-root rejection and bounded hostile-byte checks.
- The Engine ownership regression passes (eight selected/import tests).
- A real encrypted tracker download fails with InvalidDer on the older frozen
  CLI, then passes with the modified CLI and identical unrelated-first bundle.
  Exact40001-byte data, physical flush and tracker lifecycle assertions remain.
- Twelve certificate profiles times five modes pass with multi-root requests in
  each runtime:60 Bun and60 Node cases. Modes cover valid exact transfers,
  unrelated trust, wrong hostname, changed certificate signature and changed TLS
  CertificateVerify. Both final runs use the same separately copied addon; its
  SHA256 and the source overlay remain unchanged afterwards.
- Final format, default build and SDK build pass. The final shared native graph
  passes23/23 steps:2272 passes and five skips. These default shared checks do not
  execute optional independent uTP reference cases whose binaries were absent.
- SDK fixture lint passes from the SDK directory. The earlier invocation from the
  repository root fails on nested Biome configuration; no configuration is changed.

The first shared native run has a real multifile interruption-test failure: a
complete28001-byte file appears where the test requires a20768-byte prefix. The
scripted crash peer could serve queued second-piece requests before reading the
first HAVE used as its kill barrier. In crash mode it now withholds all pieces
except piece0. The exact partial-file and missing-piece resume assertions remain;
no sleep or relaxed check is added. The corrected regression passes ten repeated
runs, followed by the green full native graph. The initial failed graph and initial
test compile/fixture mistakes remain archived.

Sources, the experimental addon, hashes, old/new HTTPS logs, per-runtime cases,
repeated interruption logs and global checks are in
[verification/tls-multiple-anchors](verification/tls-multiple-anchors/overlay-manifest.json).
A separate927-file post-validation shared source archive is also preserved. That
archive is not represented as an immutable pre-build qualification snapshot.

## Remaining public trust work

This feature does not load Node/Bun roots or the operating-system store. The
existing16KiB/64-root envelope cannot hold the whole observed runtime corpus.
The parser also retains the strict certificate policy for every explicit anchor;
unsupported legacy root profiles can reject a bundle. A startup-owned default
trust store needs its own capacity, trust-anchor admission policy, diagnostics and
integration tests. It must distinguish configured anchors from untrusted peer
certificates without weakening peer validation.

The full SDK graph has not been requalified for this overlay and no new sealed
SDK package is claimed. The older qualified103/103 package remains unchanged.
These results do not establish production Tofu migration, browser/WebRTC parity,
system-store behavior or new performance measurements.
