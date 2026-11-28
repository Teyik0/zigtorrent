# Native live download peer injection

Status: implementation and focused native/SDK/interop checks pass. Full native
and SDK qualification is running on frozen sources. Tofu production is unchanged.
This is one part of the audited connectPeer contract, not complete seed/discovery
parity with libtorrent.

## API and worker behavior

Engine.connect_peer(handle, address) queues a numeric IPv4 or bracketed IPv6
endpoint and returns a snapshot. The native operation is34. Address parsing,
port validation, exact payload length and reserved fields are checked before
execution. The facade validates handles and bounded UTF8 text before submission.
The result is not a connection or data barrier: observe transfer snapshots.

Requests enter an inline, mutex-protected registry of128 distinct endpoints per
transfer. Repeated endpoints update a revision without consuming another entry.
Consumers copy changed endpoints into caller-owned fixed buffers. Metadata
resolution and later transfer phases use separate cursors, so a contact remains
available across the transition. Pause/resume retains endpoints, storage admission
and the existing disk resume semantics. Removal discards the registry.

V1 uses one coalesced notification in its existing completion queue. Reading the
registry does not acknowledge that queued notification: only consuming it does.
This preserves a single pending wake even if worker completions interleave with
many requests. Detach waits for borrowed notification callbacks under the mutex.
There is no new task, worker or production allocator. Candidate updates use a
bounded copy before committing; an active owner is preserved, while a finished
explicit candidate can be retried.

V2/hybrid admit contacts before selecting the next peer. They retain the existing
single-outgoing-peer behavior: a new contact does not preempt a healthy connection.
A stalled connection retains its original peer/transfer deadlines before failover.
No transport, family, TLS trust, private-torrent or hash-validation rule is relaxed.
The current metadata source list remains bounded at64 and the transfer pool at128;
exhaustion is explicit rather than silently dropping contacts.

## Remaining required work

Seed-mode outgoing connections currently reject with InvalidEngineOperation.
Paused/failed/static-completed jobs reject with TransferNotRunning; stale handles
reject with InvalidTransferHandle. A completed dynamic download may retain a
contact for its next data epoch, without initiating a seed connection immediately.

The command does not create a persistent job with no initial discovery source,
revive an already failed job, keep a depleted pool alive indefinitely, or forward
new contacts returned by periodic tracker/DHT announces. Automatic refresh still
needs to feed this registry. It does not implement transport/family fallback,
peer-slot recycling, configurable capacities or simultaneous hybrid dual-swarm
participation. Those gaps remain material for the complete Tofu replacement.
The manual registry retains at most128 distinct lifetime endpoints until removal;
revision exhaustion and registry/pool exhaustion fail explicitly.

## Verification and evidence

verification/live-peer-admission/ contains the frozen source archive and ordered
correction supplements, command/status logs, load samples and the previous-addon
negative control. The previous addon returns InvalidEngineOperation for34; the
new one reaches handle validation. Production sources are frozen separately from
concurrent WebRTC/SCTP work.

- 36 focused Zig tests pass: ABI validation, registry bounds, wake coalescing,
 borrowed signal lifetime, candidate retry ownership and resume preservation.
- 18 SDK codec tests pass with218 assertions; types pass460/71 files.
- The focused SDK graph passes13/13. Bun and Node each complete14 exact native
 transfers: v1/v2/hybrid, TCP/uTP, fetched/cached metadata and paused/resumed v1.
 A deliberately silent initial peer forces use of the injected contact.
- Each runtime additionally injects an independent uTP-only libtorrent C++2.1.2.0
 source and reads the exact27-byte payload. Driver logs confirm incoming uTP.
 These are functional checks, not performance comparisons.

The first compile used an optional capture for a mandatory v2 Live pointer; the
next compile caught an incomplete rename in a concurrency test. Both failures
are retained. Initial ABI assertions also confused invalid bare IPv6 syntax with
an omitted port; the final tests distinguish these cases using the Zig0.17 parser
contract. No runtime behavior was loosened to make those assertions pass.
Full graph results and the fixed-memory audit must be read from terminal statuses;
focused success alone does not qualify the complete replacement package.

Full native qualification now passes21/21 steps with1955 successful tests and one
unavailable-host-alias skip, with both C++ references supplied. Format/build pass.
The audit measures Engine31554432 bytes and Live13720 bytes; against the DHT
checkpoint this is10368 additional Engine bytes and5168 per Live. It records
64 balanced post-startup task acquisitions/releases, peak24, no denials or slots
left in use. This is a structure/pool audit, not a complete heap trace of the
injection scenarios. The new registry introduces no task or allocator in code.
The full95-step SDK graph is running separately.

The new manual C++ scenario also passes separately under Bun and Node with a
freshly compiled driver from the archived source. The build command, initial
missing-Boost-include failure, corrected build, source/binary and linked-library
hashes are retained in cpp-reference/. The separate reference-only replay changes
only the harness's scenario selection/import paths, retaining its assertions.
The driver is a test dependency; no production-core dependency is added.

The complete frozen SDK graph now finishes95/95 successfully. The package at
/tmp/zt-live-peer-sdk is frozen/archived with70 per-file hashes and passes default
Bun and Node loading, native34/33/32 dispatch and close. This package predates
automatic tracker/DHT forwarding; it retains the manual download-injection scope
and its explicitly listed seed/persistent-discovery limitations.

Automatic tracker/DHT forwarding is now implemented in a later source version;
see native-rediscovery.md for its exact scope and separate qualification. The
95/95 frozen manual-injection package described here remains immutable.
