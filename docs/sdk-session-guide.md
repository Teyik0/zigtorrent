# SDK session guide: replacing a libtorrent session

This guide is for an app (Tofu) that replaces a libtorrent `session` with one in-process
`Engine`. Everything here was checked against the source on 2026-11-18; the LSD, ban and listener notes
were re-checked on 2026-11-19. Behaviour marked
**verified** was run in the runnable example [`sdk/examples/session.ts`](../sdk/examples/session.ts)
under Bun and Node, or in the measurements below. Types: `sdk/types/types.d.ts` (`T`) and
`sdk/types/alert_types.d.ts` (`A`). Zig files are being edited concurrently, so Zig code is
cited by function name.

## Recommended defaults

| Concern | Use | Notes |
| --- | --- | --- |
| Sizing | `create_engine({ capacity: { transfers_max, active_transfers_max, seed_peers_max } })` | Fixed at open (`T` `EngineCapacity`). One Engine per process: a second open fails with `EngineAlreadyOpen` (`ffi_async.zig` `open`). |
| Listener | `listen_tcp({ listen_address: "0.0.0.0:6881" })`, at any time | Binds TCP and uTP on the same port (`engine.zig` `listen_tcp` → `start_utp_ingress`). It can be called again to change the interface or port, and `listen_tcp_stop` works with torrents loaded: running seeds and downloads are restarted onto the new listener (or onto their own sockets after a stop) without `torrent_paused`/`torrent_resumed` alerts; paused torrents keep their pause (**verified**). Omit `listen_address` from `start_seed` and from `seed_after_download`. **uTP only:** with `apply_settings({ enable_incoming_tcp: false, enable_outgoing_tcp: false })` and `enable_incoming_utp` on, `listen_tcp` binds no TCP socket on the address: only the uTP multiplexer (and the DHT on the same UDP socket) listens there, TCP connects are refused, and seeds and `seed_after_download` (also with `transport: "utp"`) serve over uTP (`sdk/tests/utp_only_network.ts`, **verified** in both roles). |
| DHT | `dht_start({ listen_address: "0.0.0.0:6881" })` on the **listener's port**, or `capacity.dht_autostart` | One node for every non-private torrent. Do not pass a per-torrent `dht_bootstrap`. On the listener's port the DHT shares the uTP UDP socket: datagrams whose first byte is `d` (bencode) go to the DHT, the rest to uTP, like libtorrent's one socket per interface (**verified**). If the listener moves, the DHT follows it; after `listen_tcp_stop` it keeps the port on its own socket. A different port still works and gets its own socket. |
| LSD | `apply_settings({ enable_lsd: true })` | Setting `enable_lsd: true` (or loading a state that has it) starts LSD; `false` stops it. `lsd_start()` remains for explicit interfaces. Automatic interfaces are enumerated on macOS, Linux (netlink) and Windows (`GetAdaptersAddresses`); only macOS has been executed. When none is found, LSD stays stopped and `lsd_snapshot()` shows it. LSD is not started at `create_engine` even though `enable_lsd` defaults to true; set it explicitly. |
| NAT | `apply_settings({ enable_natpmp, enable_upnp, zt_enable_pcp: true })` | Maps the listener's TCP port and the uTP UDP port, and remaps on change. A DHT sharing the listener's port is covered; a DHT on a separate port is not mapped (`engine.zig` `udp_listen_port`). |
| Proxy | `proxy_type`, `proxy_hostname`, `proxy_port`, `proxy_peer_connections`, `zt_proxy_udp_associate`, `zt_proxy_require` | Native SOCKS5 UDP associate carries the DHT, UDP trackers, outgoing uTP and uTP seeding. Under `zt_proxy_require`, `start_seed` with `transport: "utp"` or `"auto"` seeds through its own associate and announces the relay port; `listen_tcp`, TCP seeding and LSD still fail with `ProxyExposureDenied`. If the seed associate closes, the seed stops. `start` never fails because the associate is down: uTP dials fail per peer with `ProxyUdpAssociateFailed` and the associate is retried with backoff; `"auto"` keeps TCP through the proxy. A UDP tracker re-associates on the next announce; `reannounce` skips the retry backoff. Drop the TS relay. |
| Queue | `apply_settings({ active_downloads, active_seeds, active_limit })` and `set_auto_managed(h, true)` | This is the native queue. Drop the TS queue (see Q4). |
| Rates | `set_rate_limits({download_limit_bytes_s, upload_limit_bytes_s}, handle?)` | Global, or per torrent with a handle. `-1` means unlimited, `0` blocks. Both fields are required. |
| Alerts | `apply_settings({ alert_mask: alert_mask([...]) })` | The default mask is `error` only. |
| Deadline | `start({ timeout_ms: 4_294_967_295 })` | The default overall budget is **30 s** (`engine_codec.ts` `global_timeout(…, 30_000)`). A long download then fails with `Timeout`. |

## 1. Which call per torrent?

**New torrent:** `start(options: DownloadOptions)` → `Result<number>` (`T` `start`,
`DownloadOptions`). Pass `{ magnet, torrent?, output_path, defer_storage: true,
dynamic_selection: true, seed_after_download: {}, keep_discovering: true, file_priorities,
file_paths, sequential_download, timeout_ms }`. With `.torrent` bytes, still pass
`magnet: "magnet:?xt=urn:btih:<hash>"`. `output_path` is the content path itself: the file
of a single-file torrent, or the root directory of a multi-file torrent. For a magnet, pick it
before the name is known. The handle downloads, flushes, and then seeds on the shared
listener (**verified**).

**Restart of a complete torrent: use `start_seed`.**
`start_seed({ torrent, source_path: output_path, resume_data, file_paths })` (`T`
`SeedOptions`). Both calls skip the full recheck when resume data matches the files' sizes
and mtimes:

| 512 MiB file | Time |
| --- | --- |
| `start` full verify | 330-3360 ms (warm or cold cache) |
| `start` + `resume_data` | 23 ms |
| `start_seed` + `resume_data` from a download handle | 172 ms, no `verifying` phase |

`start_seed` is the cheapest restart (no download machinery). A finished v1
`seed_after_download` handle now also gives its workspace back when paused or queued and takes
one again on resume (see Q4). Incomplete torrents restart with
`start({ ..., torrent, resume_data })`.

**Full check:** `start_seed({ ..., check_mode: "full" })` verifies every piece read-only (it
never opens a file for writing, so hardlinked shared data is safe), continues past corrupted,
short or missing files, and exposes the piece map in `availability(h).piece_bits`,
`have_piece` and `TorrentStatus.pieces_verified`. A complete map seeds (`state: "seeding"`); an
incomplete one ends the check with the handle paused, `state: "downloading"`, `is_finished:
false` and no error. `force_recheck(h)` now works on v1 seeds the same way (a full read-only
check); on a paused torrent the check runs and the torrent stays paused. v2 seeds reject
`check_mode: "full"` with `RecheckUnsupported`.

**Check progress:** `TorrentStatus.pieces_checked` counts the pieces read by the current check,
matching or not, while `pieces_verified` counts only the matching ones. Use it to tell a slow
check from a stuck one when much of the data is missing or damaged. It starts again from 0 at
each check, keeps its last value when the check ends, and is 0 when resume data was trusted
without a check. Files that are not selected are not read, so a check can end below
`num_pieces`. A seed check without `check_mode: "full"` stops at the first bad piece. It covers v1, v2 and hybrid torrents, downloads and seeds. No alert is posted
for each piece.

**Admission:** a magnet posts `metadata_received`. Imported `.torrent` bytes post **no**
`metadata_received`, so call `metadata(h)` right after `start` (**verified**). Validate the
paths, then call `admit_storage(h)`. To deny, call `remove(h)`. `admit_storage` on a paused
torrent checks the files right away (through the check queue, like libtorrent) and leaves it
paused: the state leaves `checking_files` and `torrent_checked` is posted (**verified**). With
`resume_existing: true`, a missing root folder of a multi-file torrent is created like a fresh
download, as single-file dynamic downloads already were.

**A seed is finished only after its check:** with `check_mode: "fast"` or `"full"`, a seed reads
`checking_files` and `is_finished: false` from `start_seed` until every piece is checked and it
serves, also while it waits for a place before that check. With `seed_mode: true` or trusted
resume data it is finished at once. On `resume`, a finished seed is read again when a file
changed, or when it was started from resume data without a check: it reads `checking_files`,
then finishes again.

**Waiting for a check:** read `state` in `torrent_status(h)`. It is `checking_files` while the
check waits its turn and while it runs, with `is_finished: false`. `pieces_verified` is the result
of a check only once `torrent_checked` is posted, so `0` then means that no piece matched. A check
ended by `cancel_check` posts no `torrent_checked` and leaves no result.
`check_position(h)` tells `queued` from `checking` and returns `null` when no check is pending,
and `torrent_checked` is posted once, after the files were read. A check never needs a free active
slot. `pause(h)`, `resume(h)` and `remove(h)` work while it waits: a paused torrent stays paused
after the check, a resumed one starts when it has a slot, a removal cancels it. The pieces in
resume data saved meanwhile are not trusted: a reload opens the files and checks them again.

**Priorities:** `file_priorities` and `set_file_priorities(h, v)` take integers 0-7, one per
file in metadata order: 0 skips, 4 is normal, 7 is high (libtorrent's 0/4/7 map 1:1).
`first_last` raises the edge pieces of each file. Other per-torrent operations:
`set_sequential_download`, `connect_peer` (running torrents only; see below), `reannounce`,
`replace_trackers`, `set_super_seeding` (saved in resume data, so turn it off when it is not
wanted), and `rename_file` / `move_storage`.

**Webseeds:** like libtorrent, `url-list`/`httpseeds` from an imported `torrent` and magnet
`ws=` sources are used automatically on `start` and `start_v2` (v1, v2 and hybrid); for a
bare magnet, `ws=` starts once metadata arrives. A v1 magnet's `xs=`/`as=` `.torrent` URL
is fetched first and used as metadata after an info-hash check (bounded by
`max_metadata_size`). Extra sources go in `webseeds: [{ url, kind?, address? }]` or
`add_web_seed(h, { url })`. Omit `address`: the Engine resolves the host when it dials,
or, with a proxy and `proxy_hostnames: true`, the proxy resolves it remotely. Every
webseed and exact-source request uses the session proxy and fails closed under
`zt_proxy_require`; a policy that denies webseeds leaves the source listed with
`resolved: false`. HTTPS needs `tls_root_der` and verifies the URL hostname through tunnels.

**Streaming:** `reserve_range` → `request_read_fence` → poll `read_fence` until `ready` →
`read_reserved`, which reads at most 64 KiB per read. Then `release_range`. This needs
`dynamic_selection`. A pause revokes reservations. On a complete torrent, `read(h, range)`
works directly, also on `start_seed` handles.

## 2. One listener for TCP, uTP and the DHT

Call `listen_tcp` whenever convenient, then `dht_start` with the same port (see the defaults
table). TCP, uTP and the DHT then use one port, and port mapping covers all three. Changing the
listener later moves running torrents and the DHT with it. Proxy and IP filter are session-wide
(`apply_settings`, `set_ip_filter`, `set_port_filter`), not per torrent.

## 3. Status, alerts and main-thread cost

**How calls run:** every Engine call is a `Promise`. Bun submits each request with a short
synchronous FFI call (`zt_async_submit`). **One native bridge thread** executes requests one at
a time (`ffi_async.zig` `Bridge.run`). The JS side polls for results with `setTimeout(1 ms)`
while requests are pending (`sdk/src/bun/actor.ts`). Up to 7 requests are in flight; the rest
wait in a JS FIFO. Node-API does the same with lower per-call latency. So native work does not
block the event loop. JS pays only for encoding, decoding and the 1 ms polling timer.

**The engine ticks on its own.** Opening an engine through the SDK starts a native tick on the
engine's I/O runtime, once per second like libtorrent's session tick (`engine.zig`
`start_ticker` → `tick`). Each tick runs `observe()`: it derives and posts alerts
(`state_changed`, `torrent_finished`, `metadata_received`, tracker and piece alerts), runs the
**auto-managed queue**, seed-time and ratio limits, rotation and the check queue. The tick and
the bridge thread exclude each other with one engine call lock, so a JS call waits at most one
tick. Nothing depends on JS calling anything: an idle app that never calls `pop_alerts` still
gets its queue rotated and its alerts queued (**verified** in `sdk/tests/session_engine_network.ts`).

**Per-call cost is O(1).** Handle lookup goes through a startup-sized hash index
(`engine_tables.zig` `handle_buckets`), and `torrent_status`, `snapshot`, `pop_alerts` and
`post_torrent_updates` no longer run `observe()` per call. `pop_alerts` costs O(alerts popped).
`post_torrent_updates` compares cached status per torrent; `session_stats` is a deliberate
O(loaded) aggregate. A full status sweep is O(N).

Measured on macOS arm64, ReleaseSafe addons, 1000 `start_seed` torrents auto-managed with 16
active, medians of 7 rounds (`before` is the same tree without these changes):

| Call | Before Bun / Node | After Bun / Node |
| --- | --- | --- |
| `torrent_status` for **all 1000** handles, `Promise.all` | 1860 / 1842 ms | **190 / 8.7 ms** |
| One `torrent_status` | 2.6 / 1.9 ms | 1.3 / 0.02 ms |
| `pop_alerts()` | 2.6 / 2.0 ms | 1.5 / 0.2 ms |

Under Bun the remaining cost is the SDK's 1 ms result-polling timer (at most 7 requests in flight),
not native work. Maximum event-loop lag during the sweep stayed at 7-23 ms.

**Recommendation:** drain alerts at the UI's pace (`on()`, `alerts()` or `pop_alerts()`, one
consumer). Call `post_torrent_updates()` once per UI tick to get one `state_update` alert per
changed torrent, as in libtorrent, and use `torrent_status` for rows the UI shows. Sweeping all
handles is now affordable but unnecessary.

**Alert mapping** (`A` `AlertPayloads`). Derived ones are posted by the engine tick's
`observe` (`alerts.zig` `Watch`); others are posted at their source.

| Event | Alert or call |
| --- | --- |
| Metadata received | `metadata_received` (magnets only; see Q1) |
| Tracker reply or error | `tracker_reply`, `tracker_error`, `tracker_warning` and `scrape_reply`. These are **aggregate counter deltas**, not per URL. Read `trackers(h)` for each URL's `seeders`, `leechers`, `interval_s`, `min_interval_s`, `last_error` and `message` (`T` `AnnounceEntry`). A hybrid seed lists each tracker twice, once per announced hash; `info_hash_version` says which. |
| Piece finished | `piece_finished { piece_index }` (needs the `piece_progress` category). For the UI, use `availability(h).piece_bits`. |
| Torrent finished after a physical flush | `torrent_finished`. It is posted when the phase reaches `complete` or `seeding`, after the `flushing` phase (**verified**). `TransferSnapshot.state === "complete"` gives the same signal. It can be posted **more than once** for a torrent: after `force_recheck`, and after a resume that reads the files of a seed again. Run actions such as a move or a completion date once per torrent. |
| Errors | `torrent_error`, `file_error` (I/O names), `metadata_failed`, `listen_failed`, `portmap_error`, `peer_blocked` and `alerts_dropped`. `alert.error` is an `ErrorCode`. |

Use `peer_info(h)` for per-peer stats.

## 4. Pausing and auto-management

A paused or queued handle returns its workspace (`engine.zig` `pause` → `park_incoming` →
`release_active`) and takes one again on resume. This now includes a `seed_after_download`
download that switched to seeding and a dynamic download with an incoming manager: their state
lives in slot memory (metadata, storage, verified pieces, resume controls), and the incoming
seed manager is stopped on pause and rebuilt on resume.

**Verified** with `active_transfers_max: 2` and four `seed_after_download` torrents: pausing the
two seeding handles let the queued two start, and the first handle resumed seeding on a fresh
workspace and served its data (`engine_scale_test.zig` "paused post-download seeds hand
workspaces to queued downloads"). One exception remains: a finished **v2 or hybrid**
`seed_after_download` handle still keeps its workspace while paused; restore those with
`start_seed` if they must rotate.

**Recommendation:** use the native queue. Set `set_auto_managed(h, true)` and the `active_*`
settings. Keep `active_limit` ≤ `active_transfers_max`. For a user pause, call
`set_auto_managed(h, false)` first, then `pause(h)`. Otherwise the queue restarts the torrent.
To resume, call `resume(h)`, then `set_auto_managed(h, true)`. Queue changes made by
`set_auto_managed` and queue moves take effect at the next engine tick (≤ 1 s). `start` has no
paused flag. The `paused` and `auto_managed` flags in resume data are applied.

Peers given in a magnet's `x.pe` stay in slot memory. On resume, if the torrent has no
connected peer after a 5 s grace period, the engine adds the literal `x.pe` addresses back
(`magnet_peers.zig`); host names are resolved again by discovery. No `connect_peer` is needed.

Endpoints given to `connect_peer` are kept in slot memory (16 per torrent, `manual_peers.zig`).
While the download has no connected peer they are redialled with backoff, like libtorrent's
peer list: first 3 s after the last connection, then 3 s × (failures + 1), and an endpoint is
dropped after 3 consecutive failed redials (libtorrent's `max_failcount`; the base interval is
shorter than libtorrent's 60 s `min_reconnect_time`). A successful connection resets the count.
So a super-seeding seed that drops the connection is dialled again (**verified** in
`sdk/tests/tofu_parity_network.ts`).

## 5. Keys and handles

A handle is a `number` (u32, 1..0xFFFFFFFE, `sdk/src/engine.ts` `validate_handle`). It comes
from a monotonically increasing counter that is never reused after `remove`. It is also not
stable across restarts: the restarted engine in the example returned 3. Key everything by info
hash and keep an `info_hash → handle` map. Alerts carry `handle` only.

## 6. Banning

No dedicated ban API exists. Use `set_ip_filter(rules)` with
`{ first: ip, last: ip, flags: 1 }` (`T` `IpFilterRule`). Pass the **whole** rule list each
time, because the call replaces it.

- It is session-wide.
- It disconnects live peers (**verified**: the peer count went to 0).
- It is enforced on TCP, uTP, relays and RTC.
- It covers trackers and DHT nodes through `apply_ip_filter_to_trackers` and
  `apply_filter_to_dht`.

`ip_filter_snapshot()` counts denials. The resume field `banned_peers` (plus peers banned at
runtime by smart ban) refuses peers from resume, trackers, PEX, DHT, LSD, `connect_peer`,
incoming TCP (including relayed origins), holepunch and RTC, and outgoing and incoming TCP
peers of seeds. Incoming uTP connections to a seed are not yet checked (`seed.zig` `serve_utp`).

## Persisting a whole session

`set_resume_directory(dir)` makes `close()` write `<info-hash>.resume` for each torrent with
metadata (**verified**, byte-identical to `save_resume_data`). The directory must exist. Writes
happen only at close, and nothing is loaded automatically. Also call `save_resume_data(h)` after
completion and periodically, to survive a crash.

**Shutdown:**

1. Call `save_state()`. It holds settings, filters, peer classes and the DHT state, but **no
   torrent list**.
2. Store the `.torrent` bytes for each info hash (or `export_torrent(h)` for magnets).
3. Call `close()`.

**Startup:**

1. `create_engine` → `load_state` → `apply_settings` → `listen_tcp` → `dht_start`.
2. For each stored torrent: complete ones go to `start_seed({ torrent, source_path, resume_data })`,
   others to `start({ magnet, torrent, output_path, resume_data, ... })`.
3. Call `set_auto_managed(h, true)` on each.

**Verified:** in the example, a fresh peer downloaded all 1,506,000 bytes from the restarted
seed, with `written_bytes` 0.

## Errors

Every call returns `Result<T>` = `{ data, error: SdkError | null }`. `error.code` is an
`ErrorCode`. Every native error name has a stable code: `sdk/scripts/generate_errors.ts` scans
the Zig sources and the Zig standard library for error names and appends missing ones to
`src/bindings/errors.zig` (append-only), so `TransportDisabled`, `TrackerBlocked` and the rest
arrive with their own code. `bun run check` fails if a new native name has no code. Having no peers is not an error, as in libtorrent: `NoPeers`, `PeerDiscoveryUnsupported`
(a magnet without trackers, DHT or peers) and peer connection failures such as
`ConnectionRefused` no longer post `torrent_error` or set `TorrentStatus.error`; the torrent
stays `running` and retries discovery with backoff (1 s doubling to 60 s), switching to
`keep_discovering`. `Timeout` from the overall `timeout_ms` budget is still reported. Transfer
failures do not fail calls. They appear in `TransferSnapshot.state === "failed"` and its `error`, in
`torrent_error` / `file_error` alerts, and in `TorrentStatus.error`. A failed torrent does not
retry by itself: `resume(h)` starts it again and checks the files on disk, for example once a
missing disk is back.

| Code | Typical source |
| --- | --- |
| `EngineClosed`, `EngineAlreadyOpen` | Any call after `close`; a second engine in the process |
| `InvalidTransferHandle`, `InvalidHandle` | Stale or invalid handle |
| `EngineBusy` | Concurrent native work, such as a second creation job |
| `AddressInUse`, `InvalidListenAddress`, `DhtDisabled`, `ProxyExposureDenied` | Listener, DHT and proxy setup |
| `ProxyUdpAssociateFailed` | Per-peer uTP dial while the SOCKS5 UDP associate is down |
| `MetadataNotReady` | `metadata` before BEP 9 completes |
| `TransferNotRunning`, `TransferNotPaused` | `connect_peer` or `prioritize` while paused; `resume` while running |
| `ResumeInfoHashMismatch` | Resume data for another torrent |
| `FilePolicyBusy`, `InvalidRange`, `StreamNotReady`, `StreamFenceLimit` | Priorities and streaming |
| `RecheckUnsupported` | `force_recheck` on a dynamic download |
| `CreationBusy`, `QueueFull` | Creation and command capacity |
| `Timeout`, `FileNotFound`, `NoSpaceLeft` (state, not call) | Transfer failures, also posted as `torrent_error` / `file_error` |
