# Engine-owned native DHT listener

The native Engine now owns an optional incoming DHT service. It uses the existing
bounded [routing table](dht-routing.md), [peer publication store](dht-server.md)
and [routing cache](dht-routing-cache.md). This is executable native functionality,
not an inspector API or a browser UDP adapter.

The same asynchronous Engine interface is available under Bun and Node:

```ts
import { create_engine } from "@zigtorrent/sdk";

const opened = await create_engine();
if (opened.error) throw new Error(opened.error.message);
const engine = opened.data;
try {
    const started = await engine.dht_start({
        listen_address: "127.0.0.1:0",
        bootstrap: "127.0.0.1:6900",
        cache_directory: "./dht-cache",
    });
    if (started.error) throw new Error(started.error.message);
    const address = started.data.bound_address;
    if (address === null) throw new Error("MissingDhtAddress");
    const transfer = await engine.start({
        magnet: "magnet:?xt=urn:btih:<your-public-torrent-info-hash>",
        output_path: "./download",
        dht_bootstrap: address,
    });
    if (transfer.error) throw new Error(transfer.error.message);
    let complete = false;
    for (let attempt = 0; attempt < 300; attempt += 1) {
        const polled = await engine.snapshot(transfer.data);
        if (polled.error) throw new Error(polled.error.message);
        if (polled.data.state === "failed") throw new Error(polled.data.error.message);
        if (polled.data.state === "complete") {
            complete = true;
            break;
        }
        await new Promise((resolve) => setTimeout(resolve, 100));
    }
    if (!complete) throw new Error("TransferNotFinished");
    const status = await engine.dht_snapshot();
    if (status.error) throw new Error(status.error.message);
    console.log(status.data.routing_nodes, status.data.received);
    const stopped = await engine.dht_stop();
    if (stopped.error) throw new Error(stopped.error.message);
} finally {
    const closed = await engine.close();
    if (closed.error) throw new Error(closed.error.message);
}
```

Supply a real torrent hash and an existing bootstrap node for this example.
`127.0.0.1:6900` may be a CLI `dht-serve` process from the routing examples. The
example waits for transfer completion before stopping DHT. Applications can also
deliberately pause/remove a transfer. Closing earlier cancels active transfers,
rather than completing them.

`create_engine` dispatch is unchanged. Explicit `@zigtorrent/sdk/node` exposes the
new named `DhtListenerOptions` and `DhtListenerSnapshot` types; the root Engine
interface also carries their method signatures. The external root dispatch and
Bun backend files were not edited. Bun currently follows its existing Node-API
bridge; these results do not claim that direct Bun FFI has been restored.

## API and ownership

- `dht_start({ listen_address, bootstrap?, cache_directory? })` returns only after
  successful bind and service readiness. It does not wait for bootstrap success
  or routing convergence. Starting an active listener fails with
  `DhtListenerAlreadyRunning`.
- `dht_snapshot()` returns a frozen snapshot. Before first start its phase is
  `stopped`; after stop it may retain the historical bound endpoint and node ID.
- `dht_stop()` asks the UDP loop to finish, joins it and completes the final cache
  checkpoint when replay permits. Successful stop has phase `stopped`. A stored
  service error is returned explicitly; the failed snapshot remains observable
  until a fresh start. Repeated successful stop is harmless. Per-transfer outbound
  lookup/announcement tasks are separate; pause/remove those transfers, or close
  the Engine, to stop that additional work.
- `close()` cancels/joins the transfer slots first, then stops the DHT service and
  its cache worker, then tears down the runtime. Cache errors are returned after
  cleanup, so an error does not leave a live Engine or prevent a fresh Engine.
  Native Zig `deinit()` remains a best-effort teardown wrapper; use `close()` when
  the caller must observe flush errors.

One listener exists per Engine, independently of its two transfer slots. It has
no artificial service lifetime; the caller explicitly stops it. The UDP loop
checks for shutdown around its at-most1000ms receive polling and bounded sends.
Disk synchronization can add time; this is not a hard real-time shutdown deadline.
An internal cancellation/failure is reported, closes its resources and permits
restart. No task or borrowed command buffer may outlive its owner.

## Snapshots and bounded work

The monitor copies status under an I/O mutex. Phase/readiness are explicit;
traffic counters are refreshed at most once per second and forced at termination.
Calling the SDK snapshot method copies that published state, without walking the
routing table on every UI poll or every incoming packet. No seqlock over racing
non-atomic struct fields is used.

Twenty traffic counters use `bigint`: incoming/outgoing packet and byte counts,
truncation and protocol/amplification/network drops, four quota counts, four
routing-I/O counts and four probe/result/capacity counts. `routing_nodes`, queued
candidates and active queries are bounded numbers. `cache_replay_pending` means
an initial hint round has not drained and the previous cache must be retained.
Snapshots and decoded errors remain independent of later native calls.

Workspace, routing cache and monitor state are preallocated in the native Engine.
The existing16warmed workers and32fixed task slots remain bounded; the listener
uses one job, and an optional checkpoint uses one more. Startup saturation returns
an explicit error and releases opened cache handles. At the listener checkpoint the Engine reserved28796864bytes on macOS ARM64, an increase of271552bytes
over the preceding28525312-byte layout. That includes the173040-byte service
Workspace,98072-byte cache and fixed control/options/alignment. This reservation
exists even when the listener is disabled, so first start needs no heap allocation.
It is a structural memory cost, not an RSS measurement or a speed improvement.
The exact Engine reservation is recorded by [audit-io](io-runtime-audit.json); it is not whole-process RSS.
Bindings retain their bounded command queue and result buffer. JS allocates the
frozen object, strings and20bigints per snapshot; core bounds do not control the
JS allocator, kernel networking or browser allocations.

## Privacy and platform limits

Starting the listener does not silently enable DHT for every transfer. Existing
per-transfer `dht_bootstrap` remains explicit. To use the Engine's listener, pass
its returned address to a public download or seed operation. This connects the
existing outbound lookup/publication path to the incoming service; it is not a
second, automatically shared query API over the live routing table.

Private torrents without DHT remain usable while the independent listener runs.
Private seeding with an explicit DHT bootstrap is rejected before publication.
The new tests query the service for that private hash and find no peer values.
The existing magnet metadata privacy rules remain applicable; a caller must not
assume a magnet is public merely because its metadata has not arrived yet.

The service accepts a concrete unicast IPv4 or IPv6 literal, and an optional
same-family literal bootstrap. Wildcard binds, hostname bootstrap, automatic
public bootstrap, dual-family operation, external-IP consensus/NAT identity
replacement and peer-wire PORT bootstrap remain absent. A private bind address
is not proof of a valid public BEP42 identity. Persistence is implemented for
macOS/Linux; Linux execution must be distinguished from cross-compilation.
Browser UDP, native WebRTC/uTP Engine integration, complete Tofu migration and
complete BEP5 compliance are not established by this feature.

## Tests

`zig build test-dht-listener-network` rebuilds the SDK and runs the same actual
Node/Bun script. It transfers40001bytes through DHT discovery with simultaneous
native seeding and download, verifies metadata/readback, performs an IPv6 ping,
checks private publication exclusion, restarts from cache while a remote node ID
changes, propagates a corrupted-cache close failure and creates a fresh Engine.
A final case closes two seeding slots with two incomplete-handshake TCP clients
and verifies EOF plus a committed cache after shutdown. Clients drain the seed
handshake before testing EOF; otherwise unread JS buffers conceal socket closure.

Core lifecycle tests cover readiness, startup errors, cancellation/restart,
cache ownership/flush,16-worker exhaustion and alias refusal. ABI tests cover
request truncation/reserved fields, ZTD1 output, session validation and all20
u64counters above2^53. TypeScript tests cover immutable snapshots, hostile frames,
SharedArrayBuffer/detached input and facade lifecycle/session checks. Exact logs,
source hashes, full regression scope and remaining limits are in
[progress](progress.md). No throughput/CPU/RSS improvement is claimed.

The current full Engine reservation also includes the later preallocated uTP swarm
workspaces; use [the current audit](io-runtime-audit.json) for the complete size.
