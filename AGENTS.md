# Agent instructions

These rules apply to the entire repository.

## Project

- Current minimum version: Zig 0.17.0, declared in `build.zig.zon`.
- `build.zig` defines modules, the executable, and build and test steps.
- `build.zig.zon` contains metadata and dependencies. Preserve the fingerprint.
- `src/main.zig` contains the entry point, arguments, and CLI input/output.
- `src/root.zig` exposes the `zigtorrent` module API and imports modules for testing.
- `src/bencode.zig` contains the Bencode codec and its tests.
- Organize files by feature; introduce subdirectories when they improve navigation.

## Architecture & Data-Oriented Design (DOD / Yuku / TigerStyle)

Reference: [TigerBeetle TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md) and Yuku Data-Oriented Design.
Follow these design rules across all modules:

- **Safety and performance first:** Keep control flow explicit and abstractions minimal.
- **No pointer graphs (Pointerless design):** Avoid trees of heap-allocated structs linked by 64-bit pointers. Represent ASTs and collections as flat, contiguous arrays or `std.MultiArrayList` indexed by `u32` offsets.
- **Bound work and resources:**
  - **No recursion:** Implement all traversals and parsers iteratively using an explicit, fixed-capacity stack (`depth_max`). Reject inputs exceeding `depth_max` with an explicit error (e.g. `error.NestingTooDeep`).
  - **Zero runtime allocations:** Allocate all memory statically or during startup. After initialization, do not dynamically allocate, free, or reallocate memory.
  - Parsers and processors must operate on preallocated fixed-capacity buffers or caller-supplied memory slices.
- **Zero-copy slices:** Borrow byte strings directly from input buffers `[]const u8` without duplication.
- **Untrusted data validation:** Treat file, network, and peer inputs as untrusted.
  - Reject invalid data with explicit errors.
  - Never use `assert`, `unreachable`, or `catch unreachable` on external or unvalidated data.
  - Assert only program invariants, preconditions, and postconditions.
- **Strict code style:**
  - **Zero comments:** Do not write comments in code (no `//`, `///`, `//!`). Code must be completely self-explanatory through precise naming, clear control flow, and explicit types.
  - Limit functions to 70 lines and lines to 100 columns; indent with 4 spaces.
  - Use `snake_case` for files, functions, and variables, and `PascalCase` for types.
  - Choose descriptive names with units and qualifiers as suffixes: `timeout_ms_max`, `depth_max`, `bytes_len_max`.
  - Group ambiguous arguments in an options struct.
  - Minimize variable scope, centralize state changes, and keep computations pure.
- **Dependencies:** Do not add external dependencies. Rely exclusively on the Zig toolchain and standard library.

## Project-specific guidance

- **Bencode parser:**
  - Implement Bencode traversal with an explicit, fixed-capacity stack instead of recursion.
  - Use an iterative flat parser operating on caller-provided buffers.
  - Enforce bounds: `depth_max`, `integer_len_max`, `dict_keys_max`.
  - Test resource exhaustion, truncated payloads, integer overflow, and nesting depth limits.

## Verification

After changing Zig code, run:

```sh
zig fmt --check build.zig src
zig build
zig build test
```

Keep `test` blocks close to the code. Use `std.testing.allocator` to detect leaks when testing
startup allocation and teardown; it does not exempt production code from the allocation rules.
For each new module, ensure its tests are reached by `zig build test`.
Report checks not run and pre-existing failures without hiding them.

For uTP fuzzing, use `python3 bench/utp/fuzz.py TARGET --iterations 20K --output PATH`.
Require its JSON verdict, complete iteration report, unchanged inputs, and absence of
worker failures. Zig can return zero and print a success summary after a fuzz worker
crashes; the build exit code alone is not a passing fuzz gate.
