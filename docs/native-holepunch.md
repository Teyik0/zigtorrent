# Native holepunch BEP55

Status: driver, codec, same-bind uTP dial and NAT-filter fixture compiled and tested.
The swarm hook is wired. Engine wiring is described in "Engine and SDK wiring" below.

## Engine and SDK wiring (2026-11-11)

- `Engine.listen_tcp(address)` now also starts `src/session/utp_ingress.zig`, which is a
  shared Engine uTP multiplexer on the same port. It is best effort: if the UDP bind fails,
  the TCP listener still runs. Inbound SYNs pass the Engine IP filter
  (`multiplexer.controller_filter`). They include the crossed SYN of a holepunch, which arrives
  as a separate inbound connection. Accepted streams are relayed byte-exact to the loopback TCP
  listener, which routes them by info hash to the right torrent, as SSL and I2P relays do. The
  mux holds `endpoints_max = 2` connections, so the ingress relays at most 2 at a time and
  counts the excess as `dropped`. `Engine.listen_utp_snapshot()` reports it.
- v1 downloads with uTP or transport fallback, no proxy and `swarm.holepunch` enabled get
  `swarm.Options.holepunch`. The swarm skips private torrents itself. The settings are
  `{ multiplexer = &engine.utp_ingress.multiplexer, self_endpoints = [ingress address],
  accept_unsolicited_connect = true }`. Without a running ingress the swarm only relays
  (`multiplexer = null`, unsolicited connects off).
- SDK: `swarm.enable_holepunch` defaults to `true` (start extension flag bit 16 clears it).
- Gaps: `ut_holepunch` advertisement in `peer/extension.zig` belongs to the swarm owner.
  v2/hybrid swarms are not wired. No real-NAT or libtorrent uTP holepunch interop run exists.

## Sources

- [BEP55](https://www.bittorrent.org/beps/bep_0055.html), re-read 2026-11-10.
- libtorrent 2.1.2 `bt_peer_connection::on_holepunch` / `write_holepunch_msg`
  ([source][lt]), `peer_connection::connect_failed` and `pex_flags.hpp`
  (`pex_holepunch = 0x08`), read 2026-11-10.

## Files

- `src/peer/holepunch/message.zig`: wire codec, framing, `ut_holepunch` handshake id
  parser, PEX flag constants, libtorrent `is_local` bridging classifier.
- `src/peer/holepunch/driver.zig`: `HolepunchDriver` (`Driver`), fixed-capacity relay,
  initiator and target roles with an action queue.
- `src/peer/holepunch/transport.zig`: `plan` (absolute awake deadline to `finish_us`),
  `reserve`/`dial` on a shared `utp_mux.Multiplexer` bind.
- `src/net/utp/multiplexer.zig`: `Config.inbound_filter = .solicited_only` NAT
  emulation (address-dependent filtering, `Snapshot.filtered`).
- `src/holepunch_test.zig`: dedicated root; three-party UDP loopback simulation.
- `tests/reference/holepunch_libtorrent.cc`: libtorrent 2.1.2 relay interop harness.

The old `state.zig`/`service.zig` foundation was replaced by `driver.zig`.

## Wire format

Payload after the BEP10 header `[len][20][remote ut_holepunch id]`:
`msg_type u8 (0 rendezvous, 1 connect, 2 error)`, `addr_type u8 (0 IPv4, 1 IPv6)`,
`addr 4|16`, `port u16 BE`, `err_code u32 BE`. Error codes 1 NoSuchPeer,
2 NotConnected, 3 NoSupport, 4 NoSelf. Encode always emits the full BEP form (12/24
bytes, zero `err_code` for non-errors). Decode also accepts the libtorrent short form
(8/20 bytes) for rendezvous/connect; error messages must carry `err_code` in 1..4.
Unknown type, address type, length, code, port 0 or non-unicast addresses fail with
explicit errors.

## Behaviour (libtorrent parity)

Relay, on rendezvous for T from S (S must have advertised `ut_holepunch`, else
silently ignored): T equal to a configured own endpoint or T == S gives NoSelf;
family mismatch gives NoSuchPeer; T not connected gives NotConnected; T without
`ut_holepunch` gives NoSupport; local/non-local bridging is silently dropped; otherwise
connect(T) goes to S and connect(S) goes to T. The error echoes the requested
endpoint. Rate limits: 8 rendezvous per peer and 64 total per 10 s window; excess is
dropped silently and counted.

Initiator: `on_connect_failed(E)` sends rendezvous through a connected relay that
advertised E in PEX with flag 0x08 and supports `ut_holepunch`. Attempts expire after
10 s with a `failed` action whose `code` is null. A relay error, relay disconnect or
`ut_holepunch` withdrawal also yields one `failed` action. A connect from that relay
for E yields `dial{role=initiator}`. When a holepunched dial itself fails,
`on_connect_failed` returns `holepunch_failed` and does not send rendezvous again
(libtorrent `!m_holepunch_mode`).

Target: an unsolicited connect from a relay yields `dial{role=target}` (libtorrent
dials without prior consent). It is ignored when E is already connected, already being
dialed, is self, or is local while the relay is non-local. Limits: 4 per relay and
16 total per 10 s, at most 16 concurrent attempts. `accept_unsolicited_connect=false`
turns this off.

Queued sends recheck the peer at `poll`: they are dropped if the peer disconnected or
withdrew support, and they use the current remote extension id.

## Swarm hook (src/session/swarm.zig, wired)

The v1 swarm now implements this hook when `swarm.Options.holepunch` is set,
uTP is enabled, and the torrent is neither private nor proxied. Dials require
`Holepunch.multiplexer`; without it the swarm acts only as a relay.

At startup the swarm allocates one `holepunch.Driver` per torrent and calls
`driver.init(.{ .self_endpoints = &listen_endpoints })`. Times are awake-clock ms
(`transport.awake_now_ms`). The swarm makes these calls:

1. Peer established (after BT handshake): `try driver.on_peer_connected(peer_id,
   remote_endpoint)`. Use the connection's remote address, as libtorrent `remote()`
   does.
2. Extension handshake received: `try driver.on_extension_handshake(peer_id,
   try holepunch.message.parse_handshake_id(payload, &nodes))`. A null id keeps the
   previous mapping and 0 withdraws it.
3. Extended message whose id equals our advertised `ut_holepunch` id:
   `driver.on_extension_message(peer_id, payload_after_id_byte, now_ms)`. Treat
   decode errors as an ignored message, not as a disconnect, as libtorrent does.
4. PEX added/dropped: `try driver.on_pex_peer(relay_peer_id, address, flags)` and
   `driver.on_pex_dropped(relay_peer_id, address)`.
5. Outgoing uTP connect failure to E: `_ = try driver.on_connect_failed(E, now_ms)`.
6. Disconnect: `driver.on_peer_disconnected(peer_id)`. Periodic: `driver.tick(now_ms)`.
7. Drain: `for (driver.poll(&sink)) |action|`:
   - `.send`: write `action.encode_frame(&buf)` to that peer's writer.
   - `.dial`: run IP filter/ban/proxy/private-torrent policy, then
     `plan = try transport.plan(action.dial, transport.awake_now_us(io))` and
     `stream = try transport.dial(io, shared_mux, plan, workspace)`. The mux must be
     the one bound to the advertised uTP listen port. Keep `shared_mux.accept` running,
     because the crossed inbound SYN arrives there as a separate connection. Then call
     `driver.on_dial_finished(E)` (or `on_peer_connected` on success). Arbitrate
     duplicate peer connections by peer id after the BT handshake.
   - `.failed`: optional fallback/logging.

Advertise `ut_holepunch` only while uTP is enabled and the torrent is not private or
proxied. Do not dispatch holepunch messages for proxy-only routes.

## Required changes outside owned files (not applied)

- `src/peer/extension.zig`: add `holepunch_id` to `State`/`Options`, add
  `"ut_holepunch"` to `mapped_names`, and emit `12:ut_holepunchi{d}e` in sorted order
  (after `lt_tex`, before `ut_metadata`). libtorrent uses local id 4.
- `src/root.zig`: `pub const holepunch = @import("peer/holepunch/root.zig");` plus
  test reachability for `src/holepunch_test.zig`.
- `build.zig`: add `src/holepunch_test.zig` to the test step.
- `src/session/swarm.zig`: calls listed above. Mux capacity is `endpoints_max = 2`,
  so one holepunch consumes both slots (crossed outgoing and incoming).

## Validation (2026-11-10)

- `zig test src/holepunch_test.zig`: 215/215 passed, including the transitive
  uTP/bencode tests. The three-party test ran 5/5 passing with `--test-filter`.
- Temporary root over `src/net/utp/multiplexer.zig`: 51/51 passed, including the new
  solicited-filter test. The temporary root was deleted.
- Three-party test: A and C have real muxes on 127.0.0.1, and C uses `.solicited_only`.
  A's direct same-bind dial to C is filtered and fails. Then rendezvous → relay →
  connect/connect, using real encoded frames between three drivers. A dials first and
  its SYN is filtered (asserted). C then dials, which opens its filter. Both crossed
  connections establish (A→C needs A's SYN retransmit after C's filter opens), and
  each carries an exact payload echo.
- libtorrent interop: Zig `Driver` initiator frames were emitted to a file and the
  harness built against Homebrew libtorrent-rasterbar 2.1.2:
  `clang++ -std=c++17 -I/opt/homebrew/include tests/reference/holepunch_libtorrent.cc
  $(pkg-config --cflags --libs libtorrent-rasterbar) -o holepunch_libtorrent`,
  run as `holepunch_libtorrent 47124 47123 frames.txt workdir`. Result:
  `{"verdict":"passed"}`. libtorrent (as relay, ut_holepunch id 4) accepted the Zig
  12-byte rendezvous. It sent connect to both peers in the 8-byte short form,
  NotConnected for an absent endpoint and NoSelf for the initiator's own endpoint.
  The captured replies are pinned in `src/holepunch_test.zig`.
- No uTP packet parsing changed (filter sits before `Router.ingest`), so the uTP fuzz
  gate was not run. `zig build`/`zig build test` were not run because the test root is
  not wired into `build.zig`.

## Gaps

- No libtorrent run as initiator or target over uTP. The harness's peers are raw TCP
  sockets, and libtorrent uTP holepunch-mode retry timing is not reproduced.
- Real NAT behaviour (port-mapping changes, symmetric NAT) is not modelled. The filter
  emulates only address-dependent filtering with endpoint-independent mapping.
- Swarm integration, extension.zig mapping, build/root reachability and SDK capability
  are still pending with their owners.

[lt]: https://github.com/arvidn/libtorrent/blob/v2.1.2/src/bt_peer_connection.cpp
