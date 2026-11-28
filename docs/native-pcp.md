# Native PCP work in progress

Owner: UPnP/PCP P0 worker, 2026-11-06. Sources are mutable and unqualified.
No capability is enabled. Engine, SDK and default test reachability are pending
Core integration; presence of files does not imply protocol support.

## Sources and contract

`src/pcp/{message,lease,client,service,root}.zig` and `src/pcp_test.zig`.
The draft MAP implementation uses fixed packet buffers, explicit gateway/local
socket, nonzero per-transport random nonce and exact response source correlation.
It has no NAT-PMP fallback and makes no claim to implement PEER, authentication,
third-party mappings, filters, failover or address-family options.

Service owns its requests, socket and leases; start/snapshot/stop mirror the
existing NAT-PMP lifecycle without modifying it. Expiry uses Clock.boot and the
request send timestamp. Snapshot is copied under a mutex. Stop sends deletion
only for attempted owned nonces. Cleanup failures remain visible. A failed or
expired lease must never be published. TCP and UDP entries are distinct.

Integration contract remains under negotiation: Core needs gateway, local
socket/address, protocol, owned nonce, grant endpoint, obtained boot_ms, expiry,
generation and active/expired/revoked/error status. The initial draft snapshot
still lacks some of those explicit fields; it is not ready for integration.
Core alone arbitrates NAT-PMP/PCP/UPnP, validates external public addresses and
matches the lease to the actual UDP DHT socket. No direct DHT publication exists.
Under strict proxy policy no mapping may authorize direct discovery traffic.

## Verification and remaining work

No compiler, test, build, fuzz or fixture job has run. Disk check returned353MiB
free; coordinator subsequently prohibited all new compiler/fixture jobs until
an explicit Core lane, even if a later disk check improves. Existing sources,
logs, caches and artifacts were preserved.

Inline codec and epoch tests are written but unexecuted. Independent loopback
fake router, nonce/source forgery, renewal, deletion, reboot, address change,
expiry, cancellation, error and saturation gates remain open. Retry timing and
epoch drift need RFC audit before qualification. Service cleanup concurrency,
recovery and complete snapshot semantics need review before integration.
Required format/build/test and Engine/SDK qualification remain unrun.

Primary source: [RFC6887](https://www.rfc-editor.org/rfc/rfc6887), including its
linked updates RFC7488, RFC7652 and RFC7843. Retrieved2026-11-06; those updates
are not implemented or claimed. This report establishes no conformity verdict.

## Restart2026-11-07 source tranche

Development resumed under RESTART; the old disk-stop statement above records the
previous run. Core owns the first exclusive compiler/test lane. No compiler,
format command, test or network fixture has run in this tranche. Dedicated-root
slots were requested; execution still requires explicit handoff from Core.

Snapshot now includes provider, configured gateway/local address, TCP/UDP ports,
client address, generation, owned nonce, obtained/expiry boot_ms and separate
cleanup/gateway errors. Expired endpoints are withheld on snapshot even while a
worker is blocked. Stop withdraws evidence before deletion, after joining its
worker. Address changes and epoch discontinuities invalidate prior leases.
Errors invalidate evidence and schedule bounded retry. Local address must match
the on-wire PCP address; unspecified/multicast addresses are rejected.

The epoch comparison now permits RFC6887's clock drift tolerance. Additional
written tests cover immediate snapshot expiry and a real loopback fake gateway
that independently constructs response bytes and injects a forged nonce. None
has been compiled or executed. Packet timing/jitter, restart reconstruction,
unsolicited announcements, deletion deadline, complete cancellation/recovery and
IPv6 scope handling still need implementation/audit and independent verification.

Core accepted the provider-specific snapshot contract. Gateway correlation is
not cryptographic authentication; configured authority/policy or DHT consensus
is required before public address promotion. Engine/SDK integration remains
pending the independent pilot, with one provider per actual listener tuple and
explicit fallback. No publication or capability activation was added.

## Source-only handoff2026-11-07T09:55:42Z

All paths below are new/untracked owned files, not an applied shared delta.
Engine/SDK paths and flags remain OFF; src/root.zig and build.zig have
no PCP/UPnP imports (rg returned no matches). Dedicated roots exist only.
Terminal inspection: date/shasum/git status exit0; line-width rg had
no matches and exit1. These are inspection results, not validation.
No compiler, fmt, build, test, network fixture, fuzz or benchmark ran.
No test log or runtime verdict exists. Core exclusive lane remains in force.
Source hashes identify this tranche, not any subsequent mutable edits.

```text
8efe79903bb2e1579d17206c29ff9498dfb47a7f3774dfbb257de8fafd54e63d  src/pcp/client.zig
d0db78046691e31c34207919c2945beb0f93eaed464cb05de559f172c01ef6f1  src/pcp/lease.zig
21c6ce24ece767a10e6a720358c5d8a690296ba556b7a22ea9e09fda4fdf1648  src/pcp/message.zig
f78c7e890e1586c95e23b6e257ff7e27ec68d653ca4b5b58948e8c0c4d2d6143  src/pcp/root.zig
a7527f9415d8404f6820509461c557921895c4285f169b5d3e018daf89ff52df  src/pcp/service.zig
1b091cc5664e22a7dfda9bd8a8966a627952f5434cc39e1bc6f1aef951dda2e0  src/pcp_test.zig
```

## Owned formatting correction 2026-11-07T10:34:01.934561+00:00

Core failure preserved at docs/verification/tcp-listener-restart/
current-worktree-format-20261107.log. UPnP invalid errdefer error captures
were replaced by catch wrappers retaining the exact error; admission checks
remain outside failure mutation. Formatting changed owned sources only.

Commands: zig fmt src/upnp src/pcp src/upnp_test.zig src/pcp_test.zig
exit0; zig fmt src/upnp/service.zig exit0;
zig fmt --check src/upnp src/pcp src/upnp_test.zig src/pcp_test.zig exit0
with empty output. No compiler/build/test/fixture executed.
Global fmt is not claimed; all integration/qualification gates stay open.

```text
7058b1092d98de6e8f05ca280a9f84806680d5d012e3ab0b6bfc741b7d7ec7f9  src/pcp/client.zig
d0db78046691e31c34207919c2945beb0f93eaed464cb05de559f172c01ef6f1  src/pcp/lease.zig
9cd675cac593c1f1d51550012ab90977c2245c0ff05a60767eb74d2f7fdb768d  src/pcp/message.zig
f78c7e890e1586c95e23b6e257ff7e27ec68d653ca4b5b58948e8c0c4d2d6143  src/pcp/root.zig
a8bea67003b44931eec1f4f7d2a2a6249dfaaff0e85315a653a7a1ecee039d48  src/pcp/service.zig
1b091cc5664e22a7dfda9bd8a8966a627952f5434cc39e1bc6f1aef951dda2e0  src/pcp_test.zig
```

## Single authorized PCP command2026-11-09: FAILED compilation

Lane returned before any correction or rerun. Exact command:
`zig test src/pcp_test.zig`. Natural exit1, signal null, PID86075,
18:42:48.179789Z–18:42:49.642772Z, duration1.463s.
ZERO tests/behaviors executed; fake gateway did not run. No UPnP, second
compiler command, formatter, global build, probe, fuzz or benchmark ran.

Errors retained: client.zig96 anonymous tuple passed to memcpy is not
indexable; lease.zig20 signed duration_ms /2 requires explicit signed division.
Sources left unchanged. Required next steps remain source correction followed
by a separately authorized command, then independent lifecycle qualification.

Immediate pre-Popen reserve42,414,985,216B; after42,314,539,008B.
No competing compiler observed in recorded process list. Six project inputs
and the Zig executable/library tree hashes are identical before/after.
The wrapper exited0 for evidence collection; PCP exited1 and FAILED.

[Result and named-execution list](verification/pcp-single-gate-20261109T184243609269Z/result.json),
[complete stderr](verification/pcp-single-gate-20261109T184243609269Z/stderr.log),
[complete stdout](verification/pcp-single-gate-20261109T184243609269Z/stdout.log),
[before manifest](verification/pcp-single-gate-20261109T184243609269Z/before.json),
[after manifest](verification/pcp-single-gate-20261109T184243609269Z/after.json),
[admission](verification/pcp-single-gate-20261109T184243609269Z/admission.json),
[process list](verification/pcp-single-gate-20261109T184243609269Z/processes-before.txt).

Stderr SHA256 `9dc4226da77ca9e5c19674a4d1297ca0b1df0e92ee10c547d4b3aae617c7dd18`,945 bytes.
No test pass, protocol conformity, integration or capability activation follows.

## Source-only compiler correction 20261109T184614484326Z

After explicit lane return, two authorized expressions changed only:
typed [4]u8 source for fake-gateway memcpy; @divTrunc for i64 renewal.
No assertion changed. Lifetime is u32, zero rejected by existing guard:
1..4,294,967,295s gives1,000..4,294,967,295,000ms, strictly within i64.
Every duration is even, so @divTrunc(duration_ms,2) is exact and yields
500..2,147,483,647,500ms. Checked timestamp additions remain unchanged.
Before hashes match the immutable failed-gate after manifest. Hashes and
exact [delta](verification/pcp-source-correction-20261109T184614484326Z/delta.patch) are retained in
[source correction record](verification/pcp-source-correction-20261109T184614484326Z/result.json).
No rerun, fmt, UPnP edit, compiler, fixture or new lane. The correction
is UNCOMPILED/UNRUN; prior failed gate remains FAILED/zero behavior.

## Corrected single-command gate2026-11-09: targeted PASS

Explicit lane returned at terminal, no automatic next command.
`zig test src/pcp_test.zig` ran once,19:14:52.546559Z–19:14:54.925806Z,
PID10807, natural exit0, signal null,2.379s. Six tests passed: two
import sentinels and four behavioral tests: MAP nonce/truncation, epoch
discontinuity, independent real loopback UDP grant after forged nonce,
and immediate expired-snapshot endpoint withdrawal. No worker failure
appeared in complete output. No UPnP or second Zig command ran.

Pre-Popen reserve23,798,059,008B, after23,788,367,872B; no compiler
conflict observed. Six project sources and full Zig executable/library
manifests unchanged. Corrected client e91765... and lease2c6eaa... verified.
Stdout empty; stderr422B SHA256 `cb0eaa96471395c9bec875d25b58171a145c542bcf284671017d46daa8c21cec`.

[Result](verification/pcp-corrected-single-gate-20261109T191447312627Z/result.json).
[Complete stdout](verification/pcp-corrected-single-gate-20261109T191447312627Z/stdout.log).
[Complete stderr](verification/pcp-corrected-single-gate-20261109T191447312627Z/stderr.log).
[Before closure](verification/pcp-corrected-single-gate-20261109T191447312627Z/before.json).
[After closure](verification/pcp-corrected-single-gate-20261109T191447312627Z/after.json).
[Process admission](verification/pcp-corrected-single-gate-20261109T191447312627Z/processes-before.txt).
[Behavior scope](verification/pcp-corrected-single-gate-20261109T191447312627Z/coverage.json).

Full Service.start/stop/worker renewal/deletion/reboot/address change,
cancellation/saturation, IPv6 interop, Engine/SDK and global qualification
remain open. Unused methods can remain semantically unanalyzed by Zig.
Earlier failed gate remains immutable; this pass does not qualify it or
UPnP, enable a capability, or establish full RFC6887 conformance.
