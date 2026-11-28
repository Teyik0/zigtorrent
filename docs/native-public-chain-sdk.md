# Native rate and public-chain SDK checkpoint

This native checkpoint is qualified for its recorded source and test scope.
The global Tofu replacement remains incomplete. No deployment or publication
has been performed, and no new performance comparison is qualified here.

## Local artifact and provenance

Package: `/tmp/zt-public-chain-rate-sdk`, macOS aarch64, Zig0.17.0.
Its72 files are sealed with per-file hashes and a checked archive in
[checkpoint evidence](verification/public-tls-roots/empty-subject/checkpoint/frozen-sdk.json).
The addon SHA256 is
`30de004209bf17cee1a87dcde16b6f84acd1b52edda3cf78b9db50bd17d3a000`.

The900-file source snapshot is `/tmp/zt-public-chain-sdk-snapshot`.
Its [manifest](verification/public-tls-roots/empty-subject/checkpoint/sources.json)
and sources.tar.gz preserve the earlier native rate/serial checkpoint, SDK failure
diagnostics, declaration formatting and the new public-chain parser regressions.
It deliberately retains its older uTP/RTC boundary. It does not import the
concurrent optimization or dedicated browser/WebRTC work.

The packaged README has a separately hashed documentation-only overlay describing
the rate API and explicit TLS trust requirement. Runtime and declarations are
unchanged from the qualified source. CLI/addon/WASM binaries and hashes are
archived in native-artifacts.tar.gz/json. The WASM artifact's existence does not
qualify full browser parity or the dedicated RTC integration.

## Validation

- Frozen format and default build pass.
- Frozen reference-enabled native graph passes23/23 steps:2210 passes, one skip.
- Full frozen SDK graph passes103/103 steps. The addon hash is identical before
  and after execution, and all source hashes are rechecked.
- I/O audit passes: Engine31625088 bytes,64 balanced slot acquisitions/releases,
  peak24, zero denial and zero slots left in use. This audit is not a whole-process
  heap trace or proof about Node/Bun allocations.
- Default package-name factory loading passes in Bun and Node, including global
  and local rates, input errors, stale handles and pause/resume/remove/close.
- Final-package stress passes sixteen exact64MiB independent-C++ transfers,
  eight per runtime, with eight immediate pause/resume cycles each. All128 cycles
  complete with the expected SHA256. Sixteen complete source stderr logs are
  hash checked; normalized duplicate-peer markers are absent.

The stress is a separate campaign from both earlier128-cycle campaigns. It is
functional evidence, not proof that every intermittent race is eliminated or a
performance benchmark. Previous failures, including the whole-SDK64MiB Timeout,
remain archived. The passing run does not establish that Timeout's cause.

The later shared workspace also passes format/default build and native23/23,
2257 passes/five skips. That run includes concurrent source changes and differs
from this frozen checkpoint. Do not combine their totals or artifact identities.

## Core and SDK contract for Tofu

The package carries native download/upload rate controls plus the earlier
buffered-control and bounded TCP teardown fixes. Real SDK tests cover v1, v2 and
hybrid TCP/uTP, metadata while payload is blocked, live quotas and lifecycle.

Use `rate_limits()` and `set_rate_limits(limits)` for global settings. Pass the
real torrent handle as the final argument for local settings. Explicit SDK
handle0 is invalid. The setter replaces both `download_limit_bytes_s` and
`upload_limit_bytes_s`: -1 unlimited,0 blocked, positive integer bytes/s up to
2147483647. Tofu's partial configuration updates must be merged with owned desired
state and serialized before calling the paired setter; concurrent read/modify/
write calls can lose another update.

Global and local credit both apply, with a bounded burst of one second or16KiB,
whichever is larger. Metadata/control traffic is outside payload credit. For
blocking before the first payload request, configure global limits before start,
or use deferred storage admission and set local limits before admit_storage.
Already requested or sent bytes cannot be retracted. Pause/resume retains limits;
a removed slot's successor starts with unlimited local limits.

The native Engine still has two occupied slots until removal,16 readers and64
fences per torrent. Existing reserve_range/fence/read_reserved behavior remains
available. This package does not establish production file-route integration,
more torrent capacity, superseed, rename/remap, creation, proxy, LSD or port mapping.
It does not establish automatic transport/family fallback, simultaneous hybrid
dual-swarm participation or useful outgoing v2 PEX.

## Public TLS evidence and remaining trust gate

The parser now accepts canonical zero serials, empty non-CA subjects with a
critical nonempty SAN, and structurally valid noncritical certificatePolicies.
Critical policies and unsupported constraints remain rejected. Malformed,
over-capacity, missing/noncritical SAN, empty issuer and CA/CRL-issuer cases have
explicit negative regressions. Policy-specific authentication is not implemented.

The captured Let’s Encrypt chain passes offline verification and rejects wrong
hostname, expiration and signature tampering. A separate native ReleaseFast probe
using this frozen core performs real TLS1.3 and an HTTP200 request to
valid.x1.test-certs.letsencrypt.org with the independently trusted ISRG Root X1.
Its live leaf fingerprint matches the captured DER. Replacing that anchor with
an unrelated public root fails with CertificateUntrusted. The expected rejection
keeps its nonzero raw command status.

Probe sources, binary, DNS, logs and hashes are in
[live-native-corrected](verification/public-tls-roots/live-native-corrected/result.json).
The initial collector fails on an archive-variable NameError after compilation,
before networking; that failure remains in live-native/. It is not a TLS result.

The native SDK still requires an explicit tls_root_der. Default runtime/system
roots, multiple-anchor admission and production HTTPS/WSS remain open, as detailed
in [public trust](native-public-tls-trust.md). The real probe does not migrate Tofu
or validate its WebRTC route. Tofu production remains owned by its separate thread.

## Completion boundary

The [replacement gates](tofu-readiness.md) remain authoritative for the broader
goal. Production Tofu integration, dedicated browser/WebRTC validation, remaining
native contracts/capacity and updated independent native/C++ benchmarks are open.

The fresh native/C++ benchmark preparation is scripted against this exact frozen
source, with an independently compiled standalone C++ reference. Its first
preflight observes an active uTP collector and exits2 before any build or sample.
That deferred attempt is preserved in checkpoint/benchmark-preflight.json and
benchmark-preparation-coordinator logs. It is neither a failed performance case
nor a new comparison. A later attempt must use a fresh outer capture prefix.

After temporary files were removed externally, the900-file source and72-file
package are restored from their immutable archives and every file hash matches.
The subsequent preparation builds ReleaseFast drivers and a fresh independent
C++ reference, then passes fresh/half/complete interop on16MiB. A separate
[1GiB controlled-load comparison](../bench/suite/results/2026-11-04-public-chain-steady/REPORT.md)
then completes eight exact transfers (one warmup and three measured trials per
engine), with stable windows of at least3s and no competing benchmark detected
by its sampled rule. This new cohort does not requalify the old refresh or imply
maximum throughput. Raw per-client telemetry arrays are not retained by the
inherited harness; that report identifies the available per-trial evidence.
