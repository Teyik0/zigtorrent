# Browser TURN reference interoperation

The browser SDK download and seed roles transfer exact public v1 payloads through
an authenticated local coturn4.6.3 reference. WebTorrent3.0.21 is the independent
BitTorrent peer. Both browser endpoints in the same Chromium page use iceTransportPolicy relay with a single TURN/UDP
URL and no public ICE server. getStats is inspected while the channel remains open:
both selected candidate pairs must be nominated and succeeded, both local and
remote candidates must be relay, and the DTLS transport must be connected.

Each positive case transfers99019bytes exactly. Seeder startup verification and
per-read rehash remain enabled. Wrong TURN credentials on the SDK side yield
Timeout and zero data transfer with no direct fallback, for both roles. Coturn's
raw log records authentication refusal and allocation count returning to zero.
The TURN listener binds only127.0.0.1 and uses a bounded relay-port range. It is
stopped after the tests; no service was installed or published.

This verifies local authenticated TURN/UDP and encrypted browser DataChannels.
It does not prove TURN/TCP/TLS, public NAT topologies, native Zig ICE/DTLS/SCTP/DCEP,
v2/hybrid WebTorrent interoperation, or performance. Browser and coturn allocations
are outside the Zig core's fixed-memory guarantee. Coturn is a test reference,
not a production dependency. The SDK production dependency list is unchanged.

## Reproduction

Evidence lives in verification/browser-turn. The upstream4.6.3 annotated tag was
dereferenced to commit b6e53ca4c9fcdae1f4d1f6273db0dafe59cbfc85; source archive,
tag metadata, configured build logs, executable and dynamic-library hashes are
preserved. The reference was built in an owned temporary directory using the
already installed OpenSSL3.6.2 and libevent2.1.12. No system package was installed.
The release is https://github.com/coturn/coturn/releases/tag/4.6.3.

Start the archived test executable in a separate terminal from the repository root:

```sh
docs/verification/browser-turn/turnserver -n \
  --listening-ip=127.0.0.1 --relay-ip=127.0.0.1 --listening-port=50047 \
  --min-port=50048 --max-port=50063 --relay-threads=1 \
  --lt-cred-mech --realm=zigtorrent.test \
  --user=zt-browser-test:local-fixture-only --fingerprint \
  --no-cli --no-tls --no-dtls --no-tcp --no-tcp-relay \
  --allow-loopback-peers --no-multicast-peers --user-quota=4 --total-quota=8 \
  --pidfile=/tmp/zt-browser-turn-reference.pid --log-file=stdout --simple-log
```

This loopback-peer configuration is a local test fixture, not a deployment example.
For each script below, supply the archived SDK/WASM and independent reference paths:

```sh
bun sdk/tests/browser_webtorrent_client_network.ts \
  --turn-config=docs/verification/browser-turn/turn-config.json \
  --sdk=docs/verification/browser-resume/browser.js \
  --wasm=docs/verification/browser-resume/artifacts/lib/zigtorrent.wasm \
  --tracker-reference=/absolute/path/to/bittorrent-tracker \
  --webtorrent-reference=/absolute/path/to/webtorrent/dist/webtorrent.min.js

bun sdk/tests/browser_webtorrent_seed_network.ts \
  --turn-config=docs/verification/browser-turn/turn-config.json \
  --sdk=docs/verification/browser-resume/browser.js \
  --wasm=docs/verification/browser-resume/artifacts/lib/zigtorrent.wasm \
  --tracker-reference=/absolute/path/to/bittorrent-tracker \
  --webtorrent-reference=/absolute/path/to/webtorrent/dist/webtorrent.min.js
```

Each command runs the positive case and the invalid-credentials case. Existing
no-TURN and seeding error scenarios remain available without turn-config. The
initial invalid-credentials run exposed an overly strict fixture connection-count
assertion: browsers can finish gathering and signal an empty offer before timeout,
creating either one or two connections. The corrected fixture bounds both cases
while still requiring zero BitTorrent data and no direct fallback. Its failed log
is retained separately. Initial type-check failures in concurrent native-admission
fixtures and intermediate lint failures are also preserved.
