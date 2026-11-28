# Native outgoing v2 peer exchange

Useful outgoing v2/hybrid PEX is implemented in the native data downloader and
incoming seed service. Frozen format/build/native/audit pass. The complete SDK
retry passes107/107 on unchanged sources and addon. The first105/107 failure
remains archived separately. This report separates implemented behavior, focused
evidence and the remaining gates.

## Behavior and bounds

`session/v2_pex_publish.zig` owns a fixed three-entry registry: two incoming
connections and the single v2 downloader connection. A compile-time check ties
its capacity to the existing two-contact publisher. It adds no worker, heap
allocation, discovered-peer pointer graph or unbounded queue.

Registration occurs only after the BitTorrent handshake succeeds. Each record
retains the actual remote handshake's wire info hash and peer ID. Scoped cleanup
removes it on success, failure and cancellation, with uncancelable removal. A
pure seed owns its registry for the entire joined server lifetime; the managed
incoming service borrows the downloader manager's stable registry.

An outgoing connection publishes its actual established endpoint, with flag0x10
or0x14 for TCP/uTP. An incoming TCP connection is publishable only after BEP10
provides a nonzero TCP listen port, with flag0. Its ephemeral source port is
never substituted. An incoming uTP socket or its TCP `p` field does not prove
that its UDP source port accepts new uTP connections; those incoming uTP
endpoints are conservatively omitted in this948-file checkpoint. A later
[cross-transport port overlay](native-v2-pex-cross-transport-port.md) accepts the
explicit TCP `p` learned over uTP with flag0, without using an unannounced UDP
source port or claiming that the TCP port accepts uTP. That overlay is qualified
separately and is not in this frozen full-SDK checkpoint.

Snapshots exclude the recipient, duplicate endpoints and peer IDs, known local
listener endpoint and own identity. They isolate hybrid v1/v2 wire swarms and
filter local contacts from public recipients, including IPv4-mapped addresses.
Private torrents never register contacts or publish PEX. A wildcard local bind
has no concrete self address to exclude; own peer identity remains excluded.

The metadata service's local PEX offer is optional and defaults to zero outside
the native v2 seed integration. The sender uses the recipient's current remote
PEX mapping, honors zero and remapping, and commits its snapshot/timer only after
the full write succeeds. Existing `peer/pex_publish.zig` supplies deltas and the
sixty-second limit. Bounded receiver polling observes changes while the peer has
no application traffic; it preserves existing operation and overall deadlines.

[BEP10](https://www.bittorrent.org/beps/bep_0010.html) defines peer-local IDs and
TCP `p`; [BEP11](https://www.bittorrent.org/beps/bep_0011.html) defines liveness,
flags, batching and corresponding drops.

## Focused evidence

Evidence is in `docs/verification/v2-pex-outgoing/`.

- `seed-offer-red`: the old native v2 seed advertises PEX0 instead of2.
- Native targeted runs pass27,36 and84 tests in their recorded scopes. A later
  dedicated downloader test verifies its actual publication method, remote ID9,
  incoming listener port rather than ephemeral port, private exclusion and zero.
- Real three-process SDK scenarios pass eight cases per runtime: TCP/uTP,
  v2/hybrid and public/private. The origin holds the only data. The native relay
  connects to it with a zero download rate and remains at zero verified/written/
  uploaded bytes. The recipient initially knows only the relay and authenticated
  metainfo, discovers the origin via PEX and downloads exact262145 selected bytes.
  Public cases give the origin two accepted connections; private cases leave it
  at one and the recipient fails with zero bytes. No hidden tracker/DHT source
  supplies the endpoint. Logs, configs, final reports and bytes are retained.
- Real TCP wire tests pass normal ID9, zero followed by remapping, disabled PEX,
  hybrid wire-hash mismatch and private exclusion under Bun/Node. Incoming TCP
  contacts contain the advertised listener port with flag0.
- Separate idle-drop runs close the advertised connection, retain the recipient
  with keepalives only and observe its drop after60028ms under Bun and60013ms
  under Node. The wire client uses a bounded65-second read deadline for this
  explicit minute-cadence check; ordinary fixture reads retain their3-second
  deadline. These elapsed values are functional cadence observations, not
  performance benchmarks.

## Preserved failures and limits

The first multi-engine prototype failed `EngineAlreadyOpen`: the native binding
supports one Engine session per process. The fixture was corrected to three real
processes. Its initial type errors and logs remain archived. This does not change
the product's two-slot capacity limitation.

The first three-process public transfer completed, but stopping origin and relay
simultaneously made the relay's final observation fail with EndOfStream. The
fixture now records/stops the relay before stopping its provider. The failed
collection and pre-correction test sources remain separate from passing results;
no runtime reconnect fix is inferred from this fixture correction.

The first private recipient used generic `start` with an `x.pe` source and no
tracker in its metainfo. `discovery.Source.validate_private` deliberately rejects
that source configuration. The negative PEX case instead uses direct `start_v2`.
The earlier wording that generic private-v2 admission itself was unsupported was
too broad: private metainfo with its authorized tracker and no injected source is
accepted by the existing code. A separate real tracker campaign is recorded in
[private tracker admission](native-private-tracker-admission.md); it is outside
this948-file snapshot. Privacy guards remain in place.

Initial global preparation failed before running tests because
`/tmp/zt-utp-reference-ipv6` is absent. Resumption reuses the unchanged948-file
frozen source and the archived IPv4 C++ reference with SHA256
`70d07cd79add77286b127fe7b59d1b53402513673c48ec62d27072371f53d7bd`.
No substituted or restored IPv6 C++ interoperability evidence is claimed.

This work does not establish automatic transport/family fallback, simultaneous
hybrid dual-swarm participation, product capacity, native WebRTC/browser parity,
production Tofu integration or new native/C++ performance results. Those remain
under the original global objective. The prior default-TLS package is preserved.


## First full SDK result and controlled retry

The first948-file full SDK graph fails105/107 steps on Node's hybrid64MiB staged
uTP transfer. The provider reports67092481 uploaded bytes; the receiver verifies
and writes67059712 bytes, then times out before the32769-byte second file arrives.
The source, command, complete output and negative status are retained. The queued
minute-cadence checks and package assembly do not run after that failure.

The collection's power log confirms a sleep/wake interval within a2628-second
sampling gap (`sdk-host-gap.json`). This explains why wall time alone is not a
useful runtime estimate; it does not independently prove the Timeout's cause.
The same pinned addon then passes Node's pure/hybrid64MiB staged transfer and
zero-write offline resume in a separate protected focused retry. That passing
sample does not erase the global failure or prove an intermittent race fixed.

`qualify-after-sleep.py` rechecks all948 source hashes and reruns the full graph
with an idle-sleep assertion scoped to the command. It retains separate names,
statuses and a2400-second process-group guard. A new package remains unqualified
until the complete retry, both frozen minute-cadence checks and package checks
actually pass.


The protected full retry completes107/107 steps with the same addon SHA256
`2700a112af0fc59e6a47978a92c34ca16cce0df0e443c78fd81de8547a056d67`.
Both frozen Bun/Node minute-cadence drop checks pass. All948 source hashes remain
unchanged; the source and artifact archives are read back and verified in
`qualification-result.json`. No sleep-causality or intermittent-race resolution
is inferred from this passing retry.

Local package checks pass package-name/default-factory loading on Bun/Node.
The public HTTPS transfer and private-root override pass under Bun. The initial
Node public run fails `HttpInvalidResponse` before peer traffic; a separate
unchanged-package Node retry passes. Both records remain in the package
qualification. This external-network intermittence remains a limitation.
