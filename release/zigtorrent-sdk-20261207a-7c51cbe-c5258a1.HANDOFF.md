# zigtorrent SDK checkpoint 2026-12-07a

**Tarball:** `zigtorrent-sdk-20261207a-7c51cbe-c5258a1.tgz` (read-only; earlier checkpoints kept).

- **SHA-256:** `c5258a1f6f707a298562ba2f8a45d6f9696e97f097ef2ef2815a07fd55b55a81`
- **Commit:** `7c51cbe` on `stabilize/sdk-baseline`, tag `sdk-20261207a-7c51cbe`.
  Built in a clean detached worktree; `git describe --tags --dirty` gives
  `sdk-20261207a-7c51cbe` before and after the build.
- **Build:** gates first, then `zig build sdk-cross -Doptimize=ReleaseSafe`, darwin-arm64 copied
  over `native/zigtorrent.node`, then `bun pm pack`. Zig 0.17.0, Bun 1.4.6, Node 24.4.0.
- **Includes:** checkpoint 20261206q plus the fixes below. No TypeScript or public API change.

  | platform | SHA-256 |
  |---|---|
  | win32-x64 | `261668d7c9c95db300e4d27c35fd20d8a446a43aa47f4bbf4ef4504e663fd294` |
  | linux-x64 | `c010ae6897dc6a29349f841cddbf4d08b412a015308308f4b1f2e9c51c0b642d` |
  | linux-arm64 | `a355399dc3f439a8595775c39efcba63f78400950f810b983a547bb013234ec7` |
  | darwin-arm64 | `4c0f980a89a5a146006944dafe724de4c52890c0055fbdd6ff85c70c68696b31` |
  | darwin-x64 | `0a7449b56611b722011e8287369ed706f2eb0fa7b2ec261418d6b4256172851e` |
  | wasm | `1a4e739e42c637e84930400c8056fe287dfed89d4704f520f81e437a1df3698d` |

- **Windows symbols:** `zigtorrent-sdk-20261207a-7c51cbe-win32-x64.pdb`.
  - SHA-256 `645303a990b53503080846ed58ae2236c7a3ff3142cc13f4c09c13f2f2171c20`.
  - CodeView GUID `{1603AF76-34EB-9170-4C4C-44205044422E}`, age 1. It matches the win32 addon.

## Real-peer transfers stalled with every byte received (Tofu macOS CI with q)

**Symptoms (Tofu, macOS-15 runners, one flaky test per run):**

- `lifecycle.test.ts` watched-folder: `received` 65536 of 65536, `pieceMap [0,1,1,1]`, the seed
  connected and unchoking us (`IC`), no new request for piece 0.
- `zig-sdk.test.ts` "streams flushed bytes" and `network.test.ts` super-seeding: 30 s timeouts.

**Root cause: checkpoint p's in-place retarget (`09cdf62`) broke two assumptions.** Before p, any
file policy wake ended the swarm epoch, which dropped every piece slot and re-attached the policy
signal. Since p, a wake that keeps the file set retargets in place and the epoch continues.

1. **A piece verified during a policy wake was lost.** `commit_required` refuses to write while
   `policy_interrupt` is set, but it kept the piece's picker slot (every block `finished`) and its
   scheduler lease. In the continuing epoch nothing rewrites, re-verifies or re-requests that
   piece. Workers see the lease as "busy" and wait, so the transfer idles forever with the peer
   connected and `received == length`. This is exactly the lifecycle state above.
2. **Later wakes in the same epoch were swallowed.** `file_policy.Controller` clears
   `wake_queued` only on `attach` and `detach`. After one in-place retarget, every later change
   in that epoch stayed pending without waking the swarm. That covers priority updates,
   `release_range`, read fences and the completion flush. A streaming transfer therefore waited
   on a fence or flush that was never processed. `set_file_priorities` then returned
   `FilePolicyBusy` for the rest of the epoch.

Each piece commit can wake the policy (`count_piece` → `update_counts` / `stream_progress`), and
streaming calls wake it more. The window is the time from the wake to the epoch loop's retarget.
It is microseconds locally and wider on a loaded runner, which is why only macOS CI hit it.

**What is proven and what is not:**

- The mechanism is proven deterministically. In unit tests the new tests fail without the fix
  and pass with it. At SDK level (table below), a build with only fix 2 reproduces Tofu's
  signature.
- Locally I could not reproduce Tofu's exact CI failures, even under CPU stress:
  - lifecycle watched-folder: 40/40 with q;
  - Zig SDK streaming: 40/40 with q, 30 of them under 8 CPU burners.
- In the lifecycle test the only wake I observed locally is the completion flush. Which wake
  discarded piece 0 on CI is therefore inferred, not observed.
- The super-seeding stall is attributed to the same mechanism by symptom only. Its leeches are
  Tofu dynamic-selection downloads.

## Fixes (`d5e8627`)

- **Lost piece:** `commit_required` now drops the slot and releases the lease when it refuses a
  piece during a wake, as it already did for an unwanted piece. The piece is requested again after
  the retarget. The cost is a re-download of the pieces that finished inside a wake window.
- **Swallowed wakes:** new `Controller.acknowledge` clears `wake_queued`. `retarget_in_epoch`
  calls it after clearing the interrupt and before taking work, so any change made after that
  point wakes the epoch again.
- **Hardening for the same stuck state:** if a worker fails after a block reached `writing`, for
  example on a storage write error, `accept` now abandons the piece (drops the slot and releases
  the lease) instead of leaving it stuck while the epoch keeps redialing the peer.

## Tests

- **New Zig tests:**
  - "swarm: a piece finished during a policy interrupt is requested again";
  - "swarm: a piece whose storage write fails is requested again";
  - "file policy: an acknowledged wake lets a later change wake the same epoch".

  All three fail without their fix.
- **Updated Zig test:** "webseed scheduler commit gate rejects policy interruption before
  storage" now expects the lease to be released.
- **New SDK network test:** `sdk/tests/retarget_storm_network.ts` (`7c51cbe`), registered in
  `build.zig`.
  - It runs a seed process with a 2 MiB torrent and 16 KiB pieces. The leech is started the way
    Tofu starts a watched-folder torrent: `defer_storage`, `dynamic_selection`,
    `resume_existing`, `sequential_download`, `seed_after_download`, then `set_auto_managed`,
    `admit_storage` and `connect_peer`, at 1 MiB/s.
  - During the transfer it calls `set_file_priorities([4]/[7])` every 1 ms.
  - A round passes when the transfer finishes with every piece verified and accepted changes
    outnumber `FilePolicyBusy`.
  - Run it with `bun retarget_storm_network.ts bun --sdk=@zigtorrent/sdk --rounds=10`.

  | addon | rounds passed | detail |
  |---|---|---|
  | checkpoint q | 0/4 | finished, but 275–1910 `FilePolicyBusy` against 7–19 accepted |
  | fix 2 only | 1/4 | 3 stalls: all bytes received, 118–127 of 128 pieces verified |
  | this checkpoint | 10/10 Bun, 3/3 Node | all accepted, 0–2 busy |

## Gates

- **Main checkout:**
  - `zig fmt --check build.zig src` and `zig build` passed.
  - Full `zig build test --summary all`: 7301/7311 passed, 9 skipped, 1 failed. The failure was
    "seed handoff v2: a leecher stays connected across auto-seed and keeps receiving data"
    (Timeout).
  - A direct `zig test src/root.zig -lc` run then timed out on that test and on "engine
    storage: 6000 file v2 download seeds automatically from the peer arena". Both pass 3/3 in
    isolation, and the seed handoff filter passes 5/5.
  - They are v2 paths: `v2_*` imports only types from `swarm.zig`, not the changed transfer path.
    Treat them as load timeouts. They were not re-checked against q under the same load.
  - A rerun of the `zig build test-unit` step was stopped at a 30-minute tool limit without
    output.
- **Clean seal worktree:**
  - fmt and build passed;
  - `zig test src/root.zig` with the `swarm` and `policy` filters: 312 passed;
  - `zig build test-sdk-unit`: 13/13 steps.
  - The full suite was not repeated there: disk dropped to about 2–5 GB free.
- `zig build sdk-cross -Doptimize=ReleaseSafe`: passed. darwin-arm64 is the 6.8 MB ReleaseSafe
  build, and the tarball's legacy `native/zigtorrent.node` equals it.
- **Smoke tests from the extracted tarball, macOS arm64:**
  - `retarget_storm_network.ts`: Bun 10/10.
  - Libtorrent-seed repros with Tofu's watched-folder call sequence: 0/30 stalls. With the
    1 ms priority storm: 0/10.
  - Tofu tests in a scratch clone of Tofu `e7dd76a`, with only the addon swapped:
    - `lifecycle.test.ts` watched-folder: 10/10;
    - `zig-sdk.test.ts` "streams flushed bytes": 10/10;
    - `network.test.ts` super-seeding: 5/5.

    Tofu itself was not modified.
- **Not run:**
  - anything on Windows or Linux;
  - Tofu's full suite;
  - the full `zig build test-sdk`;
  - the uTP fuzz gate (no uTP code changed).
- **Pre-existing failures:** the stale MSE mock tests listed in the p HANDOFF are unchanged.

## Commits since 8c053dc (checkpoint q HANDOFF)

| commit | message |
|---|---|
| d5e8627 | fix(swarm): re-request pieces lost to a policy wake and re-arm in-place retargets |
| 7c51cbe | test(sdk): retarget priorities during a Tofu-style transfer and require every piece and change |
