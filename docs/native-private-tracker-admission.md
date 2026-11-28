# Private v2 admission through an authorized tracker

Generic native SDK `start` accepts imported private v2/hybrid metainfo when its
tracker catalog supplies the authorized peer source. The rejection observed in
the outgoing-PEX fixture concerned an injected `x.pe` endpoint and no authorized
tracker; it did not establish that the generic private API was absent.

`discovery.Source.validate_private` requires a nonempty metainfo tracker catalog,
rejects DHT, rejects `x.pe`, and rejects extra magnet trackers that do not exactly
match an authorized catalog URL. These guards are preserved. Direct `start_v2`
remains a separate explicitly supplied-peer interface.

The new `sdk/tests/private_tracker_network.ts` uses a real UDP tracker and an
independent TCP data peer. Pure v2 and hybrid cases pass under Bun and Node:
exact262145 selected bytes, one data connection and no extended peer messages.
Export retains the byte-identical private info dictionary and authorized tracker.
Before each transfer, four synchronous negatives verify no tracker query, data
connection or output directory: missing catalog, injected peer, foreign tracker
and DHT. The successful snapshot has DHT disabled.

Evidence is in `docs/verification/private-tracker-admission/`. Final Bun/Node
runs use an unchanged native addon copied from the948-file outgoing-PEX snapshot;
`candidate.json` records its SHA256. The test is an extra fixture outside that
snapshot and its running full SDK graph, not a production source change or new
private-discovery bypass. Type checking and lint pass after correcting the
fixture's borrowed Buffer type/formatting. Initial logs remain separate.

This is evidence for the allowed native tracker path. It does not validate Tofu's
production private-torrent entrypoint, private browser/WebRTC discovery or
arbitrary private-magnet bootstrapping without authenticated metainfo.
