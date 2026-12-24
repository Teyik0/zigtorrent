# Bounded native TLS root store

Status: implemented and validated in the worktree, after configured-anchor
admission. Default public trust loading remains open. The earlier sealed SDK
package is unchanged; this work is a separate overlay.
The later [SDK default-loader overlay](native-default-tls-trust.md) implements
runtime-bundled defaults with separate diagnostics and qualification boundaries.

Explicit concatenated DER trust now accepts up to262144 bytes and256 anchors.
Each certificate remains limited to16384 bytes. Parsing uses a per-certificate
window into the borrowed input, so enlarging the store does not enlarge the
untrusted DER parser's individual-certificate bound. Prepared spans are cleared
when a later certificate fails. The verifier can select anchor index255.

The bound is shared by Engine-owned root storage, discovery, direct v2 discovery,
seeding, tracker lifecycle, announce clients and CLI DER loaders. Native request
layout stays unchanged; its maximum grows to 1415985 bytes. SDK serializers and
their maximum-size tests use that bound, including v2 auto-seeding. The separate
PEM decoder retains its existing64-certificate and per-certificate limits.

Root storage remains preallocated: the two Engine slots reserve524288 bytes for
roots, an increase of491520 bytes. Each eight-slot native request bridge adds
1966080 bytes of input reservation. HTTPS uses2048 bytes of caller-owned root
spans instead of512. No allocator, dependency or recursion is added.

The current shared I/O audit reports Engine35624960 bytes and21682944 bytes per
native bridge. Other concurrent core work is included in those total sizes;
their difference from an older frozen package is not attributed solely to this
change. The audit records64 balanced task acquisitions/releases, peak24, zero
denied and zero remaining in use. This is a bounded task-pool/structure audit,
not a whole-process heap-allocation trace.

## Validation

- Final format, default build, SDK build and I/O audit pass. The native graph
  passes23/23 steps:2280 executed passes and five skips. Optional independent uTP
  reference cases are not enabled by this default invocation.
- SDK unit tests pass231/231. Type checks and lint of changed SDK files pass.
  The native v2 fixture now explicitly requires its nullable received counter
  before division, preserving the expectation that the native backend reports it.
- A copied, hash-stable addon passes60 encrypted tracker cases under Bun and60
  under Node with all150 archived Node roots preceding the private test authority.
  These cover exact40001-byte transfers, wrong root, wrong hostname, certificate
  signature changes and CertificateVerify changes. Explicit private roots still
  define the supplied trust set; no default roots are loaded or appended.
- The eight-scenario v2 discovery suite passes under each runtime with the same
  large bundle for HTTPS. It also checks UDP/HTTP/DHT, fallback, pause and private
  torrent behavior; those extra scenarios do not themselves exercise TLS.
- The final native CLI fetches the real public Let’s Encrypt test site with the
  complete159591-byte Node bundle. Removing ISRG X1/X2 makes it fail with
  CertificateUntrusted. The older frozen CLI rejects the large bundle before
  networking with CertificateInputTooLarge.
- Rebuilt corpus probes preserve admission results: Node150/150, Bun117/118.
  Bun's P-521 root remains unsupported. Corpus admission is not a successful
  connection against every listed root.

The first global run fails because a CLI oversized-input fixture still uses the
old16KiB boundary. The fixture now tests262145 bytes, and the parser separately
rejects a single oversized certificate inside an otherwise bounded large store.
The first focused compile, test-discovery and lint attempts also remain archived.
No failed run is relabelled as passing. Eight old inactive test executables were
transparently compressed with byte/hash/metadata verification to preserve disk
margin; no source, result or measured binary was removed.

Sources, executables, addon, corpus provenance, raw logs, failures and SHA256
hashes are recorded in
[verification/tls-store-capacity/result.json](verification/tls-store-capacity/result.json).
The source archive is a post-validation worktree capture, not a pre-build frozen
qualification snapshot. No full SDK graph, new sealed package or performance
cohort is claimed. Default native trust loading and diagnostics, P-521, production
Tofu HTTPS/WSS and the remaining WebRTC/browser gates still require work.
