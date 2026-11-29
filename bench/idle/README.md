# Idle footprint and wakeup harness

Measures an idle engine the way Tofu runs it: one Bun process, the Bun FFI SDK,
Tofu's capacities (`transfers_max` 4096, `active_transfers_max` 32,
`seed_peers_max` 128, `download_peers_max` 64), a 250 ms `post_torrent_updates`
and `pop_alerts` poll, DHT on (bootstrap to a dead loopback port), LSD, UPnP and
NAT-PMP off. The same torrents run against the libtorrent reference binding.

```sh
export ZIGTORRENT_NODE=/path/to/zigtorrent.node          # ReleaseSafe addon
export LIBTORRENT_NODE=/path/to/tofu-libtorrent.node     # reference, read only
export IDLE_ROOT=/tmp/zigtorrent-idle                     # fixtures and downloads
bun bench/idle/measure.ts zigtorrent,libtorrent 0,1,8,32 seed 250
IDLE_WATCH=1 bun bench/idle/measure.ts zigtorrent,libtorrent 1,8,32 seed 250
bun bench/idle/measure.ts zigtorrent,libtorrent 1,8,32 transfer 250
```

Scenarios:

- `seed`: N complete seeds with no peers.
- `pause`: N complete torrents added and then paused.
- `seed` with `IDLE_WATCH=1`: each seed also holds one idle TCP peer (`watcher.ts`)
  that completes the handshake and then only sends keep-alives.
- `transfer`: N torrents are downloaded from a libtorrent seeder in another
  process (`seeder.ts`). The seeder is then killed, so the engine is left with
  idle seeds that have already moved data.

Each line of output is one JSON record. It gives the physical footprint and the
interrupt-wakeup rate over the window, both from `proc_pid_rusage`, `top` CPU and
thread count, and the `vmmap -summary` VM_ALLOCATE row. Set `IDLE_VMMAP_DIR` to
keep the full `vmmap -noCoalesce` output. `IDLE_SDK` selects another SDK entry
point, which lets you compare an older addon with its matching SDK.

Tofu's release build bundles the SDK. Importing `sdk/src` makes Bun keep the
transpiled TypeScript of every module, about 2.8 MB more of Bun heap. For
release-like numbers, bundle the SDK first:

```sh
bun build sdk/src/index.ts --target bun --minify --outfile "$IDLE_ROOT/sdk.js"
IDLE_SDK="$IDLE_ROOT/sdk.js" bun bench/idle/measure.ts zigtorrent,libtorrent 0,1,8,32 seed 250
```

## Transfers

`throughput.ts` runs one engine in its own process and measures a single
transfer: elapsed time, process CPU (all threads, from `process.cpuUsage`),
peak footprint sampled every 50 ms, and interrupt wakeups. In `download`
mode a libtorrent seeder (`seeder.ts`) serves the torrents. In `upload`
mode the engine seeds and a libtorrent leecher (`leecher.ts`) downloads
from it. Engine startup is included, so use payloads of 256 MiB or more.

```sh
IDLE_BYTES=$((256*1024*1024)) IDLE_WAIT_POLL_MS=50 \
    bun bench/idle/throughput.ts zigtorrent 1 download "$IDLE_ROOT"
```

Set `IDLE_THREAD_DIR` to keep a `ps -M` thread table and a one-second
`sample` of the process after the transfer. Each script loads only its own
engine; the zigtorrent session imports the SDK when it opens.
