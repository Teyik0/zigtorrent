# Buffered peer controls before request refill

Status: implementation and32 focused tests pass. Three independent C++ interop
cases pass with exact files and exact source payload counts. The full native23/23 graph (1973 passes/one host skip) and audit then pass;
the complete SDK qualification also passes101/101. The sealed70-file native
package /tmp/zt-buffered-choke-sdk contains this correction; the preceding
readonly-DHT package remains unchanged.

The new standalone Engine benchmark exposes an error hidden by the earlier
direct TCP helper: a16MiB fresh transfer makes the source upload an extra128KiB.
The strict harness rejects this result rather than accepting duplicate payload.
The failing attempt and unchanged source/client binaries are retained under
verification/native-engine-benchmark/.

A separate diagnostic TCP relay decodes the actual request and piece frames.
It finds one connection and eight initial block requests each sent twice. The
output SHA-256 is exact. The source sends unchoke/choke/unchoke, already buffered
by the receiver, but the worker fills its request window after the first control.
Processing choke then correctly clears pending requests; unchoke causes them to
be sent again. The relay is diagnostic only and supplies no performance evidence.

Worker.prepare_request now waits while its input buffer contains unread bytes
or its receiver holds an incomplete frame. A completed, processed receiver frame
does not block refill. Choke semantics, request admission, deadlines and endgame
leases are unchanged. The next receive consumes buffered controls before new
requests are sent. This introduces no state field, allocation, queue or dependency.

The regression uses a fixed writer and the real receiver/state/request logic.
Coalesced control frames produce two requests before the correction and exactly
one afterward. The strengthened test also holds a partial frame header and checks
that it emits no request. Its source and RED/GREEN logs are archived;32 focused
swarm/request-window/peer-state tests pass. Two existing fuzz entry points are
included by that command; no sustained fuzz campaign is claimed.

The corrected ReleaseFast standalone Engine client passes fresh, half-present
and complete-cache cases against unchanged C++ libtorrent. All six outputs match
their expected SHA-256; source uploaded bytes equal expected missing bytes in
each case. These are single-round16MiB functionality/interoperability checks,
with no qualified CPU/RSS/throughput conclusion.

The839-file source checkpoint is /tmp/zt-buffered-choke-snapshot, reconstructed
from the preceding native Engine benchmark checkpoint with only swarm.zig
overlaid. Later shared RTC/uTP changes are excluded. Source/binary archives,
command captures and interop-verification.json are under
[verification/buffered-choke](verification/buffered-choke/).

The disk returns to about1GiB free during full native tests. Their existing child
continues; only our outer coordinator is suspended to prevent later SDK work
starting below its resource reserve. A separate guard resumes it once enough
space exists, reclaiming only hash/mode-verified inactive derived cache after an
observed quiet interval. Consult resource-state.json and the actual command
statuses. A suspended coordinator or a passing interop case is not a full graph
success. Reserved uTP files, all prior benchmark results and Tofu are preserved.


The resource guard archives/reclaims21 further inactive derived entries after
its quiet check and resumes the coordinator with enough disk reserve. The
complete native graph finishes23/23:1973 passes and one host-alias skip. Audit
passes next. The complete SDK graph is now running; neither its final status
nor a new package is inferred from the native result.


The complete SDK graph finishes101/101 in878.89 seconds. A new70-file package
passes default Bun and Node loading, controls34/33/32, managed source-less start,
pause/resume/remove/close, and directory/archive hash verification. Its addon
SHA-256 is5c8a4f69f008ef808c5bce4865ff82a08b4165267caf104e9fad48f5b1b52a04.
This hash was sampled after the SDK graph and before/after package smoke; no
addon hash was captured before the complete SDK graph. The initial package
verification correctly stops because the build replaced the inherited old
sdk/native/zigtorrent.node. source-post-sdk-differences.json records this sole
generated-output change; all other839-checkpoint entries match. The resumed
check requires the installed and SDK addon hashes to match, preserving the first
failure log. No performance, final pause stress, browser or product migration
qualification follows from this package.
