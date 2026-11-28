# Tofu contract refresh, 2026-11-07

Read-only inspection confirms that Tofu still pins the old incoming-v2-PEX SDK
and its production native/service adapters import libtorrent. The70-assertion
stream milestone is not a production migration. No Tofu file was changed here.

The separately qualified82-file package `/tmp/zt-shared-downloads-sdk` is intact;
its46 installed-package groups passed under Bun/Node. Its native declarations
already expose peer injection, reannounce, global/local rates, live super-seed
control, startup file mapping, v1 creation, LSD and shared TCP listener control.
The older Tofu migration document's missing-API list describes its pinned older
checkpoint and must not be treated as the current core's missing-API inventory.
API presence and package checks do not establish semantic equivalence for every
Tofu call or authorize switching its production adapter.

| Surface | Contract available in the newer package | Product work still required |
| --- | --- | --- |
| Discovery/rates | `connect_peer`, `reannounce`, rate getters/setters | Tofu projection, queue ownership, privacy and real workload tests |
| Super-seeding | Initial setting and live mode getter/setter | Preserve actual product transitions and storage preconditions |
| File paths | Explicit startup mappings | Audit live rename/remap separately; do not relabel startup mapping as live rename |
| Creation | Native/SDK v1 file/directory creation | Replace the product creation route and verify metadata/error/cancel contracts |
| Local service | LSD and shared TCP listener lifecycle | Preserve port ownership, actual service configuration and close/remove semantics |
| Proxy/mapping/RTC | No complete replacement contract qualified | Finish core/SDK integration and independent interoperability before product activation |

Production streaming must retain SDK reservations/fences and authenticated
sidecars for ignored files, with queue/priority ownership established before
awaits. The product worker/snapshot/stats routes remain on the old command API.
No new Tofu benchmark or product test ran during this refresh. The newer package
also excludes the later1042-file integration candidate, whose focused Webseed
passes do not qualify that package or Tofu transitively.

## Read-only refresh, 2026-11-09

The dependency still pins the incoming-v2-PEX checkpoint and production
`src/api/modules/torrents/native.ts` still loads `tofu-libtorrent.node`.
The corresponding service imports the C++ binding options. Neither the native
Node phase-wait correction nor the newer Webseed package has been consumed by
production Tofu in this check. No product file or dependency was modified.

The live contract also includes session network configuration, external announce
port distinct from the actual local UDP port, runtime `banPeer`, IP/CIDR/range
blocklists, diagnostics, per-peer encryption and transport reporting, and an
event-to-snapshot adapter. These must survive the migration; the presence of
`connect_peer` and startup file mappings does not replace those behaviors.
The service currently applies bans to both its transport and native session.
Suppressing only a UI row would not satisfy that contract.

The current bounded Webseed SDK accepts explicit URL/numeric-address pairs for
imported v1/v2/hybrid and direct v2/hybrid starts. Package consumption and exact
offline reimport have independent targeted evidence. The latest Node bridge
correction has passed its native/build/audit gates, while its complete SDK graph
is still running. Native NAT-PMP Engine ownership is a separate uncompiled source
delta with no SDK API yet. None of these claims is a production migration.

`verification/tofu-contract-refresh/contract-20261109.json` records this refresh's
exact six read-only inputs and SHA256 values. Older product and SDK proofs remain
scoped to their original inputs.

`verification/tofu-contract-refresh/contract.json` pins the inspected Tofu files,
dependency and newer package hashes, available contracts and outstanding work.

## Filter lifetime and scope audit, 2026-11-09

The startup C++ filter is installed in the main and optional auxiliary DHT
sessions. The runtime `banPeer` branch updates only the main session. The
transport `blockAddress` method adds a Node BlockList entry; that method does
not enumerate or destroy open sockets. Direct `open` checks the target before
connect and the actual remote address afterward. Proxy bootstrap DNS results
have a separate filter check. These are source observations, not network tests
or proof that every existing connection stops immediately.

The installed libtorrent header defines a separate tracker-filter setting;
Tofu does not explicitly set it in the inspected binding. Its actual default
or current session value was not measured. Do not infer tracker/DHT/runtime
scope solely from the presence of `set_ip_filter`. A replacement must document
its explicit policy and validate active-traffic and mapped-address behavior.
Read-only input hashes and limits are recorded in
`verification/tofu-contract-refresh/filter-scopes-20261109.json`.

## Qualified Core package refresh, 2026-11-09

Core now provides /tmp/zt-native-filter-sdk-20261109,84 files, addon SHA256
bb622a3fbfe6726c23cf2b0034d70566dba99659791e0e39208412c5b7880108, from the
frozen1062-source checkpoint. Native2663/1 skip and SDK183/183 pass. Installed
public types/factory/trust/lifecycle, six NAT-PMP cases and66662 command bridge
responses pass under Bun/Node. The original control fixture also completes128
zero-hold pause/resume cycles and16 exact64MiB outputs on that package. Sources,
inputs, binaries and logs have archive readback; see rtc-budget-integration-20261109
and family-reconnect-20261109 under verification. These are functional proofs,
not updated bare-native-vs-C++ performance comparisons.

Read-only package.json and native.ts hashes were rechecked unchanged after this
qualification: Tofu still pins incoming-v2-PEX and loads tofu-libtorrent.node.
No production adoption or product test ran here. NAT-PMP has a qualified Core
SDK contract now; the older source-only statement above is historical.
Standalone RTC transfers have independent exact512KiB evidence with Node proxy
signaling; native Engine/SDK RTC remains unavailable. Current TCP peer-policy
work is a newer, separately tested candidate and is not in this package.

Primary-source follow-up finds apply_ip_filter_to_trackers default true in the
vendored settings_pack.cpp. This is a source default, not a query of the
running Tofu binary setting. The earlier statement that runtime state was not
measured remains true. Source hashes and accept/remote-address observations are
in verification/tofu-contract-refresh/cpp-filter-source-defaults-20261109.json.

## Source capacity audit, 2026-11-09

Read-only source evidence capacity-source-20261109.json records the C++ binding
defaults maxConnections80 and maxConnectionsPerTorrent40. service.ts forwards
resolved.config values, so this is not a query of the running application's
settings. Current Core TCP filter lease pool is64, Engine default transfers2
and fixed capacity5; seed active peers2 and combined per-transfer connections4.
These limits describe different resources and must be reconciled with actual
configured product usage before replacement. The source constants do not justify
claiming equal connection capacity or arbitrarily enlarging startup reservations.
No Tofu file, dependency, runtime configuration or production adapter was changed.
