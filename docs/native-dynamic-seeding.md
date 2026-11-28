# Incoming seeding during mutable downloads

Verified checkpoint, 3 November 2026: twenty integrated SDK cases pass (Bun 10
and Node 10), including tracker restart and global remaining bytes after cached
resume. Sixteen independent libtorrent 2.1.2.0 client transfers pass (eight per
runtime). Native Debug/ReleaseSafe, SDK regression, memory audit and targeted fuzz
checks pass within the scopes below. This is not a complete Tofu replacement.

The existing `dynamic_selection: true` and `seed_after_download: {}` options are
combined without a new SDK operation. A transfer retains download mode:
file priorities, range reservations and read fences remain available while it
accepts incoming peers. Selected completion continues to require disk flush and
does not imply possession of every torrent piece.

A persistent manager binds one TCP or UDP port before metadata discovery. Tracker
queries receive that actual port. A listener serves one address family; tracker
addresses from another family are skipped with an explicit diagnostic rather
than advertising a service that cannot accept their peers. Application readiness is published only when
metadata and storage have been prepared and the incoming worker can run. The
manager borrows the download storage and shares its lifecycle and counters;
it starts no second tracker announcer.

Incoming workers are cancelled and joined before the coordinator changes file
routing or invalidates verified pieces. The listening socket and uTP dispatcher
remain attached across these epochs and pause/resume; removal and shutdown own
their final close. Authenticated metadata is prepared once per handle, so later
policy changes do not overwrite the live dispatcher workspace.

Within an epoch, verified availability can grow. Each peer receives an initial
snapshot and bounded HAVE updates, using atomic verification bits. Receive
framing survives short polling timeouts in a separate fixed buffer, so sending
HAVE cannot overwrite a partially received request. Missing data remains denied.

Fatal incoming errors wake the download coordinator, including when it is idle.
Interrupted event waits also check pending cancellation before returning a timeout
or joining another worker, so pause cannot lose its cancellation request.
They survive cancellation and final joins. An intentional cancellation is
suppressed only for the incoming epoch being stopped.

The combined monitor permits at most four active connections per transfer: two
outgoing and two incoming. Standalone seeding retains its two-peer default.
The runtime prewarms 24 workers instead of 16, with the same 32-slot task pool
and 256 KiB requested stacks. Eight additional requested stacks account for
2 MiB; this is not a measured RSS bound. Engine reservation is 31,457,664 bytes,
132,800 more than the static partial-seeding checkpoint. Each native bridge remains
18,913,856 bytes. The 32-exchange audit records 64 balanced task leases, peak 24
including startup, no denial and no outstanding lease. See the separate
[core, stack, binding and JS budgets](io-memory-audit.md).

New verification entry point: `zig build test-dynamic-seed-sdk`, running the same
ten TCP/uTP v1/v2/hybrid magnet and direct-v2 cases under Bun and Node. The test includes priority
changes, skip-all, range reservations, read fences, upload during an unfinished
download, exact availability, stable port, pause/resume and cleanup. The twenty cases pass.

No Tofu file is changed. Native WebRTC, complete browser engine parity and the
final fair performance comparison remain separate outstanding requirements.

## Verification and reproducibility

The source/config checkpoint contains 495 files. Its
[SHA256 manifest](verification/2026-11-03-dynamic-seeding-source.sha256) hashes to
`12564e87b9a3f49c85598b9942b482d2e76afb72a8f9ec2218ee449e86527582`.
The normalized [source archive](verification/2026-11-03-dynamic-seeding-source.tar.gz)
is 1,376,107 bytes, SHA256
`85e47d5fd22779dfdfcbefcdedcfbc13f2eaa6dba31d164f0fc964053ce67540`.
All members were verified against the manifest. This preserves this checkpoint
while subsequent work changes the shared tree; documentation is outside the archive.

[Exact check results](verification/2026-11-03-dynamic-seeding-checks.json),
[toolchain fingerprints](verification/2026-11-03-dynamic-seeding-toolchain.json),
[17 artifact hashes](verification/2026-11-03-dynamic-seeding-artifacts.json) and
[the memory audit](verification/2026-11-03-dynamic-seeding-io-audit.json) accompany it.
Tests ran on macOS arm64 with Zig 0.17.0, Bun 1.4.4 and Node 24.4.0:

- Required format/default build pass. Final native graph: 19/19 steps,
  1,764/1,765 tests pass; the unavailable 127.0.0.2 alias accounts for one skip.
  Units: 1,375/1,375 in both Debug and ReleaseSafe; integration 381/382,
  swarm 6 and deterministic simulation 2.
- The full SDK graph passes 83/83 steps, including static and dynamic independent
  references. After the final behavior-preserving context helper extraction,
  the native graphs and the 19-step SDK unit/dynamic/reference graph were rerun:
  178 Bun units, 6 Node units, 20 dynamic network cases and 16 dynamic reference
  transfers pass. The full 83-step graph was not repeated after that extraction.
- The independent reference fetches metadata and selected data after selected
  completion while the coordinator remains mutable. It does not independently
  prove upload during an unfinished download; the SDK controlled-peer matrix does.
  Hybrid BTIH/BTMH labels specify bootstrap namespace, not payload-v1-only proof.
- Dedicated incremental receive fuzz: 10,052 runs, 40 unique, 11/11 target tests.
  Instrumented coverage is 153/33,087 regions of the linked binary (0.46%);
  this is neither whole-engine coverage nor a network simulation claim.
- Type checks: 423 source and 69 declaration-check files; lint: 211 files.
- Fresh Linux x86_64-musl CLI/addon cross-build: 7/7 steps. ELF architecture,
  program/section file extents, nonempty output and hashes were checked. These
  artifacts were not executed. Byte-identical native builds across paths are
  not proven. Browser bundle and WASM bytes are unchanged; RTC was not rerun.

Run heavy graphs sequentially, with sufficient free disk space:

```sh
zig fmt --check build.zig src
zig build -j1 --summary all
zig build test -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1 --summary all
zig build test-unit -Doptimize=ReleaseSafe -j1 --summary all
zig build test-sdk test-partial-seed-sdk-reference test-dynamic-seed-sdk-reference -Dpartial-seed-reference=/tmp/zt-partial-seed-libtorrent-20261102 -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1 --summary all
zig build test-seed-receive --fuzz=10000 -j1 --summary all
zig build audit-io -j1
ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/cross_dynamic/global" zig build install node-addon -Dtarget=x86_64-linux-musl --cache-dir .zig-cache/cross_dynamic/local --cache-poison=poisoned --prefix .zig-cache/checkpoints/dynamic-seeding-linux-x86_64-fresh -j1 --summary all
```

The native reference helpers and their test-only libraries are fingerprinted in
artifacts.json; no reference implementation becomes a production dependency.
Historical failed runs are listed in checks.json; the
[verified log archive](verification/2026-11-03-dynamic-seeding-logs.tar.gz) preserves
16 final and failed-run logs across restarts. Disk exhaustion invalidated
an initial combined graph and Linux outputs, which were rejected and rebuilt.
A deadline test was replaced by an exact virtual-clock test; cancellation, cached
tracker restart and preserved resume counters also have genuine red/green evidence.
No timeout or correctness assertion was weakened to obtain the final passes.

## Remaining limits

At this frozen source checkpoint, mutable magnets only look up DHT peers. The
later [DHT-publication checkpoint](native-dynamic-seeding-dht.md) implements and
verifies listener publication for those routes; its source archive is separate.
There is one selected discovery namespace for hybrids, not two simultaneous swarms.
The new dynamic matrix uses IPv4 loopback. The listener has one explicit TCP/uTP
transport and one address family, two incoming peers, two outgoing peers and two
Engine slots. Standalone start_seed still requires a complete source. Event history
remains absent; the later [global-availability checkpoint](native-global-availability.md)
exposes the native bitmap and counters. Resume rehashes disk.
Native WebRTC, browser Engine parity and the external Tofu migration remain open.
No performance gain, complete allocation bound for JS/browser internals, or Tofu
readiness is claimed; no Tofu file or integration-ready notification was produced.
