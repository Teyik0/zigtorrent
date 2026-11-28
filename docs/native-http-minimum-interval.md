# HTTP tracker minimum intervals

Status: frozen format/build, native21/21 with1963 passes/one host-alias skip,
audit and SDK97/97 pass. The70-file native package is qualified within this
checkpoint's scope. This change is later than automatic peer forwarding and
earlier than managed discovery waiting and subsequent shared SCTP work.

HTTP/HTTPS responses retain both raw interval and optional min interval. The
native parser validates a nonnegative u32 hint; absence means zero. The legacy
HTTP codec retains its existing wider integer range and rejects negative or
noninteger hints. UDP has no hint and defaults to zero. No production dependency,
allocation, timer, task or persistent workspace is added.

The shared Announce.regular_interval_seconds helper returns the maximum of the
two values. Registered download refreshes and the seed announcer use it for
regular scheduling. The one-second local bound for forced reannounce stays in
place; explicit force continues to bypass tracker minimum hints, matching the
intent of Tofu's ignore_min_interval native command. This does not add an
ordinary early-reannounce API or claim identical libtorrent policy/defaults.

The reference separates both response fields in
[libtorrent's HTTP parser](https://github.com/arvidn/libtorrent/blob/RC_2_0/src/http_tracker_connection.cpp)
and tracks separate deadlines in
[its torrent scheduler](https://github.com/arvidn/libtorrent/blob/RC_2_0/src/torrent.cpp).
Those moving upstream URLs document the comparison, not a frozen benchmark.

verification/http-minimum-interval/ preserves the initial NoSpaceLeft compilation,
the isolated behavioral RED accepting a negative hint, source archives, raw logs
and49-test GREEN. The isolated graph covers the actual shared codecs and
schedule, with only those imports; it is not an Engine/network integration test
or a timed fuzz campaign. Existing fuzz entry points execute their normal corpus
checks. The later caller/full results below extend this isolated coverage.

The existing real HTTP completion/retry fixture now returns interval1 and minimum
120 seconds. Its shared exercise asserts that Service.query schedules at least
120 seconds after the request began, then retains the previous completion,
lost-ACK, failure and stopped-event assertions. This added network assertion is
now passing in the35-test focused run. The822-file frozen source is /tmp/zt-http-minimum-snapshot;
it includes the complete automatic-discovery correction chain and this later
HTTP change, independently of subsequent shared WebRTC/SCTP edits.

The prerequisite automatic-discovery SDK graph passes97/97 before this sequence
starts. format-full, build-full and focused-callers pass, followed by the native,
audit and SDK results below. Logs/statuses stay in this directory.

## Qualified package

The complete SDK graph finishes97/97,846.14 seconds. Native-full finishes21/21,
1963 passing tests and one unavailable-host-alias skip. The pool audit passes:
Engine31554432, Live13720 and tracker workspace515376 bytes,64 balanced task-slot
acquisitions/releases, peak24 and zero denials/in-use. These are structure/pool
measurements rather than a full transfer heap trace.

/tmp/zt-http-minimum-sdk has70 archived files and passes default Bun/Node loading,
native controls34/33/32 and close. All package/archive hashes match. Its addon
SHA256 is07e19e3b5340a25ce958b55762352af11a5b4ef7c5c1c976099ae5a264f3c1ff.
The CLI/addon and complete source are archived separately. The package excludes
later keep_discovering and shared SCTP/WebRTC work. No product or performance
qualification follows from these functional checks.
