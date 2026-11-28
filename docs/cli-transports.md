# Explicit peer transport in the CLI

TCP remains the default. The terminal `--transport=utp` selects IPv4 or unscoped IPv6 uTP for
peer metadata, authenticated hash layers, data and incoming seeding. It does not
change tracker protocols: HTTPS stays HTTPS and DHT stays UDP.

```sh
zig-out/bin/zigtorrent fetch-v2 data.torrent 127.0.0.1:6881 output 30000 --transport=utp
zig-out/bin/zigtorrent resume-v2 data.torrent 127.0.0.1:6881 output 30000 --transport=utp
zig-out/bin/zigtorrent seed-v2 data.torrent 127.0.0.1:6881 source 30000 3 --transport=utp
zig-out/bin/zigtorrent magnet-v2 'magnet:?xt=urn:btmh:1220...' output 30000 --transport=utp
zig-out/bin/zigtorrent magnet 'magnet:?xt=urn:btih:...' output 30000 --transport=utp
```

Selectable commands are `fetch-v2`, `resume-v2`, `seed-v2`, `seed-v2-trackers`,
`metadata`, `metadata-v2`, `magnet[-resume]`, `magnet-v2[-resume]`,
`magnet-dht[-resume]` and `magnet-tls[-resume]`. Explicit `--transport=tcp` selects
existing TCP behavior. Other commands reject the suffix with UnsupportedTransport;
legacy `fetch-utp`, `resume-utp`, `seed-utp` also reject a contradictory TCP suffix.
Their default uTP behavior is unchanged.

The suffix follows all positionals, including optional timeout, DNS, bootstrap,
root certificate or connection count when present. Unknown values, duplicates,
bare `--transport` and nonterminal options return InvalidTransportOption before
runtime initialization, file access or network activity. Mandatory argument slots
remain literal: an output named `--transport=utp` is a path. The parser returns an
argv subslice; it does not copy or marshal the arguments.

`magnet-v2` requires a btmh topic. A BTIH-only hybrid uses `magnet`, which discovers
its v2 catalogue from authenticated metadata. `metadata-v2` writes authenticated
raw info, not a complete torrent or external piece layers. Its output is created
exclusively and synchronized, retaining the existing output contract. It reserves
an additional241984-byte transport workspace at startup only for uTP. Data, seed
and Engine workspaces already include their bounded transport storage.

`seed-v2` remains finite: one accepted connection by default,1..128 total, at most
two active at once. Three separate metadata/layer/data connections count as three
sessions, not one torrent download. Limit0 is rejected; it does not acquire the
historical `seed-utp` duration-service meaning. V2 command timeout remains
1..60000milliseconds, default30000.

Verification is in `tests/integration/utp_v2_cli.zig`, reached by `zig build test`:

```sh
zig build test-utp-v2-cli-network -j1
zig build test-utp-v2-cli-network -Dutp-reference=PATH -j1
```

The final controlled/reference cohort passes12/12Debug cases: pure/hybrid exact
files without physical padding, corrupt repair and completed offline reopening,
raw SHA256 metadata and SHA1 hybrid metadata, exclusive output, pure/dual/BTIH
magnets, IPv6 rejection before output, seed limit0, corrupted source before bind,
literal flag-looking paths and hostile option placement. Optional independent
libtorrent clients have TCP disabled and confirm graceful uTP drain. The cohort additionally downloads from independent libtorrent seeders and checks
explicit TCP selection. All12network cases and8CLI unit cases also pass
ReleaseSafe; the default graph passes19/19steps with the known macOS cross-IP
skip. Linux x86_64-musl CLI/addon cross-build passes but was not executed.
Complete regression results are recorded in
[the progress journal](progress.md). With no reference path, independent tests
explicitly skip; this is not a production dependency.

Limits: no automatic TCP/uTP choice; scoped/link-local IPv6 remains unsupported.
See [native IPv6 uTP](native-ipv6-utp.md) for the later IPv6 tests. A new CLI magnet process does
not persist its authenticated catalogue across restarts; even complete data may
need metadata resolution. Direct `resume-v2` with complete metainfo can finish
without a peer. DHT/TLS wrapper transport propagation has parser coverage and retains existing
TCP network tests; this cohort adds no combined uTP plus DHT/HTTPS discovery
scenario. The wrappers retain their BTIH formats; pure btmh uses `magnet-v2`,
which has a bootstrap argument but no new root-certificate argument.

The `magnet-v2` CLI currently initializes its own Engine runtime
in addition to the main CLI runtime, totaling32workers rather than16; the Engine
size alone is not its whole-process budget. Browser networking, externally owned
Bun FFI, Tofu readiness and performance comparisons are separate work.
