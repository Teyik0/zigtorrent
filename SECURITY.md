# Security Policy

## Supported Versions

Security reports are investigated for the current `main` branch. This project is in early development; there are no published releases yet.

## Reporting a Vulnerability

Please report suspected vulnerabilities privately through [GitHub's vulnerability reporting form](https://github.com/teyik0/zigtorrent/security/advisories/new). Include:

- A description of the vulnerability and its potential impact
- The affected component (e.g. Bencode parser, peer wire codec, piece assembler)
- A minimal reproduction or proof of concept
- The expected and observed behavior

Do not include secrets or personal data in the report.

If the private reporting form is unavailable, [open an issue requesting a private contact](https://github.com/teyik0/zigtorrent/issues/new) without publishing exploit details. Please do not disclose the vulnerability publicly before maintainers have had an opportunity to investigate and coordinate a fix.

## Security Design

ZigTorrent treats all network input as untrusted by design:

- All peer and tracker data is validated with explicit errors before use
- `unreachable` and `assert` are reserved for verified program invariants only, never for external data
- Buffer sizes are bounded at initialization; hostile length fields cannot allocate arbitrary memory
- No external runtime dependencies reduce the third-party attack surface to zero
