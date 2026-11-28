# Bounded repeated trust admission

Status: implemented and native-validated in the later worktree. This overlay is
separate from the qualified75-file default-TLS SDK and is not in that package.
The complete SDK graph has not been rerun for this overlay.

Repeated HTTPS announcements previously parsed and validated every configured
root on every connection. A fixed cache now stores at most256 span offsets,
a SHA256 digest and a count. Each use hashes the bounded current input. Unchanged
bytes reuse admission spans while borrowing the current caller's byte slice;
changed bytes require full admission again. Failed admission clears the valid
count. Empty, oversized and overlapping input cannot publish admission.

The cache stores neither a source pointer nor server authentication results.
The TLS verifier still checks the current server chain, hostname, dates, purpose,
authority and signatures. There is no connection or TLS session reuse.

Download-tracker and seed-announcer workspaces own their cache. HTTP options
borrow it explicitly; standalone HTTP callers without a cache preserve the
previous parsing path and workspace initialization contract. Seed startup resets
the cache before launching its worker, including the manually prepared startup
paths. Download tracking already initializes its whole workspace. Tracker mutex
and task ownership serialize access. No allocator, recursion or dependency is
added, and the1000ms final-event budget is unchanged.

The shared audit reports Engine35633280 bytes, tracker workspace523320 bytes,
download-tracker workspace517464 bytes and HTTP workspace503592 bytes. Independent
concurrent uTP changes are included in the whole-engine total; its difference
from the qualified package is not attributed entirely to this cache. The HTTP
workspace itself does not gain a persistent cache. I/O acquisitions/releases
remain64/64, peak24, zero denied and zero remaining in use.

## Validation and limits

- Format, default build, SDK build and I/O audit pass. Shared native23/23 passes
  2292 tests with five skips. Concurrent uTP close/stream changes and their tests
  are preserved and included in this worktree result, outside this overlay's
  ownership.
- Four cache tests cover relocated identical buffers, same-address mutations,
  malformed unrelated trailing roots, unsupported keys, empty/oversized inputs,
  overlapping state and equivalence with fresh admission. The bounded fuzz run
  reports2068 executions and68 unique executions without failure.
- The later copied addon passes60 large-bundle private TLS cases per runtime.
  All150 archived Node roots precede the private test authority. Wrong trust,
  hostname, certificate signature and CertificateVerify cases still reject.
- A server switches its certificate after the authenticated started announce.
  Both runtimes reject a changed signature and a changed hostname on subsequent
  connections, retain exact40001-byte data, and deliver only one HTTP request to
  that server. These four cases also pass on the earlier cache addon. They use
  sdk/tests/tls_cache_network.ts with an explicit bounded bundle.
- SDK type checks and changed-fixture lint pass. First fixture compile/runtime
  mistakes and the initial wrong expected DER error remain archived separately.

Real public tests still include a final-event Timeout under Bun on the earlier
cache addon; Node completes all three events in that observed run. The cache is
not presented as resolution of the public shutdown timeout. Default-TLS package
tests separately complete all three events under both runtimes, without this
cache. CPU diagnostics were collected alongside functional work and are not a
qualified throughput or latency comparison with libtorrent.

Evidence and the two distinct copied addon hashes are under
verification/tls-anchor-validation-cache. The new code does not alter the
reserved uTP implementation or the separate WebRTC/browser perimeter. P-521,
production Tofu migration and the other replacement gates remain open.
