# Bounded v2 metadata and Merkle hash exchange

Sources read for this milestone are official [BEP52](https://www.bittorrent.org/beps/bep_0052.html),
[BEP9](https://www.bittorrent.org/beps/bep_0009.html), and the official
[libtorrent v2.0.11 peer implementation](https://github.com/arvidn/libtorrent/blob/v2.0.11/src/peer_connection.cpp)
and [Merkle implementation](https://github.com/arvidn/libtorrent/blob/v2.0.11/src/merkle.cpp).
No implementation source was copied and no production dependency was added.

## Acquiring raw info

```sh
zig build -j1
zig-out/bin/zigtorrent metadata-v2 FULL_64_HEX_INFOHASH 127.0.0.1:6881 new-info.bencode 30000
```

`metadata.fetch_v2` shares the v1 BEP9 implementation and preallocated workspace.
The handshake uses the20-byte prefix, but acceptance requires all32 SHA256 bytes
of the raw dictionary. In particular a mismatch in the last12bytes cannot pass
merely because the peer handshake matched. Verification precedes canonical
Bencode/schema acceptance and output creation. The CLI creates exclusively,
writes raw info and syncs before reporting success; preexisting output survives.
Limits remain1MiB,16KiB blocks, one outstanding request,4096 frames and a single
shared exchange deadline (CLI1..60000ms). Directional extension IDs and negotiated sizes
retain the existing checks. Wrong data, refusal, stalls and invalid v2 schema fail.

`metainfo_v2.parse_info` borrows the info dictionary itself, preserving exact hash
bytes and source spans. It validates the pure-v2 schema, names, flat file tree,
private flag and capacities. It does not create piece layers that were not sent:
large-file transfer layout validation still rejects the absent layers. The output
above is raw info, not a complete .torrent file or a working v2 magnet downloader.
The [direct v2 magnet path](v2-magnets.md) now separately acquires those layers,
verifies every proof and reconstructs complete metainfo for the native transfer.

## Hash frames and verification

`peer/hash.zig` encodes/decodes request21, hashes22 and reject23. The53-byte
header includes the length prefix, ID,32byte root and four big-endian u32 fields.
Hash payloads borrow the frame; callers must finish using them before reusing it.
A request identifies a root, base layer, aligned index, power-of-two length and
proof depth. The codec separates syntactic validation from the local512-hash
response limit, so an incoming larger request can receive a bounded rejection.
The mathematical endpoint2^32 is checked with u64 arithmetic rather than overflow.

The response count is length + max(0, proof_layers - (log2(length)-1)). Requested
base hashes are followed by the required sibling hashes toward the root. File
bounds and the expected root are checked separately. `verify` requires enough
proof to reconstruct that root, checks zero-subtree padding and rejects unknown
roots, malformed counts, incomplete proofs and altered hashes. Its base reduction
uses10fixed hashes (320bytes), without recursion or allocation. Encoding supports
in-place and overlapping payloads before header publication.

## Actual network service and resource policy

The native v2 downloader now serves the authenticated piece layer contained in
its complete metainfo, even while choked. Leaf service is available from that
layer when piece size is16KiB; other leaf layers and missing roots are rejected.
No data upload or availability is advertised, so this is not a complete seed.
The service uses iterative indexed subtree folding and correct zero hashes at the
piece height, including short final pieces and virtual padding beyond real pieces.

| Resource | Bound |
| --- | ---: |
| Base hashes in generated response | 512 |
| Generic proof-depth field | 50 |
| Maximum generated frame | 18037bytes |
| Service subtree stack | 17hashes /544bytes |
| Native transfer piece catalogue | 65536pieces,64files |
| Hash requests per data connection, including rejections | 64 |
| Transfer frame budget | 8388608 control slack + selected16KiB block count; at most276824064 |
| V2 download workspace | 1512944bytes, including native Stage/proof state |
| Native proof workspace, caller-owned | 8192hashes /262144bytes; no large stack-local cache |
| Whole native Engine structure | 29764800bytes; resolver fits existing workspace union |

Native respond_native_with_reader accepts pieces up to64MiB and requires the
caller-owned tree; the old respond/respond_with_reader admissions and128-node
stack cache stay1MiB. Reader scans use caller16KiB scratch. A512-hash request
below piece height may touch256pieces, up to16GiB of nominal source data at
64MiB per piece; per-chunk deadline/cancellation checks bound its execution.
This is a structural work bound, not a measured throughput improvement.

The65th hash request closes with TooManyPackets. The512 limit is local resource
policy, not a BEP52 MUST: syntactically valid larger requests receive23 with their
original identity in53bytes. Unsupported layers and out-of-tree ranges also get23;
malformed frames close explicitly. Requests share the existing operation deadline;
CPU work is bounded by the piece catalogue. Hash control bytes do not inflate the
received/uploaded data-payload counters. No browser or kernel allocation claim is
made from these native structure bounds.

Independent Node crypto fixtures check exact hashes/proofs for a nonzero range,
padded sibling and piece-layer-only request, as well as unknown/oversized requests
and quota exhaustion. The flood fixture withholds data to isolate the quota;
otherwise early closure can leave unrelated payload writes pending in the peer.
Bun/Node SDK runners also check a real piece-layer reply and retain exact data
counters. Zig integration tests cover raw metadata success, tail-hash mismatch,
corruption, refusal, timeout, invalid schema and exclusive output preservation.
Wire tests include independent vectors, overlap, all truncated prefixes, extreme
indices, invalid padding and bounded hostile/fuzz input. The old private
reject-only helper/tests were replaced by the shared codec and service tests.

Direct network hash acquisition and reconstruction of external layers now work
through the v2 resolver. Bounded v2 discovery, seeding and consistent hybrids
through the v2 transport have since been added. Still absent: full leaf service,
hybrid v1-swarm transport and browser transfers. No full BEP52/BEP9 compliance or throughput gain
is inferred from this milestone.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
