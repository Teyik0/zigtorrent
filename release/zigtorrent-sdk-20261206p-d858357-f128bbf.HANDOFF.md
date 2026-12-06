# zigtorrent SDK checkpoint 2026-12-06p

**Tarball:** `zigtorrent-sdk-20261206p-d858357-f128bbf.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `f128bbf35aaec71a5a05954773dea380eb7698b2d67e98f653673e25d329dea9`
- **Commit:** `d858357` on `stabilize/sdk-baseline`, tag `sdk-20261206p-d858357`.
  Built in a clean detached worktree; `git describe --tags --dirty` gives
  `sdk-20261206p-d858357` before and after the build.
- **Build:** gates first, then `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied
  over `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6.
- **Includes:** checkpoint 20261206o plus the fix below.
- **Changed package files:** all native binaries and the wasm. No TypeScript or public API
  change.

  | platform | SHA-256 |
  |---|---|
  | win32-x64 | `d4b8960c4a1b5932530cdc77ffb6bac333d786492719f548970c3c5259209eb3` |
  | linux-x64 | `2cb0ad73636fc96e2b84a0de779ac2597bb76def9e74e921c307ab293969d1ef` |
  | linux-arm64 | `a5c5969bd355ad99434ede21b4c4f027b6e6c2e42b43ec95b1d95bee832bae0e` |
  | darwin-arm64 | `470c1b9a84477130c6981795fb15bb536c63a4df084b86dde49ed44800c39fe9` |
  | darwin-x64 | `35afe9b2b3a366405a1d6cdfd4bcab439e0b13ed74c0fd221cd2b769943e12e9` |
  | wasm | `c7ca73edc20e0d8f09e741b37b2c8bad7b2241e87551668f2281a11bb3634f95` |

- **Windows symbols:** `zigtorrent-sdk-20261206p-d858357-win32-x64.pdb`.
  - SHA-256 `458ae67742b8a4693e1cbe8306d807948b41c818834b3a1a66473b587a42f80d`.
  - CodeView GUID `{0B13F012-21FC-A21A-4C4C-44205044422E}`, age 1. It matches the win32 addon.

## A file priority change dropped every peer and reset fresh inbound connections

**Symptom (Tofu, all platforms, frequent on Windows CI):**

- `network.test.ts` "torrent bandwidth, live IP bans…": a raw inbound peer was accepted and
  routed, then closed without a handshake and without an alert.
- At the same moment, the outgoing peer of the same handle was disconnected with `Canceled` and
  redialled about 35 ms later.
- The trigger was Tofu's `set_file_priorities(handle, [4], { first_last: true })` right after
  resume.

**Root cause (`src/session/swarm.zig`):**

- A dynamic-selection download runs in swarm epochs. Any file policy request
  (`set_file_priorities`, or a stream reservation change) notified the swarm, and the epoch
  returned `.policy`.
- The epoch's `defer` then:
  - cancelled every worker (`select.cancelDiscard()`): each connected peer was dropped with
    `Canceled`;
  - ran `close_inbound`: routed inbound connections still waiting for a worker were closed with no
    alert.
- `run_controlled_loop` then applied the update and started a new epoch, which redialled the
  peers.
- This affected every user who changes file priorities or first/last-piece priority during a
  download. Peers that had connected to us inbound could not be redialled at all.

**Fix (`09cdf62`):**

- When the requested file set equals the applied one, the update is applied inside the epoch:
  - new `file_policy.Controller.take_retargetable_work` returns `.restart` when the set changes,
    `.idle` when there is nothing to apply, or the work;
  - new `swarm_policy.Context.retarget` installs the priorities and `first_last` and retargets the
    scheduler with leases kept. This is the mechanism live piece priorities already used
    (`sync_live` → `retarget_live`).
  - All of it runs under the swarm mutex, which is the same lock workers take to pick blocks. No
    storage reselection and no upload workspace reset are needed, because the file set is
    unchanged.
- Covered in place: priority values, `first_last`, and stream reservation work without a set
  change. Workers, their connections and queued inbound peers survive. Pieces already leased stay
  leased.
- **Still restarts the epoch:**
  - an update that selects or deselects files, because it reselects storage: files are created
    and boundary pieces are invalidated;
  - a stream deadline expiry;
  - an update that leaves a stream flush pending;
  - any in-place failure, which falls back to the full apply.
- **Behaviour change:** an in-place update no longer re-arms the transfer deadline
  (`policy_timeout_ms`). The old restart did so as a side effect.
- **Not changed:** v2 and hybrid-v2 downloads (`v2_download.zig`) have their own policy path.

**Alternative not taken:** applying set-changing updates in place as well, as libtorrent's
`prioritize_files` does. That needs storage reselection and upload invalidation while workers
write blocks, which is a much larger concurrency change.

## Earlier hypotheses, all ruled out

- **Rate limits do not gate handshakes:** `exchange_extensions` writes the handshake and the
  extension hello directly.
- **The Windows AFD peek from o is not involved:** the same failure reproduces on macOS.
- **No listener state survives `listen_tcp_stop`:** `--relisten` reproduces Tofu's settings and
  the second listener, and passed 10/10.
- **No port collision:** I briefly suspected a Windows port collision with a non-exclusive
  `0.0.0.0` listener. Tofu's counters (accepted 1, routed 1) ruled it out, so that change was not
  shipped.

## Network test: `sdk/tests/inbound_during_transfer_network.ts` (`d858357`)

- `--paused`: Tofu's order:
  - start with `defer_storage`, then rate limits;
  - pause, `admit_storage`, resume;
  - `connect_peer`, then `set_auto_managed(true)`.
- `--priorities`: `set_file_priorities([4], { first_last: true })` at three points:
  - at admission;
  - after `connect_peer`;
  - at the same moment as the raw inbound probe.
- `--relisten`: opens and stops a first listener with Tofu's settings (encryption enabled, uTP,
  `connections_limit` 200, empty IP filter) before the real one.
- **A round fails when** the probe gets no extension handshake with `ut_metadata`, or the
  outgoing peer of the round's handle was disconnected with `Canceled`.
- Results, `--paused --priorities --rounds=30`, macOS arm64:

  | addon | rounds passed | inbound probes reset | outgoing peer cancelled |
  |---|---|---|---|
  | checkpoint o | 0/30 | 24 | every round |
  | this fix | 30/30 | 0 | never |

- Run it on Windows with
  `bun inbound_during_transfer_network.ts bun --sdk=@zigtorrent/sdk --paused --priorities --rounds=50`.
- It is part of the SDK network suite in `build.zig`.

## Tests

- **New:** "swarm policy: a priority update that keeps the file set retargets with leases kept".
  - A set-preserving request (`[1, 7]` with `first_last`) retargets with piece 0 still leased and
    is finalized.
  - A set-changing request (`[0, 7]`) returns `.restart` and stays pending.
- The existing "swarm policy: a requested update joins both leased workers…" test still ends its
  epoch, because it deselects the only file.

## Gates

- `zig fmt --check build.zig src`: passed.
- Full `zig build test --summary all` in the main checkout on this code: 25/25 steps,
  7292/7301 tests passed, 9 skipped.
  - After that run, one test's error name changed from a new `TestExpectedRetarget` to std's
    `TestUnexpectedResult`, so that no new error code is generated. That test was re-run.
- **In the clean seal worktree:**
  - `zig fmt --check`, `zig build`, and `zig test src/root.zig` filtered to `swarm` and `policy`:
    308 passed;
  - `zig build test-sdk-unit`: 13/13 steps, 365 Bun tests and 8 Node tests passed.
  - The full suite was not repeated there: it needs about 3.5 GB of cache, and only about 4.5 GB
    was free.
- `zig build sdk-cross -Doptimize=ReleaseSafe`: passed. darwin-arm64 is the 6.8 MB ReleaseSafe
  build.
- **Smoke tests from the extracted tarball, macOS arm64:**
  - `inbound_during_transfer_network.ts --paused --priorities`: Bun 10/10 and Node 5/5;
  - the same script in its default mode: Bun 5/5;
  - `v2_file_policy_network.ts`: 17 cases passed.
- **Not run:**
  - anything on Windows;
  - Tofu's suite;
  - the uTP fuzz gate (no uTP code changed);
  - the full `zig build test-sdk`.

## Pre-existing failures found (also on checkpoint o)

These SDK network tests fail identically with checkpoint o's addon, so p did not cause them:

- `file_policy_network.ts`
- `streaming_network.ts`
- `partial_seed_network.ts`
- `multifile_network.ts`

**Cause:** their mock peers expect a plaintext `\x13BitTorrent protocol` handshake, but the
engine dials with MSE encryption. This is the same stale-mock problem as `large_piece_network.ts`
in the n HANDOFF. Real engine-to-engine transfers pass. The mocks need a plaintext policy or MSE
support; they are not fixed in p.

## Commits since 02821eb (checkpoint o HANDOFF)

| commit | message |
|---|---|
| 67dde48 | test(sdk): connect a raw inbound peer during a rate-limited transfer and require its handshake |
| ae3b6d3 | test(sdk): order the inbound probe like Tofu and require its extension handshake |
| 09cdf62 | fix(swarm): apply file priority changes that keep the file set without dropping peers |
| d858357 | test(sdk): change file priorities while a raw inbound peer connects and require no dropped peer |
