# V2 PEX listen-port prerequisite

The native v2 data handshake can advertise the actual bound TCP listener from
its incoming-seed manager. It omits `p` when there is no listener, when the bound
transport is uTP, or when private metadata disables the extension offer. A UDP
source port is not a TCP listen port.

This is a prerequisite for useful contact propagation, not an implementation of
outgoing v2 PEX lists. The downloader still receives incoming PEX; publishing
verified live contacts, drops and same-swarm isolation remains open.

The shared BEP10 codec retains an optional peer-local `listen_port`. Omission in
a later handshake preserves it, and zero explicitly clears its useful value.
Negative, non-integer and greater-than-65535 values fail transactionally before
any extension mapping is committed. The encoder emits the optional integer in
canonical dictionary order. All storage is inline; no allocation or worker is
introduced.

Protocol references: [BEP10](https://www.bittorrent.org/beps/bep_0010.html) defines
`p` as a TCP listen port and peer-local extension IDs;
[BEP11](https://www.bittorrent.org/beps/bep_0011.html) requires established contacts,
corresponding drops and at most one PEX update per minute.

## Evidence

Evidence lives in `docs/verification/v2-pex-listen-port/`.

- `red`: the old codec accepts a malformed port and changes the mapping; the
  regression fails with `TestUnexpectedResult`.
- `focused`: shared extension, v2 receive state and incoming-manager tests pass.
- `handshake-focused`: actual TCP/UDP sockets are bound, then the exact outgoing
  handshake is decoded. TCP advertises the bound port; UDP, unbound and private
  cases do not advertise it.
- `sdk-red`: an initial fixture omitted `seed_after_download`; it therefore had
  no listener and failed `MissingBoundTcpListener`. This is a fixture error,
  retained separately.
- `sdk-red-bound`: after explicitly enabling the incoming listener, the previous
  qualified default-TLS addon transfers the exact selected file but advertises
  no port. The new wire assertion fails `IncorrectAdvertisedTcpListenPort`
  (`null` versus its actual bound port). The old package remains unchanged.

The SDK PEX matrix now explicitly enables the incoming listener, records its
bound address in the child report and checks the relay-observed `p` against it.
The existing private, remapping, disabled-ID, direct promotion, exact bytes and
no-data-from-relay assertions remain in force.

The frozen944-file source passes format, build, native23/23 steps
(2295 successful tests/five skips), and the I/O audit. The first targeted SDK
run fails after17 Bun cases: the new assertion incorrectly requires an active
bound address after an expected invalid-peer failure has already stopped the
listener. Node is not run in that failed graph. This failure is preserved.

A four-file test-only overlay corrects that lifecycle assumption and the lint
findings, and adds exact257-byte incoming-listener reads to all positive TCP
cases. The resulting targeted SDK graph passes15/15 steps and all28 cases per
runtime,56 total. Eighteen positive TCP cases across the two runtimes verify
that the announced port matches the actual listener and serves the exact block.
Invalid peers still must fail and leave the useful provider untouched; private
and uTP cases must not announce a TCP port. Type checks (480 source/test files
and72 consumer files) and lint of the four changed TypeScript files pass.

No production source or binary changes during the test overlay. Final frozen
source hashes are unchanged. The current shared tree differs from the final
manifest only in concurrently owned `bench/utp/README.md` and `bench/utp/run.ts`;
those changes are preserved. The Engine reservation is35633280 bytes;64 I/O
leases are balanced with peak24, zero remaining and zero denied. This is not a
whole-process heap-allocation audit.

`result.json` and `logs-manifest.json` record command outcomes, hashes and the
limits of the evidence. Source archives contain both initial and corrected-test
snapshots; the artifact archive contains the CLI, native addon and WASM. All
archive entries were read back and checked against their source/binary hashes.
The addon SHA256 is
`f16f3e4e4d29a15948519ec235cd6fad4a84ef2e5a2408c9896b516abdd088c4`.

This checkpoint includes the earlier TLS admission cache and the concurrent uTP
runtime state captured at snapshot time. It does not replace the previously
qualified75-file default-TLS package. No new performance comparison, full SDK
graph qualification, native/WASM equivalence, useful outgoing contact list or
production Tofu migration is claimed here.
