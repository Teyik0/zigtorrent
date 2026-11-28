# Yuku reference and design audit

The user clarified that Yuku means the TypeScript parser written in Zig. The
matching official project is [yuku-toolchain/yuku](https://github.com/yuku-toolchain/yuku),
also documented at [yuku.fyi](https://yuku.fyi/). Source inspection on 30 October
2026 pins commit `118ea7f75b6bf850ea4f64ff8a97353cf425e5e3`. This identifies the
reference before assigning patterns; earlier progress entries recorded its then
unconfirmed identity.

The actual Zig sources below were fetched at that commit and read. This is a
source audit, not a run of Yuku's build/tests or a reproduction of its benchmarks.
No Yuku code was copied into production, no dependency was added, and no Yuku
performance figure is claimed for ZigTorrent.

## Concrete observations and applicability

| Source | Observed design | ZigTorrent decision |
| --- | --- | --- |
| [ast.zig](https://github.com/yuku-toolchain/yuku/blob/118ea7f75b6bf850ea4f64ff8a97353cf425e5e3/src/parser/ast.zig) | Nodes use a MultiArrayList, u32 NodeIndex values and indexed ranges for child lists. Tree owns the source reference, separate extra-index and diagnostic arrays, and an arena. | Keep flat indexed records and borrowed source spans. Our Bencode array remains AoS; a move to SoA requires evidence about which fields dominate actual access. |
| [parser.zig](https://github.com/yuku-toolchain/yuku/blob/118ea7f75b6bf850ea4f64ff8a97353cf425e5e3/src/parser/parser.zig) | ensureCapacity estimates node/extra capacities from source length and initializes several scratch arrays. These are estimates, and append paths can still grow. | Use source-aware admission sizing where useful, while keeping hard caller-supplied capacities and explicit saturation errors. Estimates do not establish an upper bound. |
| [ffi/napi.zig](https://github.com/yuku-toolchain/yuku/blob/118ea7f75b6bf850ea4f64ff8a97353cf425e5e3/src/parser/ffi/napi.zig) | Node-API C declarations are written directly. Calls borrow/release arenas through a pool with 64 retained entries and a 128 MiB per-arena retention policy. Acquisition attempts the lock at most 1024 times, then may allocate a new arena; release can destroy an uncached arena. | Direct ABI declarations and memory reuse are relevant. Do not copy its fallback allocation policy: our native workspace uses immediate EngineBusy and never allocates after setup. A retention pool is not a fixed runtime allocation budget. |
| [ffi/transfer/root.zig](https://github.com/yuku-toolchain/yuku/blob/118ea7f75b6bf850ea4f64ff8a97353cf425e5e3/src/parser/ffi/transfer/root.zig) | A little-endian transfer representation separates header, fixed node records, extra indices, string pool and optional sections. Spans avoid reconstructing a native pointer graph at the boundary. | Retain a compact explicit binary boundary and typed decoding. ZT01 is our independently implemented metadata format, not Yuku's AST format. |
| [traverser/walk.zig](https://github.com/yuku-toolchain/yuku/blob/118ea7f75b6bf850ea4f64ff8a97353cf425e5e3/src/parser/traverser/walk.zig) | The normal walk recursively dispatches by node tag. At depth 256 it switches to an iterative deep walk with a dynamically growing step array and potentially resized path storage. | Do not describe Yuku as recursion-free or allocation-free. Our traversals start iteratively with fixed-capacity stacks and reject excessive depth. |
| [testing/root.zig](https://github.com/yuku-toolchain/yuku/blob/118ea7f75b6bf850ea4f64ff8a97353cf425e5e3/src/parser/testing/root.zig) | Test discovery explicitly imports cases for traversal order, scope/symbols, corpus, tokens, comments and code generation. | Keep feature tests discoverable from the root and assert ordering/lifetime contracts. This reading does not prove network simulation, fuzz coverage or test results for Yuku. |

## Memory and license boundaries

Yuku's arena-owned AST and its reuse pool optimize compiler workloads; they do not
satisfy this repository's stronger prohibition on allocation after initialization.
We adopt relevant representation and boundary principles, not that memory policy.
ZigTorrent still separates core workspace budgets, binding buffers, JS values and
transport/system storage. Nothing in this audit bounds browser internals.

The pinned [LICENSE](https://github.com/yuku-toolchain/yuku/blob/118ea7f75b6bf850ea4f64ff8a97353cf425e5e3/LICENSE) is MIT, copyright
2026 Yuku. Studying principles adds no linked dependency. If substantial code is
copied later, retain the copyright/permission notice and satisfy the license;
this audit authorizes no exception to AGENTS.md or the user's dependency ban.
