# Native public TLS trust

Status: incomplete. Concrete public-certificate parsing defects are corrected;
default public/system trust loading and complete HTTPS/WSS integration remain open.
The later [native SDK default loader](native-default-tls-trust.md) now implements
runtime-bundled public trust in the worktree, with rootless HTTPS transfers under
Bun/Node and explicit rejected-root diagnostics. OS/user trust, P-521, production
Tofu/WSS and frozen full-SDK qualification remain open. Default-loading statements
below describe the earlier checkpoints.
The original serial, subject and certificatePolicies fixes are included in the
[qualified native rate/public-chain SDK](native-public-chain-sdk.md). The earlier
rate preview remains a distinct unqualified artifact without those fixes.

Later [configured-anchor admission](native-trusted-anchor-admission.md) resolves
the legacy self-signature, key-usage and vendor-metadata admission failures while
preserving strict peer signature checks. All150 archived Node roots are admitted;
Bun's P-521 key remains unsupported. The later
[bounded store](native-tls-store-capacity.md) admits the full explicit Node bundle
within256KiB/256 anchors and passes real public HTTPS plus hostile trust checks.
These overlays are not part of the sealed SDK package. The historical
observations below describe the earlier strict parser and limits.
Default loading remains open.

A subsequent [explicit multiple-anchor implementation](native-tls-multiple-anchors.md)
passes the shared native graph and120 Bun/Node TLS cases. It is a separate overlay,
not part of that sealed package, and still does not load default public roots.

## Corrected zero serial

The certificate parser rejected a canonical DER INTEGER zero as a serial number.
Six actual runtime-bundled roots reproduce this: Go Daddy G2, Starfield G2,
Starfield Services G2, SECOM RootCA2 and the HARICA RSA/ECC roots from2015.
The parser now permits zero while preserving the length/sign checks and all
certificate-signature, authority, hostname and validity verification.

[RFC5280 section4.1.2.2](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.1.2.2)
describes nonconforming zero serials and recommends accommodating such inputs.
This change does not add SHA1 verification or change trust-anchor selection.
No allocation, dependency, recursion or persistent storage is introduced.

The synthetic regression first fails with InvalidCertificate on the old parser,
then passes. It also requires a negative serial to reject and a modified signed
message to fail signature verification. A separate chain regression accepts a
zero-serial trusted authority but rejects a tampered leaf. Six real public roots
are parsed and their self-signatures verified. All24 selected/import parser tests
and the separate authenticated-chain test pass. The first synthetic test attempt
had a missing type qualification and is retained as a compile failure; it is not
counted as the behavioral RED.

The frozen corrected CLI builds. Its replay of the160 distinct DER certificates
removes all six zero-serial InvalidCertificate failures observed in the Bun set.
Two other Node roots still fail key-usage canonical checks; algorithm and
constraint failures also remain. In this diagnostic each CA is supplied as a
server leaf, so CertificateServerIsAuthority is the expected rejection after
parser/key/time admission. It is not a successful TLS handshake or proof that a
public certificate authenticates a server.

## Actual trust-store boundaries

The extracted runtime versions and root sets are recorded in
verification/public-tls-roots/{bun,node}/manifest.json. They differ and both
exceed the current64-root verifier count and16KiB native Engine root request
limit. Node's rootCertificates is not evidence of macOS Keychain integration.
Runtime DER files, extraction/admission sources, raw failures, both CLI binaries,
source overlays and SHA256 manifests are archived in verification/public-tls-roots.

Automatically passing this corpus into the existing strict root parser would
still fail. Remaining cases include unsupported root signature algorithms,
unsupported constraints and the two legacy key-usage encodings. Root-store
admission needs an explicit policy and bounded representation before default
loading can be enabled. Errors must not silently become trusted roots.

[RFC5280 sections6.1.1 and6.2](https://www.rfc-editor.org/rfc/rfc5280.html#section-6.1.1)
separate configured trust-anchor information from the untrusted certificate path.
A future loader must distinguish that role without enabling weak signatures or
ignoring unsupported constraints on network-provided leaf/intermediate
certificates. The current strict network path remains in effect.

Closing this gate requires default native Bun/Node trust with an explicit private
CA override, multi-anchor and hostile-bundle tests, bounded startup-owned storage,
valid/invalid real HTTPS chains and WSS use through the dedicated WebRTC path.
Unsupported profiles and OS/user-store behavior must remain explicit.

## Global validation boundary

Shared formatting passes. The first shared build fails in concurrent
tls/client.zig transport callback work on a local name shadowing write. That
failure is retained; this thread leaves that owned file intact. Shared build/test
checks must be repeated after that work settles. Focused parser/chain results and
the frozen CLI build do not imply a green shared native or SDK graph.


The frozen serial snapshot subsequently passes full reference-enabled native
tests23/23:2205 executed passes and one skip. The separate chain regression is
not added to that earlier frozen snapshot; it passes independently and is reached
by the shared test command. Shared default build now passes after the concurrent
transport/uTP compile errors were corrected in their owned files. Shared tests
finish2238/2245 passes, five skips and two failures in the new uTP cached-SACK
unit tests (InvalidPayload); this thread leaves connection.zig untouched. Thus
the shared graph remains red despite the passing isolated TLS checkpoint.

## Empty public subject and noncritical policy admission

A fresh authenticated Node TLS1.3 capture from
valid.x1.test-certs.letsencrypt.org preserves three peer certificates and the
ISRG Root X1 anchor. The anchor must match Node's actual bundled rootCertificates
by SHA256; an arbitrary peer certificate is never accepted as a trust anchor.
Node's authorization succeeds. The earlier frozen Zig CLI rejects the leaf's
empty subject with InvalidCertificate. The capture script, DERs, timestamp and
both raw results are in verification/public-tls-roots/.

The parser now permits an empty subject only with a nonempty critical SAN, and
rejects it for a CA or CRL issuer. Issuer names remain nonempty. These rules follow
[RFC5280 sections4.1.2.6 and4.2.1.6](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.1.2.6).
The regression fails on the previous parser and passes after correction, including
signature verification and negative cases for absent/noncritical SAN, CA, CRL
signing and empty issuer. All32 module/import tests then pass. Format and default
build pass; the required shared test run fails on manifest_create NoSpaceLeft.
The same disk exhaustion interrupts log capture, so its output is incomplete and
no native success total is attributed to that run.

Replaying the unchanged public DER chain with that corrected CLI reaches a second
failure: UnsupportedCertificateConstraint on noncritical certificatePolicies.
The subsequent parser change validates the bounded policy/qualifier structure and
duplicate policy OIDs for noncritical policy extensions. No policy-specific
authentication requirement is configured or claimed. Critical policies, policy
mappings, policy constraints, inhibitAnyPolicy and name constraints still reject.
This follows the critical-extension distinction in
[RFC5280 section4.2.1.4](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.4).
All34 module/import tests pass, including the32-policy limit and malformed/critical
negative cases. The updated default build passes. Offline replay of the original
three-certificate public chain now passes against the captured, independently
trusted ISRG Root X1. A dedicated regression also rejects wrong hostname,
expiration and a changed leaf signature. Its first compile attempt has an array
versus slice type error; that failure is retained, and the corrected test passes.
Formatting initially flags the newly added policy test list, then passes after
formatting that owned file. The final shared native run with -j1 passes23/23
steps:2257 executed passes and five skips. These results supersede the earlier
shared failures without removing them. The earlier rejecting binary and both source stages are preserved under
verification/public-tls-roots/empty-subject/; subsequent results must keep their
artifact boundary explicit. Neither an offline path check nor this Node capture
is a successful native HTTPS/WSS handshake or default root-store integration.

A separate900-file candidate under empty-subject/checkpoint/ freezes these crypto
changes on the earlier observed SDK candidate. It preserves the older uTP and
RTC source boundary rather than importing concurrent runtime changes. Its sources
and hashes are archived; qualification starts from false and must not be inferred
from selected shared tests.

That frozen candidate subsequently passes its default build, original public
chain replay and reference-enabled native graph23/23:2210 executed passes and
one skip. Its I/O audit passes with Engine31625088 bytes,64 balanced slot
acquisitions/releases, peak24, zero denial and no slots in use. These are the
older RTC/uTP sources of the candidate, separately from the shared2257-pass run.
SDK build and full SDK qualification are the next gates; no qualified package
or new performance claim follows from these native checks alone.

The subsequent qualification completes: SDK103/103, unchanged addon hash before/
after, default package consumption in Bun/Node, and final-package128-cycle stress
all pass. The72-file sealed package is /tmp/zt-public-chain-rate-sdk; exact hashes
and source boundaries are in [the checkpoint report](native-public-chain-sdk.md).
No new performance result follows from that functional qualification.

## Real native public TLS exchange

A separate small ReleaseFast probe imports the frozen core and uses its native
TLS client, explicit ISRG Root X1 and the actual clock. It completes TLS1.3 and
an HTTP200 response from valid.x1.test-certs.letsencrypt.org. The live leaf SHA256
matches the earlier authenticated Node capture. An unrelated Go Daddy root
produces CertificateUntrusted and a retained nonzero command exit. This proves a
real native authenticated exchange for this explicit trust input; it does not
enable default public roots or production Tofu/WSS integration.

Evidence and probe/binary hashes: verification/public-tls-roots/live-native-corrected/.
The initial archive collector has a NameError after a passing compile, before any
network attempt; its sources, raw failure and empty partial archive are retained
in live-native/. The corrected collector has a separate directory and passes.
