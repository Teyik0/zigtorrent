# Bounded direct-v2 transport fallback

Native direct v2/hybrid download now supports an explicit automatic transport
choice. SDK `start_v2({ transport: "auto", ... })` prefers TCP and can retry uTP
on the same endpoint after a connectivity failure. Existing `tcp`, `utp` and
omitted choices keep their strict behavior. Native Zig callers can additionally
choose uTP as the initial transport with `transport_fallback = true`.

A failed attempt closes and joins before the alternate transport starts. The
same peer identity, candidate, authenticated torrent and original global deadline
are retained. Each transport uses the existing peer timeout, or3000ms if absent.
Hybrid wire-hash retry remains independently authenticated. Once the alternate
transport has been used, a later failure cannot bounce back indefinitely.

Fallback covers failed connection/handshake and connectivity failures after the
handshake. Data already authenticated by the downloader remains in its existing
verified bitmap/storage. Cancellation, authentication, storage and resource
failures are not classified as transport failures. The outgoing PEX registration
uses the actual established transport rather than the initial preference.

No transport enum or seed-listener behavior is widened. Auto-seeding after a
direct auto download uses the initial TCP listener configuration. This does not
create simultaneous TCP/uTP listeners. The ABI adds bit128 for direct-v2 and
v2-auto-seed requests, rejects its combination with forced-uTP and continues to
reject reserved bit64. Public source/declaration types agree.

Evidence is in `verification/v2-transport-fallback/`:

- Before correction, a real uTP-only provider fails with ConnectionRefused when
  the downloader starts in TCP. The negative source and command are retained.
- The first connect-only implementation passes the real SDK stalled-TCP case,
  but fails a separate case where TCP completes its handshake and then stalls.
  That negative case and its exact addon hash are retained.
-13 targeted Zig tests pass, including real IPv4/IPv6 pure/hybrid/proof transfers,
  uTP-to-TCP fallback, rejection of identity/content errors and bounded timeout.
- Bun and Node each pass eight actual SDK transfers: pure/hybrid, IPv4/IPv6,
  TCP stalling before/after handshake. A separate uTP-only seed holds the data;
  all4177921 bytes match, zero-length files persist, each stale TCP socket closes,
  TCP retries retain their peer identity and the provider accepts one uTP peer.
- Independent libtorrent C++2.1.2.0 passes the four pure/hybrid IPv4/IPv6 cases
  under Bun and Node. Each source explicitly reports
  uTP-only operation, an incoming uTP connection and exactly4177921 uploaded
  bytes, then exits cleanly. Offline reimport completes with zero new writes.
- Codec tests, SDK source/public declaration typechecking and changed-file lint
  pass. A new `test-transport-fallback-sdk` step is part of the full SDK graph.

The first expanded native compilation fails NoSpaceLeft. A separate cached test
executable has an invalid signature and is killed before executing; its cause is
unestablished. The binary, hashes and negative logs are retained. Fresh emitted
executables have valid signatures and the targeted tests pass. Inactive compiler
objects are transparently compressed with byte/hash/metadata checks, preserving
paths and contents; no benchmark result or source is removed.

The frozen953-file native graph passes23/23 steps,2318 tests and one skip,
using the pinned C++ fixture for IPv4 and IPv6. Its I/O audit passes with64
balanced acquisitions/releases, peak24, zero denial and zero remaining slots.
The frozen SDK target passes15/15 steps with all16 stalled-TCP cases and eight
independent C++ transfer/offline cases. `native-target-result.json` records the
readback-verified source/binary archives. The complete frozen SDK graph now passes111/111 steps, with unchanged953
source hashes and readback-verified artifacts. A75-file package is qualified
at `/tmp/zt-v2-auto-transport-sdk`: both default package-name factories pass
loading/lifecycle, eight stalled-TCP cases and four C++ transfer/offline cases
per runtime. No explicit addon path is used by those consumers. The addon SHA256
is `eb59fb56f6b47c1bf628c68d3576354cf6f0b842ad4b14cb7733da39d017785a`.
The newer metadata-fallback foundation is outside this package. This implementation currently
covers the direct `start_v2` route. Generic magnet metadata, v1 swarm download and
automatic address-family fallback remain required work. Data-prefix recovery assertions and final product validation remain separate
gates. IPv4/IPv6 cases are not proof of automatic family switching.
The previously qualified75-file PEX package is preserved and does not include
this new fallback. No new native/C++ performance measurement is claimed. The earlier C++ command
used the wrong helper mode and failed before serving data; its negative log is
preserved separately from the corrected `seed`/`seed6` commands.
