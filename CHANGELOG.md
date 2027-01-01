# Changelog

All notable changes to ZigTorrent are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Changed

- A download starts or resumes when a selected file has a second hard link. The file is opened
  read-only and served if it is complete after the check. If a piece that lies entirely in it is
  missing or damaged, the torrent stops with `HardLinkUnsupported` before it writes anything. A
  v1 piece shared with another file is downloaded and compared with the linked file: if the
  bytes are the same, only the other file is written. If not, the torrent stops with that error
- The `file_error` alert has an optional `file_index`. It is set when a hard-linked file stops a
  v1 torrent
- A seed reads `checking_files` and `is_finished: false` until every piece is checked and it
  serves. With the `fast` check it read `seeding` and finished as soon as it was added, and
  after a full check that found missing or damaged pieces it did so during the check that
  follows `resume`
- A seed that waits for a place before its first check reads `checking_files` instead of `seeding`
- `torrent_finished` can be posted more than once for a torrent. A finished seed is read again on
  `resume` when a file changed, or when it was started from resume data without a check: it
  reads `checking_files` and `is_finished: false`, then finishes again. Right after `resume`,
  `is_finished` can stay true beside `checking_files` until the engine has compared the files.
  Actions on completion must run once per torrent
- A fast uTP peer on the shared port can queue up to a quarter of the free receive pool, at least
  64 packets, instead of 256. On a 50 ms path to one peer, no packet is lost to a full queue and
  384 MiB take 10.7 s instead of 14.9 s on Linux. The pool keeps its fixed size
- Removing or pausing a torrent, and `close`, no longer wait for each tracker in turn. The
  last `stopped` message goes out in the background with the counters taken at that moment,
  and `remove` answers at once. `close` sends all of them together. It ends after 1 second
  without any answer, and after 3 seconds even if answers still arrive; the messages left
  are dropped. `stop_tracker_timeout` replaces either limit when it is longer. Thirty
  torrents on a tracker that does not answer took 30 seconds and take 1 second. A torrent
  added again waits for its own `stopped` to a tracker before it announces `started` there, and
  not for its other trackers. A tracker that does not answer is announced after the others.
  These messages do not count in `max_concurrent_http_announces`: at most 16 are sent at a
  time, or 64 on `close` or when more than 512 wait
- `tracker.announces` no longer counts the last `stopped` of a torrent, nor the `completed` sent
  when its download ends, because nothing waits for their answers. A failure of these messages
  is not shown in the snapshot either, and seeding starts without the answer to `completed`.
  An application that counted announces to see that the tracker was told must not do so
- v1 padding files (`attr` with `p`) are never created, opened or written, also with
  `dynamic_selection` or a file selection. They read as zeros, keep their file index and
  take the priority of the real file before them, whatever priority is set. Padding files
  that an earlier version wrote stay on disk as they are
- `resume` starts a torrent that ended as `failed` again, once the disk is back, the file in the
  way is gone or the limit of open files is no longer reached. A seed whose files were missing or
  damaged is checked again. It answered `TransferNotPaused`, so the torrent had to be removed
  and added again
- A v2 download starts a thread and its memory for a peer when it has one to talk to, instead
  of for every peer it may have. With 4 peers and `peers_max` at 32, 13 threads run instead of
  40 and the peak goes from 12.5 to 10.6 MiB on macOS. At the default of 8 it saves 0.3 MiB
- v2 downloads write several parts of a file at the same time, and hash two blocks at once on
  ARM processors with SHA-2 instructions. With `peers_max` at 40 and 30 fast local peers, a
  128 MiB download written to memory takes 18 % less time on x86-64 and 35 % less on ARM. With 4
  peers, 5 % and 14 % less. With one peer the time does not change. On a disk that takes 50 ms
  per write, it takes 6.6 to 6.9 s instead of 25.9 to 32.0 s in 0.1.6. Torrents that use the
  file pool (more files than `file_pool_size`, or more than 64 with `dynamic_selection`) still
  write one part at a time
- SHA-1 and SHA-256 use the SHA instructions of x86-64 processors, and of ARM processors on
  Linux, found when the program runs, so the published builds use them too. With one fast local
  peer on x86-64, a 384 MiB v1 download takes 33 to 41 % less time, and a v2 one 69 to 74 %
  less. On ARM Linux, 26 to 27 % and 52 to 56 % less

### Fixed

- A v2 or hybrid download gives the torrent's metadata to the peers it connects to, as v1 already
  did. A peer that only had the magnet link got nothing from us before our download ended. Private
  torrents still offer nothing, and each peer can ask for the metadata four times at most
- `peer_info` lists the peers of a v2 download started with a magnet link, and the alerts
  about its peers and its pieces are sent. The list was always empty and those alerts never came,
  although the download worked. Present since 0.1.0
- A v2 download started with a magnet link tells its peers the `handshake_client_version`
  of the session and uses its `utp_*` settings. It announced the default name and dialed with the
  default uTP values. A v1 magnet link whose torrent is hybrid had the same fault, and also
  ignored the choking, request queue, `send_redundant_have` and share mode settings
- `seed`, `seed-trackers`, `seed-dht`, `seed-v2` and `seed-v2-trackers` with a limit of several
  connections no longer stop when one peer fails. They print `peer <address> left: <error>` on
  stderr and serve the next ones, and `seed-utp` now prints that line too. The exit code is 0 once
  all the connections were used. A local error still stops the command, and a limit of one
  connection still fails when its peer does
- A peer that connects to a v2 download no longer waits while the engine asks a tracker that does
  not answer. When every other peer slot was busy or not started yet, it waited for the whole
  time limit of the tracker. It now waits at most about 0.3 s, unless `peers_max` leaves no slot
- A change of selection in a v1 torrent with more than 64 files no longer stops the torrent with
  `WouldBlock`, and no longer leaves it running without progress. It left files open and locked,
  and the engine was then refused by its own lock. Another program that uses a file is still
  refused. Present in 0.1.5 and 0.1.6
- A download that knows a peer, from the magnet or `connect_peer`, starts with it at once and asks
  its trackers beside. A magnet without metadata, and every v2 or hybrid download, waited for the
  first series of announces: 9 s with three trackers that do not answer, 18 s for a hybrid. The
  announces go on until their end, also when the download ends first. A torrent with one tracker
  does the same. All of these together take at most 8 of the 32 requests that run at the same time
- A v2 or hybrid download reports `completed` at once; it waited for the next announce (often 30
  minutes) or the stop. A v1, v2 or hybrid download that ends before a tracker has answered now
  reports `completed` to it too. Each tracker gets it once, after `started`, and only after a real
  download: never for a selection of files, a check, an import or a finished torrent that starts
  again. A tracker that refuses it gets it again; one whose answer is lost does not. When the
  answer to `started` is lost, the tracker is asked again after 15 s, then later each time, even
  if another tracker has answered
- A download that changes to seeding on the same port keeps its place on its trackers. Each of them
  got `stopped` and then `started` again, and could give the torrent no peer in between
- An optimized macOS build can no longer erase data in use when it gives back the unused part of a
  thread stack. It happened only if the compiler merged that function into a large caller. The
  published packages 0.1.0 to 0.1.6 are not affected; a program built from source can be
- A busy uTP connection on a shared port no longer loses a packet because acknowledgements wait to
  be read. Each took one of its 64 places, so the next packet of the peer was dropped, even a
  request or the end of the connection. Past half of the places, a newer one replaces the last
  one that waits
- `file_priorities` given to `start` or `start_v2` is no longer replaced by the selection saved in
  `resume_data`. The torrent opens with the saved selection, where its bytes are, then the new one
  is applied as with `set_file_priorities`. Before, the new selection was lost, and a v1 torrent
  with an unticked file dropped the proof of its finished pieces and downloaded them again.
  Present in 0.1.5 and 0.1.6
- Selecting a complete file again in a v1 torrent no longer writes it again. The bytes kept in the
  parts file are compared with the file first, and only the ranges that differ are written. The
  file keeps its date, so a program that watches it sees no change. A short or damaged file
  is still repaired from the parts file. v2 and hybrid torrents never wrote these bytes.
  Present in 0.1.5 and 0.1.6
- Clearing a file of a v1 torrent when the disk has too little room for its copy no longer leaves
  the disk full. The bytes copied so far are given back, the selection stays as it was, and the
  error is still shown. The same holds for a timeout or a stop during the copy. When another
  file listed after it was already cleared, or with `use_part_file` while another file is
  cleared, the room is kept for later copies and returned once every file is selected. A torrent
  with a single file also gives back the room of its parts file when the file is selected again
- `pause`, `remove` and `close` no longer hang when they come before the first tracker has answered
  and no peer is known. The stop was lost, and the call waited for a peer or for `timeout_ms`, while
  every other call to the engine waited behind it. One tracker that answers after a second was
  enough. It touched v2 and hybrid downloads, and v1 downloads without a shared listener, as with a
  proxy. Present in 0.1.5 and 0.1.6
- Stopping a magnet while it reads its `xs` or `as` link stops the transfer at once
- Seeding right after a download no longer hashes the whole piece again for every 16 KiB block
  until the next restart. Once a file has kept the same number, size and dates for 2 s, each of
  its pieces is checked once and then read directly. A file that changes is checked again. With
  1 MiB pieces, sending 96 MiB to a second local peer goes from 3 s to 0.2 s, and seeding at
  5 MB/s uses 0.7 s of processor time instead of 5.1 s. With 4 and 16 MiB pieces, later peers
  get the data 6 to 10 times faster
- A seed paused while its full check ends on missing or damaged pieces stays paused. Now and then
  it ended as `complete` with a completion date, and `resume` answered `TransferNotPaused`
- A download that cannot use a selected file because it is not a regular file, is another
  symbolic link or needs a repair while it has a second hard link stops with that error. v1
  kept trying forever in `checking_files`, and v2 and hybrid reported `LocalTransferFailure`.
  Resume it once the file is corrected
- `listen_tcp` with port 0 on Linux and macOS picks a port that is free in both TCP and UDP, as
  it did on Windows. A port taken in UDP left the engine without its shared uTP port, and
  without the DHT when it starts on its own. A port chosen by the application is never replaced
- When the port chosen by the application is taken in UDP, the DHT that starts on its own opens a
  free UDP port on the same address instead of staying off. `listen_failed` is still posted and
  peers are still told the TCP port. It returns to the shared port at the next free `listen_tcp`
- A DHT stopped before any of its known nodes had answered, for example by two `listen_tcp` in a
  row, keeps the nodes it knew instead of saving an empty table
- A torrent stopped during an announce to a UDP tracker sends its last `stopped` at once. It
  opened a new connection to the tracker first, so the message needed one more answer from the
  tracker and could miss the time limit of `close`
- An HTTP announce that waits for one of the `max_concurrent_http_announces` places does not count
  as a failure of its tracker, and it keeps its whole time limit once it has a place. With three
  silent trackers in a list, 300 torrents that started together also gave failures to a tracker that
  works, and tried it again 15 seconds later. Trackers that have not answered in the last 10
  minutes now share half of the places, so the trackers that answer always have the other half
- A tracker that does not answer is asked after the others by every torrent for 1 minute, also
  when it is in a higher tier. Each torrent waited for it in turn before it reached a tracker
  that works. It is only asked later, never left out: a torrent whose trackers are all silent asks
  them in the normal order at once. A tracker must miss two requests in a row. A failure of the
  proxy or of DNS, or a missing route, does not count. `reannounce` ignores this memory, and
  `listen_tcp` or another proxy clears it
- A torrent with several trackers asks up to 3 of them at the same time instead of waiting for
  each in turn. The next one is asked after 1 second without an answer, or at once when one fails
  or when `announce_to_all_tiers` and `announce_to_all_trackers` are both on. At most 32 of these
  requests run in the whole engine; beyond that, trackers are asked one at a time as before. A
  private torrent always asks one tracker at a time, in tier order
- A download of a `.torrent`, v1, v2 or hybrid, that waits for peers no longer asks a tracker a
  second time right after it failed. The tracker waits for its retry time, 15 seconds after the
  first failure, and the answer of another tracker no longer waits behind that second request. The
  same rule holds for torrents that ask one tracker at a time, such as private ones, and their
  order is unchanged
- With many torrents on the same trackers, an HTTP tracker that has not answered yet gets a twelfth
  of `max_concurrent_http_announces`, 4 by default, instead of half. A torrent that finds no place
  there within 1 second asks its next tracker. Private torrents and torrents with one tracker wait
  as before
- A v1 torrent with two padding files of the same path starts with `dynamic_selection`. It
  stayed in `verifying` for ever
- A download whose files cannot be opened, such as a path taken by a folder or two files
  of one path, ends as `failed` with its error. It stayed `running` without an error and
  waited for peers
- A v1 download with padding files and `dynamic_selection` no longer checks every piece again
  at each restart
- A download keeps the name of a file renamed with `rename_file` after a pause or a restart.
  It created the file again under the old name, unless other names were given when it was added
- A tracker address that the engine refuses, such as one with `key`, `ip` or `port` in its
  query, no longer refuses the whole torrent at `start`. Only that tracker is left out, the
  others keep their tiers, and `trackers` lists the address with the reason in `last_error`.
  A torrent with no other tracker starts too: it uses DHT and peers added by hand, and a private
  one starts without peers. `start_seed` already did this
- An empty, unreadable or too long tracker text in a torrent or a magnet leaves out that entry
  instead of refusing the torrent. Such an entry is not listed
- A uTP peer that has received everything, closes and then resets the connection at once no
  longer counts as an error when this side reads both together. A seed limited to one
  connection, such as the command line, could end with `ConnectionReset` after serving its
  client, and data received just before was lost
- A uTP connection that has no time left when it closes now sends its goodbye before it resets.
  It sent only the reset, and the other side reported `ConnectionReset`
- A torrent on a UDP tracker behind a SOCKS5 proxy sends its last `stopped`, with the final
  totals, when it is stopped during an announce, after an announce without an answer, or, for
  a seed, after the proxy closed its idle connection. Nothing was sent, so a private tracker
  could miss the last upload. The message only goes through the proxy; when the proxy cannot
  be reached it is dropped
- A v1 download whose places are all taken no longer refuses an incoming peer while one of its
  outgoing attempts starts or ends. The peer waits for that place, at most for the peer time
  limit. With no other peer to call, the download could wait until its own time limit
- An automatically managed seed whose full check found missing or damaged pieces stays paused. The
  queue started it again at once, so the check ran without end. `resume` and `force_recheck` check
  it again; a `resume` without a free place waits for one
- Closing the engine no longer sends `started`, and `stopped` right after it, for torrents that
  were still waiting for their turn to announce. Each torrent closed before them gave its HTTP
  place to the next one

## [0.1.6] - 2026-12-31

Downloads faster from distant peers, uses less memory on Windows, and fixes torrents that
stopped or waited for good. The SDK adds one status field and removes nothing. Resume data with
more than 16 trackers does not start on 0.1.5 or earlier.

### Added

- `TorrentStatus.pieces_checked` counts the pieces read by the current check, matching or not,
  so that a check over missing or damaged data shows that it advances

### Changed

- A finished torrent reads `is_finished: false` during a recheck and posts `torrent_finished`
  again after it, like libtorrent. An application that acts on completion must not act twice
- v1 downloads keep up to 2000 requests in flight per peer instead of 64 and start at 32
  instead of 8, within the limit the peer announces, or 500 when it announces none. The
  depth follows the measured round trip, so a fast distant peer is used fully without
  building a long queue. `max_out_request_queue` accepts 2 to 2048 and defaults to 2000.
  One peer 100 ms away went from 9 to 165 MiB/s in a local relay test
- While a piece deadline or a stream is active, the queue is kept close to one round trip.
  A new deadline also takes back requests that can wait from peers with the Fast Extension
- v1 pieces are hashed and written while they arrive instead of when they are complete.
  A piece still counts, and is announced, only once its hash matches; until then its place
  in the file can hold unverified bytes
- v2 downloads use the same request queue as v1 instead of 8 requests per peer, take
  several pieces per peer and hash SHA-256 leaves on helper threads while pieces arrive.
  v2 pieces above 1 MiB are assembled in memory instead of a temporary file, and only the
  blocks received take memory. A hybrid torrent
  whose v1 and v2 hashes disagree reports `HybridInconsistent` at every piece size, where it
  reported `HashMismatch` above 1 MiB
- Pure v2 pieces above 256 KiB are written while they arrive, as v1 pieces are. A piece still
  counts, and is announced, only once its hash matches; until then its place in the file can
  hold unverified bytes. Memory with 4 peers and 4 MiB pieces went from about 15 to 11 MiB.
  Hybrid pieces are still written once both hashes match
- The uTP receive window grows with the measured path up to 2 MiB (512 KiB on Windows)
  instead of a fixed 128 KiB. 128 MiB from one peer 50 ms away went from 65 to 5 seconds in
  a local relay test
- uTP acknowledges full packets received in order once per 32 packets or 2 ms instead of at
  each wake-up. A loss is still reported at once
- Each block a peer sends restarts the time limit of the requests queued behind it, up to what
  the peer can send in ten time limits at its measured rate. A slow but steady peer is kept,
  and one that slows to a trickle times out. A request the peer skipped keeps its limit
- v2 peers that share a download no longer search for new blocks after each block when memory
  limits their queue, and wait briefly before sleeping on the shared lock. With 4 local peers,
  a v2 download takes about 8 % less time and 10 % less CPU
- Peers with a deep queue fill their own pieces first, and extra hashing threads start only
  when the rate needs them, which lowers memory and CPU use
- File checks run in their own workspaces, beside `active_transfers_max`: `active_checking`
  (default 1) sets how many queued checks run at once. Memory is charged only while a check runs
- `torrent_status` reports `checking_files` and `is_finished: false` from the moment a check is
  requested until it ends. A `resume_existing` download without a free slot also reports it
  until its files are read
- `resume` on a torrent whose check is waiting no longer skips the check: the transfer starts
  once its files are checked
- At the end of a download, a block is requested from a second peer only when the first one
  will deliver it late or went silent. Before, a peer with nothing left to request asked
  again for blocks other peers were already sending
- A torrent keeps up to 64 trackers instead of 16, with 32 KB of URLs in total. Longer
  lists keep their first trackers in tier order; malformed lists are still rejected.
  `replace_trackers` does the same instead of returning `TooManyTrackers`. `add_tracker` and
  `create_torrent` return an error beyond 64
- Resume data and exported metainfo saved with more than 16 trackers do not start on 0.1.5 or
  earlier. Keep a copy from before the update if you may need to go back
- `replace_trackers` orders entries by `tier` and keeps entries that share a tier together
- A UDP tracker that never answered no longer keeps a socket open between attempts

### Fixed

- A slow peer without the Fast Extension is no longer dropped as silent while it sends blocks
  that were asked of it and canceled because another peer was faster
- A v2 or hybrid download calls a lost peer again, after 1 second and then with a growing
  delay up to 1 minute. A peer that left stayed unused until the next announce, even after
  `connect_peer`, and a download with no other peer stopped. An address of a peer that is
  already connected through another one is only called once that connection ends
- `connection_speed` and `torrent_connect_boost` also limit the calls of v2 downloads
- A v1 download started with its torrent and a magnet dials the peers the magnet names with
  `x.pe`. When the engine listened for incoming peers and no other source gave a peer, it
  stayed at 0 bytes without an error until it was paused and resumed
- A v1 download that listens for incoming peers calls its known peers again, after 1 second and
  then less and less often until one gives data, when none of them is connected any more
- A download that starts to seed no longer calls again a peer whose connection it kept
- A v2 or hybrid torrent starts when a file that is not selected cannot be used: longer than
  in the torrent, a second hard link, or a folder in its place. That file is left untouched
  and its pieces are not offered. It used to stop with `FileTooLarge` or `HardLinkUnsupported`.
  Selecting the file later still reports the error
- On Windows, a running torrent reserves memory for a peer when that peer connects, and for
  downloaded blocks as they arrive, instead of reserving its whole workspace when it starts.
  When Windows refuses that memory, connected peers stay and a new peer has to connect again
  later. A download goes on with the memory it has, or waits until a whole piece fits
- A file check requested while every active slot is taken now waits its turn and runs.
  `admit_storage`, `force_recheck` and `start_seed({ check_mode: "full" })` reported the check
  as finished with no verified piece, although no file had been read
- The automatic queue no longer stops a torrent during its check, which also ended the check early
- Pausing a download at the moment it runs out of peers keeps it paused. It could start again
  by itself
- Pausing, removing or closing a download while it reloads the blocks of its unfinished pieces no
  longer waits until the transfer time limit
- Pausing, removing or closing a download just after its first web seed is added no longer waits
  until the peers leave
- `cancel_check` pauses again a torrent that was paused before its check
- A forced recheck of a torrent that never had a slot no longer trusts its resume data
- Resume data saved while a check waits or runs keeps the paused flag, and its pieces are not
  trusted: the files are checked again on reload
- The end of a file check posts `torrent_checked` and starts the next one at once instead of
  up to a second later: 20 small checks took about 20 s
- Another program can copy a finished file while the torrent seeds, or while other files are
  still downloading. On Linux and macOS each file now moves from an exclusive to a shared
  lock once all its pieces are verified; .NET programs such as Sonarr failed to copy it
  before. If a finished file needs a repair while a program reads it, the torrent waits in the
  transfer phase. A repair of a finished file that is hard-linked elsewhere is refused with
  `HardLinkUnsupported`
- With more seeds than places, a seed that was never checked no longer waits for good behind
  seeds that nobody downloads from. It takes the place of one of them, so every seed is checked.
  A seed that uploads keeps its place. A download started outside the queue also takes the place
  of an idle queued seed when none is free
- Resume data and `download_queue` report a block as `finished` only once it is in the file. A
  received block still in memory is `writing`, so a restart after a crash no longer reads
  missing bytes as received ones, nor blames the peers that sent the rest of the piece
- An auto-managed seed that reaches `share_ratio_limit`, `seed_time_limit` or
  `seed_time_ratio_limit` keeps seeding, as in libtorrent. It was paused and never started
  again, 200 % being the default ratio: peers still downloading were dropped and new ones
  refused. A seed past a limit now gives its `active_seeds` slot to seeds below their limits,
  and one paused by an earlier version starts again. `seed_limit_reached` follows the current
  settings and totals instead of staying set until `set_auto_managed`
- Incoming uTP, SSL, I2P and WebRTC peers are accepted when the engine listens on one address
  instead of all of them. They were handed over on the loopback address, where nothing was
  listening, or their origin was refused
- A uTP connection closed by a reset after both sides finished no longer counts its last packet
  as still in flight
- uTP datagrams already received are no longer discarded when a short read deadline expires
  just after they arrive. The sender saw a loss each time and halved its rate
- Closing a uTP download drops blocks that arrive late instead of keeping up to 2 MiB per peer
- On macOS, dialing a closed port on the same machine could rarely fail with an unexpected
  error instead of a refused connection, and the uTP fallback was then not tried
- A resumed seed no longer reads all its data again when the size, dates and file number of
  every file are the same as before the engine's last full check. Each piece is then hashed
  once, before it is first sent. Any difference or error brings the full check back
- A v2 download announces its last pieces before it hands its connection over to seeding,
  so the other peer no longer misses one
- One lost UDP packet no longer delays a DHT announce by 15 seconds. The first query to the
  bootstrap node is sent again after 250 ms, then after twice as long each time, until the
  node answers or the lookup ends. Each announce is sent again the same way until one is
  acknowledged
- More than 16 incoming peers can use encryption at once. The limit now follows
  `connections_limit`. Peers beyond the 16th were refused, had to retry without encryption,
  and could not connect at all when they required it
- Many peers connecting at the same moment no longer evict each other: a handshake is
  dropped to make room only once it is one second old. A seed with free places also keeps
  up to 32 new peers waiting instead of 2, and refuses the others only when it is full
- A DHT node answers its peers while it looks up the names of its routers. It answered nobody
  for up to a second per name, so a node that had just started could miss its first queries
- `save_state` holds the first DHT node as soon as it answers, instead of up to five seconds
  later
- A UDP datagram that the system refuses for lack of buffers (`ENOBUFS` on macOS) counts as a
  lost datagram, and the protocol sends it again on its timer. The refusal ended the uTP
  connection, and the whole transfer when it happened in a download. It also ended a WebRTC
  connection, a DHT lookup, the DHT service, or a magnet that was asking a UDP tracker or a DNS
  server, and stopped a seed behind a SOCKS5 proxy from learning its external port
- On Windows, a network error reported for a single UDP datagram, such as a router that answers
  "time to live exceeded", no longer stops the uTP listener, the DHT node, a uTP seed or a uTP
  download. They stayed stopped until the engine was started again
- A UDP datagram that the system refuses for another reason, such as a firewall or a VPN that
  blocks traffic on Linux (`EPERM`), a local address that is gone after a network change, or a
  network that is cut on Windows, also counts as lost. The refusal ended the same connections
  and services, and the whole transfer when it happened in a uTP download
- Refused datagrams of the DHT node and of the uTP listener count in their `network_errors`, so
  that a lasting block is visible
- A TCP connection that the local system denies (`EPERM` or `EACCES` on Linux and macOS) ends
  that attempt with `NetworkDown` and does not count against the peer. One denied connection to
  a peer, an HTTP tracker or a web seed ended the whole transfer with `AccessDenied`
- File and piece priorities apply to a v1 download with `sequential_download`: the highest
  priority comes first, in order inside each priority. They were ignored, except for skipped
  files, and so were the first and last pieces raised by `first_last`. v2 downloads already
  followed them
- A file raised while a v1 download runs, in any order, comes before the pieces already started
  for other files. With a rate limit most of a small torrent could be started, and the raised
  file came last
- `torrent_status` of a v1 download with unselected files counts the selected files only, as
  for v2. `total_wanted_bytes` was the size of the whole torrent, so `progress` of a finished
  download stayed below 1. The share ratio limit uses the same size
- A `.torrent` with more than 16 trackers starts. Downloads and seeds returned
  `TooManyTrackerTiers` or `TooManyTrackers` for such a file, while a magnet with the same
  list worked
- Resume data with more trackers than the limit, and a magnet whose trackers add to a full
  metainfo list, no longer prevent a transfer from starting. A private torrent past the limit
  accepts a magnet that lists its trackers
- A magnet started with its `torrent` announces to the metainfo trackers first, then to the
  magnet's, as `trackers()` lists them. The magnet's trackers could push metainfo trackers out
- A resumed v1 download looks for peers through its saved tracker list only, not through the
  metainfo trackers that `replace_trackers` removed
- `replace_trackers` no longer lists removed trackers until the next announce
- `peer_info()` returns a UTF-8 client name such as `μTorrent 3.6` as sent, instead of
  `Î¼Torrent 3.6`, and no longer cuts a long name in the middle of a character

### Known limitations

- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- A v1 download is slower than with 0.1.5 on a network share that waits for each write: mounted
  with `cache=none` on Linux, or mapped with `UseWriteThrough` on Windows. 512 MiB took about
  1.5 to 5 times longer from peers sending 100 MB/s, and 5 to 12 times longer without a rate
  limit. These are not the default settings of a share. With the default ones on Windows, 4
  peers at 100 MB/s took 1 % longer
- On Windows, with more files than `file_pool_size` (40 by default), a pause can wait until a
  finished file is saved to disk. A large file on a slow disk or share can take tens of seconds
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The API can change before 1.0

## [0.1.5] - 2026-12-30

Fixes v2 and hybrid downloads that could stop for good. The SDK API does not change.

### Fixed

- A v2 or hybrid download no longer stops for good when a peer connects to it and announces
  its listen port, as libtorrent and Transmission do. No block was requested any more from any
  peer, and no error was reported

### Known limitations

- The known limitations of 0.1.4 still apply

## [0.1.4] - 2026-12-28

Gives memory back on Windows, and fixes `snapshot()` on a seed with several peers. The SDK API
does not change.

### Fixed

- On Windows, pausing or removing a torrent gives the memory of its workspace back to the
  system. The engine used to write zeroes over the whole workspace, so 30 paused torrents
  could hold 13 GB, and pausing them took several seconds
- On Windows, a torrent that finishes its download no longer keeps the memory it used to
  download while it seeds
- `snapshot()` works on a torrent that seeds to more than two peers. It returned
  `InvalidEngineSnapshot`, and so could `connect_peer()`, `pause()` and `resume()` although
  the engine had done the work

### Known limitations

- On Windows, a running torrent still reserves its whole workspace against the memory limit
  of the system, 435 MB with 128 seed peers and 64 download peers. Lower
  `capacity.seed_peers_max` or `capacity.active_transfers_max` to reduce it
- When Windows refuses that memory, a started or resumed torrent waits and starts as soon as
  the memory is available. Reading a paused torrent with several files returns
  `ActiveTransfersExhausted` meanwhile, and adding a torrent can fail with `OutOfMemory`
- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The API can change before 1.0

## [0.1.3] - 2026-12-23

Fixes two issues listed as known limitations of 0.1.2. The SDK API does not change.

### Fixed

- A peer is no longer dropped when verifying and writing one piece takes longer than its
  timeout: time spent on local work does not count against the peer, in v1 and v2
- On Windows, the SDK no longer writes a stack trace to stderr when it picks a port that
  the system reserves, so a parent process that pipes stderr cannot block on it

### Known limitations

- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The API can change before 1.0

## [0.1.2] - 2026-12-22

Fixes a v1 download that one corrupt peer could stop, and packet loss on Windows.
Every CI job passes on Windows, Linux and macOS.

### Fixed

- A v1 download no longer ends with `PieceNotDownloading` when a peer sends corrupt data
  while another peer is writing into the same piece
- Windows keeps a datagram that arrives as a receive deadline expires, so uTP, DHT and
  UDP trackers no longer lose packets there
- A uTP seed no longer reports `ConnectionReset` when the peer resets after both sides
  have finished
- A seed keeps a uTP peer that is still acknowledging uploaded data
- A started download reads `checking_files` until its existing files are scanned
- On Bun, a close that reports a gateway error releases the engine first, so a new engine
  can open right after it
- Debug builds of the command line client no longer write a stack trace for system errors
  they handle

### Added

- The SDK is published on npm as `@zigtorrent/sdk`

### Known limitations

- On Windows, the SDK can write a long trace to stderr when it picks a port that the
  system reserves, before it tries another one. A parent process that pipes stderr must
  read it, or the pipe can fill and block
- A peer is dropped and dialed again when verifying and writing one piece takes longer
  than its timeout, for example 64 MiB pieces on a very slow disk. No verified data is lost
- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The API can change before 1.0

## [0.1.1] - 2026-12-21

Windows support. Some Zig and SDK tests still failed in CI on Windows, and one on Linux.

### Known issues, fixed in 0.1.2

- One peer sending corrupt data can end a whole v1 download with `PieceNotDownloading`
- Windows can lose a datagram that arrives as a receive deadline expires, which affects
  uTP, DHT and UDP trackers

### Fixed

- Windows datagram receives survive stale ICMP errors, and an oversized datagram is
  reported as truncated
- Windows TCP listeners refuse a second listener on the same address, and listeners on
  port 0 pick a random dynamic port that both TCP and UDP can bind
- TCP seed listeners queue concurrent dials instead of refusing them when Windows
  answers a full backlog with a reset
- Banned and evicted TCP streams are aborted so pending Windows reads end
- uTP drains queued datagrams before sending a FIN, and the incoming uTP listener
  stops promptly on engine close
- Windows symlink rereads accept native separators, and the DHT lock rejects a
  symlink to a directory
- The SDK reads the native addon header without `Bun.mmap` and resolves paths with
  `fileURLToPath`, so it loads on Windows
- `metadata_received` is posted before the first `piece_finished`, and
  `torrent_finished` after the last piece and file alerts

### Known limitations

- On Windows, the SDK can write a long trace to stderr when it picks a port that the
  system reserves; a parent process that pipes stderr must read it
- On Windows, banning a peer does not interrupt a read already in progress; that read
  ends only at its timeout
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The SDK is distributed as a tarball on the GitHub release, not on npm
- The API can change before 1.0

## [0.1.0] - 2026-12-20

First public release: a BitTorrent engine in Zig with a command line client and a
TypeScript SDK for Bun, Node and the browser.

### Known limitations

- Windows is experimental: the SDK binary is provided, but part of the test suite fails there
- On Linux, a few time-bound tests on large v2 pieces still fail on slow Debug CI runners
- macOS x64 and Linux arm64 binaries are cross-compiled and not tested
- The SDK is distributed as a tarball on the GitHub release, not on npm
- The API can change before 1.0

### Added
- 26 more `settings_pack` keys with real effect (124 of 228 covered): per-phase peer
  timeouts, peer list and PEX source limits, peer socket buffers and DSCP, tracker client timing and backoff,
  `announce_port`, peer fingerprint and client version, DHT routing policy and search
  branching, web seed limits; saved, loaded, exposed in the SDK and round-tripped with
  libtorrent 2.1.2
- `download_peers_max` engine capacity (default 32, up to 255): v1, v2 and hybrid download
  swarms keep per-peer state in a lazily committed startup arena per active workspace
- Resume and smart-ban peer bans now refuse tracker, PEX, incoming, holepunch and RTC peers;
  `disable_pex` also applies to v2 and hybrid swarms
- Native SDK resolved metadata, verified reads during transfer and file-range
  prioritization with 16 MiB lookahead; working Bun ReadableStream example
- Pure bounded piece picker, atomic verified-read publication and streaming
  network tests under actual Bun and Node processes
- Bounded multi-file v1 storage shared by CLI and native SDK downloads,
  resume and CLI seeding, including cross-file pieces and path confinement
- Multi-file network tests under Bun/Node and CLI, plus deterministic opening/
  flush fault injection and bounded metadata-layout fuzzing
- Native SDK engine: Bun FFI and Node-API asynchronous v1 magnet downloads,
  two fixed slots, atomic progress, pause/resume/remove/close and post-flush completion
- Real Bun and Node SDK transfer tests, including pause, corruption repair,
  output exclusivity, saturation, stale handles and socket cleanup
- Bencode codec — iterative parser with fixed-capacity stack, zero allocations
- BitTorrent handshake encoder and validator (`src/peer/handshake.zig`)
- Peer wire protocol codec — all 9 v1 message types, fragmented receive, backpressure (`src/peer/message.zig`)
- Piece assembler — bounded block slots, SHA-1 integrity verification, corruption retry (`src/torrent/piece.zig`)
- Peer state machine — choke/interest, availability bitmap, bounded in-flight requests, expiry (`src/peer/state.zig`)
- TCP download command `fetch` — single peer, piece-by-piece verify and write, exclusive file creation
- TCP seeding command `seed` — pre-verify full file, single-piece cache, tamper detection mid-session
- BEP matrix (`docs/bep-matrix.md`) — 57 explicit entries with status, dependencies, and platform notes
- Architecture and Tofu audit (`docs/tofu-and-architecture-audit.md`)
- Progress tracker (`docs/progress.md`)
- Fuzz targets for Bencode, handshake, peer message, and peer state
- `lefthook.yml` — pre-commit format and build check

### Fixed

- Active uTP close repeats the final ACK within operation and global deadlines,
  recovering finite ACK loss without extending the existing close grace

- Standalone uTP skips final-ACK grace after a confirmed passive FIN exchange;
  active and simultaneous closes retain their existing grace interval
- Batched ACK fuzz fixtures include the configured reader workload in their
  bounded iteration budget, with regressions for both minimum-reader failures
- Pieces finished while file priorities change are requested again instead of stalling the transfer
- A peer sending corrupt data is banned for that torrent only and never added to the user's IP filter
- One deadline covers every retry while a download waits for peers
- Peer sockets disable Nagle coalescing, so small protocol messages are sent immediately
- The DHT routing cache is synced to disk on Linux through a readable directory handle

[Unreleased]: https://github.com/Teyik0/zigtorrent/compare/v0.1.6...HEAD
[0.1.6]: https://github.com/Teyik0/zigtorrent/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/Teyik0/zigtorrent/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/Teyik0/zigtorrent/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/Teyik0/zigtorrent/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/Teyik0/zigtorrent/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/Teyik0/zigtorrent/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/Teyik0/zigtorrent/releases/tag/v0.1.0
