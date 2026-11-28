# Proposed RTC test lane, 2026-11-07

NOT AUTHORIZED TO RUN. The preceding core lane ended, but reserve is below 2 GiB.
RTC is next in the proposed queue only. Start requires both recovered reserve and
an explicit core handoff naming the command. No compiler, probe or fixture was
launched to prepare this note. A later `df` result alone grants no permission.

## First command: owned-timeout and borrowed-message regression

From the repository root, after explicit assignment:

```sh
zig test src/rtc_peer_test.zig --test-filter 'rtc connection: stream reader' > /tmp/zt-rtc-owned-timeout-targeted.log 2>&1
```

One writer only; no parallel probe build or network fixture. Use the existing
compiler caches, without deleting or compressing other owners' objects. This
filter selects the in-memory native RTC stream regression, not the real-UDP test.
It checks fragmented/coalesced reads, rejected relative/non-awake setters that
preserve the previous deadline, expiration, exact loan release, alias rejection,
EOF/truncation and cancellation. The SCTP import sentinel may also be selected by
the toolchain; it is not another stream behavior test.

Budget estimate, not measured on a rebuilt cache: allow up to 1 GiB additional
compiler/cache/link temporary space for this cold targeted root, with the final
test executable in the low tens of MiB or less. Require at least 4 GiB free at
handoff for this initial conservative reservation. Never start below 2 GiB.
If core grants a different bounded budget, follow that explicit assignment.
No benchmark or compiler-load performance comparison is included.

Success requires a terminal exit zero, the named behavior actually executed and
passed (a zero-test run is failure), no panic/signal/worker error, and complete
stdout/stderr retained. Record exact command, UTC start/end, source hashes before
and after, and actual artifact/cache growth. Any source drift makes qualification
inconclusive; compilation failure remains a failure. Historical November 6 passes
do not substitute for this run. Return the lane with its terminal result before
requesting the next command. Do not auto-chain the commands below.

Current owned inputs are pinned in
`verification/native-rtc-integration/owned-timeout-source-only.json`. This is an
owned-source handoff, not a complete frozen import closure. Capture the actual
import closure/shared dependency hashes for qualification and detect changes;
do not claim that the mutable worktree is an immutable snapshot.

## Later separately assigned steps

1. Broaden to `zig test src/rtc_peer_test.zig --test-filter 'rtc connection:'`.
   This includes the real local UDP fixture: its assignment must explicitly allow
   network fixtures. Check full message/limit/fingerprint/lease behavior and report
   behavior tests separately from import sentinels.
2. Compile the seeding diagnostic, separately:
   `zig build-exe src/rtc_peer_probe.zig -femit-bin=/tmp/zt-rtc-peer-probe`.
   Record exit status, source set and executable SHA256/size/mode. A built probe
   alone is not transfer interoperation. Its current CLI takes bind address,
   offer-SDP file, torrent file, content file and the local 20-byte peer ID as hex.
3. Only with a fixture/browser grant, run the independent reference harness:
   `node tests/reference/rtc_peer.mjs --probe=/tmp/zt-rtc-peer-probe --tracker-reference=/Users/teyik0/Documents/Tofu/node_modules/bittorrent-tracker`.
   This writes a fresh 512 KiB input and logs into its reported unique temporary
   directory. It opens loopback HTTP/WebSocket/STUN services and awaits the browser.
   Reference package availability and pinned hashes must be checked first. Its
   final JSON verdict must be true, with exact 524288-byte content/hash, native
   exit zero without signal, no native error, correct accounting and clean teardown.
   Quota exhaustion, timeout, missing browser result and forced termination fail.
   Record the Node signaling proxy limitation; it is not native tracker ownership.

The first independent attempt failed on mDNS-only admission. Numeric candidate
selection alongside unsupported candidates and the real local STUN reference
remain untested changes. Preserve the earlier failure; do not rewrite its SDP or
enable capability flags to bypass this gate. Wider cancellation/backpressure/range
scenarios follow only after the exact independent happy path is established.

Required global fmt/build/test, native Engine/SDK adoption, idle-budget propagation,
native signaling and integrated package qualification remain separate core-owned
gates. RTC and Fast-on-RTC stay off. No build/root/Channel/shared integration change
is authorized by this test plan.
