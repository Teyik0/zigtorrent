# Engine and SDK capacities

Every bound below is enforced with an explicit error. "Startup" means the value is chosen when
the engine opens (`EngineCapacity` in the SDK, the operation 41 capacity request in the ABI)
and memory is sized once at that point. "Fixed" means a compile-time constant.

## Limits raised for libtorrent replacement

| Limit | Old | New | Location | Configurable |
| --- | --- | --- | --- | --- |
| v2/hybrid metadata files (ABI records, inspector, `metadata()`) | 64 | 4096 | src/bindings/metadata_v2.zig:6 | Fixed (matches v1 `src/bindings/metadata.zig:6`) |
| v2/hybrid metadata path components | 4096 | 16384 | src/bindings/metadata_v2.zig:7 | Fixed (matches v1 `src/bindings/metadata.zig:7`) |
| v2/hybrid total path bytes before JS expansion | 262144 | 8388608 | src/bindings/metadata_v2.zig:13 | Fixed |
| SDK v2 metadata decoder files / paths / path bytes | 64 / 4096 / 262144 | 4096 / 16384 / 8388608 | sdk/src/v2_metadata_codec.ts:4-6 | Fixed |
| Engine result buffer (`output_bytes_max`) | 1278044 | 1343620 | src/bindings/engine.zig:53 | Fixed |
| v2/hybrid creation files (`create_v2`) | 64 | caller memory, up to `files_capacity` | src/torrent/create_v2.zig:33 (`Buffers.digests`, `Buffers.order`) | Startup (`files_capacity`) |
| v2/hybrid creation through Engine/SDK | not exposed | `version: "v1" \| "v2" \| "hybrid"` | src/bindings/creation.zig:12, sdk/src/creation_codec.ts | n/a |
| Native in-flight commands per engine | 7 (8th rejected with `QueueFull`) | unbounded JS FIFO in front of 8 native slots | sdk/src/bun/actor.ts:11, sdk/src/node/index.ts | Fixed native slots, unbounded queue |
| Stream readers (`reserve_range`) per torrent | 16 | 64 | src/session/stream_reservations.zig:3 | Fixed |
| Read fences (`read_reserved`) per torrent | 64 | 255 | src/session/stream_fences.zig:3 | Fixed (ticket slot field is 8 bits) |
| Stream reservation `file_index` in the SDK | 63 | 65535 | sdk/src/stream_reservation_codec.ts:15 | Fixed (engine checks `file_count`) |
| v2 start-time file selection (`StartV2.selected_files`, operations 15 and 17) | 64 | 4096 (64 selection words) | src/session/engine.zig:247-248, src/bindings/engine.zig (`decode_v2_selection`), sdk/src/v2_codec.ts:83 | Fixed ABI bound; the engine copies words into slot memory sized by `files_capacity` |
| Concurrent torrent creations | 1 (`CreationBusy`) | 4 by default, up to 16; the SDK waits and retries on `CreationBusy` | src/session/creation.zig:121-122 | Startup (`creation_jobs`) |
| Loaded transfers per Engine (`transfers_limit` / `transfers_capacity` / `transfers_max`) | 16 | 4096 | src/session/engine_tables.zig:10, src/session/queue.zig:4, sdk/src/engine_codec.ts:16 | Startup |
| Active transfer workspaces (`active_transfers_max`) | one per slot (16) | 1 up to the loaded count; default `min(loaded, 16)` | src/session/active_pool.zig, src/session/engine.zig (`InitOptions.active_count`) | Startup |
| Workspaces reserved for file checks | 0 | `min(loaded - active_transfers_max, 16)`, beside `active_transfers_max` and not counted in `active_slots`; address space only, one is charged per running check, so 1 at the default `active_checking` | src/session/engine.zig (`InitOptions.checks_reserved`) | Startup (derived); used up to the live `active_checking` |
| Download peers per torrent (v1, v2, hybrid swarms) | 32 (`swarm_slots_max`), peer workspaces inline in the download workspace | 255 (`download_peers_max`, default 32); per-peer state lives in a startup arena per active workspace | src/session/download_peers.zig, src/torrent/scheduler.zig (`swarm_peers_max`), src/session/active_pool.zig | Startup |
| Seed peers per torrent (`seed_peers_max` / `connections_limit`) | 32 | 255 | src/session/seed_monitor.zig:7, sdk/src/engine_codec.ts (`seed_peers_capacity_max`) | Startup |
| Engine I/O workers | 96 | `min(requested, 3968, OS threads available)`; see "I/O workers and OS threads" | src/session/engine.zig (`InitOptions.workers_requested`, `InitOptions.workers`), src/io/thread_budget.zig, src/io/runtime.zig (`workers_capacity_max`) | Startup (derived) |
| Session connections across all torrents | unbounded per Engine | bounded by the `connections_limit` session setting (default 200); seeds and downloads are both refused up front, and `apply_settings` changes the budget live | src/session/seed_monitor.zig (`SessionBudget`), src/session/swarm.zig (`hold_budget`) | Runtime setting |
| Incoming encrypted connections across all torrents | `connections_limit` + 32 (default 232) | 512, the bound on open TCP connections; the extra 32 cover handshakes in progress, so half-open connections cannot take the slots of admitted peers. One slot is about 5.7 KiB and uses memory only once it has been taken | src/session/incoming_listener.zig (`encryption_slots_max`, `limit_encrypted`) | Startup reservation, runtime limit |
| New incoming connections waiting for one torrent | 2 | 32 (`burst_max`) for a seed, never more than its free places; memory is used only during a burst | src/session/incoming_tcp.zig (`Queue.expect_burst`) | Startup reservation |
| Loaded downloads without a workspace | refused with `ActiveTransfersExhausted` beyond `active_transfers_max` | queued, up to the loaded count | src/session/engine.zig (`launch_new`, `active_releasable`) | Startup |
| `peer_info` records per torrent | 64 | `min(510, max(64, seed_peers_max + 2 * download_peers_max))`, so every connection a torrent can hold is listed | src/session/peer_stats.zig (`peers_capacity_max`), src/session/engine_memory.zig (`peer_records_capacity`) | Startup (derived) |
| LSD transfers | 16 | loaded count | src/lsd/service.zig (`Memory`), src/lsd/policy.zig (`Registry.attach`) | Startup (derived) |
| RTC torrents | 16 | `max(16, active_transfers_max)` | src/session/rtc_swarm.zig (`attach_slots`), src/session/engine.zig (`rtc_slot_count`) | Startup (derived) |
| SSL torrent certificates / requirements | 8 / 64 | loaded count + 1 / `max(loaded, 64)` | src/session/ssl_torrents.zig (`Memory.init_torrents`) | Startup (derived) |

### Why the old limits existed

- **64 files for v2/hybrid.** `create_v2.Digests` held `[64]` inline arrays for roots and layer
  spans, and `write_layers` sorted a `[64]u8` index buffer. The v2 metadata ABI encoder sized
  its static output for 64 file records. Digests and order now live in caller memory
  (`create_files.Workspace` inline arrays up to 64 files, or `create_files.Memory` sized by
  `files_capacity`), and the ABI encoder uses the v1 bounds.
- **7 in-flight commands.** The native bridges (`src/bindings/ffi_async.zig:8`,
  `src/bindings/node_async.zig:8`) have 8 fixed slots, each holding a full request and result
  buffer. One slot is kept free for `close`, so the SDK rejected the 8th caller with
  `QueueFull`. The SDK now keeps callers in a FIFO and submits when a slot frees. The native
  slot count is unchanged, so native memory is unchanged.
- **16 readers / 64 fences.** Reservations and fences are fixed pools with bit masks
  (`u16` and `u64`). The masks are now `@Int(.unsigned, entries_max)`, so the pools hold 64
  readers and 255 fences. Tokens keep the slot in their low 8 bits, so 255 is the ABI ceiling
  for both pools.
- **Single creation.** The engine state held one `creation.Job`. It now holds a
  `creation.Pool` of jobs allocated at engine open, each with its own `create_files.Memory`.

## Engine startup capacities (`EngineCapacity`)

| Capacity | Default | Range | Zig location | SDK location |
| --- | --- | --- | --- | --- |
| `transfers_limit` | 2 | 1-4096 | src/session/engine.zig (`InitOptions`) | sdk/src/engine_codec.ts (`encode_engine_open`) |
| `transfers_capacity` | `transfers_limit` | 0-4096 | src/session/engine.zig (`InitOptions`) | sdk/src/engine_codec.ts |
| `transfers_max` (SDK only) | unset | 1-4096; sets `transfers_limit` when it is unset and raises `transfers_capacity` to at least this value | n/a | sdk/src/engine_codec.ts |
| `active_transfers_max` | `min(loaded slots, 16)` | 1-loaded slots | src/session/engine.zig (`InitOptions.active_transfers_max`) | sdk/src/engine_codec.ts |
| `seed_peers_max` (SDK alias of `connections_limit`) | 2 | 1-255 | src/session/seed_monitor.zig:7 | sdk/src/engine_codec.ts (`seed_peers_field`) |
| `files_capacity` (files per torrent) | 4096 | 1-65536 | src/storage/files.zig:10-11 | sdk/src/engine_codec.ts:170 |
| `file_pool_size` (open file handles) | 40 | 1-4096 | src/storage/files.zig:12-13 | sdk/src/engine_codec.ts:171 |
| `pieces_capacity` | 65536 | 1-2097152 | src/storage/files.zig:14 | sdk/src/engine_codec.ts:173 |
| `connections_limit` (seed connections) | 2 | 1-255 | src/session/seed_monitor.zig:6 | sdk/src/engine_codec.ts |
| `download_peers_max` | 32 | 1-255; sizes the download peer arena of every active workspace | src/session/download_peers.zig, src/session/engine.zig (`InitOptions.download_peers_max`, `validate_init`) | sdk/src/engine_codec.ts (`download_peers_field`) |
| `v2_peers_max` | 8 | 1-`download_peers_max`; the SDK raises `download_peers_max` to `v2_peers_max` when only the latter is above 32, and rejects `v2_peers_max > download_peers_max` | src/session/v2_swarm.zig, src/session/engine.zig (`validate_init`) | sdk/src/engine_codec.ts |
| `max_metadata_size` | 4194304 | 16384-33554432 | src/peer/extension.zig:7-8 | sdk/src/engine_codec.ts:178 |
| `creation_jobs` | 4 | 1-16 | src/session/creation.zig:121-122, src/bindings/engine.zig:1136 | sdk/src/engine_codec.ts:176 |

`creation_jobs` is carried in bits 16-23 of the capacity word at offset 32 of the operation 41
request. Older SDKs send 0 there, which selects the default of 4.

`download_peers_max` is carried in bits 24-31 of the same word. Older SDKs send 0 there, which
selects the default of 32, so their memory and behavior are unchanged. The per-download
`peers_max` (SDK `swarm.peers_max`, resume `max_connections`) may now be 1-255; a v1 start above
`download_peers_max` fails with `InvalidPeerLimit`, and v2 tuning is clamped to it.

`active_transfers_max` is carried in the `u32` at offset 36 of the operation 41 request. That
word used to be reserved and had to be zero; zero still selects the default, so older SDKs are
unaffected. Values above 4096 fail with `InvalidEngineRequest`, and values above the loaded slot
count fail at engine open. `seed_peers_max` and `connections_limit` share bits 0-7 of the word at
offset 32; the SDK rejects both together when they differ.

## I/O workers and OS threads

Every I/O worker is one OS thread with a 1 MiB stack (`runtime.worker_stack_bytes`). Workers are
spawned on demand up to the ceiling below and, except on Windows, exit once more than 8 have been
idle for 5 s (`runtime.idle_kept_max`, `runtime.idle_retire_ms_default`). Each connected peer
(seed or download) occupies one worker, so the ceiling bounds concurrent peers engine-wide. The
ceiling is reserved in a process-wide budget (`src/io/thread_budget.zig`), so a second engine sees
it as used. Slots, slot memory and active workspaces are committed on first use and returned when
a transfer is removed (slots) or stops using its workspace (active entries).

```
requested = 96                                       if seed_peers_max <= 32,
                                                     active_transfers_max <= 16 and
                                                     download_peers_max <= 32
requested = 96 + seed_peers_max + 4 * active_transfers_max
            + (download_peers_max > 32 ? active_transfers_max * download_peers_max : 0)
available = kern.num_taskthreads - threads already in the process - 64   (macOS)
          = unbounded                                                    (other systems)
workers   = min(requested, 3968, available)
```

- `create_engine` fails with `ThreadLimitReached` when `available` is below 96.
- When `workers < requested`, the engine still opens. The session connection budget
  (`connections_limit`) is clamped to `max(workers - 96 - 4 * active_transfers_max, workers / 2)`,
  so peers beyond the worker pool are refused up front with `ConnectionCapacityExceeded` instead of
  starving tracker, DHT and disk tasks. `download_peers_max` stays a per-torrent bound.
- `active_transfers_max` above the loaded transfer count fails with `ActiveTransfersAboveLoaded`.

The old failures came from macOS: `kern.num_taskthreads` is 2048 per process, so any request
above about 2000 workers failed in thread spawn with `ConcurrencyUnavailable` (32 x 64: 2400,
16 x 128: 2210, 8 x 255: 2170). The 3968 ceiling and the 255 field encoding were not the limit.

Measured on macOS arm64 (Debug addon, Bun 1.4.4, 32 loaded transfers, `ps -M` and `footprint`):

| Shape (active x download peers, seed peers) | Requested | Threads after open | Footprint |
| --- | --- | --- | --- |
| 1 x 32, 2 | 96 | 108 | 200 MB |
| 16 x 64, 2 | 1186 | 1199 | 242 MB |
| 32 x 64, 128 | 2400 | 1984 | 273 MB |
| 8 x 255, 2 | 2170 | 1984 | 270 MB |
| 32 x 255, 255 | 8639 | 1984 | 2069 MB with 4096 loaded |

The thread and footprint columns above predate on-demand workers. Current figures are asserted by
`sdk/tests/idle_budget_network.ts`: every shape opens below 35 MB and 25 threads on macOS arm64.
Download peers still need one worker each while connected.
