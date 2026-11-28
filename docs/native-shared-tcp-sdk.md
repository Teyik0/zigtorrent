# Shared TCP listener through the native SDK

The standalone public-API checkpoint now passes format/build, native23/23 with
2542 passes/one skip, I/O audit and full SDK175/175. Its328-member terminal archive
readback verifies SHA256
55cc281500ec498e3f8b63fdb03dad8084d9f584120648443c62b418f8b6fdb7.
See verification/shared-session-listener/sdk/qualified-artifacts.json. This source
excludes the later download-manager integration, whose qualification is separate.

The native Engine and public SDK now expose `listen_tcp`, `listen_tcp_snapshot`
and `listen_tcp_stop`. Configure the listener before admitting transfers. TCP
`start_seed` jobs then share its real socket; validated handshake identities reach
the existing v1/v2/hybrid handlers directly, without a loopback relay.

```ts
const result = await create_engine({ transfers_limit: 5 });
if (result.error !== null) throw new Error(result.error.message);
const engine = result.data;
const listening = await engine.listen_tcp({ listen_address: "127.0.0.1:0" });
if (listening.error !== null) throw new Error(listening.error.message);
console.log(listening.data.bound_address);
```

The address is a bounded IP literal, including its port. Port zero selects an
available port; wildcard addresses explicitly expose their configured family.
A seed may omit its endpoint, or specify the same bound endpoint. A conflicting
explicit endpoint or non-TCP seed transport fails instead of silently opening a
second listener. `listen_tcp_stop` requires every transfer removed, including
paused jobs. Pause/remove retire only their owner's pending/active connections;
the shared listener and other registered torrents remain available.

Snapshots contain `phase`, `bound_address`, three bigint counters
(`connections_accepted`, `connections_routed`, `connections_rejected`) and a typed
`error`. A fatal accept failure retires registered routes and reaches per-transfer
snapshots/completion with the original failure; those snapshots stop advertising
`listening`. Stop clears the address while retaining failure diagnostics until a
new listener start. Engine close joins transfer workers before closing its listener.

The ABI appends operations48/49/50 to the40-byte ZTE1 request envelope. Only start
has a1..128-byte literal address, whose byte length is at offset12; unused fields
are zero. Responses use ZTLC with an80-byte header, session at4, address-present
at8, failure code at12, port/family at16/20,16 address bytes at24, three u64 counters
at40/48/56, error length at64, zero reserved bytes68..80 and at most128 error-name
bytes. Native request parsing and SDK decoding reject invalid sizes, addresses,
sessions, reserved fields, counter geometry and shared/detached response storage.
Route/SDK errors append native codes403..407 without changing prior codes.

## Evidence and scope

The1013-file frozen source passes17 focused native tests and5 SDK codec/facade
tests, plus source and public-declaration type checks. Native tests cover an actual
fatal accept failure and callback/route retirement. The public factory, with an
explicit addon path, passes14 exact262161-byte independent C++ downloads in Bun
and14 in Node. Cases include distinct simultaneous torrents on one TCP endpoint,
v1/v2/hybrid, pause/resume, removal, slot reuse and rejection of retired hybrid
identities while another owner remains available. C++ performs its own piece
verification and flush; the harness independently compares every downloaded file.

The first C++ attempt remains failed: its generic final fsync opened synthetic
padding files that libtorrent does not materialize. The received v2 data already
matched its source SHA256, but that does not turn the failed process into a pass.
A separately named reference adds only a padding-file exclusion to final fsync;
protocol settings, hash verification and the original reference remain unchanged.
All inputs, failed/successful terminal captures, three fixture workspaces and
runtime images are retained in a243-member archive with verified readback SHA256
ac8e7e4b96049115e10afd3b2c3a5f1fe06b613a56bfa0c110e076c9868504a8.
See verification/shared-session-listener/sdk/interop-artifacts.json and
runtime-inputs.json. The latter confirms that the actual cached addon and installed
snapshot addon have identical bytes.

The earlier1009 native-only listener checkpoint independently passes format/build,
native23/23 (2535 passes, one skip), I/O audit and SDK173/173. It excludes the later
public listener commands and fatal-error propagation. Its passing SDK graph does
not replace the prior1008 FAILED80/173 graph; nine isolated diagnostics from that
older source pass separately without proving a causal runtime repair.

Full native/audit/SDK qualification of the1013 public-API source is running after
space recovery. The first C++ failure and subsequent compilation-space guard stop
remain terminal failed attempts. Inactive compiler intermediates were reclaimed;
selected inactive functional test executables were archived/readback-verified and
transparently compressed with identical bytes, paths, mode and timestamps. No
benchmark-directory artifact was changed.

Run the new C++ interoperability gate with:

```sh
zig build test-shared-tcp-sdk -Dshared-tcp-reference=/absolute/path/to/reference -j1
```

The supplied reference must accept `torrent-file output-directory peer-port` and
verify/flush an explicit TCP download. Supplying the same option to `test-sdk`
includes both Bun/Node C++ tests in that graph. Without it, the targeted gate fails
with `MissingSharedTcpCppReference`; regular SDK unit coverage remains available.

This feature currently governs standalone TCP seeding only. Dynamic download
incoming-manager routing, downloading through incoming peers, shared uTP/DHT
ownership and simultaneous dual-family binding remain open. Native Zig capacity
coverage for five owners/ten peers excludes simultaneous tracker/DHT/LSD auxiliary
load. Default consumption of an installed package and production Tofu integration
have not yet been requalified for this source. These are functional interop tests,
not a performance comparison or a causal fix for the original duplicate-peer-id/
EndOfStream or intermittent uTP failures. WebRTC/browser ownership remains separate.


The1013 source has now completed format/build, full native23/23 (2542 passes,
one skip), I/O audit and the explicit shared-C++ build target with both runtimes.
Its full SDK graph with the shared-reference option remains running. Frozen sources
are unchanged. The1009 native-only terminal archive separately verifies36 members,
SHA2560d3f8838a6f090a73ecc103c0f4dee25e8c51fa454f2a5154718a205d67c9610.
