# Bounded tracker lifecycle for downloads

CLI get, magnet/magnet-resume and native SDK magnet downloads retain their attempted
UDP sessions and HTTP tracker records until the execution ends. Started, periodic, completed and
stopped events use the existing [BEP 15](https://www.bittorrent.org/beps/bep_0015.html)
wire client and [BEP 3](https://www.bittorrent.org/beps/bep_0003.html) lifecycle.
This remains partial protocol support, not a claim of full interoperability.

## Ownership and timing

`tracker/download_lifecycle.zig` owns at most 64 fixed records keyed by resolved
address, URLData and advertised TCP port. A record retains its UDP socket, source
port, execution peer ID/key and connection ID. The shared client renews an expired
connection ID rather than reusing it after 60 seconds. All URLData slices borrow
from retained configuration. Admission and oversized URLData fail explicitly.

Discovery uses started until confirmed. The periodic task runs during both BEP 9
metadata retrieval and data transfer. A tracker interval of zero becomes one
second; errors back off from 15 seconds to a maximum of 3840 seconds. Operations
remain clipped to the execution's global deadline; individual tracker operations
are limited to60seconds. Native global budgets have a separate wider bound;
see [transfer deadlines](native-transfer-timeouts.md).
Exchanges are sequential across records, so a slow tracker can delay later
announcements. The task is canceled and joined before discovery mutates records
or retries a new source batch; periodic work is suspended during those source
queries. It never races discovery over its packet/peer scratch buffers.

Initial discovery requests 128 peers for CLI get or 64 for magnets. Periodic and
final announces request zero peers. Their returned peer lists are validated but
not admitted to the running download. Continuous peer replenishment and download
BEP 12 tier scheduling remain future work; attempted sessions are refreshed
independently. Explicit endpoints can finish without ever visiting later trackers.

Before a complete catalogue is available, magnet discovery keeps left positive as
an explicit unknown-size placeholder. V1 uses its full-torrent progress. V2/hybrid
announcements now use the authenticated global real-byte total separately from the
SDK's selected progress. Their conservative left subtracts only known verified
selected bytes: deselected/unverified files still count as remaining. Virtual
padding is not data to download. See [selection accounting](tracker-selection.md).
Downloaded uses received block-payload counters where supplied, including losing
or corrupt payload; the fallback is newly written bytes. It is not used to derive
left. Uploaded reads the fully sent block-payload counter exposed in snapshots;
see [upload while downloading](download-upload.md).

## Completion and shutdown

The existing storage path enters flushing, syncs every file, then publishes
completed. Only that phase with new written bytes and all bytes verified permits
the completed tracker event. An already complete resume or empty torrent does
not send completed. CLI get with zero pieces synchronizes its empty output
without tracker registration; magnet downloads still resolve their metadata. Existing injected disk-failure tests prove that a failed
single-file or second multi-file sync leaves the phase flushing; the lifecycle
unit tests reject completion in that phase.

On success, pause, remove, failure, timeout or close, the caller first joins the
periodic task. Cleanup blocks cancellation while attempting completed, where
eligible, then stopped. All final attempts share one 1000 ms network budget;
confirmed registrations receive stopped priority. Unconfirmed started attempts
remain eligible after a lost reply, even if a later attempt is rejected. A mere
failed connection handshake is not treated as an attempted announce. Every socket
is closed before the workspace is reused.

Completed is due as soon as the transfer ends; it does not wait for the next
periodic announce. It is sent again after a tracker refuses it, not after a lost
answer. The next interval counts from that announce.

When the transfer changes to seeding on the same port, `download_accounting.Completion`
hands over the trackers that the seed also lists. One that answered started gets
completed only, with the same key, totals and tracker id; one that did not answer,
or whose name gives another address, gets started first. If the seed cannot open,
it sends the final events for them. A tracker that the seed does not list, or that
knows another port, gets completed and stopped from the download, and then started
from the seed if it is listed.

If the answer to that started is lost, the seed asks this tracker alone again after
15 s, then with a doubled delay, without waiting for the interval of the trackers
that answered.

Completed takes at most half of the cleanup budget, so that stopped is always
sent. Lost datagrams, deadline exhaustion and abrupt process termination can
leave a stale tracker registration until remote expiry. No delivery guarantee,
indefinite shutdown wait or durable registration after process death is claimed.
The transfer's disk result is retained even if tracker cleanup fails. Kernel or
disk stalls are outside the network deadline guarantee.

## SDK, resources and evidence

No ABI or TypeScript API change is required. The existing `snapshot.tracker`
contains enabled/phase/announces/failures/error for downloads too. A later success
clears the last diagnostic while preserving the failure count. Transfer errors
remain in the separate snapshot error field. Pause joins the old execution;
resume creates a fresh identity, counters and tracker sessions.

| Resource | Bound on macOS aarch64 / Zig 0.17.0 |
| --- | --- |
| Download tracker workspace per Engine slot | 763,280 bytes, records touched only when used |
| Tracker records / UDP sockets per download | 64, sockets kept only for trackers that answered |
| Periodic tasks per active download | 1 |
| Final cleanup network budget | 1000 ms across all records/events |
| Entire Engine structure | 29,764,800 bytes |
| Magnet workspace within each slot | 10,087,376 bytes |
| Core workers / task pool | Existing 16 workers and 32 × 4096-byte slots |

The tracker lifecycle milestone grew Engine by 20,224 bytes relative to the
eight-request pipeline. The later DHT feature adds 229,056 bytes. The shared client's attempted-announce flag also increases the seed
tracker workspace from 16,616 to 16,744 bytes. These are structural capacity
measurements, not RSS or comparative performance results. Core workspaces are
preallocated; bindings, JS heaps, kernel sockets and browser resources remain
separate budgets. The fixed pool has no fallback allocator.

Eight independent CLI scenarios verify periodic barriers before data and before
metadata, exact identity/source-port/connection-ID reuse, file contents at the
completed event, corruption/disconnect without completed, already complete
resume, a lost stopped response and periodic rejection followed by reconnection.
A real UDP unit scenario drops started, rejects a second started and still
observes stopped. Actual Bun and Node runners check normal completion,
pause/resume and two concurrent tracker-backed downloads with exact events and
immutable diagnostics. Existing IPv4/IPv6 UDP session tests remain applicable;
the new lifecycle scenarios specifically run on IPv4.

HTTPS/WS(S) trackers, network scrape, DHT server/routing, seeder PEX, automatic
seeding after completion and browser/WebRTC networking remain absent. The Bun FFI
backend is owned by the external SDK author; these tests currently exercise the
shared Node-API bridge under Bun. No Tofu readiness or measured speedup is claimed.

Plain HTTP trackers were subsequently implemented for native discovery and
download/seeding lifecycle; see [HTTP tracker capabilities](http-trackers.md).

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
