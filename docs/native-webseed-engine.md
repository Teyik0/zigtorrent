# Webseed Engine admission in progress

The 2026-11-07 source-only delta adds native `Engine.Start.webseeds` and
`Engine.StartV2.webseeds`: at most32
explicit URL/numeric-endpoint pairs. Imported torrent metadata is required. The
v1 path copies URLs into its Slot catalogue, opens one Stage, and passes the
worker's Webseeds scheduler options through magnet/download to the swarm.
Removal and Engine close release staging; pause/resume retain the catalogue,
including integrity bans. No runtime heap allocation was added.

The caller supplies endpoints; this tranche performs no DNS. Catalogue entries
have `explicit_user` provenance. No `url-list` from peer metadata is imported.
An infohash authenticates identity/layout, not URLs outside `info`; automatic
outer-metainfo and magnet URL admission still need separate provenance policy.

Native v2 and hybrid paths now forward these sources into the returned worker
scheduler plumbing. Direct v2 can omit a peer port only with configured sources;
HTTPS Webseed trust roots do not require enabling post-download seeding.
This is source integration, not a verified transfer. No public SDK Webseed option or
capability is enabled. Native admission and worker scheduler sources are not
compiled or executed yet. Stage commit/cancellation/selection, webseed-only
completion, corrupt-source fallback, v2/hybrid, proxy policy and final memory
budgets require verification. The TLS client now has a source-only adopt_stream entry point for established
tunnels. HTTPS/proxy composition still requires its independent pilot and
policy/dialer integration before that route can be enabled.

`src/session/webseed_sources.zig` contains the bounded Slot storage and startup/
teardown tests. Engine imports it, making its tests reachable from the root.
The current TCP qualification excludes every change described here.

Engine admission also rejects URL slices or source arrays borrowing its own
startup storage before copying metadata or paths, and bounds URL bytes before
mutation. A source-only regression test covers aliased URLs and oversized input.
No compiler or runtime test was launched for this follow-up.
