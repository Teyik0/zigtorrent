# Zig integration test migration inventory

Completed October 30, 2026. All **115 named scenarios from ten former Python
files** now run in Zig, including their parameterized variants. The source paths
below identify the migration baseline; those Python files have been removed.

## Execution and dependencies

`zig build test-integration` compiles the real CLI and passes its executable path
through build options to the independent Zig runner. Tests launch separate CLI
processes and use temporary files and loopback peers, trackers and DNS responders.
No Python, live tracker or public swarm is required.

`zig build test-unit` runs unit and native ABI tests. `zig build test` runs both
unit and integration tests. CI invokes the separate targets to avoid duplicate
integration execution. The seven former network test commands listed below are
compatibility aliases for the complete integration suite; multiple aliases in one
build share one run step.

Every replacement must bound accept/connect/read/write, child-process completion,
output capture and worker shutdown, and must reap children on failures. Preserve
exit-code, stderr error-name, stdout, output-absence/preservation, request-index,
identity and byte-exact assertions, not merely successful transfer. Use a
prebuilt executable path supplied by the Zig build graph. Do not link production
protocol encoders into the independent fake peer in place of its wire assertions.

The UDP retransmission case deliberately takes at least 15 real seconds. The
writer-lock case requires POSIX-style advisory locking; symlink and IPv6 tests
must report platform skips explicitly. Interrupted-transfer cases synchronize on
an observed piece completion before killing the child; replace events with an
explicit bounded synchronization mechanism, not a fixed sleep.

Implemented groups live under `tests/integration/`, imported by
`tests/integration.zig`. All rows below are ported and verified.

## Coverage map

### `tests/tcp_smoke.py` → `tests/integration/tcp.zig`

Build step: `zig build test-tcp`. Dependencies: fetch; independent TCP peer; shared byte/hash fixtures.

**Ported and verified:** all six rows map to `integration TCP: <existing scenario>`
in `tests/integration/tcp.zig`. On October 30, 2026 the original Python group
passed 6/6 against the same build artifact and `zig build test-integration` passed
10/10 including the CLI harness tests. Required format/build/test checks passed.
The former Python source and shared fixtures were removed after all consumers migrated.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_fragmented_transfer` | Fragmented handshake and piece frames produce exact data. |
| `test_corruption` | Corrupt piece fails with HashMismatch; output remains empty. |
| `test_wrong_hash` | Wrong peer infohash fails with InfoHashMismatch; output remains empty. |
| `test_truncated_connection` | Partial piece frame fails with TruncatedFrame; output remains empty. |
| `test_stalled_handshake_times_out` | Silent handshake fails with Timeout under the CLI deadline. |
| `test_existing_file_is_preserved` | Existing destination fails with PathAlreadyExists and retains its bytes. |

### `tests/download_smoke.py` → `tests/integration/download.zig`

Status: **ported and verified** (10/10 scenarios). Each row maps to the exact
Zig test name `integration download: <existing scenario>`. The former Python source and shared fixtures were removed after final baseline comparison.


Build step: `zig build test-tcp`. Dependencies: get; independent UDP tracker and TCP peers; tcp fixtures.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_tracker_to_tcp_transfer` | Tracker discovery feeds a TCP transfer; announce and handshake use the same peer ID. |
| `test_wrong_infohash_falls_back_to_another_peer` | Wrong-infohash peer receives no requests; next peer supplies both pieces. |
| `test_corruption_falls_back` | Corrupt peer falls back to a valid peer and produces exact data. |
| `test_unnegotiated_extension_falls_back` | Unnegotiated extension falls back to a valid peer. |
| `test_partial_peer_preserves_verified_piece` | Verified first piece survives fallback; second peer receives requests only for piece 1. |
| `test_duplicate_peer_is_not_retried` | Duplicate peer is contacted once; final error is InfoHashMismatch. |
| `test_empty_peer_list` | Empty tracker peer list fails with NoPeers and leaves empty output. |
| `test_refused_connection_falls_back` | Refused TCP connection falls back to a valid peer. |
| `test_global_deadline_bounds_silent_peer` | Silent peer is bounded by the global deadline and reports Timeout. |
| `test_existing_output_is_preserved_before_discovery` | Existing output fails with PathAlreadyExists before tracker discovery and retains bytes. |

### `tests/seed_smoke.py` → `tests/integration/seed.zig`

Status: **ported and verified** (8/8 scenarios). Each row maps to the exact
Zig test name `integration seed: <existing scenario>`. The former Python source and shared fixtures were removed after final baseline comparison.


Build step: `zig build test-tcp`. Dependencies: seed/fetch; readiness capture; independent TCP requester; tcp fixtures.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_independent_peer_non_aligned_and_pipelined_requests` | Pipelined non-aligned requests return exact slices and preserve source data. |
| `test_zigtorrent_to_zigtorrent` | Two Zig processes seed/fetch exact data successfully. |
| `test_invalid_request_range` | Out-of-range request closes connection and reports InvalidBlockRange. |
| `test_truncated_request_is_not_clean_disconnect` | Truncated request is reported as TruncatedFrame rather than clean EOF. |
| `test_modified_source_is_not_served` | Modified source piece is refused with HashMismatch and remains unchanged. |
| `test_silent_peer_times_out` | Silent connected peer expires with Timeout. |
| `test_no_client_expires` | No-client listener expires with Timeout and stops accepting connections. |
| `test_invalid_file_rejected_before_listen` | Wrong-length and corrupt sources fail before readiness with FileLengthMismatch/HashMismatch and remain unchanged. |

### `tests/resume_smoke.py` → `tests/integration/resume.zig`

Status: **ported and verified** (8/8 scenarios). Each row maps to the exact
Zig test name `integration resume: <existing scenario>`. The former Python source and shared fixtures were removed after final baseline comparison.


Build step: `zig build test-tcp`. Dependencies: resume/fetch; independent TCP peer; file identity; POSIX advisory lock; kill coordination.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_truncated_last_piece` | Truncated final piece is repaired; only piece 1 is requested and inode is retained. |
| `test_corrupt_first_piece_preserves_valid_last_piece` | Corrupt first piece is repaired; valid last piece is retained and only piece 0 is requested. |
| `test_empty_file` | Empty existing file is repaired by requesting both pieces; inode is retained. |
| `test_complete_file_needs_no_network` | Complete file succeeds without contacting a peer and remains unchanged. |
| `test_oversized_file_is_unchanged` | Oversized file fails with FileTooLarge and is never truncated. |
| `test_resume_requires_an_existing_file` | Missing resume destination fails with FileNotFound and is not created. |
| `test_cooperating_writer_lock_is_respected` | Conflicting advisory writer lock fails with WouldBlock without altering data. |
| `test_killed_download_resumes_same_file` | Kill after first verified piece write; restart repairs only piece 1 in the same inode. |

### `tests/tracker_udp_smoke.py` → `tests/integration/tracker_udp.zig`

Status: **ported and verified (10/10)**. Each original method `test_NAME` maps
to `integration tracker UDP: test_NAME` in the destination Zig file. The former Python source was removed during final migration cleanup.

Build step: `zig build test-tracker-network`. Dependencies: discover; independent UDP tracker; IPv4/IPv6 loopback; no external network.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_ipv4` | IPv4 connect/announce prints interval 1800 and expected compact peer. |
| `test_ipv6` | IPv6 connect/announce prints expected IPv6 peer; skip explicitly if IPv6 loopback unavailable. |
| `test_spoofed_source_and_stale_transactions_are_ignored` | Spoofed-source and stale-transaction packets are ignored; valid response still succeeds. |
| `test_error_response` | Tracker failure packet produces TrackerFailure without peer output. |
| `test_invalid_port` | Zero-port peer produces InvalidPort without peer output. |
| `test_peer_capacity` | Too many peers produce BufferTooSmall without peer output. |
| `test_oversized_datagram` | Oversized UDP datagram produces PacketTooLarge without peer output. |
| `test_packet_budget` | Packet flood exhausts budget with TooManyPackets. |
| `test_timeout` | Silent tracker terminates with Timeout. |
| `test_connect_retransmission_after_fifteen_seconds` | Dropped initial connect triggers the real 15-second retransmission and eventually succeeds. |

### `tests/metadata_smoke.py` → `tests/integration/metadata.zig`

Status: **ported (17/17)**. Each original method `test_NAME` maps to
`integration metadata: test_NAME` in the destination file.

Build step: `zig build test-metadata-network`. Dependencies: metadata; independent extended TCP peer; canonical info fixture and SHA-1.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_multiblock_fragmented_transfer` | Multiblock fragmented metadata is assembled byte-exactly and success is reported. |
| `test_updated_remote_id_while_request_in_flight` | Remote extension ID update while request is in flight is accepted. |
| `test_unverified_metadata_request_is_rejected` | Request for local unverified metadata receives a reject, never data. |
| `test_peer_rejection` | Peer rejection produces MetadataRejected and no output. |
| `test_peer_disables_metadata` | Remote disabling ut_metadata produces MetadataDisabled and no output. |
| `test_global_deadline` | Stalled peer terminates with Timeout and no output. |
| `test_work_budget` | Frame flood terminates with MetadataFrameLimit and no output. |
| `test_oversized_frame` | Oversized frame produces MessageTooLarge and no output. |
| `test_truncated_frame` | Truncated frame produces TruncatedFrame and no output. |
| `test_metadata_capacity` | Oversized advertised metadata produces MetadataTooLarge and no output. |
| `test_unrequested_block` | Unrequested block produces UnsolicitedMetadata and no output. |
| `test_inconsistent_size` | Inconsistent total size produces SizeMismatch and no output. |
| `test_hash_failure_does_not_create_output` | Corrupt metadata produces HashMismatch and no output. |
| `test_infohash_binding` | Wrong handshake hash produces InfoHashMismatch and no output. |
| `test_extensions_required` | Missing extension support produces ExtensionsUnsupported and no output. |
| `test_matching_hash_does_not_bypass_canonicality` | Matching SHA-1 does not admit noncanonical dictionary; UnsortedKeys and no output. |
| `test_existing_file_is_preserved` | Existing destination produces PathAlreadyExists and retains original bytes. |

### `tests/magnet_smoke.py` → `tests/integration/magnet.zig`

Status: **ported (14/14)**. Each original method `test_NAME` maps to
`integration magnet: test_NAME` in the destination file.

Build step: `zig build test-magnet-network`. Dependencies: magnet/magnet-resume; metadata peer plus data peer; tcp and metadata fixtures.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_hex_magnet_downloads_and_flushes_verified_data` | Hex btih magnet resolves, downloads exact data and reports completion. |
| `test_lowercase_base32_hash` | Lowercase base32 btih resolves and downloads exact data. |
| `test_percent_encoded_peer` | Percent-encoded peer address resolves and downloads exact data. |
| `test_duplicate_peer_is_not_contacted_twice` | Duplicate explicit peer is not contacted twice. |
| `test_metadata_failover_then_data_from_donor` | Bad metadata hash falls back to another peer, then downloads from donor. |
| `test_data_failover_preserves_verified_pieces` | Data fallback preserves verified first piece; next peer only receives piece 1 requests. |
| `test_resume_skips_valid_first_piece` | Resume preserves valid first piece and requests only piece 1. |
| `test_complete_resume_does_not_open_data_connection` | Complete resume resolves metadata but opens no data connection. |
| `test_existing_file_is_preserved` | Existing destination produces PathAlreadyExists and retains original bytes. |
| `test_missing_resume_file` | Missing resume file produces FileNotFound and is not created. |
| `test_unverified_metadata_never_creates_output` | Unverified metadata produces HashMismatch before output creation. |
| `test_verified_info_still_requires_a_valid_torrent_schema` | Verified but invalid info schema produces InvalidFileMode before output creation. |
| `test_v2_info_inside_a_btih_magnet_is_not_misclassified_as_v1` | v2 info carried under btih produces UnsupportedFormat before output creation. |
| `test_unsupported_requirements_fail_before_network_or_output` | Five admission variants fail before network/output: selection, HTTPS-only tracker, absent source, invalid peer, and hybrid topic. |

### `tests/metadata_seed_smoke.py` → `tests/integration/metadata_seed.zig`

Status: **ported (13/13)**. Each original method `test_NAME` maps to
`integration metadata seed: test_NAME` in the destination file.

Build step: `zig build test-metadata-seed`. Dependencies: seed/magnet/magnet-resume; seed readiness helper; independent extension requester; tcp fixtures.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_exact_verified_info_bytes` | Metadata response contains exact verified raw info bytes and negotiated remote extension ID. |
| `test_multiblock_metadata_and_short_last_block` | Multiblock metadata is served exactly, including short final block. |
| `test_remote_mapping_updates_are_directional` | Remote ut_metadata mapping updates affect outbound ID directionally. |
| `test_out_of_range_requests_get_matching_rejects` | Out-of-range pieces 1 and u32 max receive matching reject piece IDs. |
| `test_metadata_repeat_quota_does_not_disable_data` | Four metadata repeats succeed, fifth is rejected, while data requests still work. |
| `test_metadata_output_preserves_cached_piece_bytes` | Serving metadata does not overwrite cached piece data. |
| `test_unknown_metadata_kind_is_ignored` | Unknown metadata message kind is ignored without breaking later service. |
| `test_request_requires_remote_mapping` | Request without remote mapping closes connection with MetadataNotNegotiated. |
| `test_peer_identity_and_mapping_are_per_connection` | Peer identity is stable and extension mapping is reset per connection. |
| `test_two_zig_processes_download_from_magnet` | Two Zig processes complete a magnet metadata/data download. |
| `test_two_zig_processes_resume_from_magnet` | Two Zig processes complete a magnet resume from the first verified piece. |
| `test_ready_message_flood_cannot_extend_the_absolute_deadline` | Continuous ready-message flood cannot extend the absolute seed deadline; Timeout. |
| `test_invalid_connection_limits_are_rejected_before_listening` | Connection limits 0 and 129 fail with InvalidConnectionLimit before listening. |

### `tests/magnet_tracker_smoke.py` → `tests/integration/magnet_tracker.zig`

Status: **ported and verified (15/15)**. Each original method `test_NAME` maps
to `integration magnet tracker: test_NAME` in the destination Zig file. The former Python source was removed during final migration cleanup.

The long original `test_data_failure_uses_next_tracker_without_overwriting_metadata`
name maps to `integration magnet tracker: data failure preserves metadata and verified pieces`
to keep the Zig source within 100 columns.

Build step: `zig build test-magnet-tracker`. Dependencies: magnet; independent UDP tracker, DNS server, metadata/data peers; IPv4/IPv6.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_tracker_only_magnet` | Tracker-only magnet resolves metadata and downloads exact data. |
| `test_url_data_spans_multiple_options` | Long URL path/query spans multiple UDP URLData options byte-exactly. |
| `test_duplicate_tracker_is_not_reannounced` | Duplicate tracker is announced only once. |
| `test_metadata_failure_moves_to_next_tracker` | Metadata failure advances to next tracker and donor. |
| `test_data_failure_uses_next_tracker_without_overwriting_metadata` | Data failure advances tracker, preserves metadata/verified piece, requests piece 1 only and announces remaining left_bytes. |
| `test_empty_tracker_falls_back` | Empty tracker falls back to another tracker. |
| `test_tracker_failure_falls_back` | Tracker failure falls back to another tracker. |
| `test_malformed_tracker_falls_back` | Malformed tracker response falls back to another tracker. |
| `test_empty_swarm_does_not_create_output` | Empty swarm produces NoPeers without creating output. |
| `test_tracker_deadline_does_not_create_output` | Silent tracker hits global Timeout without creating output. |
| `test_peer_capacity_is_explicit` | More than 64 discovered peers produces TooManyPeers without output. |
| `test_tracker_hostname_uses_explicit_bounded_dns` | Tracker hostname is resolved using explicitly supplied bounded DNS. |
| `test_explicit_peer_hostname_uses_bounded_dns` | Explicit peer hostname is resolved using explicitly supplied bounded DNS. |
| `test_localhost_peer_uses_local_resolution` | localhost peer resolves locally without supplied DNS. |
| `test_ipv6_tracker_and_peer` | IPv6 tracker and peer complete a transfer; explicitly skip if IPv6 unavailable. |

### `tests/multifile_smoke.py` → `tests/integration/multifile.zig`

Status: **ported and verified (14/14)**. Each original method `test_NAME` maps
to `integration multifile: test_NAME` in the destination Zig file. The former Python source was removed during final migration cleanup.

Build step: `zig build test-storage-network`. Dependencies: fetch/resume/seed; independent TCP peer and two-process transfers; filesystem tree, symlinks and kill coordination.

| Existing scenario | Required observable guarantee |
| --- | --- |
| `test_piece_crosses_three_files_and_an_empty_file` | Piece crossing three files and an empty file produces exact tree; no extra torrent-name directory. |
| `test_resume_skips_piece_spanning_file_boundaries` | Resume recognizes verified cross-file piece and requests piece 1 only. |
| `test_resume_repairs_corruption_in_middle_file` | Middle-file corruption repairs piece 0 while preserving valid piece 1. |
| `test_resume_creates_missing_file_and_keeps_valid_later_piece` | Resume recreates missing component and keeps valid later piece; requests piece 0 only. |
| `test_resume_rejects_oversized_component_without_truncating_it` | Oversized component fails with FileTooLarge without truncating it or changing later file. |
| `test_complete_resume_needs_no_peer` | Complete tree resumes without contacting a peer. |
| `test_single_entry_multi_file_layout_still_uses_a_directory` | Single-entry multifile torrent still uses directory layout. |
| `test_all_empty_files_at_capacity_complete_without_a_peer` | 64 empty files at storage capacity complete without a peer. |
| `test_fresh_download_preserves_existing_root` | Fresh download refuses existing root with PathAlreadyExists and preserves contents. |
| `test_invalid_file_layouts_fail_before_output_creation` | Six invalid layouts fail before output: duplicates, file/directory collision, slash traversal, dot-dot component, case collision, 65-file capacity overflow. |
| `test_resume_refuses_symlink_components_and_never_writes_outside_root` | Root, directory and file symlinks are refused on resume; external target tree is unchanged. |
| `test_seeder_serves_non_aligned_cross_file_ranges` | Independent requester gets exact non-aligned ranges crossing file boundaries; source tree unchanged. |
| `test_seed_to_fetch_between_zig_processes` | Two Zig processes seed/fetch the exact multifile tree. |
| `test_killed_transfer_resumes_after_cross_file_piece_write` | Kill after cross-file verified piece write; resume requests piece 1 only and restores exact tree. |

## Migration gate

Every original group and its Zig replacement passed against the same executable
before removal. The coverage map retains every scenario and its required observable
guarantees; platform skips remain explicit. The shared Python fixtures were kept
until their last consumer migrated, then all ten Python files and their build
invocations were removed together.

A later deterministic simulation target supplements these real-I/O tests; it must
not replace process, socket or filesystem coverage.

## Seed, resume and discovered-download port validation

The `seed`, `resume` and `download` groups preserve all 26 named baseline scenarios.
The independent peer records requested piece indexes and checks the TCP identity
against the UDP announce identity, synchronized with an event before the tracker
response. Interrupted resume waits for the peer-observed HAVE message before
killing/reaping the downloader, checks the first persisted piece and verifies the
same inode after repair. Seeder tests retain pipelined non-aligned requests,
source-tamper rejection, half-closed/truncated requests and no-client expiry.
Writer-lock coverage explicitly skips Windows.

The reusable process helper can finish an already spawned child; completion clears
handles to make deferred cleanup idempotent. Readiness, connection establishment,
worker lifetime, reads/writes and child completion are bounded. Connect deadlines
race a cancellable connection operation because Zig 0.17's Threaded backend panics
when the native connect timeout option is used on macOS.

Verified on macOS aarch64 with Zig 0.17.0: Python seed 8/8, resume 8/8 and download
10/10 against the built executable; Zig integration 36/36; formatting, build,
`zig build test` (239/239 across all groups), and `git diff --check` pass.

## Metadata and direct-magnet port validation

All 44 scenarios in the metadata client (17), metadata seed (13) and direct
magnet (14) groups are implemented and imported by the Zig integration runner.
The metadata peer builds and checks wire bytes independently of production
protocol modules. Its multi-block fixture, fragmented sends, hash/canonical
failures, unsolicited requests, frame budget and mapping changes preserve the
Python scenarios. The magnet peer checks one stable client identity across
metadata attempts and data transfers and records requested piece indexes.

Metadata-seed tests compare exact raw metadata blocks, short final blocks,
directional remaps, matching rejection indexes, quota exhaustion followed by
working data transfer and cached-piece lifetime. Two real Zig processes exercise
magnet download and resume. The ready-message flood test requires disconnect
without a returned byte and a final Timeout from the seeder. Admission tests
retain both invalid connection limits and all five unsupported-magnet variants.
All new I/O, subprocesses and worker waits remain bounded; no production source
was changed. Python baselines were retained at that milestone until their dependent groups migrated.

Verified on macOS aarch64 with Zig 0.17.0: Python metadata 17/17, metadata seed
13/13 and magnet 14/14; Zig integration 80/80; `zig fmt --check build.zig src tests`,
`zig build`, `zig build test` (283/283 across all groups) and `git diff --check`
pass. No browser, Linux or Windows execution was performed for this lot.

## Final tracker and multifile port validation

The remaining 39 scenarios are ported: UDP tracker (10), tracker/DNS magnet (15),
and multifile storage (14). All Python baselines passed against the same built
CLI: 10/10, 15/15 and 14/14. Zig integration passes 122/122 including the 115
baseline scenario methods and infrastructure/import tests. Full `zig build test`
passes 325/325 in the shared tree at this milestone; counts can grow as the other
production thread adds tests. Formatting, `zig build` and `git diff --check` pass.

The UDP suite retains an actual 15-second connect retransmission, verifies the
same request and source, and bounds process completion at 25 seconds. IPv6 tests
report a skip if loopback cannot bind. Fake magnet trackers check BEP 41 URLData
across multiple options, stable peer identity/key, decreasing remaining byte
counts on fallback and bounded peer requests. An independent bounded DNS
responder supplies A records and empty AAAA answers. All peers, trackers and
processes are local; no external network is required.

Multifile coverage keeps all six invalid layouts and all three symlink locations,
compares the external tree after rejection, verifies cross-file request ranges,
and synchronizes interruption with the observed HAVE after the verified piece
write. The independent fake TCP peer rejects requests crossing a piece boundary.
New Zig source follows the 70-line function and 100-column line limits.

Python files and their build invocations were still present at this milestone,
before the final cleanup below. Linux and Windows execution were not checked.

## CI and Python removal

All ten former `tests/*_smoke.py` files and their generated cache directory are
removed. Build steps use only Zig for core unit and integration tests. The single
integration import block removes three redundant aggregator tests: the suite now
contains 119 tests, including all 115 original scenarios, three CLI/harness tests
and one import aggregator. This count change removes no scenario coverage.

CI checks formatting in `build.zig`, `src/` and `tests/`, runs unit/native ABI and
integration suites separately, and retains SDK type/lint/build/runtime checks.
The pre-commit hook already checks staged Zig files and runs `zig build test`,
which includes both suites. No extra integration invocation is needed there.

Cleanup verification on macOS aarch64/Zig 0.17.0: formatting, build, unit/native
ABI tests, integration 119/119, and diff checks pass. Invoking all seven legacy
network aliases together was verified to share one successful integration run.
No `.py` or `.pyc` files remain in `tests/`. SDK native Bun typechecking and the
TypeScript bundle build pass. SDK lint was blocked by concurrent SDK configuration
changes (missing lint script and missing ignore file); that separate thread owns
the repair. Linux/Windows execution and remote CI have not been run here.

## Initial deterministic simulation

`tests/simulation.zig` is a separate test root importing the real production
`peer_state`, `peer_message.Receiver` and `piece.Assembler`. The integration test
root remains independent of production protocol code. No production source was
changed for this simulation.

Run `zig build test-simulation` or replay a chosen numeric `u64` with
`zig build test-simulation -Dsimulation-seed=42`. The default seed is 24301;
additional pinned seeds are 0, 1, 42 and 18446744073709551615. Each seed runs twice:
virtual fault schedule, fragment count, expiry/ignored/corruption counters, trace
hash and verified output hash must match. Different pinned seeds must produce
different schedule traces while delivering identical verified data. Failures
print the seed's replay command.

The bounded scenario uses three blocks, a fixed packet buffer, three request
slots and a caller-owned piece buffer. SplitMix64 controls ordering, fragmentation
and delays. It drops one block, delays another past a virtual request deadline,
checks expiration and ignored late replies, re-requests and chokes, discards a
partial frame on simulated disconnect, rejects a completed corrupt piece, and
finally delivers valid blocks with varied ordering and fragmentation. Only
SHA-1-verified byte-exact data can become visible. Virtual time requires no sleep,
network, filesystem or subprocess. The tests are included in `zig build test` and
run explicitly in CI through `test-simulation`.

This is an initial peer/wire/piece fault simulation, not a complete engine swarm,
transport congestion, disk-failure or OS simulator and not a VOPR equivalent.
The 115 real-process integration scenarios remain necessary and unchanged.

The concurrent SDK lint conflict reported during cleanup was subsequently resolved
by its owning thread. The parent verified native `bun check`, `bun run lint` and
`bun run build` successfully with the restored lint script and explicit VCS
configuration.

Simulation validation on macOS aarch64/Zig 0.17.0: default and seed 42 Debug
runs pass both tests; seed 18446744073709551615 also passes both in ReleaseSafe.
Formatting, build, full `zig build test` and diff checks pass. The full test run
includes the 119 integration tests and the two simulation tests alongside cached
unit/native ABI suites. No Linux, Windows or remote CI run is claimed.
