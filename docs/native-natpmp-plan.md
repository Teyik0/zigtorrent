# NAT-PMP integration

The current Tofu binding exposes `OpenOptions.natPmp`. ZigTorrent previously had
no implementation. The first native foundation is now in src/natpmp: a bounded
wire codec, a serialized UDP client and pure lease/epoch state. The primary
protocol reference is [RFC6886](https://www.rfc-editor.org/rfc/rfc6886.html);
verification/natpmp retains its downloaded text and fetch log.

Requests distinguish TCP and UDP. Replies must match the gateway endpoint,
opcode and internal port; malformed/oversized replies are ignored within an
absolute attempt deadline and a256-packet exchange budget. Nine exponential
attempts are the default. Unknown refusal codes remain failures, not mappings.
Deletion targets one internal port and cannot request deleting every mapping.
No actual router configuration has been changed by these tests.

The client returns owned values and its request/response timing window. Leases
expire conservatively from the first request, renew using the assigned external
port and reject already-expired replies. Epoch observations detect lost router
state without trusting reversed client clocks. All data is fixed size; these
modules add no runtime allocation or production dependency.

The boot-clock focused source passes26 tests, including seven import sentinels.
Nineteen behavioral tests cover wire values and bounds, actual loopback UDP loss/
retries, wrong-source-port packets, malformed flooding, refusal, cancellation,
expiry, overflow and epoch reset. The initial lease compilation failed on fixture
name shadowing; a subsequent compile failed on a renamed test union field.
Their failed captures remain retained. Those intermediate source revisions were
not frozen independently. Required global checks for the final frozen source
are queued behind the ongoing shared-download SDK/package validation.

An earlier25-test frozen foundation used the awake clock for client timing. This
is unsuitable for leases because a sleeping computer's router lease continues to
expire. Its queued global verifier was stopped before starting any global check;
the original source and captures remain retained. The replacement explicitly uses
boot-clock timestamps in requests, deadlines, leases and epoch observations. A
real UDP regression supplies an Io whose awake clock is frozen while its boot
clock advances, and verifies the returned lease interval. Do not qualify the
superseded awake-clock source as a completed NAT-PMP implementation.

The identical suspension regression fails with `NatPmpNoResponse` when only the
production clock selection is changed back to awake; the boot-clock frozen source
passes all26 selected tests. Both binaries, manifests, source archives, specification,
toolchain hashes and all focused captures are sealed in65 members with verified
readback SHA256
8d49b7c5f98890a8ddc5ca2b82db982e1da0d0c8b927921c5bfa02b51f921588.
See verification/natpmp/focused-artifacts.json. Global native qualification remains
queued; this does not provide an Engine/SDK mapping API or a real-router test.

## Remaining integration requirements

The [native worker/service](native-natpmp-service.md) now exists on a later frozen
source with34 focused tests. The Engine/SDK API does not exist yet. Native gateway discovery,
bind/proxy policy, multicast reboot notifications, lease renewal/deletion on
shutdown and restart recovery still need integration. The module is not exposed
as an enabled product option. PCP negotiation and UPnP IGD are separate missing
protocols.

Map only real active listening ports. Keep bound local addresses distinct from
external mappings in snapshots. Trackers and DHT must use the granted external
port when appropriate, force publication refresh after changes and retain the
local port for LSD. A packet-level success alone cannot satisfy these gates.
Mock-router integration must assign a different port and verify actual peer
reachability and publication through it, plus lease shortening, restart, refusal,
cancel/restart, shutdown deletion and worker-budget exhaustion. Real Tofu network
settings remain owned by the Tofu thread and require product validation there.
