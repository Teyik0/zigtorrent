# Native NAT-PMP service

The native Service now owns one UDP client and one worker for up to two configured
mapping requests, one UDP and one TCP. Mapping traffic is serialized. The worker
queries the external address, renews shortened leases using their assigned ports,
and detects gateway epoch changes. It retains the preferred ports across a
restart and applies bounded random recreation delay.

Snapshots return owned values. Expired leases disappear while a gateway is
unresponsive; failed mappings are not reported as reachable. Stop cancels and
joins the worker, then sends bounded deletion requests for every attempted owned
port, including a request whose acknowledgement may have been lost. Startup
worker-admission failure closes the UDP client and permits retry. Gateway refusal
and cleanup refusal retain distinct codes so shutdown cannot mask the first error.

The1019-file frozen source passes34 focused tests:27 behavioral and seven import
sentinels. The eight service tests cover actual local UDP renewal/deletion for two
protocols, reboot recovery, partial-map refusal, worker-admission failure, expired
snapshots, cleanup diagnostics and a warmed native runtime with balanced task-slot
release and no allocation denial. The two initial compilation errors and their
changed sources remain retained. Global format/build/native/audit qualification
is queued after the shared-download installed-package matrix.

This is a native library service with an explicit gateway and configured ports.
Engine/SDK commands, automatic gateway discovery, proxy/bind policy, multicast
reboot notifications and integration with real listener ownership are unfinished.
Tracker/DHT publication must use granted external ports while LSD retains local
ports. Actual Tofu network settings and physical-router reachability remain
unverified. No product option is enabled and no real router was configured by the
local tests. This source does not implement PCP or UPnP IGD.
