# Native Fast Extension (BEP6)

Status: peer state and static v1/v2 seed sessions integrated over TCP/uTP.
Independent interoperability, SDK and global snapshot qualification remain open.
Dynamic, super-seed, swarm download, magnet and RTC paths remain Fast OFF.

Primary specification: https://www.bittorrent.org/beps/bep_0006.html

## Current implementation

`src/peer/fast.zig` provides bounded canonical IPv4 allowed-fast generation,
bounded sets and a caller-buffer upload ledger. A request occupies a slot until
its piece or reject is successfully sent. Duplicate live requests and capacity
exhaustion are explicit connection errors. Cancellation marks a pending reject;
it never silently drops an obligation. Choke marks all non-allowed requests for
rejection. Unknown cancellation is harmless. Response validation rejects a second
completion, unknown response and piece completion after rejection was selected.
The session must close on partial/failed writes; it must not retry a partially
written frame on the same byte stream.

`src/peer/state.zig` embeds eight upload slots per peer, independently tracks the
local upload allowed set and remote download allowed set, and registers Fast
requests in its receive path. `upload_choke` updates obligations;
`send_upload_response` validates before send and commits only after send succeeds;
`send_upload_rejects` drains marked rejects. Storage/rate failures must explicitly
select rejection or close the connection. Callers must not bypass these helpers
when Fast is enabled. Allowed-fast is permission, not availability or discovery.

Existing download negotiation, mandatory initial availability, unsolicited piece
and reject handling, have-all/none, advisory suggest, and allowed-fast request
scheduling remain in place. Fast request expiry and DontHave now preserve pending
response obligations. Expiry still returns Timeout to the session: close the
connection rather than reuse the slot and confuse a late response with a retry.
No dependency, runtime allocation, recursion or code comment was introduced.

## Initial session delta sent to core (superseded by integration below)

Owner contacted directly, copying coordination. No shared session file edited.

1. Keep Fast off until the complete selected path is connected.
2. Negotiate the exact reserved bit bilaterally before processing wire messages.
3. Teach tcp.Channel.receive and seed_receive.poll to use decode_with_options,
   with fast_enabled default false and set only for the negotiated connection.
4. Send exactly one initial bitfield/have-all/have-none before other messages.
5. Configure Peer negotiation and any separate receiver consistently.
6. Route piece sends through Peer.send_upload_response, including rate-queue
   flushes. Convert unavailable data and bounded-resource denial into rejects.
7. On upload_cancel remove the rate queue item and drain send_upload_rejects.
   On upload_reject drain the same helper. Never clear Fast obligations silently
   on not-interested or choke. Send choke before upload_choke and reject drain.
8. Keep super-seed, magnet, incoming, RTC or other paths off until separately
   connected; do not infer their coverage from seed or download coverage.

Affected owner files: seed, v2_seed, seed_server, swarm, incoming routes and shared
channel/seed receiver. SDK and build/root remain core-owned. RTC was informed that
no Channel behavior or Reader/Writer seam has been changed by this work.

## Verification record (2026-11-06)

- `zig test src/peer/fast.zig`: exit 0, 17 tests passed.
- `zig test src/peer/state.zig`: exit 1, import outside module root; retained here
  as a failed invocation, replaced with the dedicated root below.
- `zig test src/peer_fast_test.zig --test-filter fast`: exit 0, 14 tests passed
  before the final send helper test was added.
- `zig test src/peer_fast_test.zig`: exit 0, 120 tests passed before the final
  send helper test was added, including related download/window/codec coverage.
- `zig fmt --check build.zig src`: exit 0 before the final send helpers.

The dedicated entry is `src/peer_fast_test.zig`. Production fast and state modules
already have root imports, so their tests remain reachable by zig build test.
Full build/test, SDK, v1/v2 independent Fast TCP/uTP transfers and snapshot source
hashes are pending the core build lane and integration. Earlier archived native
transfer results do not qualify these mutable sources. No global fuzz campaign,
addon replacement or large artifact was started. No frozen artifact was changed.

### Final focused gate

`zig test src/peer_fast_test.zig`: exit 0, 123 tests passed, including the final
piece/reject send failure, duplicate response and queue exhaustion tests.
Evidence: `tests/fast/peer-20261106.log`. Source fingerprints after formatting-only
line wrapping: `tests/fast/peer-20261106.sha256`. `zig fmt --check build.zig src`
then passed (exit 0). These are focused peer tests, not a frozen engine snapshot.
The exact, unapplied decoder delta is `docs/native-fast-channel.patch`, sent to
core for application or an editing window. No shared file was edited.

### Additional session audit

v2_seed's serve_requests decodes raw frames directly after the BEP52 hash-message
dispatch. It needs negotiated decode options too, and hash messages must not bypass
mandatory initial availability ordering. Both seed implementations currently send
the extended handshake before bitfield: Fast activation must reorder this.
The upload rate queue has 512 entries while the initial Fast peer ledger has eight;
Fast request_queue_max advertisement must be capped to fast.uploads_max, rather
than continuing the rate queue's 512 advertisement. Super-seed withdrawal contains
silent returns in upload helpers; keep that mode off until those become rejects.

## Integrated session handoff

Core granted a shared editing window. The decoder patch has now been applied to
`src/net/tcp.zig` and `src/session/seed_receive.zig`. Their defaults stay false.
No changes were made to Channel deadlines, EOF/truncation, finish_or_abort,
seed_server's tcp_listener bind or incoming_seed's shared routing.

`src/session/seed.zig` and `src/session/v2_seed.zig` now advertise and negotiate
Fast only for static sources without super-seed mode tracking. Their local
bitfield precedes extended handshake when Fast is negotiated. Reqq is capped at
eight. IPv4 allowed sets use the canonical generator and remote connection
address; IPv6 retains Fast semantics without sending an IPv4 allowed set.

A borrowed Peer pointer in each session Source routes all immediate, cached and
staged piece responses through the ledger helpers, including queued rate uploads.
Cancel removes queue entries and drains marked rejects; denied requests drain
rejects too. Not-interested no longer silently clears a Fast queue. Unavailable
pieces produce explicit rejects. Invalid ranges, duplicate outstanding requests,
capacity exhaustion and malformed initial availability close the peer connection.
Storage integrity and cancellation errors retain their original error paths.
The v2 raw-frame decoder uses negotiated options, and hash requests cannot precede
initial availability when Fast is enabled.

`src/session/swarm.zig`, seed_server and incoming_seed were inspected but not
changed. Swarm, dynamic/live Engine sessions, super-seed, magnet and RTC remain
unadvertised; this is deliberately not a claim of full engine or BEP6 completion.

### Real socket verification

`zig test src/fast_session_test.zig --test-filter 'fast session'`: exit 0,
six tests including four actual v1/v2 TCP/uTP socket scenarios. V1 exercises
allowed data during choke and explicit unavailable rejection. V2 exercises allowed
data during choke, cancellation after completion, then a second request after
unchoke. Evidence: `tests/fast/session-v1-v2-20261106.log`.
The remote side uses native wire helpers, so these are not independent libtorrent
interoperability results. Authenticated source bytes are checked before sending.

The first v2 compile failed because try appeared inside defer; corrected with
bounded best-effort finish_or_abort. Failure retained in
`tests/fast/session-v2-first-compile-20261106.log`. The preceding v1-only pass is
`tests/fast/session-v1-20261106.log`. Final relevant source fingerprints are
`tests/fast/session-20261106.sha256`.

Targeted fmt passes for all changed Zig files. The final global
`zig fmt --check build.zig src` returns 1 for concurrently owned
`src/rtc_peer_probe.zig`; that file was not edited here. Earlier global fmt passed.
No full build/test or SDK gate was launched: the lane is core-owned and disk
reserve reached 796 MiB. No cache or another worker's artifact was deleted.

### Remaining reception gates

- Independent v1/v2 TCP/uTP Fast interoperability, including hostile cancel/choke,
  duplicate/range/capacity and rate-queue scenarios against the integrated source.
- Enable and qualify dynamic/swarm download, magnet, super-seed and RTC paths
  individually before announcing Fast there.
- SDK tests and global build/test on a single frozen source snapshot, owned by
  core. Native socket passes above must not substitute for that gate.
