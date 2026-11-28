# Configured native transfer admission

The candidate adds Engine.init_with_options and SDK EngineOptions.transfers_limit.
The admitted startup limit is1..5; omitted remains2. Native ABI41 has a fixed
40-byte request with its only nonzero payload field at offset12. All reserved
fields, invalid limits and lengths are rejected before runtime initialization.
Legacy operation0 is unchanged. This option is forwarded through package,
Node-API and Bun FFI entry points and their public declarations.

Storage for five slots is fixed in Engine at startup. The worker count stays24,
and admission does not allocate memory or grow a collection. This increases the
static Engine/binding memory bound even for the default limit; the forthcoming
audit must quantify it. This is an explicit memory tradeoff, not a lower-RSS
claim. Saturation preserves handle generation and other sessions. The setting
cannot be changed while Engine is open.

Focused native tests pass11/11 including imported roots: invalid startup,
five admissions and a rejected sixth, pause retaining capacity, remove/reuse,
stale handles, default two-slot behavior, and five simultaneous v2 seeds with
ten exact TCP data peers. The pool is balanced with zero denial after teardown.
SDK codec/lifecycle tests pass21/21, checking default bytes, reserved bytes,
invalid-value rejection before command submission and explicit startup forwarding.
SDK type checks pass496 files plus72 public type fixtures. Two initial Zig
fixture preparation failures and SDK style/type failures are retained in
verification/configured-session-capacity; these are not semantic RED evidence.

The new test-capacity-sdk gate runs the real Bun/Node SDK. It creates metainfo,
opens five simultaneous seeds, checks saturation and pause/remove/reuse, and
optionally downloads all five through independent C++ processes with exact byte
checks. Without -Dcreation-reference it records cpp_interop=false. The frozen978 dedicated gate now passes under both runtimes,
including five concurrent exact C++ downloads per runtime. Full frozen978 qualification now passes native23/23 with2402 executed
passes/one skip, audit, format/build and SDK165/165. All978 source hashes and
four final artifact/archive members were independently checked after completion.
The later mapping source requires its own qualification. No new benchmark or product validation is included.

This is a partial capacity change. Every paused/completed torrent still owns its
workspace until remove. Tofu defaults to queue disabled and can bypass queue
limits through forceStart; its configured five-active limit is not a universal
product bound. Durable logical torrents must remain separate from active
workspaces, preserving metainfo, selection, rates, stable product identity and
restart behavior. Arbitrarily many active torrents remain impossible with fixed
resources; overload must be explicit and handled by the product, never hidden
behind libtorrent. This candidate does not close the capacity replacement gate.

## Later TCP checkpoint structural audit, 2026-11-07

The frozen1020-file TCP checkpoint completed its I/O audit before the SDK
resource suspension. Its Engine structure is87,389,184 bytes and native binding
State91,628,544 bytes. Each bridge reservation is22,211,648 bytes; these are
separate structural figures, not an inferred sum of simultaneously resident
backend memory. The24 requested worker stacks total6,291,456 bytes. The warmed
scenario balances64 post-startup pool acquisitions/releases, zero slots left
in use and zero denials.

Exact output and source provenance are preserved in
`verification/tcp-listener-restart/qualified-structural-budgets.json`. This audit
does not measure SDK stress RSS, account for the JavaScript runtime/kernel or
attribute observed macOS swap growth. It does not qualify the later1042-file
Webseed/Fast/DHT/TLS integration candidate, whose budgets remain unmeasured.
The terminal SDK capture is unqualified; see its separate failed-step and
resource-timeout records.
