# SSL torrents (libtorrent parity)

## libtorrent 2.1.2 behaviour (source checked)

- Outgoing SNI: `torrent::create_peer_connection` sets the host name to
  `to_hex(info_hashes().get(peer->protocol()))`: the 40-hex v1 hash for v1 peers, the
  40-hex *truncated* v2 hash (first 20 bytes) for v2 peers. Never the full 64-hex v2 hash.
- Incoming SNI: `ssl_server_name_callback_impl` rejects names shorter than 40 bytes, decodes
  the first 40 hex characters and calls `find_torrent`, which matches v1 hashes and truncated
  v2 hashes. A hybrid torrent is therefore reachable under both names.
- `torrent::attach_peer` drops non-SSL peers on SSL torrents (`requires_ssl_connection`) and
  drops peers whose TLS context belongs to another torrent (`invalid_ssl_cert`).
- MSE is disabled over SSL; an MSE handshake inside TLS is a protocol error.
- Per-torrent context: `ssl::context::tls`, `no_legacy_tls_versions` (TLS 1.2+), verify peer,
  fail if no peer certificate, trust = the torrent's `ssl-cert` only, name check = SAN DNS or
  CN equal to the torrent name or `*`. `set_ssl_certificate` needs a DH parameter file.

## ZigTorrent

- TLS 1.3 only (OpenSSL negotiates 1.3 with libtorrent; TLS 1.2 is not needed for interop).
- Key shares: x25519 and secp256r1, HelloRetryRequest in both directions (client retries with
  the requested group, server asks for its preferred group). Server group order is
  `ServerOptions.groups`.
- Identities: Ed25519, ECDSA P-256 and RSA 2048/3072/4096 (CertificateVerify uses
  rsa_pss_rsae_sha256). Keys load from PKCS#8, SEC1 (`EC PRIVATE KEY`) and PKCS#1
  (`RSA PRIVATE KEY`) PEM; encrypted keys are refused.
- `ssl_torrents.Certificate.alias` registers the truncated v2 hash beside the primary hash;
  SNI with 40 or more hex characters routes by the first 40, as libtorrent does.
- Outgoing relay honours `Service.set_outgoing_policy` (proxy for `peer_tcp`, IP filter on the
  real address) and `PeerRoute` lets the swarm send every dial of an SSL torrent through TLS.
- Incoming relay origins carry `ssl_info_hash`; `relay_origins.admits_ssl_peer` implements
  libtorrent's attach-time checks.

## Interop

`tests/reference/ssl_libtorrent.cc` creates v1, v2 and hybrid SSL torrents with
`create_torrent::set_root_cert`, seeds or downloads with an `s` listen interface, and the
`ssl` suite of `tests/reference/libtorrent_interop.py` runs `src/ssl_probe.zig` in both
directions with RSA and P-256 keys, plus a refusal case for a certificate from another root.

## Magnet links

libtorrent cannot know that a magnet link names an SSL torrent: the magnet carries no SSL
marker and `ssl-cert` lives in the info dictionary. `torrent::init` marks the torrent SSL
once the metadata is in place; until then ut_metadata peers are dialed in plaintext, and SSL
seeds reject those plaintext connections at attach time (`requires_ssl_connection`). Metadata
therefore has to come from a source that serves it in plaintext, or from `ti` in the add
parameters.

ZigTorrent matches this:

- Metadata fetches go through `ssl_route` only when the transfer already knows it is SSL (a
  `.torrent` or resume `info` with `ssl-cert`); otherwise they are plaintext, as in libtorrent.
- When the fetched metadata carries `ssl-cert`, `magnet.ssl_upgrade` (v1),
  `v2_magnet.ssl_upgrade` and `hybrid_magnet.ssl_upgrade` register the info hash (and the
  truncated v2 alias) as SSL-only, switch the swarm to TCP over TLS, drop holepunch and the
  uTP relay, and hand the route to the incoming seed and the auto seed. The incoming
  listener and every seed admit only TLS origins of the same torrent from then on.
- `set_ssl_certificate` accepts the magnet once its metadata is published; TLS dials fail
  with `SslCertificateRequired` until a certificate is installed.

## Relay capacity

The SSL relay pool is sized at Engine startup to the Engine peer capacity:
`slots * (max(v2_peers_max, peers_default) + seed_connections_max)`, clamped to
`[16, 256]` (`engine.zig` `ssl_relay_capacity`, `ssl_torrents.Memory`).
