# Bounded native HTTP trackers

Native magnet discovery, download tracker lifecycle and persistent seeding
use HTTP and explicitly trusted restricted HTTPS trackers as well as UDP.
The transport sends requests and validates responses; URL parsing alone is not
considered tracker support. It follows the tracker portion of
[BEP 3](https://www.bittorrent.org/beps/bep_0003.html), receives compact IPv6
peers6 from [BEP 7](https://www.bittorrent.org/beps/bep_0007.html), and implements
a deliberately bounded subset of [HTTP/1.1 framing](https://www.rfc-editor.org/rfc/rfc9112.html).
No full HTTP, BEP 3 or BEP 7 compliance is claimed. No implementation source was copied.

## Requests and discovery

The parser accepts http:// and https:// URLs with a literal IPv4/IPv6 or ASCII/punycode DNS
host, optional port (default 80 or 443) and borrowed path/query. It rejects credentials,
fragments, raw controls/spaces, backslashes, malformed escapes and oversized URLs.
Bracketed IPv6 authority and explicit port are preserved in Host. An empty path
or query-only URL produces an origin-form target starting with /. DNS uses the
existing bounded local/hosts/resolver path and global operation deadline.

GET announces percent-encode every infohash and peer-ID byte, retain nonreserved
authentication query parameters, and send exact decimal port, uploaded, downloaded,
left, key, compact=1 and numwant. No event parameter is sent for ordinary periodic
announcements. started/completed/stopped are distinct. Parameters added by this
client are reserved; existing query names matching them after one percent decode
are rejected to prevent ambiguous duplicate protocol values. Case folding is
conservative. Other path/query credentials remain byte-preserved.

Discovery shares one 16-URL catalogue across HTTP and UDP. Protocol, host/port and
path/query distinguish entries; HTTP default-port spelling can deduplicate. Source
fallback can continue after HTTP status/framing/body failures. Malformed configured
URLs and local memory/worker failures keep their explicit admission/resource
semantics rather than being silently ignored. Source order remains bounded and
sequential: explicit peers can complete without visiting later trackers.

## Responses and limits

HTTP/1.0 and 1.1 status 200 responses support Content-Length, chunked and
close-delimited bodies. Reads may split at any byte. The decoder checks status,
field syntax, chunk extensions and trailers. Duplicate Content-Length, ambiguous
Transfer-Encoding plus Content-Length, unsupported transfer/content encoding,
truncation and trailing bytes in the supplied completed frame fail explicitly.
One connection serves one request and is closed; there is no persistent pool.

The Bencode response decoder accepts compact IPv4, compact peers6, dictionary
peers with literal IPv4/IPv6, and borrowed failure reasons. Intervals must fit a
positive u32. Both families share one bounded peer output. Nodes, schema and
peer saturation from hostile responses become typed HTTP response failures.

| Resource | Bound |
| --- | ---: |
| Tracker URL / original target | 2048 / 1024 bytes |
| Encoded request / socket input scratch | 8192 / 4096 bytes |
| Initial headers / fields | 8192 bytes / 128 fields |
| Chunk line / trailer section | 1024 / 8192 bytes |
| Decoded body / complete encoded wire | 65536 / 1048576 bytes |
| Bencode nodes / returned peers | 2048 / 128 |
| Shared tracker records per download | 16 |
| HTTP workspace, including TLS | 503592 bytes on recorded Zig 0.17.0 macOS aarch64 |

All buffers are startup/caller-owned; parsing is iterative and no request allocates
a Zig buffer or recursively follows a response. Connect, write and read share the
minimum of operation timeout and global deadline. A stalled peer cannot renew
that deadline by sending bytes slowly. Socket/kernel allocations are separate
from these Zig structure budgets.

## Lifecycle and seeding

Download records retain their resolved address and HTTP URL. They reuse the same
identity/key/advertised port across started, periodic and final events, while
opening a fresh TCP connection for each HTTP exchange. UDP continues to retain
its own socket/connection ID. Both protocols share schedule/backoff, diagnostics
and the aggregate one-second best-effort final cleanup budget.

A started request that may have reached the server is eligible for stopped
cleanup even if its response was lost. This is a conservative attempt marker,
not proof of registration. A Bencode rejection does not imply registration.
Completing selected files sends completed only if all torrent pieces were actually
verified and flushed, and this execution wrote new piece data. Otherwise stopped retains
nonzero left. Local completion remains valid if final tracker cleanup fails.

Persistent seed announces use the existing bounded tier catalogue and success
promotion, left=0, actual listen port and completed upload payload count. They
send started, periodic and stopped, without a downloader completed event. DNS
results are pinned for these sessions; periodic DNS re-resolution is absent.

## Evidence and remaining work

Independent process fixtures cover Content-Length, chunked fragmentation, EOF,
IPv6, HTTP status/truncation/ambiguous-framing fallback, partial file selection,
lost started response and real periodic seeding. The shared Bun/Node SDK fixture
uses an HTTP tracker to discover a native seed, retrieve metadata, transfer data
and check exact lifecycle counters. The same fixture also announces from that
seed and validates stopped upload bytes. Unit tests exercise full-width u64 values,
hostile framing/schema/URLs, output limits and lifecycle admission. Separate
HTTP URL/framing/response fuzz targets avoid hiding a campaign in another artifact.

HTTPS uses the [restricted TLS client](tls-client.md) when an explicit
`tls_root_der` is supplied. X.509 v3 chains may use Ed25519, ECDSA P-256/P-384 or
RSA 2048/3072/4096, including mixed families. Certificate ECDSA hashes are
independent of the issuer curve; TLS CertificateVerify uses the offered
curve-bound ECDSA or PSS-RSAE/Ed25519 schemes. RSA PKCS1 certificate signatures do
not enable PKCS1 CertificateVerify. See [signature verification](signature-verification.md).

The recorded twelve-profile Node/Bun SDK runs passed 120 targeted cases in total,
including 40001-byte downloads, exact lifecycle counters and wrong-root, SAN,
X.509-signature and CertificateVerify rejection before HTTP or output creation.
These extend earlier metadata/data, input-root ownership and identity tests;
they are not a fresh full-repository test claim. No platform trust store is loaded.
The current SDK option accepts one explicit DER root, not PEM or a general bundle.
Policies, name constraints and revocation remain outside the
[certificate profile](certificate-validation.md), with unsupported constraints
rejected rather than ignored.

HTTP proxies, redirects, compression, tracker-ID response persistence, scrape and
browser HTTP tracker transport remain absent. Native HTTP tracker code does not
handle WS(S); [browser WebTorrent signaling](webtorrent-signaling.md) is a separate
adapter. HTTPS without explicit native trust stays unsupported, with no silent
downgrade.
Seeding retains existing address-family matching. Explicit interface/source
binding and full multihomed announcement policy are absent. BEP 7 discourages
the historical ipv4/ipv6 override parameters; this client deliberately omits
them rather than treating them as a future requirement. Download announce-list tier
scheduling and complete Tofu/WebTorrent replacement are still open.

The current Zig 0.17.0 macOS aarch64 structure audit records a 29764800-byte
Engine reservation, including its separate discovery/lifecycle HTTPS scratch.
An HTTP tracker Workspace is 503592 bytes, including a 315624-byte TLS Workspace.
These rows overlap and must not be summed as separate Engine allocations.
Per-transfer root storage, native/binding pools, large-piece staging descriptors,
worker stacks and JS budgets are tracked in
[the native SDK budget](native-sdk-engine.md). Socket/kernel allocations are
separate. None of these capacities is an RSS measurement, allocation trace or
measured throughput/latency improvement.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
