# Native v1 uTP downloads in the TypeScript SDK

The unified `@zigtorrent/sdk` package now accepts an explicit peer transport on
`Engine.start`:

```ts
const started = await engine.start({
    magnet: "magnet:?xt=urn:btih:YOUR_V1_HASH&x.pe=127.0.0.1:6881",
    output_path: "payload",
    transport: "utp",
});
if (started.error !== null) {
    throw new Error(started.error.message);
}
const handle = started.data;
```

The engine must be opened with the usual asynchronous `create_engine` factory and
closed with `await engine.close()`. All existing `Result` and ownership contracts
remain in force. TCP remains the default. The option controls native BitTorrent
peer connections, not the protocol used by a tracker or DHT query. It does not
choose a transport automatically or fall back to TCP after a uTP failure.

Build the artifacts with `zig build sdk -j1`. The package remains `sdk/`; the
native image is `sdk/native/zigtorrent.node`, also installed as
`zig-out/lib/zigtorrent.node`. Bun currently uses the Node-API bridge again;
running this API under Bun does not establish the externally owned direct Bun
FFI implementation or its performance. The browser has its separate WebRTC API;
WASM does not acquire UDP sockets through this option.

## Download and memory path

Both BEP9 metadata retrieval and the existing streaming swarm use uTP. Metadata
hash and deferred hybrid-upgrade authentication remain checked. The metadata
phase borrows the first swarm worker's already reserved transport workspace; the
connection is closed before that workspace is reused for data. Supplying overlapping
metadata/transport buffers to the lower-level Zig API fails before network I/O.
No new runtime allocation or additional metadata transport reservation is needed.
The current Engine reserves31130432 bytes on macOS ARM64, including the
[persistent incoming uTP seeder](native-utp-seed.md). The dispatcher reserves198872
bytes and the finite CLI seeder3406464 bytes. These are fixed native reservations,
not JS heap, browser internals or total process RSS. The metadata phase still
reuses an existing transport workspace.
These are exact type reservations, not peak RSS or an allocation trace.

The same scheduler, two worker slots, request windows, selection, verification,
large-piece staging, storage and `Live` ranges are used for TCP and uTP. Selection
still comes from the v1 magnet `so` parameter. The public `prioritize` and `read`
methods retain their existing range validation and16MiB lookahead. Transfer
completion still follows successful disk synchronization and worker cleanup.

Pause cancels and joins work. Resume retains the selected transport and revalidates
persisted data before requesting missing pieces. `verified_bytes` includes that
revalidated prefix; `written_bytes` counts newly written bytes during the current
attempt and therefore restarts on resume. `remove` releases the transfer slot and
keeps files on disk. These are unchanged Engine contracts, not new deletion APIs.

## Closing a stream without blocking the next one

The first actual SDK test exposed a real resource-lifetime defect. Metadata closed
successfully but kept one seeder slot for its1.5s final-ACK grace. Pausing a gated
data transfer left the other slot waiting for outstanding DATA acknowledgements.
The immediately resumed metadata connection received no SYN response and expired
with the normal3s peer timeout.

Cleanup now reserves5ms of the existing25ms budget for a valid RESET when FIN
cannot complete. This forcefully ends the abandoned send, following the reset
semantics of [official BEP29](https://www.bittorrent.org/beps/bep_0029.html).
Neither SDK timeouts nor congestion retransmission rules were increased.

After a complete FIN exchange on a shared seeder port, two small fixed close
records can retain the final ACK instead of retaining the large endpoint and
worker workspace. Each record matches remote address/port, connection ID and FIN
sequence, expires within the original1.5s/global deadline, permits at most64
replies and spaces them by at least1ms. It answers only a matching duplicate FIN;
wrong-source/ID/sequence traffic cannot use it. Fresh SYNs cannot overlap a live
close record. A full close-record pool uses the old stream linger, without live
record eviction. Normal finite seeding drains these records before closing UDP;
stop/cancel still joins active I/O. Direct single-stream linger remains available.
These are bounded recovery rules, not a general TIME_WAIT or WAN security claim.

## Version negotiation and independent peer

An independent libtorrent2.1.2 uTP-only seeder exposed a separate metadata
interoperability defect. Permission to authenticate a possible hybrid reply had
also announced the BEP52 v2 bit for every unknown btih magnet. Libtorrent rejects
that announcement for a v1-only torrent before replying to the handshake. The
captured wire handshake and its
[official implementation](https://github.com/arvidn/libtorrent/blob/v2.1.2/src/bt_peer_connection.cpp#L3471)
identified this condition.

An unknown v1 identity now sends a v1 handshake. A known v2 identity explicitly
sets the v2 bit. Deferred authentication remains available: an upgraded reply
must still authenticate both the requested SHA1 metadata and its observed SHA256
prefix. The change follows the
[BEP52 upgrade path](https://www.bittorrent.org/beps/bep_0052.html#upgrade-path),
without retries, permissive hashes or a disabled independent extension.

```sh
zig build test-utp-sdk-reference \
  -Dutp-reference=/tmp/zt-utp-reference-drain -j1
```

The optional driver is built as documented in [uTP](utp.md). Both Bun and Node
retrieve metadata, validate the catalogue and download262267 exact bytes from
libtorrent2.1.2.0 with incoming/outgoing TCP disabled. The driver confirms uTP
connections and payload counters, then stops normally. This is one controlled
v1 interoperability case per runtime, not general libtorrent conformance or a
benchmark. The default SDK uTP suite does not require this test-only library.

## Explicit limits

This option currently supports native outgoing IPv4 v1 magnets. Initial IPv6
candidates are skipped without opening a socket; PEX candidates also need the uTP
support flag. Literal IPv4 peers are tested end to end. Tracker/DHT-discovered uTP
peers do not yet have a dedicated end-to-end SDK fixture. Incoming persistent
v1 `start_seed` and v1 automatic seeding also support explicit uTP; see the
[seeding tests and lifecycle](native-utp-seed.md). The v2/hybrid paths also support uTP; see [v2 transport](native-v2-utp.md).

- Unknown transport names return `InvalidTransport`.
- Btmh/dual and authenticated BTIH hybrid magnets now use the native v2 uTP path.
- Authenticated BTIH hybrid metadata continues through Merkle-layer resolution.
- Direct v2 encoders now accept the typed transport field and validate it even
  when a Proxy masks property membership.

The ZTE1 v1 operations1/11/13 use flag bit0 for resume and bit1 for uTP, preserving
all command lengths, session IDs and existing flags. Control operations reject
transport flags. Automatic v1 seeding uses the same resume/uTP bits; standalone
seed commands use announcement/uTP bits. Typed error codes
were appended without renumbering existing values.
Command allocation uses intrinsic byte lengths for metainfo and DER trust buffers;
shadowed JavaScript properties cannot hide oversize inputs or inflate allocation.
Shared and detached buffers remain rejected. An option getter cannot change an
already captured uTP choice into silent TCP auto-seeding.

## Verification and examples

`zig build test-utp-sdk-network -j1` rebuilds the CLI/native package and runs the
same real UDP cases under Bun and Node. It checks authenticated metadata, exact
content, gated live reads, accepted prioritization, pause and immediate resume
with default peer timeouts, persisted bytes before resume, multifile selection,
unsupported admission, capacity, remove and close. The UDP-only peer makes a
silent TCP fallback fail. All sockets and children are collected.

The SDK test verifies priority admission, without asserting request order. The
existing [native swarm scenarios](utp-swarm.md) independently check a prioritized
piece before a gated earlier piece, large-piece staging, corruption recovery and
completion blocked by file sync. No physical disk failure, independent libtorrent
congestion/fairness benchmark or Bun FFI overhead measurement is claimed here.

The Bun examples accept the new optional final transport argument:

```sh
bun sdk/examples/download.ts "$MAGNET" output "" utp
bun sdk/examples/stream.ts "$MAGNET" output 0 utp > streamed-file
```

The empty third argument in the download example leaves the optional DER trust
path unset. Existing invocations retain TCP. Exact checks, source identities and
structural budget changes are recorded in [progress](progress.md) and the
[current audit](io-runtime-audit.json). This milestone does not establish Tofu
replacement readiness or native WebRTC. Later checkpoints add
[v2/hybrid uTP](native-v2-utp.md) and [unscoped IPv6](native-ipv6-utp.md).


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](native-v2-utp.md). Earlier checkpoint counts are historical.
