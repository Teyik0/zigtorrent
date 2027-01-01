# Bounded native pure-v2 seeding

Engine.start_seed and the existing SDK start_seed now accept complete pure-v2
metainfo as well as their existing v1 inputs. Consistent hybrids also use the
v2 route with double integrity and virtual padding; see [hybrids](hybrid-torrents.md).
The API and command envelope are unchanged; metadata() returns the same typed
full-SHA256 catalogue as v2 downloads. Source/torrent/path/trust bytes are owned
by the slot. There are two transfer slots and two active peer connections per
seeder. This checkpoint predates the now available opt-in
[same-handle automatic seeding](native-auto-seeding.md).

```sh
zig build sdk -j1
zig-out/bin/zigtorrent seed-v2 metadata.torrent 127.0.0.1:6881 source-directory 30000 3
zig-out/bin/zigtorrent seed-v2-trackers metadata.torrent 127.0.0.1:6881 source-directory 30000 3
bun sdk/examples/seed.ts metadata.torrent source-directory 127.0.0.1:6881
```

The source directory contains the paths from the v2 file tree directly; the
advisory torrent name does not add another storage directory. The CLI network-serving phase is bounded
by its lifetime and connection count; initial disk verification precedes that
network deadline and remains cancellation-aware with a fixed piece-count bound. The SDK is persistent until pause, limit,
remove or close. Existing SDK options enable UDP/HTTP trackers, restricted HTTPS
with an explicit DER root, and DHT publication through an explicit bootstrap.
No OS trust-store or automatic public bootstrap support is implied.

With a limit of one connection, a peer error ends the command with exit code 1. With several, it
ends that connection only, and the command prints `peer <address> left: <error>` on stderr. The
exit code is then 0 when every connection of the limit was used, and 1 when the time runs out first
or on a local error (`HashMismatch`, a file that cannot be read).

## Network and storage behavior

All files, including lengths and empty entries, are checked before listening.
Each nonempty piece is authenticated against its SHA256 root/layer. Storage is
read-only and uses the existing confined flat file table. Legacy pieces up to1MiB
are reread and authenticated before every uploaded block, detecting later source
modification. Larger native pieces use a per-peer anonymous Stage: a cache miss
copies and authenticates the complete real piece, then retains that verified
snapshot. A later external source change may therefore remain hidden while the
same authenticated snapshot is cached; eviction/reload revalidates the original
source. This does not permit changed or unauthenticated bytes to be uploaded.
Each staged data block is rechecked against its captured SHA256 checksum before
copying those same bytes into the response. HashMismatch/FileLengthMismatch on
source reload, or StageIntegrityMismatch on staged data, is a local integrity/storage
failure and remains fatal to the seeding session. Peer protocol/network failures
retain their separate isolation policy. Small reads, uploads or
cache misses can scan/hash up to64MiB. No throughput or CPU advantage is claimed.

Pure-v2 handshakes and current tracker/DHT discovery use SHA256 truncated to20bytes.
Hybrid seeders also accept and echo their declared SHA1 on the same port. BEP9 only publishes
the complete authenticated info dictionary, with full32byte verification and a
bounded per-peer response quota. The bitfield uses file-aligned piece indices;
each file can end in a short piece. Requests crossing its actual data end are
rejected rather than reading an alignment gap or the next file. Block responses
count uploaded payload bytes, excluding metadata/hash control traffic.

Hash requests21 receive authenticated leaf/intermediate/piece/upper proofs22, or
reject23 for unknown roots, invalid ranges or unavailable nodes. The service
bounds requests to64 per peer and512base hashes per response. Lower nodes are
computed from authenticated data. Legacy pieces use the small local cache and
streaming reader; larger pieces share the per-peer verified Stage with uploads.
Its captured block hashes feed an8192-node/262144-byte caller-owned proof tree;
no such tree is materialized on the256KiB worker stack. Hybrid SHA1 virtual
padding is authenticated when loading the Stage. Source corruption is detected
on reload, while hashes for a cached snapshot remain valid for that snapshot.
A disk/hash failure while constructing a proof prevents its response write. Exact bounds, independent
wire tests and remaining download-path limits are in [hash service](hash-service.md).
No full BEP52 conformity is claimed.

Tracker announcements use the existing seeder tier policy and shared peer ID,
key, bound port and uploaded counter. A seeder sends started, periodic and stopped;
it does not announce a new download completion. Stop is bounded and best effort.
Tracker failure leaves direct peer service available. DHT obtains tokens before
announcing the actual TCP port, with the truncated hash and read-only flag.
Private+DHT is rejected before admission/listening/discovery. This does not supply
complete private-torrent source-provenance enforcement or a full DHT routing node.

Each accepted connection retains its original absolute peer deadline through
metadata, cache loads, uploads and proof requests. Serving useful data does not
extend it. A64MiB operation can consume much of a short test connection budget;
a later request can consequently fail with Timeout before reaching its intended
corruption check. That check must use a fresh connection to isolate integrity
from expiry. No peer timeout was enlarged for the large-piece tests. The OS may
complete an individual filesystem operation after a deadline; checks surround
reads/scans and precede response publication.

Pause joins peer/listener/tracker/DHT tasks and retains slot-owned storage and
verified bits for reads. Resume closes the old storage after joining, revalidates
all data and binds again. remove/close release it. Two simultaneous client tests
and two-slot shutdown tests exercise cancellation while peers remain connected.
Read() still reauthenticates every touched piece; prioritize() retains the same
file-local sixteen-MiB lookahead contract. The server has no writable disk flush:
its source is read-only. Download completion still requires destination sync.

## Separate budgets

On the tested macOS aarch64/Zig0.17.0 target:

| Resource | Bound / structural reservation |
| --- | --- |
| Torrent input / file entries / path spans | 1MiB /64 /4096 |
| Native piece bytes / total piece indices | Up to64MiB on macOS/Linux /65536 |
| Active clients / bounded CLI accepted connections | 2 /1..128 |
| Persistent SDK accepted connections | limit0 reuses fixed slots; checked counter exhaustion fails |
| Server workspace | 3901440bytes, preallocated |
| Included per-client workspace | 1622912bytes |
| Metadata response quota | four times its BEP9 block count |
| Hash requests per connection | 64 |
| Native Engine including two slot unions/runtime | 29764800bytes; current structural reservation |

Each peer includes147968bytes of Stage workspace and a262144byte native proof
tree. The current server no longer fits inside the startup-node size: two peer
workspaces dominate that overlay. It fits the10087376byte slot union, and each
separate automatic-seeding scratch reserves3901448bytes. Four active seeding
clients across both Engine slots permit at most four retained Stage descriptors
and256MiB of temporary payload. Transient directory handles, filesystem metadata,
page cache and final files are separate. Browser transfers and legacy portable
helper admissions stay1MiB. Runtime remains16 warmed
workers with256KiB requested stacks and a32-slot/4096byte task pool. Saturation
uses existing explicit errors/deadline-bounded admission. Accepted peer count
cannot grow live resources beyond two. No runtime heap allocation was introduced.
These are structural bounds, not RSS/system-allocation traces or JS/browser
budgets. See [I/O audit](io-memory-audit.md).

## Verification and remaining scope

At the current large-piece checkpoint, 26 download/capture scenarios and 12 SDK
seeding/proof scenarios pass under Node and Bun with 4/16/64 MiB geometry, pure-v2
and hybrid. The seed fixture separates proof, cache and corruption phases across
fresh connections. Its explicit peer/client budget is three seconds at 4/16 MiB
and ten seconds at 64 MiB; production defaults are unchanged. An earlier
combined 64 MiB case reached that deadline before its final corruption scan could
finish; later measured 64 MiB phases took 2.6–2.9 seconds and left too little margin
under cohort load. The corrected case still requires HashMismatch, exact counters
and zero partial response, with the same cache eviction/reload operations.
These are correctness outcomes, not throughput/CPU/latency benchmarks or a claim
of complete large-piece interoperability. The suite uses complete metainfo and
SHA256-prefix wire identity. Separate libtorrent checks now cover large magnets,
hash-only seeding with BEP9/piece layers and forced hybrid SHA1 wire transfers;
see [reference interoperability](interoperability-v2.md).

Native unit tests cover bitfields/options, hostile requests, authenticated source
state, two concurrent TCP peers, BEP9 and persistent cancellation/live ownership.
CLI tests download complete metainfo and hash-only magnets from another Zig
process, including short nonfinal pieces, and reject corrupt sources before
listening. Bun/Node runners use independent Node TCP clients to verify metadata,
Merkle proofs, all payload bytes, two concurrent clients, quotas, invalid ranges,
malformed messages, wrong roots, corrupted/truncated storage, pause/resume,
capacity and closing two active slots. Separate local discovery fixtures cover
UDP/HTTP/HTTPS lifecycle and DHT token/announce behavior; HTTPS trust failure is
isolated without HTTP transmission.

The optional frozen libtorrent2.1.2.0 client starts with only the full info hash,
retrieves metadata/hashes and downloads from both CLI and native SDK seeders.
All three real files match independently generated expected bytes for72770byte
and171074byte datasets (32KiB and128KiB pieces). SDK upload counters match each
payload, both reference processes and CLI seeders exit cleanly, and SDK close
joins teardown. See [reproducible reference checks](interoperability-v2.md).

V2 upload during download now serves verified blocks/proofs on the active outbound
connection; see [download uploads](v2-download-upload.md). Hybrid simultaneous
dual-swarm discovery/announcements,
v2 multiple data peers/recovery, browser transfers, WebRTC and full Tofu
replacement remain open. No comparative performance result is inferred.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
