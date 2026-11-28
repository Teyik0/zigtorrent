# Source organization

The entry points remain in `src/main.zig` (CLI), `src/root.zig` (public API
and test discovery), and `src/wasm.zig` (WASM compilation entry point).
Bencode remains in `src/bencode.zig`, in accordance with the repository guide; an
additional folder for this single codec would not yet improve navigation.

| Folder | Responsibility |
| --- | --- |
| `src/torrent/` | Metainfo, magnet URI parsing, piece integrity/assembly and bounded priority picking |
| `src/peer/` | Handshake, wire messages, peer state, shared portable download machine, verified metadata service, PEX codec and pure publication state |
| `src/dht/` | Bounded KRPC codec, indexed lookup candidates, token-based seed announcements and a separate incoming service with flat token store/quotas, verified routing buckets and correlated probe/refresh state |
| `src/tracker/` | HTTP/UDP codecs, URL validation, UDP client, URLData and bounded WebTorrent JSON/signaling |
| `src/storage/` | Confined single/multi-file positional storage and piece revalidation for resume |
| `src/session/` | Download orchestration, fallback, seeding, verified metadata retrieval, bounded discovery, indexed PEX admission, observed availability and verified download-upload cache, magnet resolution, atomic progress, verified streaming state, portable browser download/seeding and native engine lifecycle |
| `src/cli/` | Command-specific argument handling and output |
| `src/net/` | TCP, endpoint validation, bounded DNS and deadline/cancellation handling; `utp/` contains bounded packet, congestion, reliable connection and UDP stream modules |
| `src/io/` | Fixed pool and I/O backend initialization |
| `src/crypto/` | Bounded DER/PEM, certificate and chain validation, server identity and signature verification |
| `src/tls/` | Restricted TLS1.3 key schedule, records, handshake and native transport |
| `src/bindings/` | Metadata ABI, bounded engine command ABI, shared C ABI/leases, bounded asynchronous Node-API transport for Bun/Node, and WASM exports |

Files are grouped by their actual function. This organization adds no
object hierarchy or runtime layers. Relative imports have been fixed, and the names
exposed by root.zig are preserved: Zig consumers
do not have to migrate their calls because of the reorganization.

Native automatic seeding connects `session/engine.zig`, magnet orchestration and
the existing v1/v2 seeders through retained storage and a separate seed workspace per slot.
`session/auto_seed.zig` owns the flat aligned scratch and common options;
`session/auto_seed_v2.zig` shares v2/hybrid handoff and offline resume across source routes.
`tracker/tiers.zig` borrows the original magnet's tracker catalogue and
`tracker/announcer.zig` preserves its payload counters. The SDK's `auto_seed_codec.ts`
and `v2_auto_seed_codec.ts` add bounded commands without changing legacy encodings. See
[native automatic seeding](native-auto-seeding.md) for lifetimes and memory costs.

`session/transfer_deadline.zig` is a pure clock-arithmetic module shared by native source
drivers. Its isolated `test-transfer-deadline` target avoids compiling unrelated engine
tests for a focused fuzz run; the same tests are also imported by root.zig.

`storage/piece_stage.zig` provides bounded anonymous-file staging and authenticated
block capture for large native v1 pieces. `storage/verified_piece.zig` performs
incremental source verification and same-scan range capture. `session/staged_download.zig`
shares their request/deadline orchestration across direct TCP/uTP and swarm workers.
See [native large pieces](native-large-pieces.md) for capacity and platform limits.

The targeted build tests use root.zig with a filter to keep a common
module root for imports across folders. Tests stay next to the
code. The root WASM entry point forces the inclusion of the bindings/wasm.zig exports.

TigerBeetle is a concrete reference already studied in the architecture audit.
The Yuku reference was later identified as yuku-toolchain/yuku. Its indexed AST
and module separation were examined in `docs/yuku-architecture-audit.md`; its
dynamic arena growth and recursive traversal are not adopted. The paths in the
matrix and tracking have been updated.

The SDK keeps implementation in `sdk/src/`, runtime adapters in its `bun/`,
`node/` and `wasm/` subdirectories. Runtime types come from the authorized SDK
development type package; no production dependency is introduced.
Public declarations live independently in `sdk/types/`. Packaging scripts,
tests (including the isolated consumer), and examples live in `sdk/scripts/`,
`sdk/tests/`, and `sdk/examples/`. Generated ESM bundles live in `sdk/dist/`;
native addon and WASM binaries live in `sdk/native/`. Bun loads the original
TypeScript sources through conditional exports.

The independent integration runner lives in `tests/integration.zig` with bounded
process/network helpers and scenario groups in `tests/integration/`. It launches
the CLI supplied by the build graph without importing production protocol codecs.
`zig build test-unit` runs unit/native ABI tests, `zig build test-integration` runs
real process/socket/filesystem tests, and `zig build test` runs both. CI invokes
the separate targets to avoid executing the integration suite twice. Python is
not required by the Zig test workflow.

`torrent/selection.zig` maps bounded select-only URI indices to a wanted-piece
bitmap. `storage/files.zig` retains excluded crossing bytes in a sparse sidecar;
`session/stream.zig` guards excluded reads and priorities. See
[file selection](file-selection.md) for ownership and persistence contracts.

`crypto/` separates strict DER reading, certificate profile parsing, HTTPS server
identity matching and ordered chain policy. `crypto/testing/` generates genuinely
signed deterministic fixtures; `cli/certificate.zig` provides offline verification.
The native tracker transport uses the restricted explicit-trust TLS profile documented in
[TLS client](tls-client.md).

`session/browser_download.zig` combines bounded framing, the shared peer download machine
and acknowledged output/storage actions without importing native I/O. `bindings/browser.zig`
exposes that state machine to WASM. The SDK's `wasm/browser_*.ts` files supply browser
DataChannel I/O, bounded queues, storage acknowledgement and typed results. Protocol parsing
and integrity stay in Zig. See [browser download](browser-download.md) for its narrower scope.


`tracker/json.zig` provides an iterative fixed-capacity JSON tokenizer for untrusted
WebTorrent tracker messages. `tracker/websocket.zig` supplies the signal codec and
`bindings/browser_tracker.zig` its separate bounded WASM workspace. The SDK's tracker
codec/transport/options and webtorrent_download factory keep signaling in Zig while
using native browser WebSocket/RTC calls. These modules add no production dependency.
See [WebTorrent signaling](webtorrent-signaling.md) for the real official-reference tests
and the deliberately limited one-offer browser path.


`peer/metadata_machine.zig` makes BEP9 request/assembly state portable, while
`peer/framer.zig` bounds framing before a catalogue exists. `session/browser_metadata.zig`
retains early peer availability/choke state for the metadata-to-data transition.
The browser bindings parse URI identity with the existing Zig magnet parser and publish
only authenticated catalogues; SDK webtorrent_magnet/browser_storage coordinate asynchronous
store preparation. See [browser magnets](browser-magnets.md).


`session/browser_seed.zig` supplies a portable read-only v1 seeder with startup verification,
a SHA1-verified one-piece cache, acknowledged reads/output and bounded request/framing state.
It reuses `peer/metadata_service.zig`; `bindings/browser_seed.zig` exposes a separate bounded
WASM workspace and EOF drain feed. The SDK's `wasm/browser_seed_{abi,driver,options,types}.ts`
manage borrowed asynchronous reads and lifecycle; `responder_{codec,transport,types}.ts`
and `webtorrent_seed.ts` add the passive one-offer tracker role. Protocol JSON and identity
checks stay in the shared Zig tracker modules. The seed driver drains queued ingress through
Zig before validating EOF, including when a source read is pending.

The real inverse interoperability harness is
`sdk/tests/browser_webtorrent_seed_{network,page}.ts`: a pinned external WebTorrent client
downloads a BTIH magnet into a bounded test store, through the pinned official tracker.
Reference packages remain external test inputs and are not production dependencies. See
[browser seeding](browser-seeding.md) for the exact API, budgets, EOF policy and four scenarios.

`session/utp_download.zig` and `session/utp_seed.zig` reuse the verified v1 transfer and
seed handlers through the optional uTP channel. `cli/utp.zig` supplies explicit IPv4
commands. `test-utp` isolates portable machine tests/fuzzing; `test-utp-cli` also runs in
the default integration suite, and `test-utp-network` adds an explicit independent
uTP-only reference. See [uTP scope and reproduction](utp.md).

DHT routing persistence: `src/dht/routing_cache.zig` owns the bounded ZDR1 codec;
`src/dht/routing_store.zig` owns locking, bounded buffers and atomic checkpoint I/O.
The existing service feeds cached hints through its ordinary verification queue.
See [routing cache](dht-routing-cache.md) for platform and durability limits.

Native DHT ownership: `src/dht/listener.zig` owns the fixed listener/runtime task;
`server_state.zig` owns mutex-protected status/readiness. `session/engine.zig`
joins transfers, listener and cache before runtime shutdown. The bounded ZTD1
codec is `src/bindings/dht_listener.zig`; the shared TypeScript facade and
`dht_listener_codec.ts` expose it without backend-specific network code.

Shared-port uTP: `net/utp/multiplexer.zig` owns two flat endpoint queues and UDP
dispatch; `stream.zig` borrows/release-checks those handles.
`session/utp_seed.zig` owns two peer/transport workspaces and joins their jobs
before stopping dispatch and closing positional read-only storage.


`net/tcp.zig` retains the shared framed/raw `Channel`, now including checked
partial reads, deadline and idle setters for TCP/uTP. `net/utp/stream.zig` separates
operation expiry from hard connection lifetime. `session/swarm.zig` owns a stable
concrete transport value per worker and reuses the same scheduler/Live/Stage path;
it does not delegate to a separate CLI download implementation. The dedicated
`tests/integration/utp_swarm.zig` root shares the production module without adding
a second owner for the older CLI suite's certificate fixtures.


The v1 magnet path now passes a typed transport through `session/engine.zig`,
`bindings/engine.zig` and common SDK codecs. `session/metadata.zig` borrows the
first swarm transport workspace only during metadata resolution, then closes it
before data reuse. The uTP multiplexer owns two small final-ACK records separately
from its two large endpoint queues. `native-utp-download.md` documents explicit
format/platform refusals, version-negotiation authentication and executable SDK
interop targets. The reserved Bun dispatch and Node-API async bridge remain owned
by the external author.


Persistent incoming v1 uTP uses the existing seed/seed_server machine, with a
small tagged accepted connection and one shared dispatcher in the startup/peer
overlay. Operation deadlines are renewed separately from optional finite service
lifetimes. V2 keeps TCP while sharing the corrected timeout behavior. The common
SDK codecs expose transport bits for seed and automatic-seed commands; the
reserved Bun/Node-async implementations are unchanged. Real tests live in
sdk/tests/utp_seed_network.ts, with tracker/DHT helpers reused rather than cloned.


Native v2/hybrid uTP keeps its data connection at a stable Established address
in v2_download, with one fixed transport workspace borrowed by metadata and
v2_layers through v2_resolve before transfer begins. v2_seed uses the common
seed_server and overlays startup nodes against peers/transports/Mux. Engine and
common SDK codecs retain transport through catalogue and automatic-seeding resume.
Direct v2 ABI flags allocate value4 to transport without changing selection's2.
The separate two-SYN admission queue in net/utp/multiplexer prevents close-grace
workers from losing a pending handshake; the two accepted endpoints and final-ACK
records remain bounded independently. The new SDK network/reference/large-piece
scripts share v2_utp_fixture rather than duplicating fixture lifecycle handling.

The later explicit CLI transport parser is src/cli/transport.zig. It returns a
borrowed argv subslice before runtime setup and leaves command handlers responsible
for their unchanged positional contracts. CLI integrations are in
tests/integration/utp_v2_cli.zig, default integration plus test-utp-v2-cli-network.
See cli-transports.md for supported suffixes and platform limits.

Native IPv6 uTP shares src/net/utp/address.zig for remote/listener admission
and family matching. It adds no workspace arrays. The new CLI process tests are
in tests/integration/utp_ipv6.zig; sdk/tests/utp_ipv6.ts and its fixture cover
Bun/Node and optional explicit seed6/download6 reference modes. See
native-ipv6-utp.md for scope policy, one-family sockets and measured budgets.
