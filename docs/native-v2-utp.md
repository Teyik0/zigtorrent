# Native v2 and hybrid uTP

The native SDK accepts `transport: "utp"` on `start`, `start_v2` and `start_seed`.
The [CLI transport suffix](cli-transports.md) exposes the same native transport
for v2/hybrid transfer, metadata, magnets and seeding. TCP remains the default. This path uses IPv4 or unscoped IPv6 UDP throughout: metadata, authenticated
Merkle layers, data, hash replies and incoming seeding. It does not require a TCP
metadata connection. Magnets support pure btmh, dual topics and BTIH-only hybrids;
retained catalogues and automatic seeding preserve the selected transport.

```ts
await engine.start({ magnet, output_path, transport: "utp" });
await engine.start_v2({ torrent, peer_address, output_path, transport: "utp" });
await engine.start_seed({ torrent, source_path, transport: "utp" });
```

`seed_after_download: {}` retains verified storage after final flush and starts
the same transport's seeder. Pause/resume of that service revalidates its storage.
A completed ordinary download is reopened with a new handle and
`resume_existing: true`; `resume(handle)` still requires a paused handle.

Metadata and layers borrow the data workspace's preallocated241984-byte transport
storage during their separate phases. Borrowed pointers never refer to a copied
established Stream. Overlapping source/node/hash/frame/output and transport buffers
are rejected before socket access. Hash-layer replies remain correlated with
requests and authenticated before publication. Hybrid data retains both SHA1 and
SHA256 verification, including virtual padding.

Pure v2 connections use the truncated SHA256 identity. Hybrid fallback may retry
a SHA1 identity and advertise an optional upgrade, accepting the known SHA256
identity in response. This does not turn the upgrade bit into a universal
requirement for all v2 handshakes. Existing metadata advertisement is retained;
ordinary layer/data handshake bytes remain compatible with prior TCP behavior.
See the official [BEP52 protocol and upgrade path](https://www.bittorrent.org/beps/bep_0052.html).
No complete BEP52 conformance is claimed.

The common seed server retains two accepted peers, private metadata/hash/Stage
state and one UDP port. Operations renew bounded timeouts, while finite services
retain their global deadline. Cancellation joins accept/client work before closing
the dispatcher or reusing memory. Storage/hash/resource failures remain fatal;
malformed or disconnected peers are isolated in persistent mode.

Rapid three-phase connections exposed an admission issue when both accepted
streams were finishing. The dispatcher now has a separate queue of TWO initial
SYNs, in addition to TWO accepted endpoints and TWO closing ACK records. It admits
the oldest waiting SYN when capacity becomes available, without requiring another
SYN. Duplicates do not extend the3second admission age. The queue does not evict
live peers; full/expired admissions are dropped with bounded counters. A service
with both peers occupied for longer than that age can still reject or time out
new callers. RTO, congestion, peer timeouts, closing grace and worker/stack counts
were not increased. `Mux.Snapshot.active` counts accepted endpoints;
`pending` counts the separate SYN queue. This internal snapshot differs from the
older combined pending/active representation; SDK counters retain their meaning.

Seeders opt into `close_on_eof`; ordinary streams retain half-close behavior.
After the application reads EOF, the seeder waits for its outstanding data to be
acknowledged, then sends its FIN carrying the final ACK of the remote FIN. Until
then, other packets acknowledge only the preceding sequence number. This avoids
letting a remote peer discard the connection before receiving our FIN. The
[pinned libtorrent implementation](https://github.com/arvidn/libtorrent/blob/v2.1.2/src/utp_stream.cpp#L3179)
can discard a detached connection once its own FIN is acknowledged. The issue was
reproduced with two independent clients receiving exact4MiB payloads while the
server subsequently timed out at closure. No transfer timeout was increased.
Deterministic tests cover pending data, lost FIN, retransmission, zero window,
prepared-packet immutability and the unchanged default half-close policy.

Direct v2 ZTE1 opcodes15/17 keep their header lengths and use bit0 for resume,
bit1 for explicit selection and bit2(value4) for uTP. Only mask7 is accepted;
selection bit63, empty selection and all combinations are tested. Magnet and seed
commands keep their existing transport bit1. Codecs read transport once, including
getters and Proxies, instead of silently encoding TCP.

Measured macOS ARM64 reservations, Zig0.17.0:

| Reservation | Bytes |
| --- | ---: |
| Engine, both slots and runtime | 31,130,432 |
| V2 download, including transport | 1,754,928 |
| V2 magnet | 9,285,008 |
| V2 seeding | 4,584,280 |
| V1 seeding | 4,058,968 |
| Shared UDP dispatcher | 198,872 |
| Separate two-SYN storage, included above | 3,104 |

The Engine increases1,056,768bytes from the preceding checkpoint. The dispatcher
increases3,080bytes; old fields and alignment account for the difference from
its3104-byte new queue. Source startup nodes and runtime peers remain overlaid.
The main slot union is still dominated by the v1 magnet workspace. Binding/JS
heap, transport/kernel buffers and browser-internal allocations are separate.
The allocation audit's TCP32 workload reports64balanced pool acquisitions/releases,
peak16held and no outstanding or denied buffers. It is not a universal uTP RSS
measurement or a comparative performance result.

Verification commands:

```sh
zig build test-v2-utp-sdk-network -j1
zig build test-v2-utp-sdk-reference -Dutp-reference=PATH -j1
zig build test-utp-concurrent-network -j1
zig build test-utp-multiplexer --fuzz=10000 --seed=0 -j1
```

The SDK target runs Bun then Node against a UDP-only native seeder: direct/pure/
dual/BTIH routes, real metadata/layers/data, exact files, selection including none,
verified reads, offline reopening, automatic seeding and offline service resume.
A second script checks4MiB and64MiB Stage for pure and hybrid torrents, complete
content in16KiB JS buffers, prioritization admission, verified reads and reopening
with no source available. It does not assert priority order or partial-piece
playback latency.

The optional independent reference is libtorrent2.1.2.0 with incoming/outgoing TCP
disabled. Both runtimes pass twelve aggregate transfers: SDK magnets from the
reference and reference clients from the SDK. Each actual fixture has72770bytes.
The hybrid reference client also receives16383bytes of virtual padding on wire
(89153total); file content remains exactly72770bytes. Graceful uTP drain and
counters are checked. The original reference source/binary is unchanged.

Focused native tests pass Debug/ReleaseSafe: download29/29, resolution60/60 and
seeding25/25. They cover corrupt identities/layers/data, alias buffers, simultaneous
hybrid namespaces, a fragmented128-leaf proof,4MiB Stage, idle isolation and cleanup.
Admission tests pass19/19 in both modes. The true root fuzz target passes21/21,
10482executions with420unique;309/30794instrumented binary points(1.00%) is not
module line coverage. The first value-based scan exceeded a256KiB worker stack;
it now borrows the endpoint array instead of copying it. No stack increase masks
that error. Current full regression/build results are recorded in
[the progress journal](progress.md).

On the final passive-FIN sources, unit/install/SDK builds pass1107/1107tests in
both Debug and ReleaseSafe. Default tests plus the complete SDK and three optional
reference targets pass90/90steps,372/373fresh Zig tests with one known macOS
cross-IP skip; the1107same-source unit cases are cached in that combined graph.
The final Safe network graph passes43/43steps,32/32Zig tests and14SDK runner
invocations. Type checking and lint pass. The repeated allocation audit reports
the same structure sizes above; the new closure flags fit existing padding.

The subsequent [IPv6 uTP checkpoint](native-ipv6-utp.md) extends these native paths.

Limitations: automatic TCP/uTP choice, native WebRTC/WS(S), full v2
multi-peer swarming and other gaps in the [matrix](bep-matrix.md) remain. Verified
reads still authenticate complete touched pieces; these tests do not measure time
to partial-piece playback or prove physical-disk crash durability. Browser
networking and the externally owned Bun FFI backend are unchanged. This milestone
is not complete Tofu replacement readiness and claims no performance gain.
