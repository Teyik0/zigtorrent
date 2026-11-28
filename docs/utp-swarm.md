# uTP through the existing native swarm

The public Zig `swarm.transfer` API accepts `transport = .utp`; its default remains
`.tcp`. This uses the same two-worker scheduler, availability observations, request
windows, piece verification, storage, upload cache, `Live` ranges and progress
publication. It is a working transfer path, not a wrapper around the single-peer
CLI downloader. The [TypeScript v1 magnet path](native-utp-download.md) now propagates this choice
through authenticated metadata and data. Persistent incoming SDK seeding and
Native v2/hybrid SDK paths now also support uTP through their authenticated
[metadata/layer/data integration](native-v2-utp.md).

Each peer reserves a uTP workspace during startup. A local tagged connection owns
its TCP socket or uTP stream for the entire worker, and the common channel borrows
that stable value. There are no newly allocated per-packet or per-request objects.
The structural capacity cost is published in [the audit](io-runtime-audit.json).
It is not a peak-RSS measurement or a throughput advantage. On macOS ARM64,
241984 bytes per worker add483968 bytes per swarm and967936 bytes to the two-slot
Engine. The Engine reserves31130432 bytes with TCP default or explicit v1 uTP in the SDK.
The Stream value is456 bytes; the additional operation-deadline field costs16
bytes. Binding/JS/result buffers, worker stacks and OS queues remain separate.

## Deadlines and partial reads

`utp.Stream.connect` retains its original CLI admission and timeout limits. The
additional optional `connection_finish_us` permits a longer, explicit connection
lifetime, while the initial connection attempt is still bounded by
`timeout_ms <= 60000` and the supplied operation deadline. Existing CLI calls keep
their original lifetime. Every operation is capped by the connection lifetime.

A common `Channel.read_some(bytes, timeout)` returns a received prefix, zero at
EOF, or an explicit error. The swarm retains its incremental frame receiver and
25ms polling turns. An expired polling operation leaves buffered bytes, sequence
numbers, congestion state and prepared outgoing datagrams available for the next
operation. For partial reads, a terminal retransmission failure is `ConnectionTimedOut`, distinct
from recoverable operation `Timeout`. Exact reads retain partial-frame diagnostics.

Bytes copied to the caller are returned before attempting another ACK send; an
ACK timeout therefore cannot hide an already-consumed prefix. A prepared packet
survives a failed send and is flushed before the next mutation of the connection.
The transport continues to acknowledge, retransmit and enforce receive capacity;
application polling is not a fresh connection or an acknowledgement of unseen data.

Shared channel setters update TCP and uTP deadlines and idle limits. Waiting for
another worker's piece lease also updates the channel's configured deadline.
Otherwise a stale earlier deadline could cause a wait loop to expire immediately.
Cancellation cleanup attempts pending CANCEL frames and uTP FIN under one absolute
25ms bound, reserving5ms for RESET when FIN cannot complete and joins all workers before final storage synchronization. This is
best-effort wire teardown, without a promise of a complete FIN handshake during
pause or cancellation. The CLI's separately tested close grace remains unchanged.

## Discovery boundary

This first swarm choice forces one transport; it does not silently fall back to
TCP. Native uTP accepts IPv4 and unscoped IPv6; see [IPv6 uTP](native-ipv6-utp.md). Initial candidates may be tried without
PEX flags. PEX-derived contacts need the uTP support bit, and incompatible
candidates are consumed without creating sockets or counting peer failures.
Incoming PEX validation, source quotas and bounded candidate storage are retained.
An empty compatible candidate set reports `NoPeers`.

Outgoing PEX describes only successfully connected peers and marks uTP support
with bit0x04 alongside the existing outgoing/reachable bit0x10, according to
[official BEP11](https://www.bittorrent.org/beps/bep_0011.html).
TCP publication retains its prior flags. Protocol/remote reset failures may release
one worker's lease for another; local disk, integrity, capacity and clock errors
are not made retryable by the transport addition.

## Actual verification

`zig build test-utp-swarm-network -j1` runs six real UDP scenarios, also reached by
`zig build test` and `zig build test-integration`:

- Two complementary peers supply different pieces. A final file-sync gate proves
  that the job remains unfinished and progress remains `flushing` until released.
- A healthy connected peer reclaims a corrupt peer's piece lease and exact output
  bytes are checked.
- A requested tail range is fetched first and read through verified `Live` storage
  while the first piece remains gated. Cancellation joins work; resume revalidates
  the tail and requests only the missing first piece.
- Multi-file selection requests only the selected file's piece and creates no
  storage for the excluded file. Excluded ranges return `FileNotSelected`.
- A native CLI uTP seeder supplies a staged4MiB piece and its short tail, with exact
  bytes and progress checked.
- A real transfer whose final fileSync returns `NoSpaceLeft` cannot publish
  `completed`, despite all payload bytes being present.

Controlled peers encode BitTorrent frames independently in the test harness.
Their successful-path teardown is explicitly joined and unexpected assertion or
protocol errors fail the scenario. The large-piece case reuses the native CLI;
it is not an independent libtorrent swarm comparison. Existing optional uTP
reference cases are documented in [the transport scope](utp.md).

The new tests have a separate build module. Importing the production library into
the older independent CLI test module would give its certificate fixtures two
module owners. Keeping separate roots preserves that suite and avoids exporting
production test fixtures. `test-integration-build` compiles both roots.

Global regression logs, exact budgets and frozen source identities are recorded
in [progress](progress.md). Native v2/hybrid uTP data transfers,
automatic transport choice, IPv6 and WAN congestion
fairness remain unverified or unimplemented. No complete BEP29 compliance, Tofu
readiness or performance gain is claimed.


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](native-v2-utp.md). Earlier checkpoint counts are historical.
