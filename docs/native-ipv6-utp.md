# Native IPv6 uTP

Native uTP accepts IPv4 and unscoped IPv6 unicast addresses through the existing
SDK and CLI APIs. TCP remains the default. No automatic TCP/uTP choice, Happy Eyeballs racing or dual-stack
listener is added; existing sequential source fallback remains available. Literal, tracker and DHT peers use the selected uTP transport
for metadata, authenticated layers, data and seeding.

```ts
await engine.start_seed({ torrent, source_path, listen_address: "[::1]:0", transport: "utp" });
await engine.start_v2({ torrent, output_path, peer_address: "[::1]:6881", transport: "utp" });
const magnet = `magnet:?xt=urn:btih:${hash}&x.pe=${encodeURIComponent("[::1]:6881")}`;
await engine.start({ magnet, output_path, transport: "utp" });
```

```sh
zig-out/bin/zigtorrent seed-v2 data.torrent '[::1]:6881' source 30000 3 --transport=utp
zig-out/bin/zigtorrent fetch-v2 data.torrent '[::1]:6881' output 30000 --transport=utp
```

Remote peers require a nonzero port and a unicast, non-unspecified address.
Listeners allow port0 and wildcard `::`, but IPv6 sockets explicitly enable
IPv6-only mode. A wildcard IPv6 listener does not imply IPv4 service. The shared
router keys retain family, address, port and connection ID; datagrams from another
socket family cannot enter the bound dispatcher's queue.

The common `src/net/utp/address.zig` rejects multicast, mapped IPv4-in-IPv6,
scoped and link-local endpoints explicitly. Use an IPv4 literal to address an
IPv4 peer. Scoped addresses are not silently stripped: Zig0.17's Ip6Address.eql
compares bytes/port but not interface index, and accepting scopes without extending
that identity would alias distinct endpoints. Real loopback tests and pure address
models cover the chosen policy; global/ULA routing on a WAN has not been measured.

Discovery no longer drops IPv6 candidates solely because uTP is selected. PEX's
uTP support flag and public-to-local protection remain. Automatic seeding retains
its explicit listen family; configure `[::1]:0` to serve IPv6 after download.
DHT bootstrap/listener-family checks are unchanged. This work does not implement
multi-interface announcements or full [BEP7](https://www.bittorrent.org/beps/bep_0007.html)
conformance.

The emitted payload remains1200bytes with at most8SACK bytes plus2extension bytes.
Including20uTP,8UDP and40IPv6 header bytes gives a calculated1278bytes without
IPv6 extension headers, below the1280 minimum link MTU in
[RFC8200 section5](https://www.rfc-editor.org/info/rfc8200/). Incoming UDP buffers
remain1500bytes and the codec can still decode longer bounded SACKs. No PMTU
algorithm, congestion/RTO, operation timeout, closing grace or pool capacity was
changed. This arithmetic is not a tunnel/WAN measurement or fairness result.

Focused native tests pass Debug/Safe:41transport cases and116session/CLI cases.
They include two shared IPv6 peers with identical CIDs, wrong-source DATA/RESET,
FIN/tombstone recovery, wildcard isolation, metadata/layer corruption, v1/v2/hybrid
transfer,4MiB Stage/proofs, idle expiry and cancellation/rebind. The actual root
Mux fuzz target executes10653runs with582unique inputs, zero crashes; reported
362/30946instrumented binary points are not module coverage.

Parent Debug unit/install/SDK passes1130/1130tests. The new native CLI cohort
passes5/5, and Bun/Node controlled SDK scripts pass with v1/v2/hybrid repair,
reads, auto-seed after source deletion, service pause/resume, two child clients
through bounded relays, UDP6 tracker and DHT6 discovery. Two initial fixture
assumptions were corrected without changing production: DATA may precede a
repeated STATE, and BEP41 extends the98-byte UDP tracker announce body. Exact
validation/deadlines remain; see [progress](progress.md).

```sh
zig build test-utp-ipv6-network -j1
zig build test-utp-ipv6-sdk-network -j1
zig build test-utp-ipv6-sdk-network -Dutp-ipv6-reference=PATH -j1
zig build test-utp-multiplexer --fuzz=10000 --seed=0 -j1
```

Independent reference6 cases pass in ReleaseSafe: six CLI transfers plus twelve
SDK transfers across Bun/Node, v1/v2/hybrid in both directions. CLI7/7 and SDK13/13
graph steps pass. Actual files contain40001bytes for v1 and72770bytes for v2/hybrid.
The hybrid reference client additionally receives16383virtual padding bytes
(89153payload bytes total); no physical padding files are written.
Final Safe IPv4 regression passes43/43steps,32/32Zig tests and14SDK runners.
Debug complete graph passes98/98steps,409/410fresh Zig cases with one known
macOS cross-IP skip; the1130unit cases are cached from identical verified sources.
It includes148Bun and6Node unit tests, all configured native SDK network runners and activated
IPv4/IPv6 references. Linux x86_64-musl CLI/addon cross-build passes7/7steps; artifacts were not
executed. Browser JS/WASM are unchanged and browser networking was not rerun
for this native-only milestone. The optional reference driver adds seed6/download6 modes;
its separate binary preserves the previously frozen IPv4 reference. The tests require actual IPv6/uTP connections, exact files, source counters and
client disk flush plus graceful drain before success. They do not measure WAN behavior.
No production dependency is introduced by that external test reference.

The repeated Debug [audit](io-runtime-audit.json) confirms unchanged reservations:
Engine31130432, Stream472, transport workspace241984 and dispatcher198872bytes.
TCP32audit workload reports64balanced pool acquisitions/releases, peak16held
and zero outstanding/denied buffers; this is not exhaustive uTP allocation tracing. Address values were already IPv6-sized;
implementation adds no arrays, connection slots or caches. JS/Node-API/browser
internal allocations and kernel queues remain separate. The Bun entry currently
uses Node-API; the externally owned Bun FFI backend is not changed here.

Remaining limits include scoped/link-local peers, dual-stack service, automatic
transport choice, native WebRTC/WS(S), full v2 multi-peer and browser parity,
complete Tofu integration and fair final performance comparisons. IPv6 data with
combined HTTPS/DHT announcements under maximum slot load is not covered by this
new cohort. Exact final checks are appended to [progress](progress.md).
