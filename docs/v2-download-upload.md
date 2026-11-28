# Verified uploads during native v2 downloads

The native v2 download worker now exchanges data in both directions on its
existing outbound connection. This applies to pure-v2 and consistent hybrid
catalogues, including btmh/dual/BTIH-resolved metadata, CLI fetch/resume and native
SDK start_v2/start. The default download path closes its connection at completion.
The separate opt-in [automatic seeding](native-auto-seeding.md) opens an incoming listener
after flush, on the same handle with retained storage and counters.

## Announcements and protocol state

After handshake, the first message is the MSB-first bitfield of pieces verified
from the existing resume scan. Unverified and spare bits are zero. A freshly
verified piece is written before its HAVE is sent. Failed SHA256 or hybrid SHA1
validation sends no HAVE. A complete offline resume still finishes without
opening a peer connection. Final completion remains after storage.sync.

Remote interest and our upload choke state are independent of the remote choke
on our download. An interested peer is unchoked while upload capacity remains.
Only valid ranges of locally verified pieces are served. V2 requests that are
choked, uninterested, unavailable or beyond the upload quota receive reject16.
A hybrid SHA1 fallback retains its negotiated identity: without Fast negotiation
it uses choke/ignore rather than emitting a v2/Fast reject16. No unsupported Fast
extension is advertised. Incoming data retains strict real-piece bounds; incoming
upload request/cancel ranges use the separate hybrid upload extent.

The official [BEP52 peer rules](https://www.bittorrent.org/beps/bep_0052.html)
require leaf hashes for announced pieces, including immediately after a serviced
chunk request. The same connection now supplies these through the
[hash service](hash-service.md). Its generic reader can provide either whole
bytes or streamed leaf hashes. A streamed callback reports the exact real leaf
count; the service checks count, zero padding and reconstructed root itself.
It can use metadata-only upper siblings even when their data is not available.
A request requiring unavailable lower data receives reject23, without a partial
response. Private torrents retain their existing discovery/PEX admission policy.

## Storage and memory

The current download piece can contain out-of-order blocks. Small pieces retain
the1MiB RAM fast path; larger native pieces receive into a separate anonymous
Stage, up to64MiB on macOS/Linux. Uploads and lower proof reads scan already
verified destination data, not that unfinished Stage. The old v2_verified helpers
retain their128-node tree and1MiB admission. Native read_block_native and
read_hashes_native delegate to v2_piece scans with caller16KiB scratch; the hash
service uses a separate8192-node caller-owned proof workspace. The scan captures
requested bytes from the same chunks that authenticate SHA256 and hybrid SHA1
with virtual zeros. There is no reread between authentication and transmission.
Disk mutation or truncation fails before a payload is written. Outputs/leaf arrays
are invalidated on failure, with bounded clearing and explicit alias rejection.

Pure-v2 file alignment gaps are rejected. A hybrid can serve its declared v1
padding with generated zeros after authenticating its real piece; no padding file
is created. Short files use their own Merkle height, and short final blocks hash
only their real bytes. File-local hashes map through the same packed storage
layout as download, resume and verified reads.

The block output borrows the existing outgoing frame after its13byte header;
manual header encoding avoids overlapping-copy assumptions. Hash replies use that
same frame at a different time. Native scans borrow16KiB of the existing RAM
piece buffer and fixed digest state; that buffer is not receiving the large
unfinished piece. The v2 workspace grows by147968bytes for Stage and262144bytes
for the native proof tree, to1512944bytes. Current Engine is29764800bytes, complete
v2 magnet9043024bytes and hybrid hydration3668128bytes. The legacy helpers retain
their4104-byte local tree; native proofs never place262144bytes on a worker stack.
There is no second large RAM piece buffer, new runtime heap allocation, thread
or persistent upload queue. Worker stack and task-pool capacities stay unchanged;
JS/kernel/binding allocations remain separate budgets. These are structural
capacities, not RSS or measured performance gains.

The worker serves one upload synchronously before reading the next frame.
A connection allows64costly block reads; later requests are refused without
aborting our download. Cancellation can arrive after a block was already served;
there is no deferred upload queue to retain. Hash requests keep their separate
64request/512hash bounds. The global deadline/cancellation is checked between
scan blocks and before/after verification, using existing positional IO behavior.
This is not a hard deadline on an uninterruptible filesystem operation.

Each native upload may scan/hash up to64MiB plus bounded metadata validation;
repeated requests repeat verification. Even a one-byte upload or Engine read can
incur that full scan. Legacy helper admissions remain1MiB, browser transfers stay
1MiB, and metadata/source/layer buffers are unchanged. One v2 download Stage per
slot gives at most two retained Stage descriptors/128MiB of temporary payload
across two slots; upload/proof scans introduce no additional Stage files. Global,
useful-progress and pending-request deadlines still bound download connections;
seeder connections use their original absolute per-peer deadline. This favors integrity and fixed memory, and is not a measured
CPU or throughput improvement. Uploaded counters include actual data payload and
hybrid virtual zeros, excluding bitfield/HAVE/hash control traffic. Received and
verified byte counters keep their separate existing meaning.

## Verification and remaining work

Independent Node peers provide a piece, observe its HAVE, send a block of the next
piece and request an upload of the first. They verify exact bytes, then leaf
proofs and the final files, proving the partial download buffer survives. Both
pure-v2 and hybrid cases cover fresh/resumed bitfields, unavailable data/hash
rejections, interest/choke/cancel, gaps/overflow/padding, mutation after HAVE and
correct SHA256 with wrong hybrid SHA1. Counters are checked under Bun and Node.
An additional TCP exhaustion case performs64successful one-byte uploads, checks
exact rejects for the65th and66th after an interest toggle, then completes our
download and verifies uploaded_bytes64. Zig subprocess integration exercises the
same real CLI contract and independent
peer; module tests cover output capture, quotas, legacy refusals and deadlines.

This remains a single outbound data-peer worker. Broader swarm scheduling,
connection replacement/recovery, dynamic file exclusion/priority classes,
full dual-swarm announcement, browser
transport and complete Tofu integration remain open. No full BEP52 conformance
or benchmark advantage is claimed.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
