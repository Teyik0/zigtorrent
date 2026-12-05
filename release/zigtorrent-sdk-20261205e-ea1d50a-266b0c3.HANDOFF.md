# zigtorrent SDK checkpoint 2026-12-05e

**Tarball:** `zigtorrent-sdk-20261205e-ea1d50a-266b0c3.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `266b0c3b8a59e061bbd292cf54d5c2643fe51edf3285ad0a109bb37da15877b1`
- **Commit:** `ea1d50a` on `stabilize/sdk-baseline`, tag `sdk-20261205e-ea1d50a`.
  Built in a clean detached worktree at that commit. `git describe --tags --dirty` gives
  `sdk-20261205e-ea1d50a` before and after the build.
- **Build:** `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied over
  `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6.
- **Includes:** checkpoint 20261205d plus the fix below.
- **Changed package files:** only the native binaries (`native/*/zigtorrent.node` and
  `native/zigtorrent.wasm`). No TypeScript or public API change.

  | platform | SHA-256 |
  |---|---|
  | darwin-arm64 | `17a75b02b19bc6dfcc82c1cc4c5ad1f8ef3cb39904f8e61ce21312449c963629` |
  | linux-x64 | `88c784017d9c52b34b53811d9a8392011f07ff4b43cf46821b07b54efefbbbaf` |
  | linux-arm64 | `aa8b1d07466a83e40fd9d0e205684dd95c2f65a610c8944034654ade8c944a60` |
  | win32-x64 | `ca398a169fb4d73d0b83c24c108a42dcc04d15fc0d05c56d7d7ec6fd568479e8` |

## Bug fixed: a downloading torrent never served BEP 9 metadata

**Symptom (Tofu PR #44, run 31e78bc, ubuntu-24.04 x64 and arm64, every run):** the test
`torrent bandwidth, live IP bans and transfer choices survive restart and prevent incomplete
super-seeding` fails with `The metadata peer disconnected before its handshake`
(`tests/helpers/idle-peer.ts:44`).

**Root cause:** the download swarm's extension handshake advertised `ut_metadata` id **0**,
meaning it did not serve metadata.

- The idle peer resolves only when the extension handshake has a nonzero `m.ut_metadata`.
  With id 0 it kept waiting, and the engine dropped the silent peer after about 3 s.
- **Linux:** the 64 KiB/s limit keeps the 1 MiB torrent downloading when the idle peer
  connects. The download swarm answers, which is the scenario the test intends.
- **macOS:** the torrent had already finished before the limit applied. A seed answered the
  idle peer with `ut_metadata` 1, `upload_only` 1 and a full bitfield. That was captured on the
  wire with Tofu's own test, and it explains why the test passed there.

The connection path (accept, IP filter, encryption, peer limits) was not at fault.

**Fix (`2dd12e2`):**

- For public torrents, download workers (TCP and uTP) advertise `ut_metadata` 1 and
  `metadata_size`.
- They answer requests with the verified info dictionary through the seed's responder. That
  responder moved into `metadata_service.answer`, so the seed and the swarm share one bound: at
  most 4 responses per metadata block per connection, then rejects.
- Private torrents advertise nothing, as before.
- Pure v2 torrents (`v2_download`) are unchanged.

**Regression test:** `swarm BEP 9: a downloading worker serves verified metadata to an incoming
peer`. It checks:

- that the advertisement carries `ut_metadata` and `metadata_size`;
- `MetadataNotNegotiated` before the remote handshake;
- four data responses, then a reject;
- no advertisement for a private torrent.

**Red/green:** without the fix it fails with `expected 1, found 0`.

**End-to-end repro, macOS, from the extracted tarball:** I replayed Tofu's call sequence:
`apply_settings`, `listen_tcp 0.0.0.0:0`, then `start` with `defer_storage`,
`dynamic_selection`, `keep_discovering`, `seed_after_download` and `resume_existing`, then
`admit_storage`, `set_rate_limits` at 64 KiB/s and `connect_peer`.

- I then connected a raw peer that sends the same handshake as `idle-peer.ts`.
- **Before the fix:** the reply has `ut_metadatai0` and the connection closes after 3006 ms.
- **After the fix:** the reply has `ut_metadatai1` and `metadata_sizei714`, followed by four
  `msg_type 1` replies, then rejects.

## Tofu: "a lost DHT SOCKS association never rebuilds the network" (intermittent)

This is not diagnosed and no engine change was made for it.

- **Local runs:** it passed 8 of 8 times locally (8–10 s each, three runs at a time). I could
  not reproduce the failure.
- **Linux (linux3.log):** the test body ran to the end. The run took 17.3 s, which is the
  normal body time (about 9 s) plus the 8 s SIGKILL deadline in `tests/helpers/app.ts`
  `stop()`. So the application's shutdown most likely hung and was killed.
  - The `SuppressedError` means at least two disposers threw. Bun does not print the inner
    errors.
- **macOS (mac4.log):** the 30 s test timeout probably cut off one of the 15 s `waitFor`
  calls before it could throw with its last value.

The CI output therefore lacks the information needed to tell an engine problem from a fixture
problem. The Tofu thread message has a diagnostic patch.

## Gates

- **Passed:**
  - `zig fmt --check build.zig src`;
  - `zig build sdk-cross -Doptimize=ReleaseSafe` (includes `zig build`);
  - `zig build test-integration`: 379 pass, 5 skipped.
- **Full `zig build test --summary all`** in the clean worktree:
  - **First run, at `2dd12e2`:** 7240/7255 passed, 6 failed.
    - Five were `integration outgoing PEX` tests that pinned the old `ut_metadatai0` handshake.
      They were updated in `ea1d50a`, which builds the expected text from the fixture's info
      length.
    - One was `seed handoff v2: a leecher stays connected across auto-seed…`, a timeout that
      also fails 2/10 at `35c1cc5`, before this change. It uses the pure v2 path, which this
      change does not touch.
  - **Rerun of the failed steps, at `ea1d50a`:** 25/25 steps succeeded.
- **Smoke test, macOS arm64, from the extracted tarball:**
  - the BEP 9 repro above;
  - an 8 MiB seed→leech transfer with Tofu's capacities: 214 ms, SHA-256 checked.
- **uTP fuzzing:** not run. No uTP source changed.

## Not run / known limits

- **No Linux or Windows binary was run here.** Tofu's PR #44 CI is the check for those
  platforms.
- **Tofu's own test suite** was not run against this tarball, since Tofu is read-only here.
  On macOS the target test also passed before this fix, because there the torrent completes
  first.
- **The `seed handoff v2` flake** is pre-existing and was not investigated.
- `bun run check`: pre-existing TS and biome errors.

## Commits since 756fc4a

| commit | message |
|---|---|
| 35c1cc5 | docs(release): hand off SDK checkpoint 20261205d from tag sdk-20261205d-756fc4a |
| 2dd12e2 | fix(swarm): serve BEP 9 metadata to peers while downloading |
| ea1d50a | test(pex): expect ut_metadata in the download extension handshake |
