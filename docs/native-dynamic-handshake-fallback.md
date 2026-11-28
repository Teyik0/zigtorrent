# Late peers during an imported v2 handshake

The preceding combined963 addon still fails when a TCP peer accepts and reads
the local handshake but sends no bytes, and a healthy other-family C++ uTP source
is injected only then. With2500ms globally and5000ms per peer, it expires with
72770 total bytes, zero received/written/verified bytes and two peer errors.
The original failing run, source, binary provenance and fixture preparation
mistake are retained in verification/dynamic-handshake-fallback.

The native correction opens a live v2 peer in one temporary task from the existing
startup I/O pool. The caller waits on completion with bounded25ms polls, drains
new live contacts transactionally and only shortens the pending candidate budget.
It cancels and joins the blocked opener when that share expires, allowing another
known family before the original global deadline. A completed result is handed
off exactly once; an unclaimed successful result receives the same bounded TCP
half-close/drain before local close. Peer, authentication and caller cancellation
errors keep their existing classification. No heap allocation, dependency,
workspace or OS worker is added after startup. At most one extra temporary task
is needed for each currently opening live v2 data connection.

The socket latency regression fails against the preceding source and passes with
the correction. The final focused set passes67 tests, including cancellation,
unclaimed completed success and explicit remote EOF. The latency regression also
runs with the real fixed startup Runtime: pool calls/releases balance, no denial
or slots in use, and its peak remains24 including warm-up. These bounds do not
qualify five active product jobs or replace broader resource tests.

Four Bun and four Node independent C++ cases pass for imported pure/hybrid and
both family directions, recovering from a silent handshake through auto/uTP.
A new SDK matrix mode also passes four Bun auto/uTP and four Node TCP exact-file
cases. Typecheck passes. The complete v2 engine SDK passes Bun, and the later
cleanup refinement also passes Node and both C++ runtime matrices. Earlier C++ and SDK runs predate
the final unclaimed-result cleanup; final-named results are recorded separately.

The combined963 data-path checkpoint remains independently frozen: native23/23,
2354 tests passed/one skipped, audit, SDK auto17/17 and family53/53 with172 cases.
Its complete SDK graph has observed EndOfStream and explicit NoSpaceLeft
failures; no complete SDK or package qualification is established, and it excludes
this handshake correction. This correction will have its own immutable964 source
and global gates. No whole SDK, package, Tofu migration or performance success is
claimed by these focused checks. The dedicated browser/WebRTC integration,
capacity/logical ownership, other product APIs, hybrid dual-swarm, broader WAN/TLS
and renewed final lifecycle/performance validation remain required.

The964 source is now frozen and its archives verify readback. The source delta
also includes a concurrent uTP README update, preserved without modification or
benchmark attribution. Final CLI/native/audit/SDK qualification has not started:
the current volume is down to about130MiB. The963 full run's collector itself
fails ENOSPC after recorded SDK failures, before the child final status is
captured; no complete-step count is claimed. The conditional963 package refuses
to build. An8GiB local location/free-space request is pending. Goal remains active.

Recovery after the storage interruption: the user restored about7.9GiB free.
All964 frozen input hashes still match; the working tree differs only in later
documentation. The robust capture runner is now wired into the964 qualification,
with process-group timeout/cleanup, reserved terminal status and atomic status
publication. Its nine macOS tests pass again with complete persisted logs.
Runner, tests and qualification scripts are archived in verifier-inputs.tar.gz,
with readback hashes in verifier-manifest.json. The final qualification is now
running serially in qualification-recovered.log; no global success is assumed.
Older ENOSPC/EOF failures and unqualified package state remain preserved.

Recovered964 format/build and full native now pass23/23:2358 tests passed and
one skipped. The complete I/O audit matches every reported963 field, and all964
source hashes still match. Terminal records report complete logs, no capture
error and no timeout. SDK auto/family/full are running serially; the package
consumer pipeline will run only after full SDK success. No package, product or
performance completion is claimed at this stage.

Recovered964 now passes the complete SDK graph161/161, auto17/17 and expanded
family59/59, in addition to native23/23 with2358 passed tests/one skip and audit.
All frozen source hashes remain unchanged; source and binary archives verify
readback. Addonfa93d2bc90dfcaebacb7c68dd55078918629acf9e98922135731df7b52d098c5.
The default package-name consumer checks are running separately; no package
qualification, production Tofu migration or performance closure is yet claimed.
Earlier EOF/ENOSPC failures are retained and not relabeled as passing.

The964 local package is now qualified at /tmp/zt-live-handshake-sdk:75 files,
16/16 default package-name Bun/Node consumer groups, including late handshake,
late live/PEX prefix recovery and independent C++ auto transport. Every package
file hash and the archive contents verify readback. Archive SHA256:
c0d85bf68597e645c7d0857e93002e4588c57f7af575b3e65207fd8e5e5d0a34.
This remains a local macOS aarch64 SDK checkpoint, not production Tofu migration,
portable deployment, browser/WebRTC completion or new performance evidence.
