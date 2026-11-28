# BEP Matrix Addendum: Draft and Deferred BEPs

Originally written 2026-11-10. Wiring status re-audited 2026-11-19 against source and
`build.zig`; nothing in this addendum changed status. The out-of-scope rows were not re-run. The authoritative status of every BEP is the
[BEP matrix](bep-matrix.md). This addendum keeps the codec-level detail for draft and deferred
BEPs. Each module has focused unit tests that `zig build test` reaches through `src/root.zig`
(step `test-unit`). Specifications were fetched from bittorrent.org on 2026-11-10.

Scope: BEP 8, 18, 22, 25, 26, 28, 35, 36, 37, 39, 45, 49 and 50 are out of scope (see the
[matrix](bep-matrix.md#scope)). Their code below is kept without regression, and its
"Not implemented" column is a record, not remaining work. BEP 44/46 is the only row here that
stays in scope.

Runtime callers that exist now (see the matrix for tests):

- BEP 8: `src/session/obfuscated_trackers.zig` feeds `src/tracker/http_client.zig` and
  `src/session/discovery.zig`. HTTP announces send `sha_ih` and decode masked peers. UDP
  tracker entries are skipped, and scrape is refused (`ScrapeUnsupported`).
- BEP 22: the Engine runs the `tracker/local_tracker.zig` `Service` when
  `zt_local_tracker_discovery` is set (Engine `sync_local_trackers`, `apply_local_trackers`).
  It adds the discovered tracker to public torrents as a last tier, always with the SRV method
  (BEP 22). No Engine setting selects the `.address` method (BEP 25).
- BEP 28: lt_tex runs on v1 swarms and on v2 and hybrid swarms (`v2_download.zig`).
- BEP 36: the SDK exposes `parse_rss_feed` (`src/bindings/feeds.zig` operation 82). Fetching,
  polling and auto-add stay with the caller.
- BEP 38: Engine `similar_torrents` matches `similar` and `collections` across loaded
  torrents, and the SDK exposes it.
- BEP 39: the SDK exposes `torrent_update_url` and `evaluate_torrent_update` (operations 80
  and 81) plus `torrent_update_poll_interval_ms`. The caller performs the HTTP GET and
  polling. Replacement torrents are v1 only.
- BEP 46 (in scope): the SDK exposes `dht_resolve_mutable_torrent` and
  `watch_mutable_torrent`, running on the shared Engine DHT node. `mutable_torrent.publish`
  builds a signed publication, but no Engine or SDK call publishes an owned mutable torrent
  (only raw `dht_put_item`), and a changed torrent is not swapped in automatically.
- BEP 49: the SDK exposes the subscriptions `feed_subscribe`, `feed_accept` and
  `feed_unsubscribe` (`src/bindings/feed_subscriptions.zig`), limited to 8 subscriptions with
  4096 seen items each. The caller supplies each feed torrent.

Rows 18, 26 and 50 are codec or policy modules without a runtime caller. 26 and 50 were
deliberately not built, and 18 is not client behaviour.

| BEP | Module | Implemented | Not implemented / hooks |
| --- | --- | --- | --- |
| 8 | `src/tracker/obfuscation.zig` | `sha_ih`, unreserved percent encoding, RC4-drop768 keystream, 8 reserved bytes (`x`, `y`), masking of the announce `port`/`ip`, `iv` key derivation `sha1(info_hash ++ iv)`, `i`/`n` window decoding with wrap-around for `peers` (6-byte stride) and `peers6` (18-byte stride), tracker-side masking, `obfuscate-announce-list` parsing, and the rule that defers a legacy tracker on the same endpoint | Wired for HTTP trackers (see above). UDP trackers and scrape are not obfuscated. MSE preference is left to the peer layer. |
| 18 | `src/feed/btsearch.zig` | Parses `.btsearch` (OpenSearch subset): one root, exactly one `ShortName`, `Description` and `Url@template`. `search_url` replaces `{searchTerms}` with the percent-encoded query | No CLI or UI search box uses it. Searching is a user-facing feature |
| 22 | `src/net/dns_srv.zig`, `src/tracker/local_discovery.zig` | SRV/PTR codecs, reverse names (`in-addr.arpa`/`ip6.arpa`), removal of the leftmost label stopping before the root and non-ccTLD TLDs, the `_bittorrent-tracker._tcp.` SRV candidates, rejection of private, NAT and local external addresses, the rule that private torrents are never announced, and a default-off configuration | Runtime in `tracker/local_tracker.zig` (PTR, then iterative SRV over UDP DNS), wired to the Engine (opt-in). The external IP comes from `announce_ip` or from the leader of the BEP 24 and port-mapping votes, IPv4 only |
| 25 | `src/tracker/local_discovery.zig` (`method = .address`) | Same candidate walk with the `bittorrent-tracker.` A/AAAA prefix | The runtime method exists in `local_tracker.zig`. The Engine never selects it, and BEP 25 gives no port (80 is assumed) |
| 26 | `src/lsd/zeroconf.zig` | mDNS/DNS-SD codec for `_bittorrent._tcp.local`: `<peer-id hex>` instances, `_<infohash hex>._sub` subtype browse queries, announcements (PTR/SRV/TXT/A/AAAA, cache-flush, goodbye TTL 0), response decoding, and decoding of the legacy `_bittorrent-<ih>._tcp` form only (it is never published) | No socket service. `src/lsd/socket.zig` is hard-wired to the LSD groups and port 6771. The BEP recommends the system daemon (Bonjour/Avahi). No probing or known-answer suppression |
| 36 | `src/feed/xml.zig`, `src/feed/rss.zig` | Bounded iterative XML reader: explicit depth stack, DOCTYPE forbidden, comments and processing instructions skipped, CDATA, the five predefined entities and numeric references (an `&` that does not start a reference is kept literally). The RSS 2.0 `rss/channel/item` parser extracts `title`, `guid`, `link`, the `application/x-bittorrent` enclosure (`url`, `length`), `media:content` (`url`, `fileSize`), `media:hash` (`algo="sha1"`), eztv `torrent` (`infohash`, `magneturi`, `contentlength`, `filename`) and `ttl`. Link priority: enclosure, media, magneturi, link, guid. The info hash is derived from the torrent tag, media hash, magnet, or a hex guid | Exposed as SDK `parse_rss_feed`. Atom feeds are not handled. Polling and HTTP fetch are left to the caller. BEP 36 defines `ttl` in seconds while RSS 2.0 uses minutes. The value is exposed as `ttl_sec`, as BEP 36 specifies |
| 39 | `src/torrent/feed_update.zig` | `update-url` / `originator` in the info dictionary, `info_hash=<hex>` request URL, and evaluation of the 200 response (valid torrent, unchanged hash). The originator's BEP 35 signature, checked against the originator certificate key or a certificate it issued, authorizes automatic download and an override `update-url` taken from the signature `info`. A poll schedule retires the old feed after an update | Exposed through the SDK (operations 80 and 81). The caller performs the HTTP GET and polling. Hybrid and v2 replacement torrents are rejected by `metainfo.parse` (v1 only). BEP 38 local data reuse is not implemented |
| 44/46 | `src/torrent/mutable_torrent.zig`, `src/torrent/magnet.zig` | `xs=urn:btpk:<hex>` and `s=<hex salt>` magnets (`parse_updatable`; the existing `parse` still requires `xt`), target vectors from the specification, the `{ih: <20 bytes>}` value codec, resolution through `item_lookup.get` with signature and key re-verification, sequence comparison for polling, a signed publication, `publish` (get, then put with `cas`) and republishing | Resolution and watch polling run through the SDK (`dht_operations.zig`). There is no publish API for an owned mutable torrent and no automatic torrent swap |
| 49 | `src/feed/distributed.zig` | `info.bep49` marker dictionary, `bep46 source` / `archive next` / `prev` magnet fields, `archive: 1` with the rule that archives must not carry `prev` or a BEP 46 source, root files as items with a required BEP 47 `sha1`, subdirectory and padding files treated as metadata, the precedence of the obtained BEP 46 magnet, and append detection by content hash | SDK subscriptions keep the seen set and report new items (`bindings/feed_subscriptions.zig`). Fetching the feed torrent through BEP 46, `prev` archive chains, item auto-add and on-disk remapping are left to the caller. Item torrents are not assumed to be valid |
| 50 | `src/feed/pubsub.zig` | Insertion and removal of the 20-byte topic key `c` in canonical order, query admission (get_peers/announce_peer prohibited, get/put only for the topic item, put target checked from `k`+`salt`), per-topic latest value with forward-on-newer-seq, the K=1 bucket capacity policy (home bucket and sibling at least 8), and the forwarding fan-out list | A separate per-topic routing table and listener, and the get_peers bootstrap and announce on the topic target, still need wiring into `src/dht` |

## Specification errata found

- BEP 8: the hex values in the text are missing digits. The info hash
  `aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d` is SHA-1("hello"). Its `sha_ih` is
  `6b4f89a54e2d27ecd7e8da05b4ab8fd9d1d8b119`, which matches the published
  URL-encoded form. The published RC4 key `f36e9c...` is SHA-1 of the *ASCII*
  hex text with the typo. Following the reference Python (`sha(infohash + iv)`),
  the binary key is `b7cc54a50f7f1ab96c8b54308cace49cb20dd9ea`, which is what the
  tests use. The Python `xor()` helper formats `i`/`n` as 16 bits and then
  unpacks 32 bits. The codec uses 32-bit big-endian words, as the prose says.
  Announce `port`/`ip` masking starts at the first keystream byte after the
  discarded and reserved bytes.
- BEP 36: the eztv example puts a bare `&` inside `magneturi`. The reader keeps a
  bare `&` literally instead of rejecting the feed.
