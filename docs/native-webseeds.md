# Native webseeds

Working implementation, 2026-11-06. Not an Engine/SDK completion certificate.

## Protocol inventory

[BEP19](https://www.bittorrent.org/beps/bep_0019.html) uses `url-list` and ordinary
file HTTP ranges. Directory URLs append the torrent name; multifile URLs append
file path components. Corrupt sources must be discarded. HTTP(S) is implemented;
FTP is not implemented.

[BEP17](https://www.bittorrent.org/beps/bep_0017.html) remains a separate Draft:
`httpseeds`, script queries containing info hash/piece/ranges and its own 503 retry
body. None of that protocol is implemented or treated as BEP19 here.
The [libtorrent 2.0.8 API](https://sources.debian.org/data/main/libt/libtorrent-rasterbar/2.0.8-1/docs/reference-Add_Torrent.html)
listed `http_seeds` separately; the
[current Core reference](https://www.libtorrent.org/reference-Core.html) labels
BEP17 `http_seed` as no longer supported. Version-specific parity must preserve
this distinction, rather than assuming the current exclusion applies to all releases.

## Implemented paths

- `src/torrent/webseed.zig`: standalone borrowed URL parser, string/list forms,
  deduplication, maximum 32 admitted URLs, unsupported schemes ignored.
- `src/webseed/catalog.zig`: startup-owned bounded URL storage (32 × 2048 bytes),
  separate metainfo/explicit-user/magnet provenance and persistent URL-wide bans.
- `src/webseed/adapter.zig`: indexed catalogue-to-stage v1/v2/hybrid adapter;
  preserves bans and never commits final storage or publishes availability.
- `src/webseed/mapping.zig`: escaped individual path components, flat bounded
  file mapping, zero-length files and ranges crossing file boundaries.
- `src/webseed/response.zig`: bounded 8192-byte headers, status 206 only,
  exact Content-Range start/end/total and Content-Length, truncation/excess checks.
- `src/webseed/client.zig`: real TCP and existing authenticated TLS transport,
  caller-supplied resolved address and explicit TLS trust, absolute awake deadline
  at most 60 seconds away. Io cancellation propagates; connections close on errors.
- `src/webseed/root.zig`: callable download_v1/download_v2 into existing piece
  staging, SHA1 and existing v2/hybrid Merkle authentication before stage readiness.
  SHA1/Merkle failure disables that Source. No destination storage writes here.
- `src/webseed_test.zig`: dedicated unit and local real HTTP transfer tests.

Workspaces and piece staging must be initialized at startup. Download functions
use fixed buffers and do not allocate. Requests are currently limited to 16KiB;
there is one connection per file fragment. This is deliberately bounded but does
not yet implement the BEP19 gap/coalescing optimization.

## Security and limits

Redirect maximum is zero: all 3xx responses fail. No redirect downgrade, cookies,
authorization forwarding, peer ID, info hash or tracker parameters are sent.
Chunked transfer, compressed bodies, whole-file status 200, wildcard totals and
query-bearing base URLs are rejected. The existing tracker URL parser is reused
without modification, including its stricter query validation. No insecure TLS
fallback exists. DNS resolution and address policy belong to the admitting caller.

Sources retain metainfo, explicit-user and magnet provenance. Unknown metadata is
rejected before network/staging access. URL admission must occur after authenticating
metadata and validating its private flag. Webseeds for private torrents are an
explicit application policy extension, not a BEP27 authorization to contact peers.
DHT/PEX/LSD private-torrent restrictions are unchanged. URLs learned from peers or
trackers are not admitted by this module.

## Evidence and open integration

`zig test src/webseed/response.zig`: exit 0, one test.
`zig test src/webseed_test.zig --test-filter webseed`: exit 0, fifteen tests,
including actual loopback HTTP, a piece spanning two files, and corrupt-body
rejection with source disabling, real v2 and hybrid transfers checking Merkle/SHA1,
hostile framing headers, cancellation before connection, deadline/trust preflights,
owned catalogue, adapter rejection and fail-closed proxy route checks. This is source-local evidence, not an immutable
SDK snapshot qualification. `zig fmt --check build.zig src`: exit 0 after formatting adjustments.

During adapter editing, a targeted compile failed with two unused local result
constants; result propagation was restored and the fourteen-test run passed. Existing dirty files were
preserved. No global build, SDK rebuild, fuzzing, commit or publication performed.
Core registered root exports and dedicated tests in `src/root.zig`.
Full `zig build` and `zig build test` await the core build lane. Engine/SDK
admission/scheduling/commit hooks are not yet applied here.
A later global format check returned exit 1 for concurrently owned
`src/rtc_peer_probe.zig`; webseed files are checked separately.

Still open: real HTTPS interoperability and TLS rejection/cancel tests, multi-piece v2/hybrid
network fixtures, pause/cancel and deadline integration, peer fallback/coexistence,
source retry/backoff, source budget accounting, SDK APIs,
and independent libtorrent/file-server qualification. v2 directory multifile mapping is exercised; canonical single-file mapping
(name equals its only path component) is implemented but needs interoperability
qualification.
No capability flag has been enabled and no claim of integrated BEP19 support is made.


## Core handoff contract

Core owns DNS/address policy and source admission before DNS. The metadata-authenticated
boolean is internal core state after infohash validation, never SDK user input.
No Torrent ABI fields are needed: parse the authenticated outer torrent using the
standalone parser, then populate the startup-owned Catalog. Info-only peer metadata
contains no admissible outer url-list. Explicit magnet ws sources retain magnet
provenance and must be filtered by core policy before admission.

Call `webseed.adapter.download_v1` or `download_v2` with a Catalog index, Stage,
Request (source index, piece index, Options), and startup Workspace. Catalog and
workspace require one active writer. Success means Stage.ready(), not committed
storage. Core must recheck epoch, selection and cancellation before committing,
publishing have/progress and flushing. Transient HTTP errors propagate separately
from permanent integrity bans. The deadline is min(global transfer deadline,
operation/piece budget <=60 seconds), shared unchanged across all fragments.
The transfer as a whole may exceed 60 seconds across multiple calls.


## Disk freeze and proxy handoff

After the fifteen-test pass, the coordinator suspended new compilation, tests,
fixture writes and evidence collection because free disk fell below 1 GiB.
No webseed compiler/test process remained active when inspected. No caches,
foreign artifacts or frozen logs were removed. Full gates remain unrun.
`src/webseed_probe.zig` is an uncompiled, unexecuted HTTPS probe prepared before
the freeze; it is not HTTPS interoperability evidence.

Options.route uses the existing proxy policy Route. Only direct is currently
implemented. Tunnel fails with ProxyTransportUnavailable, deny with SourceRouteDenied
and UDP relay with InvalidWebseedRoute, before staging/network work. Core must
apply proxy/private/provenance policy before DNS and pass the resulting route.
There is no direct fallback after a proxy error. Proxy owner confirms no stable
dialer seam yet. Future proxy negotiation will operate on an already supplied
socket; HTTPS needs a TLS-owner/core change to adopt that established socket.
No proxy HTTPS capability is claimed. Proxy admission and TLS remain owned by
their respective streams; this worker did not modify their source files.

Existing evidence files (not immutable whole-tree qualification):
`docs/native-webseeds-tests.log`, `docs/native-webseeds-tests-expanded.log`,
`docs/native-webseeds-tests-catalog.log`. The last fifteen-test verdict was returned
in the tool transcript before the freeze; no new collection was started afterward.

## Restart 2026-11-07

The user lifted the development freeze after cache maintenance. Core owns the
first exclusive compilation/test lane. This worker resumed source/interface work;
no new compilation or network fixture has been started without that lane.

Prepared `tests/webseed/https.py`, an independent Python-standard-library HTTP/TLS
server harness using existing public p256 fixtures. It requires an already built
probe binary and never starts a compiler. Cases cover valid ranges over HTTP and
HTTPS, redirects rejected without following, shifted ranges, truncated bodies,
status 200 rejection, compressed responses, absolute deadlines and TLS hostname
mismatch. It checks request privacy, server worker errors, process exit status,
input SHA256 before/after and emits a complete JSON verdict. Optional output uses
exclusive creation and cannot overwrite prior evidence.

`src/webseed_probe.zig` now accepts URL, resolved address, expected error (`ok` on
success) and timeout milliseconds. Unexpected success or a different error fails
the process. Both new sources remain UNCOMPILED/UNEXECUTED on this restart.
Queued commands, only after core grants the lane:

```
zig build-exe src/webseed_probe.zig -femit-bin=/tmp/zigtorrent-webseed-probe
python3 tests/webseed/https.py --binary /tmp/zigtorrent-webseed-probe
zig test src/webseed_test.zig --test-filter webseed
```

Core was asked to apply or hand off precise Engine/SDK admission/scheduler files.
Shared swarm commit_staged already owns storage and publication; HTTP must feed
that authenticated stage under its existing lease/epoch/selection/cancel checks.
No capability is enabled by this harness or by standalone root reachability.

The prepared harness also includes invalid Content-Length, duplicate lengths,
wrong resource totals and missing Content-Range on both transports (23 cases in
all). These are planned checks, not passing evidence. The local fixture uses the
existing public leaf/intermediate chain and the probe embeds the matching root.
TLS hostname mismatch is exercised against a deliberately different URL hostname
while connecting to the fixed loopback address; no DNS lookup is involved.

Admission detail: BEP19 url-list lives outside info, so matching the infohash does
not cryptographically authenticate the URL list. Here metadata_authenticated means
core has verified the torrent identity/layout/private flag. It does not upgrade
an untrusted URL into a trusted destination. Core must separately preserve and
filter the origin of the outer metainfo or explicitly supplied URL before DNS,
including its proxy and private-torrent rules. Peer metadata must never supply
an outer URL list through this admission path.

## Granted swarm source window, 2026-11-07

Core explicitly granted `src/session/swarm.zig` and dedicated webseed tests for the
worker/source hook and scheduler Options. Engine, bindings, SDK, admission,
root/build and TLS stay with core. The following delta is SOURCE ONLY and has
not been compiled or exercised; the current frozen TCP snapshot excludes it.

`swarm.Options.webseeds` defaults to null. Its `swarm.Webseeds` value holds
caller-owned Catalog, HTTP Workspace and already-open Stage pointers, resolved
addresses aligned with catalogue indexes, route, validated-metadata state,
explicit TLS roots and a per-piece timeout bounded to 60 seconds. Core must
create these at startup and enforce provenance/private/proxy/DNS admission.
The transfer-wide deadline remains independent of this operation budget.

The scheduler reserves worker 0 for one webseed source at a time, while worker 1
can run the existing peer path. HTTP sources claim ordinary scheduler leases;
their synthetic remote bitfield is not local verified availability. On source
failure the lease/remote availability are released and the next admitted source
can run. Corruption bans persist in the catalogue. Local storage/resource errors
and cancellation propagate, rather than being classified as remote failures.
Source failures exhaust with WebseedUnavailable; core admission/discovery retry
must handle this separately from fatal storage errors.

Only Stage.ready() bytes enter the existing commit_staged path. Before storage,
commit_required now checks cancellation, valid worker/index, policy interruption,
current selection, duplicate completion and the current lease. Local have and
written progress still change only through publish_commit after staged commit.
Epoch task cancellation/join still precedes scheduler reset. Source workspaces
are single-writer and cannot be reused by another transfer while an epoch runs.

Prepared tests in `src/webseed_scheduler_test.zig`, imported by the existing
`src/webseed_test.zig`, cover a real HTTP-only swarm with no peers and fallback
from a corrupt first webseed to a valid second webseed. A close-to-code swarm test
covers policy interruption before storage and error-classification boundaries.
None of these new tests has run. `zig fmt` was run only on reserved source files;
it is formatting evidence, not compilation or runtime qualification.

Exact core handoff: add bounded explicit-source inputs (32 URLs, 2048 bytes each)
to Start/Slot admission as appropriate, populate startup catalogue/resolved
addresses after policy, keep a startup Stage and both workspaces alive for the
slot, pass Webseeds through the options reaching every swarm.transfer call,
and close Stage on slot teardown. Do not reject an admitted webseed-only transfer
just because its peer list is empty. Never expose metadata_authenticated as an
SDK input. V2/hybrid source authentication exists in the adapter, but its separate
session/v2_download scheduler hook remains open and needs another owner window.
No Engine/SDK capability is enabled by this source-only hook.

The v1 swarm source window was returned to core after preparing the hook and tests.
No further swarm edits will be made concurrently with core. Pending lane commands
must include the new dedicated scheduler tests and the existing swarm regression
suite; source review and formatting alone cannot establish that the hook compiles.
Real peer coexistence, policy changes while HTTP is in flight and HTTP budget/rate
accounting remain test/integration work. No claim is made that the new synthetic
remote source bitfield is local availability or an externally publishable peer.

## Extended source plumbing and v2, 2026-11-07

Core then extended the SOURCE window to session/download.zig, magnet.zig and
v2_download.zig. Options/Attempts in download and Options in magnet now carry
webseeds into the shared swarm, preserving the same caller-owned pointers through
cached/prepared and discovery retry copies. WebseedUnavailable is retryable at
this boundary; storage failures and cancellation retain their existing handling.
The cached route retains empty-peer support and existing private/discovery rules.
The legacy tracker-first download.get entrypoint still requires its tracker query;
the cached Engine route must be used for an independent webseed-only transfer.

The v2 connection scheduler now attempts admitted HTTP sources before its peer
path, skips verified/unselected pieces, authenticates via the v2/hybrid adapter,
rechecks deadline/cancellation/pending policy and stream revision before commit,
then commits and publishes existing progress/availability. Partial HTTP success
is retained when falling back to peers. This follows the existing sequential v2
connection architecture; it does not add simultaneous v2 HTTP and peer workers.
An address with port zero is allowed with admitted webseeds; exhaustion without
any peer/work route returns WebseedUnavailable without connecting to that address.

The separate hybrid_magnet/v2_magnet forwarding files have not been granted yet.
The magnet hybrid transition explicitly rejects supplied webseeds with
WebseedHybridSchedulerUnsupported until that plumbing is available; it never
silently drops an admitted source. Core has been notified of this boundary.
All changes in this section are uncompiled/unexecuted source; no current-tree
passing gate is implied. Fast activation is unchanged.


## Final source-window return, 2026-11-07

Core subsequently granted hybrid_magnet.zig and v2_magnet.zig as well. Their
Options now carry the same Webseeds value to v2_download.fetch; magnet forwards
it into hybrid_magnet. The temporary WebseedHybridSchedulerUnsupported refusal
was removed after wiring this route. Existing cached authentication, private
checks, discovery and transport validation remain in place. A cached hybrid with
admitted webseeds may use a zero-port absent-peer marker, which v2_download never
connects to when HTTP completes. Missing metadata/Merkle layers still require the
existing resolver; supplied webseeds do not bypass identity/proof validation.

Returned source paths to core: src/session/{swarm,download,magnet,v2_download,
hybrid_magnet,v2_magnet}.zig. Their exact hashes plus module/probe/test inputs are
recorded in native-webseeds-restart-source-20261107.sha256. This is a source handoff
manifest only, not build/test qualification. No compiler, test, network fixture,
SDK rebuild, cleanup or benchmark was run by this worker during the restart.
Source-only zig fmt commands completed with exit 0 on the granted edited paths.

Tests also prepared for v2/hybrid scheduler completion with no peer endpoint and
for cached v1 magnet forwarding with no discovered peers. Root exports were
already present; the new scheduler test module is reached via webseed_test.zig.
Core retains Engine/ABI/SDK/admission and policy; no capability flag was changed.
The source window is now returned: no concurrent edits to these six session files
will be made without a new handoff. Compilation and correction of any resulting
errors require the explicit next lane. Existing fifteen-test evidence from
2026-11-06 qualifies only that earlier module revision, not these scheduler paths.

## TLS adopt integration source delta, 2026-11-07

Core supplied Connection.adopt_stream with absolute awake deadline validation and
stream consumption on entry, including closure on validation/handshake failure.
The webseed client's direct HTTPS path now parses trust before dialing, opens one
TCP stream and transfers it immediately to adopt_stream. It passes the same URL
hostname, roots, address and absolute timeout without refreshing the deadline.
There is no caller defer-close for the consumed stream; on adoption success the
Connection defer-close owns cleanup. No redial or insecure fallback is introduced.

This delta changes only src/webseed/client.zig among production sources.
The six previously handed-off session files, Engine, ABI, SDK, root/build and TLS
were not edited. Tunnel routes remain rejected before any socket, and no
capability flag changed. The proxy owner's dial_tls helper is available in source
for a future validated tunnel integration; it is not invoked behind the gate.

Source identity and targeted formatting results are recorded in
native-webseeds-tls-adopt-source-20261107.json. Both zig fmt and zig fmt --check
for src/webseed/client.zig returned 0. No compiler/test/network fixture/global
gate was run while the SDK maker remained stopped for the disk reserve. The
previous restart source manifest remains the historical handoff and was not
rewritten to pretend it includes this newer client delta.

The prepared independent HTTPS probe will exercise adoption through this direct
path once core grants a lane. It must establish valid certificate/SNI transfer,
hostname rejection, TLS truncation and deadline/cancellation behavior before
qualification. Core's adoption closure tests and the proxy TLS pilot are also
still unrun; none is a passing gate by source inspection alone.

## Proxy composition prepared, 2026-11-07

Core confirms native Engine.Start/StartV2 explicit webseed URL/numeric-endpoint
admission, startup Slot catalogue/stage ownership, teardown and forwarding through
v1/v2/hybrid are now integrated in source. The temporary v2 admission rejection
was removed by core. This supersedes the earlier pending-admission notes; see
native-webseed-engine.md. These Engine changes are still uncompiled/unexecuted,
and no SDK webseed option or capability flag is enabled.

Owned-source preparation adds optional proxy_options to webseed/client.Options
and webseed.Options. HTTP can compose with proxy.client.dial and HTTPS with
proxy.client.dial_tls, retaining TLS adoption ownership with no second dial/close.
These branches are DORMANT: validate_route still rejects tunnel before networking.
A direct route carrying a proxy configuration is also rejected, so that choosing
direct cannot bypass a requested proxy. No TLS or Proxy implementation was edited.

The binding validator requires webseed_http use, known privacy, a tunnel decision,
matching URL/destination ports, matching URL/named destination hostname, and the
same absolute awake deadline in fetch and DialOptions. Proxy DNS retains the
hostname. Local DNS must be supplied as a numeric destination equal to the vetted
origin endpoint. No local resolver or implicit DNS fallback was added.

Pure binding tests were prepared for cross-authority destinations, unknown privacy,
changed deadlines, local unresolved names, numeric mismatches and direct-route
bypass. They have NOT RUN. Targeted formatting passed. Hashes and exact scope are
in native-webseeds-proxy-source-20261107.json; earlier source manifests remain
historical. No compiler, test, network fixture or global gate was started.

Future core handoff must supply proxy policy/credentials with caller-owned lifetime
and construct DialOptions using the current piece's bounded absolute deadline.
The same value must span every fragment of that piece; do not forward an old
transfer-start finish or extend an expired deadline. Session scheduler proxy option
forwarding is not changed by this owned-module delta. Tunnel gate removal and SDK
capabilities still require compilation, independent proxy/TLS pilots (certificate,
SNI, truncation, cancellation, no direct leakage) and integrated Engine tests.
