# Native UPnP work in progress

Owner: UPnP/PCP P0 worker, 2026-11-06. Unqualified mutable sources only.
UPnP IGD remains incomplete and disabled. PCP and NAT-PMP do not close this gap.

`src/upnp/xml.zig` is a fixed-depth iterative borrowed-slice reader with byte,
element and attribute budgets. It rejects declarations, entities, comments,
DTD, mismatched closing tags and truncation. It does not resolve entities or
fetch external documents. This deliberately restricted draft still rejects
normal XML declarations; interoperability is not established.
`ssdp.zig` parses bounded search responses and rejects duplicate key headers.
`description.zig` extracts a single supported WAN service. Multiple supported
services currently produce ambiguity rather than selecting implicitly.

No discovery socket, gateway-bound URL/HTTP client, SOAP actions or mapping
service is delivered yet. DNS/hostname policy must be explicit: no discovery
URL may trigger arbitrary DNS or access a host other than the configured
selected gateway. Redirects, URLBase and absolute control URLs require the same
origin/address checks. Discovery alone provides no trusted address evidence.
No router was configured and no network request was sent to a user router.

No compiler/test/fixture run occurred: disk check returned353MiB free, followed
by an explicit coordinator prohibition until Core grants a new lane. No cache
or artifact cleanup occurred. Tests in XML are written but unexecuted.
Independent loopback discovery/HTTP/SOAP, lifecycle, ownership/query checks,
reboot/address change, cancellation and saturation remain open. Engine/SDK,
root/build reachability and global qualification remain pending.

Primary source consulted2026-11-06:
[OCF IGD specifications](https://openconnectivity.org/developer/specifications/upnp-resources/upnp/internet-gateway-device-igd-v-2-0/).
No UPnP certification or complete IGD support is claimed.

## Restart2026-11-07 source tranche

The previous disk-stop record above is retained. Source work resumed; Core owns
the first compiler/test lane and no execution is authorized here yet. No compile,
format, network fixture or test command has run in this tranche.

New source files client/soap/service/root and upnp_test now exist. The client
reuses bounded HTTP framing and deadline TCP. Literal gateway addresses only;
hostnames/DNS, HTTPS, redirects and different gateway addresses fail explicitly.
SOAP HTTP500 status is preserved while its body uses the existing bounded
framing decoder. XML now accepts a bounded initial XML declaration; entity/DTD
resolution stays forbidden. Written tests cover fragmented500 status, rejected
redirects, XML declarations and depth exhaustion, but remain unexecuted.

SSDP has a bounded UDP search driver with selected local interface and gateway
source address filtering. Its configurable destination permits a fake loopback
router without contacting a user gateway. Service start consumes an explicit
description URL, selects a supported service and resolves absolute/root-relative
control URLs under the gateway policy. Relative paths and URLBase are not yet
supported. Description buffers are copied before HTTP workspace reuse.

The synchronous caller-serialized service exposes start/snapshot/refresh/stop.
It requests a finite mapping, checks absence before adding, attaches a random
32-digit owner token, queries owner/internal tuple before renewal/deletion, and
withholds expired proof. Lifetime is bounded conservatively by the query result.
Stop withdraws proof before network cleanup. Failed cleanup prevents a fresh
owner from starting over the retained attempted mapping.

This is uncompiled draft source, not an operational or integrated service claim.
UPnP has no atomic compare-and-delete or ownership authentication; query checks
cannot eliminate races with another controller. Reboot recovery, disappearance,
background renewal scheduling, full SOAP envelope/namespace correlation,
URLBase/relative resolution and independent fake IGD lifecycle/error/saturation
coverage remain open. Fault handling and lease-query semantics require the
primary service specification audit before integration. No Engine/SDK flag is
activated, no DHT publication exists and no user router was configured.

## Source-only handoff2026-11-07T09:55:42Z

All paths below are new/untracked owned files, not an applied shared delta.
Engine/SDK paths and flags remain OFF; src/root.zig and build.zig have
no PCP/UPnP imports (rg returned no matches). Dedicated roots exist only.
Terminal inspection: date/shasum/git status exit0; line-width rg had
no matches and exit1. These are inspection results, not validation.
No compiler, fmt, build, test, network fixture, fuzz or benchmark ran.
No test log or runtime verdict exists. Core exclusive lane remains in force.
Source hashes identify this tranche, not any subsequent mutable edits.

```text
13bcc87237985670c5533ff4680a6fa06aa0028a060409430f4629ed65555721  src/upnp/client.zig
09d503c7dc9429b37c89df4403ba8026d5fa4fc4a8f10ffca7d4a4f8df7fa496  src/upnp/description.zig
41b246ffcbfe082d2318e1dc895b09efe2a784c241a6c0cd12ba02baf4c6092d  src/upnp/root.zig
cfbe908cf973cf7503551c0ba2514b270b22f621bb2569a9b950f54e69b96c03  src/upnp/service.zig
1d356d84edc545038ad6d0953cb58668bc0ba9f8d2aa8ac5bb64ad98002e019d  src/upnp/soap.zig
68595bb01ceb930d4c565655604098471124c369dfed1f3adf18174223ed86eb  src/upnp/ssdp.zig
107db0f93aadf27a3481c81d333c960abf722037b298361b0b89b3c04a384c6e  src/upnp/xml.zig
2507a14a29d84ea9453d9dd35311306af1ce82a234b3534eb14c7e7a3dd7e7e3  src/upnp_test.zig
```

## Owned formatting correction 2026-11-07T10:34:01.934561+00:00

Core failure preserved at docs/verification/tcp-listener-restart/
current-worktree-format-20261107.log. UPnP invalid errdefer error captures
were replaced by catch wrappers retaining the exact error; admission checks
remain outside failure mutation. Formatting changed owned sources only.

Commands: zig fmt src/upnp src/pcp src/upnp_test.zig src/pcp_test.zig
exit0; zig fmt src/upnp/service.zig exit0;
zig fmt --check src/upnp src/pcp src/upnp_test.zig src/pcp_test.zig exit0
with empty output. No compiler/build/test/fixture executed.
Global fmt is not claimed; all integration/qualification gates stay open.

```text
0b4f3ef1bbedc4c6bc745cfbde53df794b68ca5d5e620561858922af0f04a5ea  src/upnp/client.zig
09d503c7dc9429b37c89df4403ba8026d5fa4fc4a8f10ffca7d4a4f8df7fa496  src/upnp/description.zig
41b246ffcbfe082d2318e1dc895b09efe2a784c241a6c0cd12ba02baf4c6092d  src/upnp/root.zig
9cec1b974e3971a911729043a288326a5520ba4b356361d034a953577891cc70  src/upnp/service.zig
3a5ed2ac89ad6e6186aa876b8ced9615f344ef8c4fb43c08478e2acc7018aa4d  src/upnp/soap.zig
df06b28a358958e947f27825d50e7817c8abbd149c6a09ef9dc5f8e6756534e9  src/upnp/ssdp.zig
107db0f93aadf27a3481c81d333c960abf722037b298361b0b89b3c04a384c6e  src/upnp/xml.zig
2507a14a29d84ea9453d9dd35311306af1ce82a234b3534eb14c7e7a3dd7e7e3  src/upnp_test.zig
```

## Single authorized UPnP gate2026-11-09: FAILED compilation

Lane explicitly returned at terminal, before any source correction.
One command only: `zig test src/upnp_test.zig`. PID18250, natural exit1,
signal null;19:27:01.260630Z–19:27:01.914923Z,0.654s. ZERO runtime
tests or behaviors executed; fake SSDP gateway did not run. No fmt,
second command, rerun, probe, benchmark, global gate or activation.

Error retained: xml.zig59 returns Reader.close !Event directly from
Reader.next !?Event; Zig rejects that error-union payload conversion.
Sources remain unchanged; any correction requires separate authorization.

Before admission, literal closure resolved13 inputs/36 import edges,
zero embeds and no src/session overlap, including the nine reserved
Core session paths. Closure/edges and executable/library bytes SHA256
are unchanged before/after. Immediate pre-Popen reserve19,276,595,200B;
after19,270,119,424B; recorded process scan found no competing compiler.

[Result](verification/upnp-single-gate-20261109T192658468935Z/result.json).
[Before manifest/imports](verification/upnp-single-gate-20261109T192658468935Z/before.json).
[After manifest/imports](verification/upnp-single-gate-20261109T192658468935Z/after.json).
[Complete stdout](verification/upnp-single-gate-20261109T192658468935Z/stdout.log).
[Complete stderr](verification/upnp-single-gate-20261109T192658468935Z/stderr.log).
[Process scan](verification/upnp-single-gate-20261109T192658468935Z/processes-before.txt).

Stdout0B; stderr1117B SHA256 `e3bbe3e1c15a08e73cce3ef1a7d13cef9a58d66ba7079c28b5b61b8edd2fa3bd`.
Wrapper exit0 reflects collection only; UPnP gate FAILED. No protocol
support, Engine/SDK integration or interoperability is qualified.

## Authorized source-only XML coercion correction 20261109T193032832604Z

After terminal lane return, Reader.next close AND analogous open return
branches now use return try: errors propagate unchanged, then Event
coerces to ?Event. Helper signatures stay !Event. Direct event literals,
null/end-of-input, validation, resource bounds and assertions unchanged.
The entire XML test suffix is byte-identical. Before closure hashes match
the immutable failed-gate after manifest; only xml.zig changed.

[Exact delta](verification/upnp-source-correction-20261109T193032832604Z/delta.patch),
[all thirteen before/after hashes and branch audit](verification/upnp-source-correction-20261109T193032832604Z/result.json).

No fmt, test, compiler, fixture, rerun or second Zig command. Correction
UNCOMPILED/UNRUN, no new UPnP lane. Failed gate remains immutable, zero
behaviors. Independent PCP6-pass scope does not qualify this correction
or the complete PCP Service. No Engine/SDK integration or activation.

## Corrected one-command gate2026-11-09: targeted PASS

Lane explicitly returned at terminal, no automatic next command.
`zig test src/upnp_test.zig`, PID23467, natural exit0/signal null,
19:36:26.149752Z–19:36:28.585240Z,2.4355s.19/19 PASS: two import
sentinels, six UPnP tests and eleven imported HTTP tests. Real loopback
SSDP search/response executed, not a complete independent IGD pilot.
The SOAP test asserts serialization and lifetime extraction; its name
does not establish a missing-port negative case. Gateway test likewise
does not directly assert a credential negative despite its broader name.

All13 source inputs,36 literal imports/zero embeds, full Zig bin/library
hashes unchanged; no session overlap. Pre-Popen reserve16,700,395,520B,
after16,687,689,728B, no competing compiler observed. XML568a193c... verified.
Stdout0B; stderr1835B SHA256 `3cac08b77f2899b943b49e7d91fda48fe5ec0f1781f3cdaa4beb8deab55de4fe`.
Output includes2 imported fuzz tests found in ordinary test mode; no
separate fuzz command or campaign. No fmt/second command/PCP/probe/global
gate/benchmark. Earlier failure logs and source correction remain retained.

[Result](verification/upnp-corrected-single-gate-20261109T193622276155Z/result.json).
[Coverage and limits](verification/upnp-corrected-single-gate-20261109T193622276155Z/coverage.json).
[Before closure](verification/upnp-corrected-single-gate-20261109T193622276155Z/before.json).
[After closure](verification/upnp-corrected-single-gate-20261109T193622276155Z/after.json).
[Complete stdout](verification/upnp-corrected-single-gate-20261109T193622276155Z/stdout.log).
[Complete stderr](verification/upnp-corrected-single-gate-20261109T193622276155Z/stderr.log).
[Process scan](verification/upnp-corrected-single-gate-20261109T193622276155Z/processes-before.txt).

HTTP description/SOAP networking and complete mapping lifecycle via fake
IGD remain UNRUN. Service methods may remain semantically unanalyzed.
No Engine/SDK activation, real router configuration, complete protocol
conformity or integration qualification follows from these19 tests.
