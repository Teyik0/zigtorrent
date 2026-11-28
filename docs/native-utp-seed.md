# Native persistent uTP seeding

The native v1 server accepts the same explicit transport choice as downloads.
Real subprocess scenarios pass under Bun and Node. The complete regression
checks are recorded with their exact scope below.

```ts
const result = await engine.start_seed({
    torrent,
    source_path,
    listen_address: "127.0.0.1:0",
    transport: "utp",
});
```

Download-to-seed uses the existing API, with the same transport on both phases:

```ts
const result = await engine.start({
    magnet,
    output_path,
    transport: "utp",
    seed_after_download: { listen_address: "127.0.0.1:0" },
});
```

Default transport remains TCP. UDP accepts IPv4 and unscoped IPv6; see [IPv6 uTP](native-ipv6-utp.md). V2/hybrid data and incoming seeding also support uTP through the
[v2 transport](native-v2-utp.md). This option does not silently choose TCP. The native CLI's existing finite uTP seeder remains available separately.
Bun still uses the existing Node-API bridge pending the external author's Bun
FFI implementation. No browser UDP or control of browser-internal allocation is
implied by this native API.

The common server verifies source data before binding, publishes the actual bound
UDP address, and uses the existing metadata service, tracker/DHT announcements,
Live storage, upload counters and error policy. There are two active peer slots
per service, two fixed closing records and 64 queued datagrams per endpoint.
Excess peers do not cause dynamic allocation. The runtime overlay reuses the
startup Bencode nodes only after parsing has finished; authenticated metadata
continues to borrow its separately owned torrent bytes.

A persistent service has no total lifetime deadline. Every network operation has
a validated timeout, at most60seconds by default configuration. An accepted
stream without an explicit channel timeout still gets a bounded operation
window. A peer making progress across operations can remain connected beyond
one such window. A silent peer expires without stopping the service. This also
corrects the old persistent TCP/v2 server behavior, which accidentally applied
its peer timeout to the total connection lifetime. Finite sessions retain their
hard deadline and the smaller peer/global bound.

Large-piece Stage reads get a fresh bounded request deadline, additionally
restricted by a finite session's hard deadline. Peer protocol/network failures
remain isolated in persistent mode. Source corruption, storage failures,
resource exhaustion and cancellation are not converted into successful peer
completion.

Pause/remove/close cancel and join acceptance and peer work before stopping the
UDP dispatcher or reusing its workspace. Orphaned accepted handles are released.
Download-to-seed retains the verified storage and catalogue, records completion
only after the existing final flush, and revalidates disk data on offline resume.

ZTE1 seed opcodes10/12/14 retain their existing header sizes: flags offset24 uses
bit0 for tracker announcements and bit1 for uTP. Automatic v1 seeding opcode16
uses bit0 for resume and bit1 for uTP. Higher bits are rejected. Existing control
operations cannot carry transport flags.

Verification target: `zig build test-utp-seed-sdk-network -j1`, under Bun then
Node, in addition to the default Zig tests, the complete SDK graph and Safe tests.
The real SDK script passes under both runtimes: two concurrent clients on one
UDP port; source corruption rejected before listening; pause during a gated
transfer; resume/remove/close and port reuse; a paced transfer lasting more than
1.5seconds with a500ms operation timeout; idle peer expiry; automatic seeding
with the original source removed; a new download after offline resume; exact
tracker and DHT announced ports; and coexistence with the Engine DHT listener.
The subprocess deadlines, UDP queues and packet counts are bounded, and children,
sockets and timers are collected. Concurrent tracker plus DHT announcements at
maximum peer load on both slots are not covered by this fixture.

At the historical v1 checkpoint on macOS ARM64, seed.Workspace was4055888bytes
and Engine30073664bytes, respectively255568 and308864bytes above its preceding
checkpoint. Startup-node/runtime-peer storage is overlaid, rather than reserving
both phases simultaneously. At that checkpoint Stream472bytes, Mux195792bytes
and finite CLI seeder3403384bytes are included in the allocation audit. Its TCP32 workload has
64balanced pool acquisitions/releases, peak16held and no outstanding or denied
buffers. This does not measure every uTP path or total process RSS.

An additional independent libtorrent2.1.2.0 client downloads exactly262267bytes
from this persistent server under Bun and Node, with TCP disabled, a confirmed
uTP drain, upload counters and port reuse after removal. Run
`zig build test-utp-seed-sdk-reference -Dutp-reference=PATH -j1` with the pinned
reference driver. This optional target is separate from the ordinary SDK suite.
The preceding independent outgoing SDK magnet case remains separate.

Global Zig checks pass1458/1459tests with the known macOS cross-IP skip.
ReleaseSafe passes1092/1092tests plus eight actual Bun/Node uTP runners.
The complete SDK/reference graph passes65/65steps:146Bun and6Node unit tests,
50network runner invocations including120TLS profile cases. Mac SDK/install
13/13steps and Linux x86_64-musl CLI/addon cross-build7/7steps pass. Finite CLI/reference regression passes20/20tests. The Linux
artifacts were not executed. The browser JS/WASM hashes are unchanged and browser
network was not rerun in this native-only milestone. Exact cohorts and source
hashes are recorded in [the progress journal](progress.md).

This is not a Tofu replacement readiness declaration or a performance claim.
Native WebRTC and other outstanding requirements remain tracked in the
[BEP matrix](bep-matrix.md).


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](native-v2-utp.md). Earlier checkpoint counts are historical.
