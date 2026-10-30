# Contributing to ZigTorrent

Thank you for your interest in contributing to ZigTorrent!

## Prerequisites

- [Zig](https://ziglang.org/download/) ≥ 0.17.0 (the only toolchain used — no external dependencies)

## Setup

```sh
git clone https://github.com/teyik0/zigtorrent.git
cd zigtorrent
```

## Development

```sh
zig build              # Build the binary
zig build test         # Run all tests
zig fmt --check build.zig src   # Check formatting
```

## Before Submitting a Pull Request

All of the following must pass before requesting a review:

```sh
zig fmt --check build.zig src
zig build
zig build test
```

Unverified pull requests will not be reviewed until the checks are green.

## Architecture Rules

ZigTorrent follows [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md). Before contributing code, read [AGENTS.md](AGENTS.md) in full. Key constraints:

- **Zero runtime allocations** — all memory preallocated at initialization; production code must not allocate after startup
- **No recursion** — all traversals use iterative explicit stacks with a fixed capacity
- **No external dependencies** — rely exclusively on the Zig toolchain and standard library
- **Zero comments** — code must be self-explanatory through naming, control flow, and types
- **Bounded resources** — every queue, pool, connection count, and request count has an explicit limit with defined backpressure behavior
- **Untrusted data** — reject invalid network, file, and peer input with explicit errors; never use `unreachable` on external data

## New Features

Open an issue first to describe the feature and discuss the approach before writing code. Include test cases for any new module. Each new module must be reachable by `zig build test`.

## Bug Fixes

Reference the related issue in your PR description. Provide a minimal reproducible case. Add test coverage to prevent regressions. Report pre-existing failures without hiding them.

## Notes

- AI-generated pull requests without human review and supervision may be closed
- No plagiarism or unattributed code copying
- Be respectful and keep the community approachable

Happy hacking!
