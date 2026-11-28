# Configured TLS anchor admission

Status: implemented in the worktree, after the explicit multi-anchor overlay.
The earlier sealed SDK package is unchanged. Default public trust loading is
still incomplete.
The subsequent [store-capacity overlay](native-tls-store-capacity.md) increases
the explicit bundle envelope and separately validates the full Node bundle.

Configured anchors now have a separate parser result containing their name,
public key, validity and constraints. Their wrapper self-signature need not use
a supported digest; this does not add SHA1 verification to the peer path.
The DER envelope and matching inner/outer algorithm identifiers remain checked.
Key support, CA status, key usage, server purpose, validity and path length remain
enforced. Unsupported known constraints and unknown critical extensions reject.
Noncritical opaque vendor metadata is ignored only for configured anchors.
Legacy trailing-zero key-usage encodings are admitted only for configured anchors;
unknown set bits and empty key usage still reject. Printable ASCII Teletex names
are supported, with control and non-ASCII Teletex bytes rejected.

A byte-identical configured anchor supplied at the end of the peer list is
removed from the prospective peer path. Duplicate detection still covers the
entire supplied list. A changed or unconfigured terminal certificate retains
strict peer parsing. Consequently Verified.chain_len excludes a redundant
configured terminal anchor; the SDK does not expose that field.

This follows the separation of configured anchor information from the untrusted
path in [RFC5280 sections6.1.1 and6.2](https://www.rfc-editor.org/rfc/rfc5280.html#section-6.1.1).
Network-provided leaf and intermediate signatures retain their existing checks.

The archived runtime corpus admits150/150 Node roots and117/118 Bun roots.
The remaining Bun root, e-Szigno TLS RootCA2023, uses a P-521 public key and
still rejects with UnsupportedCertificateAlgorithm. These are admission results,
not successful TLS connections against every root or evidence of OS-store use.
The16KiB/64-root bundle envelope remains unchanged in this overlay and cannot
hold either complete runtime corpus.

Format, default build and SDK build pass. The full native graph passes23/23
steps,2279 executed tests and five skips. Sixty encrypted multi-root cases pass
under Bun and sixty under Node on the same copied addon, covering valid transfers,
wrong root, wrong hostname, altered certificate signature and altered
CertificateVerify. Focused parser and chain tests cover the anchor-specific
exceptions and peer-path negatives. A full SDK graph has not been rerun.

Initial failed assertions and compile attempts remain archived alongside the
corrected runs. The validated source overlay, fixtures, probe binary, addon,
SHA256 hashes and raw logs are recorded in
[verification/trusted-anchor-admission/result.json](verification/trusted-anchor-admission/result.json).
This does not qualify default trust loading, production Tofu migration,
WSS/browser/WebRTC parity or new performance measurements.
