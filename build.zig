const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("zigtorrent", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const piece_window_fuzz = b.addTest(.{
        .root_module = mod,
        .filters = &.{"piece window: bounded interleaving and choke recovery fuzz"},
    });
    b.step("fuzz-piece-window", "Fuzz bounded interleaved piece assembly and choke recovery")
        .dependOn(&b.addRunArtifact(piece_window_fuzz).step);

    const corpus_exe = b.addExecutable(.{
        .name = "upstream-corpus",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/upstream/corpus.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        }),
    });
    b.step("bench-upstream-build", "Build the bounded upstream fixture inspector")
        .dependOn(&b.addInstallArtifact(corpus_exe, .{}).step);

    const exe = b.addExecutable(.{
        .name = "zigtorrent",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zigtorrent", .module = mod },
            },
        }),
    });

    b.installArtifact(exe);
    const install_alias = b.addInstallArtifact(exe, .{
        .dest_sub_path = b.fmt("zt{s}", .{target.result.exeFileExt()}),
    });
    b.getInstallStep().dependOn(&install_alias.step);

    const run_step = b.step("run", "Run the app");

    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    run_cmd.step.dependOn(b.getInstallStep());

    run_cmd.addPassthruArgs();

    const unit_filters = b.option([]const []const u8, "unit-filter", "Filter module unit tests");
    const mod_tests = b.addTest(.{
        .root_module = mod,
        .filters = unit_filters orelse &.{},
    });

    const run_mod_tests = b.addRunArtifact(mod_tests);

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });

    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run all Zig tests");
    const unit_step = b.step("test-unit", "Run Zig unit and native ABI tests");
    const dtls_filter = b.option([]const u8, "dtls-filter", "Filter isolated DTLS tests");
    const dtls_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/dtls_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = if (dtls_filter) |filter| &.{filter} else &.{},
    });
    b.step("test-dtls", "Test bounded DTLS1.2 cryptographic and handshake primitives")
        .dependOn(&b.addRunArtifact(dtls_tests).step);
    const dtls_identity_fixture = b.addExecutable(.{
        .name = "dtls-identity-fixture",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/dtls_identity_fixture.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("dtls-identity-fixture", "Emit public deterministic DTLS test identity data")
        .dependOn(&b.addRunArtifact(dtls_identity_fixture).step);
    const dtls_probe = b.addExecutable(.{
        .name = "dtls-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/dtls_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("dtls-probe", "Build authenticated native UDP DTLS1.2 client diagnostic")
        .dependOn(&b.addInstallArtifact(dtls_probe, .{}).step);
    const dtls_network = b.addSystemCommand(&.{ "node", "tests/reference/dtls_client.mjs" });
    dtls_network.addPrefixedFileArg("--probe=", dtls_probe.getEmittedBin());
    const dtls_openssl = b.option(
        []const u8,
        "dtls-openssl",
        "Independent test OpenSSL executable",
    );
    if (dtls_openssl) |path|
        dtls_network.addArg(b.fmt("--openssl={s}", .{path}));
    b.step("test-dtls-network", "Verify native DTLS1.2 against independent OpenSSL over UDP")
        .dependOn(&dtls_network.step);
    const dtls_server_probe = b.addExecutable(.{
        .name = "dtls-server-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/dtls_server_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("dtls-server-probe", "Build authenticated native UDP DTLS1.2 server diagnostic")
        .dependOn(&b.addInstallArtifact(dtls_server_probe, .{}).step);
    const dtls_server_network = b.addSystemCommand(&.{ "node", "tests/reference/dtls_server.mjs" });
    dtls_server_network.addPrefixedFileArg("--probe=", dtls_server_probe.getEmittedBin());
    if (dtls_openssl) |path|
        dtls_server_network.addArg(b.fmt("--openssl={s}", .{path}));
    b.step("test-dtls-server-network", "Verify native DTLS1.2 server against OpenSSL over UDP")
        .dependOn(&dtls_server_network.step);
    const ice_filter = b.option([]const u8, "ice-filter", "Filter isolated ICE tests");
    const ice_tests = b.addTest(.{
        .filters = if (ice_filter) |filter| &.{filter} else &.{},
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ice_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("test-ice", "Test bounded UDP ICE authentication nomination and consent")
        .dependOn(&b.addRunArtifact(ice_tests).step);
    const webrtc_filter = b.option(
        []const u8,
        "webrtc-filter",
        "Filter isolated WebRTC transport tests",
    );
    const webrtc_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/webrtc_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = if (webrtc_filter) |filter| &.{filter} else &.{},
    });
    b.step("test-webrtc", "Test nominated ICE and authenticated DTLS transport gates")
        .dependOn(&b.addRunArtifact(webrtc_tests).step);
    const rtc_transfer_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/rtc_transfer_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"rtc transfer:"},
    });
    const rtc_transfer_run = b.addRunArtifact(rtc_transfer_tests);
    b.step("test-rtc-transfer", "Test native WebRTC signaling and byte-exact v1 transfer")
        .dependOn(&rtc_transfer_run.step);
    test_step.dependOn(&rtc_transfer_run.step);
    const rtc_native_peer_probe = b.addExecutable(.{
        .name = "rtc-native-peer-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/rtc_native_peer_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const rtc_webtorrent_modules = b.option(
        []const u8,
        "rtc-webtorrent-modules",
        "node_modules holding webrtc-polyfill, node-datachannel and bittorrent-tracker",
    ) orelse "node_modules";
    const rtc_webtorrent = b.addSystemCommand(&.{
        "bun",
        "sdk/tests/native_rtc_webtorrent_network.mjs",
        "--webtorrent-reference=docs/verification/native-rtc-integration/reference/dist/webtorrent.min.js",
    });
    rtc_webtorrent.addPrefixedFileArg("--probe=", rtc_native_peer_probe.getEmittedBin());
    rtc_webtorrent.addArg(b.fmt("--modules={s}", .{rtc_webtorrent_modules}));
    b.step("test-native-rtc-webtorrent", "Test native WebRTC transfers with WebTorrent 3.0.21")
        .dependOn(&rtc_webtorrent.step);
    const websocket_filter = b.option([]const u8, "websocket-filter", "Filter WebSocket tests");
    const websocket_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/websocket_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = if (websocket_filter) |filter| &.{filter} else &.{},
    });
    b.step("test-websocket", "Test bounded WebSocket upgrade framing and message lifecycle")
        .dependOn(&b.addRunArtifact(websocket_tests).step);
    const websocket_probe = b.addExecutable(.{
        .name = "websocket-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/websocket_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("websocket-probe", "Build native ws and authenticated wss diagnostic")
        .dependOn(&b.addInstallArtifact(websocket_probe, .{}).step);
    const websocket_fixture = b.addExecutable(.{
        .name = "websocket-tls-fixture",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/websocket_tls_fixture.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const websocket_certificate = b.addRunArtifact(websocket_fixture);
    const websocket_leaf6 = websocket_certificate.addOutputFileArg("leaf6.der");
    const websocket_network = b.addSystemCommand(&.{ "node", "tests/reference/websocket.mjs" });
    websocket_network.addPrefixedFileArg("--probe=", websocket_probe.getEmittedBin());
    websocket_network.addPrefixedFileArg("--leaf6=", websocket_leaf6);
    if (b.option([]const u8, "websocket-evidence", "WebSocket reference evidence directory")) |path|
        websocket_network.addArg(b.fmt("--output={s}", .{path}));
    b.step("test-websocket-network", "Verify native ws and wss against independent ws")
        .dependOn(&websocket_network.step);
    const sctp_filter = b.option([]const u8, "sctp-filter", "Filter isolated SCTP and DCEP tests");
    const sctp_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/sctp_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = if (sctp_filter) |filter| &.{filter} else &.{},
    });
    b.step("test-sctp", "Test bounded SCTP packet and DCEP codecs without an association")
        .dependOn(&b.addRunArtifact(sctp_tests).step);
    const webrtc_probe = b.addExecutable(.{
        .name = "webrtc-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/webrtc_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("webrtc-probe", "Build native ICE DTLS SCTP and DCEP diagnostic")
        .dependOn(&b.addInstallArtifact(webrtc_probe, .{}).step);
    add_rtc_peer_probe(b, target, optimize);
    add_libtorrent_interop_steps(b, target, optimize);
    const sdp_probe = b.addExecutable(.{
        .name = "sdp-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/sdp_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("sdp-probe", "Build bounded WebRTC SDP negotiation diagnostic")
        .dependOn(&b.addInstallArtifact(sdp_probe, .{}).step);
    const gather_probe = b.addExecutable(.{
        .name = "gather-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/gather_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("gather-probe", "Build bounded native STUN gathering diagnostic")
        .dependOn(&b.addInstallArtifact(gather_probe, .{}).step);
    const gather_network = b.addSystemCommand(&.{ "node", "tests/reference/stun_gather.mjs" });
    gather_network.addPrefixedFileArg("--probe=", gather_probe.getEmittedBin());
    if (b.option([]const u8, "gather-turnserver", "Independent coturn test binary")) |path|
        gather_network.addArg(b.fmt("--turnserver={s}", .{path}));
    b.step("test-gather-network", "Verify native STUN gathering against coturn over UDP")
        .dependOn(&gather_network.step);
    const ice_probe = b.addExecutable(.{
        .name = "ice-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ice_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("ice-probe", "Build native UDP ICE diagnostic without a DataChannel")
        .dependOn(&b.addInstallArtifact(ice_probe, .{}).step);
    const turn_filter = b.option([]const u8, "turn-filter", "Filter isolated TURN tests");
    const turn_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/turn_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = if (turn_filter) |filter| &.{filter} else &.{},
    });
    b.step("test-turn", "Test bounded TURN wire messages and credential profile")
        .dependOn(&b.addRunArtifact(turn_tests).step);
    const turn_probe = b.addExecutable(.{
        .name = "turn-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/turn_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("turn-probe", "Build native TURN UDP diagnostic")
        .dependOn(&b.addInstallArtifact(turn_probe, .{}).step);
    const turn_client_probe = b.addExecutable(.{
        .name = "turn-client-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/turn_client_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("turn-client-probe", "Build asynchronous bounded TURN controller diagnostic")
        .dependOn(&b.addInstallArtifact(turn_client_probe, .{}).step);
    const turn_network = b.addSystemCommand(&.{ "node", "tests/reference/turn_wire.mjs" });
    turn_network.addPrefixedFileArg("--probe=", turn_probe.getEmittedBin());
    if (b.option([]const u8, "turn-reference", "Independent coturn test executable")) |path|
        turn_network.addArg(b.fmt("--turnserver={s}", .{path}));
    b.step("test-turn-network", "Verify native TURN control and relay against coturn")
        .dependOn(&turn_network.step);
    const stun_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/net/stun/packet.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.step("test-stun", "Test and fuzz bounded STUN Binding packets")
        .dependOn(&b.addRunArtifact(stun_tests).step);
    unit_step.dependOn(&run_mod_tests.step);
    unit_step.dependOn(&run_exe_tests.step);
    test_step.dependOn(unit_step);
    const sha1_fuzz = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/crypto/sha1.zig"),
        .target = target,
        .optimize = optimize,
    }), .use_llvm = true, .filters = &.{
        "bounded fragmented messages retain standard digest fuzz",
    } });
    b.step("fuzz-sha1", "Fuzz accelerated and standard SHA-1 digest equivalence")
        .dependOn(&b.addRunArtifact(sha1_fuzz).step);
    const sha256_fuzz = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/crypto/sha256_pair.zig"),
        .target = target,
        .optimize = optimize,
    }), .use_llvm = true, .filters = &.{"bounded messages match standard digests fuzz"} });
    b.step("fuzz-sha256", "Fuzz paired and standard SHA-256 digest equivalence")
        .dependOn(&b.addRunArtifact(sha256_fuzz).step);

    if (target.result.os.tag == .macos) {
        const phase_module = b.createModule(.{
            .root_source_file = b.path("bench/v1/phases.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        });
        const phases = b.addExecutable(.{ .name = "zig-phases", .root_module = phase_module });
        b.step("bench-v1-build", "Build the instrumented native v1 client")
            .dependOn(&b.addInstallArtifact(phases, .{}).step);
        add_engine_benchmark(b, mod, target, optimize, unit_step);
        const utp_phase_module = b.createModule(.{
            .root_source_file = b.path("bench/v1/utp_phases.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        });
        const utp_phases = b.addExecutable(.{
            .name = "zig-utp-phases",
            .root_module = utp_phase_module,
        });
        b.step("bench-utp-build", "Build the instrumented native uTP client")
            .dependOn(&b.addInstallArtifact(utp_phases, .{}).step);
        const hash_bench = b.addExecutable(.{
            .name = "zig-sha1-bench",
            .root_module = b.createModule(.{
                .root_source_file = b.path("bench/v1/hash.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .imports = &.{.{ .name = "sha1", .module = b.createModule(.{
                    .root_source_file = b.path("src/crypto/sha1.zig"),
                    .target = target,
                    .optimize = optimize,
                }) }},
            }),
        });
        b.step("bench-sha1-build", "Build the isolated native SHA-1 throughput benchmark")
            .dependOn(&b.addInstallArtifact(hash_bench, .{}).step);
        const measure_tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path("bench/v1/measure.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }) });
        unit_step.dependOn(&b.addRunArtifact(measure_tests).step);
    }

    const integration_options = b.addOptions();
    integration_options.addOptionPath("executable", exe.getEmittedBin());
    const utp_ipv6_reference = b.option(
        []const u8,
        "utp-ipv6-reference",
        "Path to the independent reference with explicit IPv6 uTP modes",
    ) orelse "";
    integration_options.addOption([]const u8, "utp_ipv6_reference", utp_ipv6_reference);
    const integration_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/integration.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    integration_tests.root_module.addOptions("integration_options", integration_options);
    integration_tests.root_module.addImport("certificate_fixtures", b.createModule(.{
        .root_source_file = b.path("src/crypto/testing/certificates.zig"),
        .target = target,
        .optimize = optimize,
    }));
    integration_tests.root_module.addImport("io_testing", b.createModule(.{
        .root_source_file = b.path("src/io/testing.zig"),
        .target = target,
        .optimize = optimize,
    }));
    const integration_run = b.addRunArtifact(integration_tests);
    integration_run.has_side_effects = true;
    const integration_step = b.step("test-integration", "Run real-process Zig integration tests");
    integration_step.dependOn(&integration_run.step);
    test_step.dependOn(&integration_run.step);
    const dht_server_network_tests = b.addTest(.{
        .root_module = integration_tests.root_module,
        .filters = &.{"integration DHT server:"},
    });
    const dht_server_network_run = b.addRunArtifact(dht_server_network_tests);
    dht_server_network_run.has_side_effects = true;
    b.step("test-dht-server-network", "Test real UDP DHT service and trackerless transfer")
        .dependOn(&dht_server_network_run.step);
    const dht_routing_network_tests = b.addTest(.{
        .root_module = integration_tests.root_module,
        .filters = &.{"integration DHT routing:"},
    });
    const dht_routing_network_run = b.addRunArtifact(dht_routing_network_tests);
    dht_routing_network_run.has_side_effects = true;
    b.step("test-dht-routing-network", "Test real UDP bootstrap, routing and trackerless transfer")
        .dependOn(&dht_routing_network_run.step);
    const dht_cache_network_tests = b.addTest(.{
        .root_module = integration_tests.root_module,
        .filters = &.{"integration DHT cache:"},
    });
    const dht_cache_network_run = b.addRunArtifact(dht_cache_network_tests);
    dht_cache_network_run.has_side_effects = true;
    b.step("test-dht-cache-network", "Test persistent DHT restart and cache rejection")
        .dependOn(&dht_cache_network_run.step);
    const v2_network_tests = b.addTest(.{
        .root_module = integration_tests.root_module,
        .filters = &.{"integration v2 "},
    });
    const v2_network_run = b.addRunArtifact(v2_network_tests);
    v2_network_run.has_side_effects = true;
    b.step("test-v2-network", "Run independent TCP v2 integration tests")
        .dependOn(&v2_network_run.step);
    const utp_concurrent_tests = b.addTest(.{
        .root_module = integration_tests.root_module,
        .filters = &.{"integration utp concurrent:"},
    });
    const utp_concurrent_run = b.addRunArtifact(utp_concurrent_tests);
    utp_concurrent_run.has_side_effects = true;
    b.step("test-utp-concurrent-network", "Test shared-port concurrent uTP peers and isolation")
        .dependOn(&utp_concurrent_run.step);

    const utp_v2_cli_tests = b.addTest(.{
        .root_module = integration_tests.root_module,
        .filters = &.{"integration utp v2 cli:"},
    });
    const utp_v2_cli_run = b.addRunArtifact(utp_v2_cli_tests);
    utp_v2_cli_run.has_side_effects = true;
    b.step("test-utp-v2-cli-network", "Test explicit uTP v2 and hybrid CLI operations")
        .dependOn(&utp_v2_cli_run.step);

    const utp_ipv6_tests = b.addTest(.{
        .root_module = integration_tests.root_module,
        .filters = &.{"integration utp IPv6:"},
    });
    const utp_ipv6_run = b.addRunArtifact(utp_ipv6_tests);
    utp_ipv6_run.has_side_effects = true;
    b.step("test-utp-ipv6-network", "Test IPv6 uTP metadata, transfers and seeding")
        .dependOn(&utp_ipv6_run.step);

    const utp_swarm_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/integration/utp_swarm.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        }),
        .filters = &.{"integration utp swarm:"},
    });
    utp_swarm_tests.root_module.addOptions("integration_options", integration_options);
    const utp_swarm_run = b.addRunArtifact(utp_swarm_tests);
    utp_swarm_run.has_side_effects = true;
    integration_step.dependOn(&utp_swarm_run.step);
    test_step.dependOn(&utp_swarm_run.step);
    b.step("test-utp-swarm-network", "Test uTP through the existing streaming swarm")
        .dependOn(&utp_swarm_run.step);

    const integration_build = b.step("test-integration-build", "Build Zig integration tests");
    integration_build.dependOn(&integration_tests.step);
    integration_build.dependOn(&utp_swarm_tests.step);

    const simulation_options = b.addOptions();
    simulation_options.addOption(u64, "seed", b.option(u64, "simulation-seed", "Replay a deterministic peer/wire/piece fault schedule") orelse 0x5eed);
    const simulation_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/simulation.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        }),
        .filters = &.{"simulation:"},
    });
    simulation_tests.root_module.addOptions("simulation_options", simulation_options);
    const simulation_run = b.addRunArtifact(simulation_tests);
    const simulation_step = b.step("test-simulation", "Replay deterministic peer fault simulations");
    simulation_step.dependOn(&simulation_run.step);
    test_step.dependOn(&simulation_run.step);

    const peer_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"peer wire:"},
    });
    const run_peer_tests = b.addRunArtifact(peer_tests);
    const peer_test_step = b.step("test-peer-wire", "Test and fuzz the peer wire codec");
    peer_test_step.dependOn(&run_peer_tests.step);

    const message_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"peer messages:"},
    });
    const run_message_tests = b.addRunArtifact(message_tests);
    const message_test_step = b.step("test-peer-message", "Test and fuzz bounded peer messages");
    message_test_step.dependOn(&run_message_tests.step);

    const piece_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"piece:"},
    });
    const run_piece_tests = b.addRunArtifact(piece_tests);
    const piece_test_step = b.step("test-piece", "Test and fuzz verified piece assembly");
    piece_test_step.dependOn(&run_piece_tests.step);

    const state_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{ "peer state:", "request window:" },
    });
    const run_state_tests = b.addRunArtifact(state_tests);
    const state_test_step = b.step("test-peer-state", "Test and fuzz bounded peer transitions");
    state_test_step.dependOn(&run_state_tests.step);

    const dht_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"DHT"},
    });
    const run_dht_tests = b.addRunArtifact(dht_tests);
    const dht_test_step = b.step("test-dht", "Test and fuzz bounded DHT lookup");
    dht_test_step.dependOn(&run_dht_tests.step);

    const dht_candidates_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"DHT candidates:"},
    });
    const run_dht_candidates = b.addRunArtifact(dht_candidates_tests);
    const dht_candidates_step = b.step("test-dht-candidates", "Fuzz DHT scheduling separately");
    dht_candidates_step.dependOn(&run_dht_candidates.step);

    const dht_announcement_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"DHT announcements:"},
    });
    const run_dht_announcements = b.addRunArtifact(dht_announcement_tests);
    const dht_announcements_step = b.step("test-dht-announcements", "Fuzz DHT announce jobs");
    dht_announcements_step.dependOn(&run_dht_announcements.step);

    for ([_]struct { name: []const u8, filter: []const u8 }{
        .{ .name = "test-observed-scheduler", .filter = "observed scheduler:" },
        .{ .name = "test-rarest-scheduler", .filter = "rarest scheduler:" },
        .{ .name = "test-availability", .filter = "availability:" },
        .{ .name = "test-file-selection", .filter = "selection:" },
        .{ .name = "test-endgame-scheduler", .filter = "endgame scheduler:" },
        .{ .name = "test-hash-wire", .filter = "hash wire:" },
        .{ .name = "test-hash-service", .filter = "hash service:" },
        .{ .name = "test-download-machine", .filter = "download machine:" },
        .{ .name = "test-piece-stage", .filter = "piece stage:" },
        .{ .name = "test-verified-piece", .filter = "verified piece:" },
        .{ .name = "test-staged-download", .filter = "staged download:" },
        .{ .name = "test-metadata-machine", .filter = "metadata machine:" },
        .{ .name = "test-browser-download", .filter = "browser download:" },
        .{ .name = "test-browser-seed", .filter = "browser seed" },
        .{ .name = "test-websocket-tracker", .filter = "websocket tracker:" },
        .{ .name = "test-websocket-responder", .filter = "websocket seed:" },
        .{ .name = "test-tracker-json", .filter = "tracker JSON:" },
        .{ .name = "test-browser-tracker", .filter = "browser tracker ABI:" },
        .{ .name = "test-v2-verified", .filter = "v2 verified:" },
        .{ .name = "test-v2-piece", .filter = "v2 piece:" },
        .{ .name = "test-v2-selection", .filter = "v2 selection:" },
        .{ .name = "test-v2-discovery", .filter = "v2 discovery:" },
        .{ .name = "test-v2-magnet", .filter = "v2 magnet:" },
        .{ .name = "test-v2-seed", .filter = "v2 seed:" },
        .{ .name = "test-hybrid", .filter = "hybrid" },
        .{ .name = "test-hybrid-magnet", .filter = "hybrid magnet:" },
        .{ .name = "test-v2-layers", .filter = "v2 layers:" },
        .{ .name = "test-v2-resolve", .filter = "v2 resolve:" },
        .{ .name = "test-v2-bundle", .filter = "v2 bundle:" },
        .{ .name = "test-v2-stream", .filter = "v2 stream:" },
        .{ .name = "test-v2-layout", .filter = "v2 layout:" },
        .{ .name = "test-v2-storage", .filter = "v2 storage:" },
        .{ .name = "test-v2-download", .filter = "v2 download:" },
        .{ .name = "test-v2-pex", .filter = "v2 pex:" },
        .{ .name = "test-v2-metadata-abi", .filter = "metadata v2 ABI:" },
        .{ .name = "test-v2-metainfo", .filter = "v2 metainfo:" },
        .{ .name = "test-merkle-v2", .filter = "Merkle v2:" },
        .{ .name = "test-dht-identity", .filter = "BEP42 identity:" },
        .{ .name = "test-dht-server", .filter = "DHT server" },
        .{ .name = "test-dht-server-quota", .filter = "DHT server quota:" },
        .{ .name = "test-dht-routing", .filter = "DHT routing" },
        .{ .name = "test-tls-crypto", .filter = "TLS crypto:" },
        .{ .name = "test-tls-record", .filter = "TLS record:" },
        .{ .name = "test-tls-handshake", .filter = "TLS handshake:" },
        .{ .name = "test-pem", .filter = "PEM:" },
        .{ .name = "test-certificate-der", .filter = "DER:" },
        .{ .name = "test-signature", .filter = "signature:" },
        .{ .name = "test-certificate-parser", .filter = "certificate parser:" },
        .{ .name = "test-certificate-chain", .filter = "certificate chain:" },
        .{ .name = "test-server-identity", .filter = "server identity:" },
        .{ .name = "test-http-url", .filter = "HTTP URL:" },
        .{ .name = "test-http-client", .filter = "HTTP client:" },
        .{ .name = "test-http-framing", .filter = "HTTP framing:" },
        .{ .name = "test-http-response", .filter = "HTTP response:" },
        .{ .name = "test-selection-uri", .filter = "selection: hostile select-only URI" },
        .{ .name = "test-selected-scheduler", .filter = "selected scheduler:" },
        .{
            .name = "test-file-policy-controller",
            .filter = "file policy controller: seeded transaction model",
        },
        .{
            .name = "test-file-policy-table",
            .filter = "file policy table: seeded byte model",
        },
        .{ .name = "test-file-policy-abi", .filter = "file policy ABI bounded request fuzzing" },
        .{
            .name = "test-v2-file-policy-table",
            .filter = "v2 file policy: bounded byte model",
        },
        .{
            .name = "test-v2-file-policy-hostile",
            .filter = "v2 file policy: hostile scalar geometry",
        },
        .{
            .name = "test-download-accounting",
            .filter = "download accounting: bounded model fuzz",
        },
        .{ .name = "test-download-upload", .filter = "download upload:" },
        .{ .name = "test-pex-codec", .filter = "PEX codec:" },
        .{ .name = "test-pex-encode", .filter = "PEX encode:" },
        .{ .name = "test-pex-publish", .filter = "PEX publish:" },
        .{ .name = "test-pex-candidates", .filter = "PEX candidates:" },
    }) |suite| {
        const pex_tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = target,
                .optimize = optimize,
            }),
            .filters = &.{suite.filter},
        });
        const run_pex_tests = b.addRunArtifact(pex_tests);
        b.step(suite.name, b.fmt("Test and fuzz {s}", .{suite.name[5..]}))
            .dependOn(&run_pex_tests.step);
    }

    const tcp_test_step = b.step("test-tcp", "Run real TCP transfer tests");
    tcp_test_step.dependOn(&integration_run.step);

    const storage_test_step = b.step("test-storage-network", "Test multi-file transfers and resume");
    storage_test_step.dependOn(&integration_run.step);

    const storage_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"storage files:"},
    });
    const run_storage_tests = b.addRunArtifact(storage_tests);
    const storage_unit_step = b.step("test-storage", "Test and fuzz bounded file storage");
    storage_unit_step.dependOn(&run_storage_tests.step);
    const stream_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{
            "stream:",        "stream ranges:",     "stream reservations:",
            "stream fences:", "stream control:",    "stream plan:",
            "v2 streams:",    "v2 policy context:",
        },
    });
    const run_stream_tests = b.addRunArtifact(stream_tests);
    const stream_test_step = b.step("test-stream", "Test and fuzz verified range scheduling");
    stream_test_step.dependOn(&run_stream_tests.step);
    const picker_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{ "picker:", "scheduler:", "swarm:", "swarm streams:" },
    });
    const run_picker_tests = b.addRunArtifact(picker_tests);
    stream_test_step.dependOn(&run_picker_tests.step);
    add_stream_model_tests(b, target, optimize);
    add_seed_availability_tests(b, target, optimize);
    add_local_availability_tests(b, target, optimize);
    add_torrent_envelope_tests(b, target, optimize);
    add_seed_receive_tests(b, target, optimize);

    const udp_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"tracker UDP:"},
    });
    const run_udp_tests = b.addRunArtifact(udp_tests);
    const udp_test_step = b.step("test-tracker-udp", "Test and fuzz UDP tracker packets");
    udp_test_step.dependOn(&run_udp_tests.step);

    const lifecycle_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{
            "tracker tiers:",      "tracker schedule:",  "tracker monitor:",
            "tracker UDP client:", "tracker announcer:",
        },
    });
    const lifecycle_run = b.addRunArtifact(lifecycle_tests);
    const lifecycle_step = b.step("test-tracker-lifecycle", "Test and fuzz bounded tracker lifecycle");
    lifecycle_step.dependOn(&lifecycle_run.step);

    const tracker_test_step = b.step("test-tracker-network", "Run real UDP tracker tests");
    tracker_test_step.dependOn(&integration_run.step);

    const deadline_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"TCP deadline:"},
    });
    const run_deadline_tests = b.addRunArtifact(deadline_tests);
    const deadline_test_step = b.step("test-tcp-deadline", "Test TCP cancellation and cleanup");
    deadline_test_step.dependOn(&run_deadline_tests.step);

    const transfer_deadline_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/session/transfer_deadline.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("test-transfer-deadline", "Test and fuzz transfer and operation deadline arithmetic")
        .dependOn(&b.addRunArtifact(transfer_deadline_tests).step);

    const utp_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/net/utp/connection.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("test-utp", "Test and fuzz the bounded portable uTP transport")
        .dependOn(&b.addRunArtifact(utp_tests).step);
    add_isolated_fuzz_steps(b, target, optimize);

    const utp_mux_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"uTP multiplexer:"},
    });
    b.step("test-utp-multiplexer", "Test shared UDP routing, bounded queues and stale handles")
        .dependOn(&b.addRunArtifact(utp_mux_tests).step);

    const utp_options = b.addOptions();
    utp_options.addOptionPath("executable", exe.getEmittedBin());
    const utp_reference = b.option(
        []const u8,
        "utp-reference",
        "Path to the independent uTP-only reference",
    ) orelse "";
    integration_options.addOption([]const u8, "utp_reference", utp_reference);
    utp_options.addOption([]const u8, "utp_reference", utp_reference);
    const utp_network_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/integration/utp.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    utp_network_tests.root_module.addOptions("integration_options", utp_options);
    const utp_network_run = b.addRunArtifact(utp_network_tests);
    utp_network_run.has_side_effects = true;
    const utp_pair_tests = b.addTest(.{
        .root_module = utp_network_tests.root_module,
        .filters = &.{"integration utp: two "},
    });
    const utp_pair_run = b.addRunArtifact(utp_pair_tests);
    utp_pair_run.has_side_effects = true;
    b.step("test-utp-concurrent-reference", "Test two independent uTP-only reference clients")
        .dependOn(&utp_pair_run.step);
    const utp_cli_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/integration/utp_cli.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    utp_cli_tests.root_module.addOptions("integration_options", integration_options);
    const utp_cli_run = b.addRunArtifact(utp_cli_tests);
    utp_cli_run.has_side_effects = true;
    b.step("test-utp-cli", "Test native uTP CLI admission, transfer and shutdown")
        .dependOn(&utp_cli_run.step);
    const utp_network_step = b.step("test-utp-network", "Transfer verified files against an independent uTP-only peer");
    utp_network_step.dependOn(&utp_network_run.step);
    utp_network_step.dependOn(&utp_cli_run.step);

    const io_audit = b.addExecutable(.{
        .name = "io-runtime-audit",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/io_runtime/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        }),
    });
    const run_io_audit = b.addRunArtifact(io_audit);
    const io_audit_step = b.step("audit-io", "Measure fixed I/O task pool usage");
    io_audit_step.dependOn(&run_io_audit.step);

    const rarest_bench = b.addExecutable(.{
        .name = "rarest-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/rarest/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        }),
    });
    const run_rarest_bench = b.addRunArtifact(rarest_bench);
    run_rarest_bench.has_side_effects = true;
    b.step("bench-rarest", "Measure bounded piece selection without network I/O")
        .dependOn(&run_rarest_bench.step);

    const wasm = b.addExecutable(.{
        .name = "zigtorrent",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wasm.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
            .optimize = .ReleaseSafe,
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;
    wasm.initial_memory = 16 * 1024 * 1024;
    wasm.max_memory = 16 * 1024 * 1024;
    wasm.stack_size = 1024 * 1024;
    const install_wasm = b.addInstallFile(wasm.getEmittedBin(), "lib/zigtorrent.wasm");
    const addon = b.addLibrary(.{
        .name = "zigtorrent-node",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bindings/node.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        }),
    });
    addon.linker_allow_shlib_undefined = true;
    if (target.result.os.tag == .linux) addon.root_module.link_libc = true;
    const install_addon = b.addInstallFile(addon.getEmittedBin(), "lib/zigtorrent.node");
    const test_artifacts = b.addWriteFiles();
    const test_addon = test_artifacts.addCopyFile(addon.getEmittedBin(), "zigtorrent.node");
    const wasm_step = b.step("wasm", "Build fixed-memory WASM inspection and browser download core");
    wasm_step.dependOn(&install_wasm.step);
    const node_step = b.step("node-addon", "Build shared Node-API addon and native C ABI exports");
    node_step.dependOn(&install_addon.step);
    const sdk_step = b.step("sdk", "Build native SDK and browser WASM SDK");
    sdk_step.dependOn(wasm_step);
    sdk_step.dependOn(node_step);
    const sdk_js = b.addSystemCommand(&.{ "bun", "sdk/scripts/build.ts" });
    sdk_js.has_side_effects = true;
    sdk_step.dependOn(&sdk_js.step);
    const package_sdk = b.addSystemCommand(&.{ "bun", "sdk/scripts/package_artifacts.ts" });
    package_sdk.addFileArg(addon.getEmittedBin());
    package_sdk.addFileArg(wasm.getEmittedBin());
    package_sdk.addArg(sdk_platform_directory(target.result) orelse "");
    package_sdk.step.dependOn(&sdk_js.step);
    sdk_step.dependOn(&package_sdk.step);
    add_sdk_cross_step(b, &package_sdk.step);

    const browser_tests = b.addSystemCommand(&.{ "bun", "sdk/tests/browser_network.ts" });
    const browser_probe = b.addSystemCommand(&.{
        "bun", "sdk/tests/browser_network.ts", "--probe-only",
    });
    const browser_path = b.option([]const u8, "browser", "Chromium-compatible browser executable");
    const ice_browser_tests = b.addSystemCommand(&.{ "bun", "sdk/tests/browser_native_ice.ts" });
    ice_browser_tests.addPrefixedFileArg("--probe=", ice_probe.getEmittedBin());
    if (browser_path) |path| ice_browser_tests.addArg(b.fmt("--browser={s}", .{path}));
    b.step("test-ice-browser", "Verify native ICE nomination and consent with a real browser")
        .dependOn(&ice_browser_tests.step);
    const webrtc_browser_tests = b.addSystemCommand(&.{
        "bun", "sdk/tests/browser_native_ice.ts", "--dtls",
    });
    webrtc_browser_tests.addPrefixedFileArg("--probe=", webrtc_probe.getEmittedBin());
    if (browser_path) |path| webrtc_browser_tests.addArg(b.fmt("--browser={s}", .{path}));
    const rtc_external_browser = b.option(
        bool,
        "rtc-external-browser",
        "Wait for navigation in the shared browser",
    ) orelse false;
    if (rtc_external_browser)
        webrtc_browser_tests.addArg("--external-browser");
    if (b.option([]const u8, "rtc-fault", "Browser diagnostic DTLS fault scenario")) |fault|
        webrtc_browser_tests.addArg(b.fmt("--fault={s}", .{fault}));
    b.step("test-webrtc-browser", "Verify native ICE and DTLS with a real browser")
        .dependOn(&webrtc_browser_tests.step);
    const sdp_browser_tests = b.addSystemCommand(&.{ "bun", "sdk/tests/browser_native_sdp.ts" });
    sdp_browser_tests.addPrefixedFileArg("--probe=", sdp_probe.getEmittedBin());
    if (browser_path) |path| sdp_browser_tests.addArg(b.fmt("--browser={s}", .{path}));
    if (rtc_external_browser) sdp_browser_tests.addArg("--external-browser");
    if (b.option([]const u8, "sdp-evidence", "SDP browser evidence output directory")) |path|
        sdp_browser_tests.addArg(b.fmt("--evidence={s}", .{path}));
    b.step("test-sdp-browser", "Verify native SDP offers and parsed browser answers")
        .dependOn(&sdp_browser_tests.step);
    for ([_]*std.Build.Step.Run{ browser_probe, browser_tests }) |browser_run| {
        browser_run.step.dependOn(sdk_step);
        browser_run.addPrefixedFileArg("--sdk=", b.path("sdk/dist/browser.js"));
        browser_run.addPrefixedFileArg("--wasm=", wasm.getEmittedBin());
        if (browser_path) |path| browser_run.addArg(b.fmt("--browser={s}", .{path}));
    }
    browser_tests.step.dependOn(&browser_probe.step);
    b.step("test-browser-network", "Test actual browser WebRTC downloads and storage failures")
        .dependOn(&browser_tests.step);

    const webtorrent_tests = b.addSystemCommand(&.{
        "bun", "sdk/tests/browser_webtorrent_network.ts",
    });
    webtorrent_tests.step.dependOn(sdk_step);
    webtorrent_tests.addPrefixedFileArg("--sdk=", b.path("sdk/dist/browser.js"));
    webtorrent_tests.addPrefixedFileArg("--wasm=", wasm.getEmittedBin());
    if (browser_path) |path| webtorrent_tests.addArg(b.fmt("--browser={s}", .{path}));
    const tracker_reference = b.option(
        []const u8,
        "tracker-reference",
        "Pinned official tracker package directory",
    );
    const tracker_probe = b.addExecutable(.{
        .name = "tracker-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tracker_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("tracker-probe", "Build native WebTorrent tracker lifecycle diagnostic")
        .dependOn(&b.addInstallArtifact(tracker_probe, .{}).step);
    const native_tracker = b.addSystemCommand(&.{ "node", "tests/reference/tracker.mjs" });
    native_tracker.addPrefixedFileArg("--probe=", tracker_probe.getEmittedBin());
    native_tracker.addPrefixedFileArg("--leaf6=", websocket_leaf6);
    if (tracker_reference) |path|
        native_tracker.addArg(b.fmt("--reference={s}", .{path}));
    if (b.option([]const u8, "tracker-evidence", "Native tracker lifecycle evidence")) |path|
        native_tracker.addArg(b.fmt("--output={s}", .{path}));
    b.step("test-native-tracker", "Verify native signaling with independent WebTorrent tracker")
        .dependOn(&native_tracker.step);
    if (tracker_reference) |path| {
        webtorrent_tests.addArg(b.fmt("--tracker-reference={s}", .{path}));
    }
    b.step("test-webtorrent-network", "Test browser signaling against the official WebTorrent tracker")
        .dependOn(&webtorrent_tests.step);

    const client_tests = b.addSystemCommand(&.{
        "bun", "sdk/tests/browser_webtorrent_client_network.ts",
    });
    client_tests.step.dependOn(sdk_step);
    client_tests.addPrefixedFileArg("--sdk=", b.path("sdk/dist/browser.js"));
    client_tests.addPrefixedFileArg("--wasm=", wasm.getEmittedBin());
    if (browser_path) |path| client_tests.addArg(b.fmt("--browser={s}", .{path}));
    if (tracker_reference) |path| {
        client_tests.addArg(b.fmt("--tracker-reference={s}", .{path}));
    }
    const webtorrent_reference = b.option(
        []const u8,
        "webtorrent-reference",
        "Pinned WebTorrent browser bundle",
    );
    if (webtorrent_reference) |path| {
        client_tests.addArg(b.fmt("--webtorrent-reference={s}", .{path}));
    }
    b.step("test-webtorrent-client-network", "Test browser transfer from official WebTorrent 3.0.21")
        .dependOn(&client_tests.step);

    const magnet_browser_tests = b.addSystemCommand(&.{
        "bun", "sdk/tests/browser_webtorrent_client_network.ts", "--magnet",
    });
    magnet_browser_tests.step.dependOn(sdk_step);
    magnet_browser_tests.addPrefixedFileArg("--sdk=", b.path("sdk/dist/browser.js"));
    magnet_browser_tests.addPrefixedFileArg("--wasm=", wasm.getEmittedBin());
    if (browser_path) |path| magnet_browser_tests.addArg(b.fmt("--browser={s}", .{path}));
    if (tracker_reference) |path| {
        magnet_browser_tests.addArg(b.fmt("--tracker-reference={s}", .{path}));
    }
    if (webtorrent_reference) |path| {
        magnet_browser_tests.addArg(b.fmt("--webtorrent-reference={s}", .{path}));
    }
    b.step("test-webtorrent-magnet-network", "Test BEP9 and transfer from official WebTorrent 3.0.21")
        .dependOn(&magnet_browser_tests.step);

    const seed_browser_tests = b.addSystemCommand(&.{
        "bun", "sdk/tests/browser_webtorrent_seed_network.ts",
    });
    seed_browser_tests.step.dependOn(sdk_step);
    seed_browser_tests.addPrefixedFileArg("--sdk=", b.path("sdk/dist/browser.js"));
    seed_browser_tests.addPrefixedFileArg("--wasm=", wasm.getEmittedBin());
    if (browser_path) |path| seed_browser_tests.addArg(b.fmt("--browser={s}", .{path}));
    if (tracker_reference) |path| {
        seed_browser_tests.addArg(b.fmt("--tracker-reference={s}", .{path}));
    }
    if (webtorrent_reference) |path| {
        seed_browser_tests.addArg(b.fmt("--webtorrent-reference={s}", .{path}));
    }
    b.step("test-webtorrent-seed-network", "Test verified browser seeding to official WebTorrent 3.0.21")
        .dependOn(&seed_browser_tests.step);

    const sdk_test_step = b.step("test-sdk", "Test native engine SDK and WASM inspector");
    const sdk_unit_step = b.step("test-sdk-unit", "Test SDK codecs and native/WASM bindings without network fixtures");
    const sdk_tests = b.addSystemCommand(&.{
        "bun",
        "sdk/tests/run_sdk_tests.ts",
        "sdk/tests/index.test.ts",
        "sdk/tests/answer_gate.test.ts",
        "sdk/tests/engine_codec.test.ts",
        "sdk/tests/creation_codec.test.ts",
        "sdk/tests/file_paths_codec.test.ts",
        "sdk/tests/webseeds_codec.test.ts",
        "sdk/tests/inspector_codec.test.ts",
        "sdk/tests/creation.test.ts",
        "sdk/tests/rate_limits_codec.test.ts",
        "sdk/tests/engine.test.ts",
        "sdk/tests/stream_codec.test.ts",
        "sdk/tests/availability_codec.test.ts",
        "sdk/tests/torrent_codec.test.ts",
        "sdk/tests/stream_reservation_codec.test.ts",
        "sdk/tests/seed_codec.test.ts",
        "sdk/tests/super_seed_mode_codec.test.ts",
        "sdk/tests/dht_codec.test.ts",
        "sdk/tests/tls_codec.test.ts",
        "sdk/tests/native_trust.test.ts",
        "sdk/tests/v2_codec.test.ts",
        "sdk/tests/v2_metadata_codec.test.ts",
        "sdk/tests/buffer_validation.test.ts",
        "sdk/tests/browser_queue.test.ts",
        "sdk/tests/browser_ice_policy.test.ts",
        "sdk/tests/browser_reader.test.ts",
        "sdk/tests/browser_resume.test.ts",
        "sdk/tests/webtorrent_codec.test.ts",
        "sdk/tests/browser_magnet.test.ts",
        "sdk/tests/browser_seed.test.ts",
        "sdk/tests/browser_seed_eof.test.ts",
        "sdk/tests/result.test.ts",
        "sdk/tests/native_path.test.ts",
        "sdk/tests/auto_seed.test.ts",
        "sdk/tests/global_timeout.test.ts",
        "sdk/tests/dht_listener_codec.test.ts",
        "sdk/tests/lsd_codec.test.ts",
        "sdk/tests/tcp_listener_codec.test.ts",
        "sdk/tests/natpmp_codec.test.ts",
        "sdk/tests/port_mapping_codec.test.ts",
        "sdk/tests/session_controls_codec.test.ts",
        "sdk/tests/rtc_turn.test.ts",
        "sdk/tests/alerts_codec.test.ts",
        "sdk/tests/utp_codec.test.ts",
        "sdk/tests/file_policy_codec.test.ts",
        "sdk/tests/piece_codec.test.ts",
        "sdk/tests/bun_ffi.test.ts",
        "sdk/tests/bun_library_lifetime.test.ts",
        "sdk/tests/bun_slow_command.test.ts",
        "sdk/tests/bun_failed_close.test.ts",
        "sdk/tests/bun_inline_busy.test.ts",
        "--",
    });
    const node_tests = b.addSystemCommand(&.{ "node", "sdk/tests/node.test.ts" });
    for ([_]*std.Build.Step.Run{ sdk_tests, node_tests }) |run_tests| {
        run_tests.step.dependOn(sdk_step);
        run_tests.addPrefixedFileArg("--addon=", test_addon);
        run_tests.addPrefixedFileArg("--wasm=", wasm.getEmittedBin());
        sdk_test_step.dependOn(&run_tests.step);
        sdk_unit_step.dependOn(&run_tests.step);
    }
    add_seed_outgoing_sdk_tests(b, .{
        .sdk = sdk_step,
        .all = sdk_test_step,
        .addon = test_addon,
    });
    add_hash_reject_sdk_tests(b, .{
        .sdk = sdk_step,
        .all = sdk_test_step,
        .addon = test_addon,
    });
    add_creation_sdk_tests(b, .{
        .sdk = sdk_step,
        .all = sdk_test_step,
        .bun_unit = &sdk_tests.step,
        .node_unit = &node_tests.step,
        .addon = test_addon,
        .cli = exe.getEmittedBin(),
        .reference = b.option(
            []const u8,
            "creation-reference",
            "Standalone libtorrent C++ TCP client for torrent creation interoperability",
        ),
        .file_paths_reference = b.option(
            []const u8,
            "file-paths-reference",
            "Standalone libtorrent C++ client with virtual padding-aware flush",
        ),
    });
    const webseed_sdk_step = b.step("test-webseed-sdk", "Test native SDK HTTP-only webseed transfers");
    const bridge_sdk_step = b.step("test-command-bridge-sdk", "Stress native SDK command delivery");
    const natpmp_sdk_step = b.step("test-natpmp-sdk", "Test owned native NAT-PMP lifecycle and cleanup");
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        var previous_network_test: ?*std.Build.Step = null;
        for ([_][]const u8{
            "natpmp_network.ts",
            "webseed_network.ts",
            "command_bridge_stress.ts",
            "command_wakeup_stress.ts",
            "engine_network.ts",
            "multifile_network.ts",
            "streaming_network.ts",
            "seeding_network.ts",
            "v2_engine_network.ts",
            "v2_discovery_network.ts",
            "v2_seeding_network.ts",
            "hybrid_engine_network.ts",
            "lower_hash_network.ts",
            "v2_upload_network.ts",
            "v2_selection_network.ts",
            "auto_seed_network.ts",
            "v2_auto_seed_network.ts",
            "auto_seed_tracker_network.ts",
            "stop_while_announcing_network.ts",
            "tracker_completed_network.ts",
            "long_timeout_network.ts",
            "progress_deadline_network.ts",
            "large_piece_network.ts",
            "large_v2_network.ts",
            "large_v2_seed_network.ts",
            "tls_profile_network.ts",
            "restart_network.ts",
            "utp_pair_network.ts",
            "rtc_pair_network.ts",
            "super_seed_pair_network.ts",
            "inbound_during_transfer_network.ts",
            "complete_priorities_network.ts",
            "foreign_file_network.ts",
            "linked_file_network.ts",
            "retarget_storm_network.ts",
            "workspace_reuse_network.ts",
        }) |script| {
            const engine_tests = b.addSystemCommand(&.{
                runtime, b.fmt("sdk/tests/{s}", .{script}), runtime,
            });
            engine_tests.step.dependOn(sdk_step);
            engine_tests.step.dependOn(&sdk_tests.step);
            engine_tests.step.dependOn(&node_tests.step);
            if (previous_network_test) |previous| engine_tests.step.dependOn(previous);
            previous_network_test = &engine_tests.step;
            engine_tests.addPrefixedFileArg("--addon=", test_addon);
            sdk_test_step.dependOn(&engine_tests.step);
            if (std.mem.eql(u8, script, "natpmp_network.ts"))
                natpmp_sdk_step.dependOn(&engine_tests.step);
            if (std.mem.eql(u8, script, "webseed_network.ts"))
                webseed_sdk_step.dependOn(&engine_tests.step);
            if (std.mem.startsWith(u8, script, "command_"))
                bridge_sdk_step.dependOn(&engine_tests.step);
        }
    }

    const seed_idle_step = b.step(
        "test-seed-idle-sdk",
        "Bound idle seed threads, retained download memory and slow tracker isolation on macOS",
    );
    const seed_idle = b.addSystemCommand(&.{ "bun", "sdk/tests/seed_idle_network.ts", "bun", "parent" });
    seed_idle.step.dependOn(sdk_step);
    seed_idle.addPrefixedFileArg("--addon=", test_addon);
    if (b.graph.host.result.os.tag == .macos) seed_idle_step.dependOn(&seed_idle.step);
    var seed_idle_previous: *std.Build.Step = &seed_idle.step;
    for ([_][]const []const u8{
        &.{ "--only=auto", "--dynamic" },
        &.{ "--only=auto", "--dynamic", "--files=4" },
        &.{ "--only=auto", "--dynamic", "--files=4", "--partial" },
    }) |variant| {
        const dynamic_idle = b.addSystemCommand(&.{
            "bun",
            "sdk/tests/seed_idle_network.ts",
            "bun",
            "parent",
        });
        dynamic_idle.addArgs(variant);
        dynamic_idle.step.dependOn(sdk_step);
        dynamic_idle.step.dependOn(seed_idle_previous);
        dynamic_idle.addPrefixedFileArg("--addon=", test_addon);
        if (b.graph.host.result.os.tag == .macos) seed_idle_step.dependOn(&dynamic_idle.step);
        seed_idle_previous = &dynamic_idle.step;
    }

    const utp_sdk_step = b.step(
        "test-utp-sdk-network",
        "Test actual uTP metadata, transfers and SDK control under Bun and Node",
    );
    add_file_policy_sdk_tests(b, sdk_step, sdk_test_step, exe, test_addon);
    add_stream_reservation_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_partial_seed_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_storage_admission_sdk_tests(b, sdk_step, sdk_test_step, exe, test_addon);
    add_reannounce_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_readonly_dht_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_udp_tracker_dial_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_public_dht_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_rate_limits_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_transport_fallback_sdk_tests(b, sdk_step, sdk_test_step, test_addon, utp_reference);
    add_family_fallback_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_rediscovery_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_session_feature_sdk_tests(b, .{
        .sdk = sdk_step,
        .all = sdk_test_step,
        .addon = test_addon,
        .cli = exe.getEmittedBin(),
    });
    add_persistent_discovery_sdk_tests(b, sdk_step, sdk_test_step, test_addon, utp_reference);
    add_connect_peer_sdk_tests(b, sdk_step, sdk_test_step, test_addon, utp_reference);
    add_shared_tcp_sdk_tests(b, sdk_step, sdk_test_step, test_addon);
    add_dynamic_seed_sdk_tests(b, sdk_step, sdk_test_step, exe, mod, unit_step, test_addon);
    add_partial_seed_reference_tests(b, sdk_step, test_addon);
    add_v2_libtorrent_reference_tests(b, sdk_step, exe.getEmittedBin(), test_addon);
    add_webtorrent_engine_tests(b, sdk_step, test_addon, rtc_webtorrent_modules);
    add_public_network_dht_tests(b, sdk_step, test_addon);
    var previous_utp_sdk_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const engine_tests = b.addSystemCommand(&.{
            runtime, "sdk/tests/utp_engine_network.ts", runtime,
        });
        engine_tests.step.dependOn(sdk_step);
        if (previous_utp_sdk_test) |previous| engine_tests.step.dependOn(previous);
        previous_utp_sdk_test = &engine_tests.step;
        engine_tests.addPrefixedFileArg("--cli=", exe.getEmittedBin());
        engine_tests.addPrefixedFileArg("--addon=", test_addon);
        utp_sdk_step.dependOn(&engine_tests.step);
        sdk_test_step.dependOn(&engine_tests.step);
    }

    const utp_ipv6_sdk_step = b.step(
        "test-utp-ipv6-sdk-network",
        "Test IPv6 uTP transfers and lifecycle under Bun and Node",
    );
    var previous_ipv6_sdk_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/utp_ipv6.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous_ipv6_sdk_test) |previous| command.step.dependOn(previous);
        previous_ipv6_sdk_test = &command.step;
        command.addPrefixedFileArg("--cli=", exe.getEmittedBin());
        command.addArg(b.fmt("--reference={s}", .{utp_ipv6_reference}));
        command.addPrefixedFileArg("--addon=", test_addon);
        utp_ipv6_sdk_step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }

    const v2_utp_sdk_step = b.step(
        "test-v2-utp-sdk-network",
        "Test uTP v2 and hybrid SDK metadata, hashes, data, seeding and Stage",
    );
    var previous_v2_utp_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        for ([_][]const u8{ "v2_utp_network.ts", "v2_utp_large.ts" }) |script| {
            const command = b.addSystemCommand(&.{
                runtime, b.fmt("sdk/tests/{s}", .{script}), runtime,
            });
            command.step.dependOn(sdk_step);
            if (previous_v2_utp_test) |previous| command.step.dependOn(previous);
            previous_v2_utp_test = &command.step;
            command.addPrefixedFileArg("--addon=", test_addon);
            v2_utp_sdk_step.dependOn(&command.step);
            sdk_test_step.dependOn(&command.step);
        }
    }

    const v2_utp_reference_step = b.step(
        "test-v2-utp-sdk-reference",
        "Test uTP v2 and hybrid SDK transfers against the independent reference",
    );
    var previous_v2_reference_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = add_reference_command(b, .{
            .name = "test-v2-utp-sdk-reference",
            .source = utp_reference_source,
            .reference = utp_reference,
        }, &.{ runtime, "sdk/tests/v2_utp_reference.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous_v2_reference_test) |previous| command.step.dependOn(previous);
        previous_v2_reference_test = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        v2_utp_reference_step.dependOn(&command.step);
    }

    const utp_seed_sdk_step = b.step(
        "test-utp-seed-sdk-network",
        "Test persistent incoming uTP SDK seeding and download-to-seed transitions",
    );
    var previous_utp_seed_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const engine_tests = b.addSystemCommand(&.{
            runtime, "sdk/tests/utp_seed_network.ts", runtime,
        });
        engine_tests.step.dependOn(sdk_step);
        if (previous_utp_seed_test) |previous| engine_tests.step.dependOn(previous);
        previous_utp_seed_test = &engine_tests.step;
        engine_tests.addPrefixedFileArg("--cli=", exe.getEmittedBin());
        engine_tests.addPrefixedFileArg("--addon=", test_addon);
        utp_seed_sdk_step.dependOn(&engine_tests.step);
        sdk_test_step.dependOn(&engine_tests.step);
    }

    const utp_seed_reference_step = b.step(
        "test-utp-seed-sdk-reference",
        "Test persistent SDK seeding against the independent uTP-only reference client",
    );
    var previous_seed_reference_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const engine_tests = add_reference_command(b, .{
            .name = "test-utp-seed-sdk-reference",
            .source = utp_reference_source,
            .reference = utp_reference,
        }, &.{ runtime, "sdk/tests/utp_seed_network.ts", runtime, "--case=reference" });
        engine_tests.step.dependOn(sdk_step);
        if (previous_seed_reference_test) |previous| engine_tests.step.dependOn(previous);
        previous_seed_reference_test = &engine_tests.step;
        engine_tests.addPrefixedFileArg("--addon=", test_addon);
        utp_seed_reference_step.dependOn(&engine_tests.step);
    }

    const utp_sdk_reference_step = b.step(
        "test-utp-sdk-reference",
        "Test SDK magnet metadata and data against the independent uTP-only reference",
    );
    var previous_utp_reference_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const engine_tests = add_reference_command(b, .{
            .name = "test-utp-sdk-reference",
            .source = utp_reference_source,
            .reference = utp_reference,
        }, &.{ runtime, "sdk/tests/utp_engine_network.ts", runtime, "--case=reference" });
        engine_tests.step.dependOn(sdk_step);
        if (previous_utp_reference_test) |previous| engine_tests.step.dependOn(previous);
        previous_utp_reference_test = &engine_tests.step;
        engine_tests.addPrefixedFileArg("--cli=", exe.getEmittedBin());
        engine_tests.addPrefixedFileArg("--addon=", test_addon);
        utp_sdk_reference_step.dependOn(&engine_tests.step);
    }

    const lsd_network_step = b.step(
        "test-lsd-sdk-network",
        "Test native LSD-only SDK transfers, privacy and optional independent C++",
    );
    const lsd_reference = b.option([]const u8, "lsd-reference", "Independent C++ LSD transfer peer");
    const lsd_auto_step = b.step(
        "test-lsd-auto-sdk-network",
        "Test startup interface selection and bound/private LSD exclusion",
    );
    var previous_lsd_auto: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const tests = b.addSystemCommand(&.{ runtime, "sdk/tests/lsd_auto_network.ts", runtime });
        tests.step.dependOn(sdk_step);
        if (previous_lsd_auto) |previous| tests.step.dependOn(previous);
        previous_lsd_auto = &tests.step;
        tests.addPrefixedFileArg("--addon=", test_addon);
        lsd_auto_step.dependOn(&tests.step);
        sdk_test_step.dependOn(&tests.step);
    }
    var previous_lsd_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const lsd_tests = b.addSystemCommand(&.{ runtime, "sdk/tests/lsd_network.ts", runtime });
        lsd_tests.step.dependOn(sdk_step);
        if (previous_lsd_test) |previous| lsd_tests.step.dependOn(previous);
        previous_lsd_test = &lsd_tests.step;
        lsd_tests.addPrefixedFileArg("--addon=", test_addon);
        if (lsd_reference) |reference| lsd_tests.addArg(b.fmt("--reference={s}", .{reference}));
        lsd_network_step.dependOn(&lsd_tests.step);
        sdk_test_step.dependOn(&lsd_tests.step);
    }

    const dht_listener_step = b.step(
        "test-dht-listener-network",
        "Test Engine-owned DHT transfer, privacy and cache under Bun/Node",
    );
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const listener_tests = b.addSystemCommand(&.{
            runtime, "sdk/tests/dht_listener_network.ts", runtime,
        });
        listener_tests.step.dependOn(sdk_step);
        listener_tests.addPrefixedFileArg("--addon=", test_addon);
        dht_listener_step.dependOn(&listener_tests.step);
        sdk_test_step.dependOn(&listener_tests.step);
    }

    const progress_network_step = b.step("test-v2-progress-network", "Test useful-data and pending-request deadlines under Node and Bun");
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const progress_tests = b.addSystemCommand(&.{
            runtime, "sdk/tests/progress_deadline_network.ts", runtime,
        });
        progress_tests.step.dependOn(sdk_step);
        progress_tests.addPrefixedFileArg("--addon=", test_addon);
        progress_network_step.dependOn(&progress_tests.step);
    }

    const large_piece_step = b.step("test-large-piece-network", "Test native v1 large-piece SDK transfers under Node and Bun");
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const large_piece_tests = b.addSystemCommand(&.{
            runtime, "sdk/tests/large_piece_network.ts", runtime,
        });
        large_piece_tests.step.dependOn(sdk_step);
        large_piece_tests.addPrefixedFileArg("--addon=", test_addon);
        large_piece_step.dependOn(&large_piece_tests.step);
    }

    const large_v2_step = b.step("test-large-v2-network", "Test native v2 and hybrid large-piece transfers and proofs");
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        for ([_][]const u8{ "large_v2_network.ts", "large_v2_seed_network.ts" }) |script| {
            const run_tests = b.addSystemCommand(&.{
                runtime, b.fmt("sdk/tests/{s}", .{script}), runtime,
            });
            run_tests.step.dependOn(sdk_step);
            run_tests.addPrefixedFileArg("--addon=", test_addon);
            large_v2_step.dependOn(&run_tests.step);
        }
    }

    const tls_profile_step = b.step(
        "test-tls-profile-network",
        "Test explicit-trust RSA, ECDSA and Ed25519 HTTPS under Node and Bun",
    );
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const profile_tests = b.addSystemCommand(&.{
            runtime, "sdk/tests/tls_profile_network.ts", runtime,
        });
        profile_tests.step.dependOn(sdk_step);
        profile_tests.addPrefixedFileArg("--addon=", test_addon);
        tls_profile_step.dependOn(&profile_tests.step);
    }

    const extension_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"extension:"},
    });
    const run_extension_tests = b.addRunArtifact(extension_tests);
    const extension_step = b.step("test-extension", "Test and fuzz extension negotiation");
    extension_step.dependOn(&run_extension_tests.step);

    const metadata_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"metadata:"},
    });
    const run_metadata_tests = b.addRunArtifact(metadata_tests);
    const metadata_step = b.step("test-metadata", "Test and fuzz BEP 9 metadata exchange");
    metadata_step.dependOn(&run_metadata_tests.step);

    const metadata_network_step = b.step("test-metadata-network", "Test BEP 9 over real TCP");
    metadata_network_step.dependOn(&integration_run.step);

    const magnet_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"magnet:"},
    });
    const run_magnet_tests = b.addRunArtifact(magnet_tests);
    const magnet_step = b.step("test-magnet", "Test and fuzz bounded magnet links");
    magnet_step.dependOn(&run_magnet_tests.step);

    const magnet_network_step = b.step("test-magnet-network", "Test magnet downloads over TCP");
    magnet_network_step.dependOn(&integration_run.step);

    const service_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"metadata service:"},
    });
    const run_service_tests = b.addRunArtifact(service_tests);
    const service_step = b.step("test-metadata-service", "Test and fuzz verified BEP 9 serving");
    service_step.dependOn(&run_service_tests.step);

    const metadata_seed_step = b.step("test-metadata-seed", "Test verified BEP 9 TCP seeding");
    metadata_seed_step.dependOn(&integration_run.step);

    const tracker_url_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{ "tracker URL:", "tracker options:" },
    });
    const run_tracker_url_tests = b.addRunArtifact(tracker_url_tests);
    const tracker_url_step = b.step("test-tracker-url", "Test and fuzz tracker URLs and options");
    tracker_url_step.dependOn(&run_tracker_url_tests.step);

    const magnet_tracker_step = b.step("test-magnet-tracker", "Test UDP tracker magnet discovery");
    magnet_tracker_step.dependOn(&integration_run.step);

    const dns_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"DNS"},
    });
    const run_dns_tests = b.addRunArtifact(dns_tests);
    const dns_step = b.step("test-dns", "Test and fuzz bounded DNS resolution");
    dns_step.dependOn(&run_dns_tests.step);

    const native_abi_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"native ABI"},
    });
    const run_native_abi_tests = b.addRunArtifact(native_abi_tests);
    unit_step.dependOn(&run_native_abi_tests.step);
    const native_abi_step = b.step("test-native-abi", "Test and fuzz native binding requests");
    native_abi_step.dependOn(&run_native_abi_tests.step);

    const bench_exe = b.addExecutable(.{
        .name = "bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/bencode/bench.zig"),
            .target = target,
            .optimize = .ReleaseFast,
        }),
    });
    bench_exe.root_module.addImport("zigtorrent", mod);

    const run_bench = b.addRunArtifact(bench_exe);
    run_bench.addPassthruArgs();
    const bench_step = b.step("bench", "Run the parsing benchmark");
    bench_step.dependOn(&run_bench.step);
    link_windows_system_libraries(b);
}

const SdkPlatform = struct {
    directory: []const u8,
    query: std.Target.Query,
};

const sdk_macos_version_min: std.Target.Query.OsVersion = .{
    .semver = .{ .major = 13, .minor = 0, .patch = 0 },
};
const sdk_glibc_version_min: std.SemanticVersion = .{ .major = 2, .minor = 28, .patch = 0 };

const sdk_platforms = [_]SdkPlatform{
    .{ .directory = "darwin-arm64", .query = .{
        .cpu_arch = .aarch64,
        .os_tag = .macos,
        .os_version_min = sdk_macos_version_min,
    } },
    .{ .directory = "darwin-x64", .query = .{
        .cpu_arch = .x86_64,
        .os_tag = .macos,
        .os_version_min = sdk_macos_version_min,
    } },
    .{ .directory = "linux-x64", .query = .{
        .cpu_arch = .x86_64,
        .os_tag = .linux,
        .abi = .gnu,
        .glibc_version = sdk_glibc_version_min,
    } },
    .{ .directory = "linux-arm64", .query = .{
        .cpu_arch = .aarch64,
        .os_tag = .linux,
        .abi = .gnu,
        .glibc_version = sdk_glibc_version_min,
    } },
    .{ .directory = "win32-x64", .query = .{
        .cpu_arch = .x86_64,
        .os_tag = .windows,
        .abi = .gnu,
    } },
};

fn sdk_platform_directory(target: std.Target) ?[]const u8 {
    for (sdk_platforms) |platform| {
        if (platform.query.os_tag != target.os.tag) continue;
        if (platform.query.cpu_arch != target.cpu.arch) continue;
        return platform.directory;
    }
    return null;
}

fn add_sdk_cross_addon(b: *std.Build, platform: SdkPlatform) *std.Build.Step.Compile {
    const target = b.resolveTargetQuery(platform.query);
    const module = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    const addon = b.addLibrary(.{
        .name = "zigtorrent-node",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bindings/node.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "zigtorrent", .module = module }},
            .link_libc = target.result.os.tag == .linux,
            .strip = target.result.os.tag == .linux,
        }),
    });
    addon.linker_allow_shlib_undefined = true;
    return addon;
}

fn add_sdk_cross_step(b: *std.Build, package_sdk: *std.Build.Step) void {
    const step = b.step(
        "sdk-cross",
        "Build the SDK, then ReleaseSafe addons into sdk/native/<platform>-<arch>",
    );
    const update_sources = b.addUpdateSourceFiles();
    update_sources.step.dependOn(package_sdk);
    for (sdk_platforms) |platform| {
        const addon = add_sdk_cross_addon(b, platform);
        const destination = b.fmt("sdk/native/{s}/zigtorrent.node", .{platform.directory});
        update_sources.addCopyFileToSource(addon.getEmittedBin(), destination);
        const install = b.addInstallFile(
            addon.getEmittedBin(),
            b.fmt("lib/sdk/{s}/zigtorrent.node", .{platform.directory}),
        );
        step.dependOn(&install.step);
        if (!std.mem.startsWith(u8, platform.directory, "darwin-")) continue;
        const check = b.addSystemCommand(&.{ "bun", "sdk/scripts/check_darwin_addon.ts" });
        check.addFileArg(addon.getEmittedBin());
        step.dependOn(&check.step);
    }
    step.dependOn(&update_sources.step);
}

fn link_windows_system_libraries(b: *std.Build) void {
    var visited: std.array_hash_map.Auto(*std.Build.Step, void) = .empty;
    for (b.top_level_steps.values()) |top_level|
        visited.put(b.allocator, &top_level.step, {}) catch @panic("OOM");
    var cursor: usize = 0;
    while (cursor < visited.count()) : (cursor += 1) {
        const step = visited.keys()[cursor];
        for (step.dependencies.items) |dependency|
            visited.put(b.allocator, dependency, {}) catch @panic("OOM");
        const compile = step.cast(std.Build.Step.Compile) orelse continue;
        const module = compile.root_module;
        const resolved = module.resolved_target orelse continue;
        if (resolved.result.os.tag != .windows) continue;
        module.linkSystemLibrary("iphlpapi", .{ .use_pkg_config = .no });
    }
}

fn add_file_policy_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    exe: *std.Build.Step.Compile,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step(
        "test-file-policy-sdk-network",
        "Test dynamic file priorities with actual TCP and uTP transfers under Bun and Node",
    );
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        for ([_][]const u8{
            "sdk/tests/file_policy_network.ts",
            "sdk/tests/v2_file_policy_network.ts",
        }) |scenario| {
            const command = b.addSystemCommand(&.{
                runtime, scenario, runtime,
            });
            command.step.dependOn(sdk_step);
            if (previous) |dependency| command.step.dependOn(dependency);
            previous = &command.step;
            command.addPrefixedFileArg("--cli=", exe.getEmittedBin());
            command.addPrefixedFileArg("--addon=", test_addon);
            step.dependOn(&command.step);
            sdk_test_step.dependOn(&command.step);
        }
    }
}

fn add_stream_model_tests(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    for ([_][]const u8{ "reservations", "fences", "plan" }) |feature| {
        const tests = b.addTest(.{
            .name = b.fmt("stream-{s}-tests", .{feature}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("src/session/stream_{s}.zig", .{feature})),
                .target = target,
                .optimize = optimize,
            }),
            .filters = &.{b.fmt("stream {s}:", .{feature})},
        });
        b.step(
            b.fmt("test-stream-{s}", .{feature}),
            b.fmt("Test and fuzz the bounded stream {s} model", .{feature}),
        ).dependOn(&b.addRunArtifact(tests).step);
    }
}

fn add_stream_reservation_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const reservation_sdk_step = b.step(
        "test-stream-reservations-sdk",
        "Test independent native streaming reservations and read flush fences",
    );
    var previous_reservation_sdk_test: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        for ([_][]const u8{ "tcp", "utp" }) |transport| {
            const command = b.addSystemCommand(&.{
                runtime, "sdk/tests/stream_reservation_network.ts", runtime,
            });
            command.addArg(b.fmt("--transport={s}", .{transport}));
            command.step.dependOn(sdk_step);
            if (previous_reservation_sdk_test) |previous| command.step.dependOn(previous);
            previous_reservation_sdk_test = &command.step;
            command.addPrefixedFileArg("--addon=", test_addon);
            reservation_sdk_step.dependOn(&command.step);
            sdk_test_step.dependOn(&command.step);
        }
    }
}

fn add_partial_seed_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step(
        "test-partial-seed-sdk",
        "Test verified partial download-to-seed transitions through Bun and Node",
    );
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/partial_seed_network.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

fn add_reannounce_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step("test-reannounce-sdk", "Test manual tracker announces in Bun and Node");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/reannounce_network.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

fn add_rediscovery_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step("test-rediscovery-sdk", "Test live tracker and DHT peer rediscovery in Bun and Node");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/rediscovery_network.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

fn add_udp_tracker_dial_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const cases = [_][3][]const u8{
        .{
            "test-udp-tracker-dial-sdk",
            "Test UDP tracker peers are dialed for cached torrents and magnets in Bun and Node",
            "sdk/tests/udp_tracker_dial_network.ts",
        },
        .{
            "test-dht-share-sdk",
            "Test wildcard DHT binds sharing the listener port in Bun and Node",
            "sdk/tests/dht_share_listener_network.ts",
        },
    };
    for (cases) |case| {
        const step = b.step(case[0], case[1]);
        var previous: ?*std.Build.Step = null;
        for ([_][]const u8{ "bun", "node" }) |runtime| {
            const command = b.addSystemCommand(&.{ runtime, case[2], runtime });
            command.step.dependOn(sdk_step);
            if (previous) |dependency| command.step.dependOn(dependency);
            previous = &command.step;
            command.addPrefixedFileArg("--addon=", test_addon);
            step.dependOn(&command.step);
            sdk_test_step.dependOn(&command.step);
        }
    }
}

fn add_readonly_dht_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step("test-readonly-dht-sdk", "Test readonly DHT refresh in Bun and Node");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/readonly_dht_network.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

fn add_public_dht_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step("test-public-dht-sdk", "Test explicit DHT discovery policy in Bun and Node");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{
            runtime, "sdk/tests/dht_public_options_network.ts", runtime,
        });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

fn add_persistent_discovery_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
    utp_reference: []const u8,
) void {
    const step = b.step(
        "test-persistent-discovery-sdk",
        "Test bounded pending discovery in Bun and Node",
    );
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/persistent_discovery_network.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        if (utp_reference.len != 0) command.addArg(b.fmt("--reference={s}", .{utp_reference}));
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

fn add_connect_peer_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
    utp_reference: []const u8,
) void {
    const step = b.step("test-connect-peer-sdk", "Test live peer injection in Bun and Node");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/connect_peer_network.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        if (utp_reference.len != 0) command.addArg(b.fmt("--reference={s}", .{utp_reference}));
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

fn add_storage_admission_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    exe: *std.Build.Step.Compile,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step("test-storage-admission-sdk", "Test metadata admission before storage I/O");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{
            runtime, "sdk/tests/storage_admission_network.ts", runtime,
        });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        command.addPrefixedFileArg("--cli=", exe.getEmittedBin());
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

const SdkProcessCase = struct {
    name: []const u8,
    description: []const u8,
    source: []const u8,
    needs_bridge: bool = false,
};

fn add_dynamic_seed_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    exe: *std.Build.Step.Compile,
    mod: *std.Build.Module,
    unit_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const bridge = add_v2_pex_bridge(b, mod, unit_step);
    const cases = [_]SdkProcessCase{
        .{
            .name = "test-dynamic-seed-sdk",
            .description = "Test mutable incoming service and streaming through Bun and Node",
            .source = "sdk/tests/dynamic_seed_network.ts",
        },
        .{
            .name = "test-dynamic-seed-dht-sdk",
            .description = "Test DHT publication of persistent mutable download listeners",
            .source = "sdk/tests/dynamic_seed_dht.ts",
        },
        .{
            .name = "test-availability-sdk",
            .description = "Test global verified availability through Bun and Node",
            .source = "sdk/tests/availability_network.ts",
        },
        .{
            .name = "test-metadata-persistence-sdk",
            .description = "Test exported metadata and new-process v1 resume through Bun and Node",
            .source = "sdk/tests/metadata_persistence_network.ts",
        },
        .{
            .name = "test-v2-metadata-persistence-sdk",
            .description = "Test v2 and hybrid metadata persistence through Bun and Node",
            .source = "sdk/tests/v2_metadata_persistence_network.ts",
        },
        .{
            .name = "test-v2-pex-wire-sdk",
            .description = "Test v2 peer publication mapping privacy and swarm isolation",
            .source = "sdk/tests/v2_pex_publish_wire.ts",
        },
        .{
            .name = "test-v2-outgoing-pex-sdk",
            .description = "Test useful native v2 peer publication through Bun and Node",
            .source = "sdk/tests/v2_pex_outgoing_network.ts",
        },
        .{
            .name = "test-v2-pex-sdk",
            .description = "Test useful incoming v2 and hybrid peer exchange through Bun and Node",
            .source = "sdk/tests/v2_pex_network.ts",
            .needs_bridge = true,
        },
    };
    for (cases) |case| {
        const step = b.step(case.name, case.description);
        var previous: ?*std.Build.Step = null;
        for ([_][]const u8{ "bun", "node" }) |runtime| {
            const command = b.addSystemCommand(&.{ runtime, case.source, runtime });
            command.step.dependOn(sdk_step);
            if (previous) |dependency| command.step.dependOn(dependency);
            previous = &command.step;
            command.addPrefixedFileArg("--addon=", test_addon);
            command.addPrefixedFileArg("--cli=", exe.getEmittedBin());
            if (case.needs_bridge)
                command.addPrefixedFileArg("--bridge=", bridge.getEmittedBin());
            step.dependOn(&command.step);
            sdk_test_step.dependOn(&command.step);
        }
    }
}

fn add_v2_pex_bridge(
    b: *std.Build,
    mod: *std.Build.Module,
    unit_step: *std.Build.Step,
) *std.Build.Step.Compile {
    const bridge = b.addExecutable(.{
        .name = "v2-pex-bridge",
        .root_module = b.createModule(.{
            .root_source_file = b.path("sdk/tests/v2_pex_bridge.zig"),
            .target = mod.resolved_target.?,
            .optimize = mod.optimize.?,
            .imports = &.{.{ .name = "zigtorrent", .module = mod }},
        }),
    });
    const tests = b.addTest(.{ .root_module = bridge.root_module });
    const run_tests = b.addRunArtifact(tests);
    unit_step.dependOn(&run_tests.step);
    const step = b.step("test-v2-pex-bridge", "Build and test the bounded uTP to TCP relay");
    step.dependOn(&b.addInstallArtifact(bridge, .{}).step);
    step.dependOn(&run_tests.step);
    return bridge;
}

fn add_seed_availability_tests(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const tests = b.addTest(.{
        .name = "seed-availability-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"seed availability:"},
    });
    b.step("test-seed-availability", "Test and fuzz the bounded verified seeding bitmap")
        .dependOn(&b.addRunArtifact(tests).step);
}

fn add_local_availability_tests(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const tests = b.addTest(.{
        .name = "local-availability-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"local availability:"},
    });
    b.step("test-local-availability", "Test and fuzz the global verified availability snapshot")
        .dependOn(&b.addRunArtifact(tests).step);
}

fn add_torrent_envelope_tests(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const tests = b.addTest(.{
        .name = "torrent-envelope-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"torrent envelope:"},
    });
    b.step("test-torrent-envelope", "Test and fuzz bounded torrent metadata envelopes")
        .dependOn(&b.addRunArtifact(tests).step);
}

fn add_partial_seed_reference_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const reference = b.option(
        []const u8,
        "partial-seed-reference",
        "Path to the independent selected-file libtorrent 2.1.2.0 client",
    ) orelse "";
    for ([_]bool{ false, true }) |dynamic| {
        const name = if (dynamic)
            "test-dynamic-seed-sdk-reference"
        else
            "test-partial-seed-sdk-reference";
        const step = b.step(
            name,
            "Test verified SDK seeding against an independent hash-only libtorrent client",
        );
        var previous: ?*std.Build.Step = null;
        for ([_][]const u8{ "bun", "node" }) |runtime| {
            const command = add_reference_command(b, .{
                .name = name,
                .source = "tests/reference/partial_seed_libtorrent.cc",
                .reference = reference,
            }, &.{ runtime, "sdk/tests/partial_seed_reference.ts", runtime });
            command.step.dependOn(sdk_step);
            if (previous) |dependency| command.step.dependOn(dependency);
            previous = &command.step;
            if (dynamic) command.addArg("--dynamic");
            command.addPrefixedFileArg("--addon=", test_addon);
            step.dependOn(&command.step);
        }
    }
}

fn add_public_network_dht_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const public_network = b.option(
        bool,
        "public-network",
        "Allow steps that contact public Internet services such as the BitTorrent DHT",
    ) orelse false;
    const command = b.addSystemCommand(&.{ "bun", "sdk/tests/public_dht_network.ts", "bun" });
    command.has_side_effects = true;
    command.step.dependOn(sdk_step);
    command.addPrefixedFileArg("--addon=", test_addon);
    command.addArg(if (public_network) "--public-network=true" else "--public-network=false");
    b.step(
        "test-public-dht",
        "Bootstrap the Engine DHT from public routers and run get_peers (-Dpublic-network)",
    ).dependOn(&command.step);
}

fn add_webtorrent_engine_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
    modules: []const u8,
) void {
    const command = b.addSystemCommand(&.{
        "bun",
        "sdk/tests/webtorrent_engine_network.mjs",
        "--webtorrent-reference=docs/verification/native-rtc-integration/reference/dist/webtorrent.min.js",
    });
    command.has_side_effects = true;
    command.step.dependOn(sdk_step);
    command.addPrefixedFileArg("--addon=", test_addon);
    command.addArg(b.fmt("--modules={s}", .{modules}));
    b.step(
        "test-webtorrent-engine",
        "Seed to and download from WebTorrent 3.0.21 through the Engine over WebRTC",
    ).dependOn(&command.step);
}

fn add_v2_libtorrent_reference_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    cli: std.Build.LazyPath,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step(
        "test-libtorrent-v2",
        "Run v2 and hybrid CLI and SDK transfers against libtorrent 2.1.2",
    );
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        for ([_][]const u8{ "", "--hybrid", "--hybrid-v1", "--hybrid-btih", "--selected" }) |mode| {
            const command = add_reference_command(b, .{
                .name = "test-libtorrent-v2",
                .source = "tests/reference/v2_libtorrent.cc",
                .reference = "",
            }, &.{ runtime, "tests/reference/v2_seed_interop.ts" });
            command.step.dependOn(sdk_step);
            if (previous) |dependency| command.step.dependOn(dependency);
            previous = &command.step;
            if (mode.len != 0) command.addArg(mode);
            command.addPrefixedFileArg("--cli=", cli);
            command.addPrefixedFileArg("--addon=", test_addon);
            step.dependOn(&command.step);
        }
    }
}

fn add_seed_receive_tests(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const tests = b.addTest(.{
        .name = "seed-receive-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .filters = &.{"seed receive:"},
    });
    b.step("test-seed-receive", "Test and fuzz incremental incoming peer framing and HAVE bounds")
        .dependOn(&b.addRunArtifact(tests).step);
}

fn add_isolated_fuzz_steps(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    for ([_]struct { name: []const u8, path: []const u8, filter: []const u8 }{
        .{
            .name = "fuzz-utp-packet",
            .path = "src/net/utp/packet.zig",
            .filter = "bounded hostile packets roundtrip fuzz",
        },
        .{
            .name = "fuzz-utp-congestion",
            .path = "src/net/utp/congestion.zig",
            .filter = "bounded startup delay loss and acknowledgement transitions fuzz",
        },
        .{
            .name = "fuzz-utp-path-mtu",
            .path = "src/net/utp/path_mtu.zig",
            .filter = "bounded probe transitions retain size and acknowledgement invariants fuzz",
        },
        .{
            .name = "fuzz-utp-connection",
            .path = "src/net/utp/connection.zig",
            .filter = "bounded hostile datagrams and acknowledgements fuzz",
        },
        .{
            .name = "fuzz-utp-flow-control",
            .path = "src/net/utp/connection.zig",
            .filter = "coalesced window updates preserve bounded reader progress fuzz",
        },
        .{
            .name = "fuzz-utp-batching",
            .path = "src/net/utp/connection.zig",
            .filter = "batched ACK loss reorder and window recovery fuzz",
        },
        .{
            .name = "fuzz-utp-duplex",
            .path = "src/net/utp/connection.zig",
            .filter = "bidirectional piggyback loss reorder and FIN retain exact streams fuzz",
        },
        .{
            .name = "fuzz-utp-multiplexer",
            .path = "src/root.zig",
            .filter = "uTP multiplexer: bounded route mutation preserves isolation capacities " ++
                "and stale tags fuzz",
        },
        .{
            .name = "fuzz-storage-padding",
            .path = "src/root.zig",
            .filter = "storage padding: piece to file mapping under changing selections fuzz",
        },
    }) |suite| {
        const tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(suite.path),
                .target = target,
                .optimize = optimize,
            }),
            .filters = &.{suite.filter},
        });
        b.step(suite.name, "Fuzz one isolated target with an explicit iteration limit")
            .dependOn(&b.addRunArtifact(tests).step);
    }
}

fn add_engine_benchmark(
    b: *std.Build,
    mod: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    unit_step: *std.Build.Step,
) void {
    const module = b.createModule(.{
        .root_source_file = b.path("bench/v1/engine_phases.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "zigtorrent", .module = mod }},
    });
    const executable = b.addExecutable(.{
        .name = "zig-engine-phases",
        .root_module = module,
    });
    b.step("bench-engine-build", "Build the instrumented standalone native Engine client")
        .dependOn(&b.addInstallArtifact(executable, .{}).step);
    const tests = b.addTest(.{ .root_module = module, .filters = &.{"engine phases:"} });
    const run = b.addRunArtifact(tests);
    b.step("test-engine-benchmark", "Test standalone Engine benchmark argument validation")
        .dependOn(&run.step);
    unit_step.dependOn(&run.step);
}

fn add_shared_tcp_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step("test-shared-tcp-sdk", "Test shared TCP SDK listeners with independent C++");
    const reference = b.option([]const u8, "shared-tcp-reference", "Independent C++ TCP download peer");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = add_reference_command(b, .{
            .name = "test-shared-tcp-sdk",
            .source = download_reference_source,
            .reference = reference orelse "",
        }, &.{ runtime, "sdk/tests/shared_tcp_network.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        if (reference != null) sdk_test_step.dependOn(&command.step);
        step.dependOn(&command.step);
    }
}

fn add_rate_limits_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step("test-rate-limits-sdk", "Test global and torrent rate limits in Bun and Node");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/rate_limits_network.ts", runtime });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
    }
}

fn add_transport_fallback_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
    reference: []const u8,
) void {
    const step = b.step("test-transport-fallback-sdk", "Test bounded generic and direct v2 TCP to uTP fallback");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{
            runtime, "sdk/tests/v2_transport_fallback.ts", runtime,
        });
        command.step.dependOn(sdk_step);
        if (previous) |dependency| command.step.dependOn(dependency);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", test_addon);
        step.dependOn(&command.step);
        sdk_test_step.dependOn(&command.step);
        const generic = b.addSystemCommand(&.{
            runtime, "sdk/tests/generic_transport_fallback.ts", runtime,
        });
        generic.step.dependOn(&command.step);
        generic.addPrefixedFileArg("--addon=", test_addon);
        step.dependOn(&generic.step);
        sdk_test_step.dependOn(&generic.step);
        const interop = add_reference_command(b, .{
            .name = "test-transport-fallback-sdk",
            .source = utp_reference_source,
            .reference = reference,
        }, &.{ runtime, "sdk/tests/v2_transport_reference.ts", runtime });
        interop.addArg("--generic");
        interop.addPrefixedFileArg("--addon=", test_addon);
        interop.step.dependOn(&generic.step);
        previous = &interop.step;
        step.dependOn(&interop.step);
        sdk_test_step.dependOn(&interop.step);
    }
}

fn add_family_fallback_sdk_tests(
    b: *std.Build,
    sdk_step: *std.Build.Step,
    sdk_test_step: *std.Build.Step,
    test_addon: std.Build.LazyPath,
) void {
    const step = b.step(
        "test-family-fallback-sdk",
        "Test bounded IPv4 IPv6 fallback and data progress",
    );
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        for ([_][]const u8{
            "trackers",
            "peers",
            "auto-peers",
            "imported-peers",
            "auto-imported-peers",
            "imported-data-stall-peers",
            "auto-imported-data-stall-peers",
            "imported-prefix-peers",
            "auto-imported-prefix-peers",
            "progress-tcp",
            "progress-utp",
            "dynamic-live-imported",
            "auto-dynamic-live-imported",
            "auto-dynamic-live-utp-imported",
            "dynamic-pex-imported",
            "auto-dynamic-pex-imported",
            "auto-dynamic-pex-utp-imported",
            "dynamic-live-prefix-imported",
            "auto-dynamic-live-prefix-utp-imported",
            "dynamic-pex-prefix-imported",
            "auto-dynamic-pex-prefix-utp-imported",
            "dynamic-handshake-imported",
            "auto-dynamic-handshake-imported",
            "auto-dynamic-handshake-utp-imported",
        }) |mode| {
            const command = b.addSystemCommand(&.{
                runtime,
                "sdk/tests/family_fallback.ts",
                runtime,
            });
            add_family_mode_arguments(command, mode);
            command.step.dependOn(sdk_step);
            if (previous) |dependency| command.step.dependOn(dependency);
            previous = &command.step;
            command.addPrefixedFileArg("--addon=", test_addon);
            step.dependOn(&command.step);
            sdk_test_step.dependOn(&command.step);
        }
    }
}

fn add_family_mode_arguments(command: *std.Build.Step.Run, mode: []const u8) void {
    if (!std.mem.eql(u8, mode, "trackers")) command.addArg("--peers");
    if (std.mem.indexOf(u8, mode, "data-stall") != null or
        std.mem.indexOf(u8, mode, "prefix") != null or
        (std.mem.indexOf(u8, mode, "dynamic-") != null and
            std.mem.indexOf(u8, mode, "handshake") == null))
        command.addArg("--data-stall");
    if (std.mem.indexOf(u8, mode, "prefix") != null) command.addArg("--prefix");
    if (std.mem.startsWith(u8, mode, "progress-")) command.addArg("--progressing");
    if (std.mem.indexOf(u8, mode, "-utp") != null) command.addArg("--source-utp");
    if (std.mem.indexOf(u8, mode, "dynamic-live") != null)
        command.addArg("--dynamic=live");
    if (std.mem.indexOf(u8, mode, "dynamic-pex") != null)
        command.addArg("--dynamic=pex");
    if (std.mem.indexOf(u8, mode, "dynamic-handshake") != null)
        command.addArg("--dynamic=handshake");
    if (std.mem.startsWith(u8, mode, "auto-")) command.addArg("--auto");
    if (std.mem.indexOf(u8, mode, "imported") != null) command.addArg("--imported");
}

fn add_hash_reject_sdk_tests(b: *std.Build, options: struct {
    sdk: *std.Build.Step,
    all: *std.Build.Step,
    addon: std.Build.LazyPath,
}) void {
    const step = b.step(
        "test-hash-reject-transport-sdk",
        "Test rejected TCP proof fallback under Bun/Node",
    );
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{
            runtime, "sdk/tests/hash_reject_transport.ts", runtime,
        });
        command.step.dependOn(options.sdk);
        if (previous) |prior| command.step.dependOn(prior);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", options.addon);
        step.dependOn(&command.step);
        options.all.dependOn(&command.step);
    }
}

fn add_seed_outgoing_sdk_tests(b: *std.Build, options: struct {
    sdk: *std.Build.Step,
    all: *std.Build.Step,
    addon: std.Build.LazyPath,
}) void {
    const reference = b.option([]const u8, "seed-outgoing-reference", "Incoming-only C++ downloader");
    const step = b.step("test-seed-outgoing-sdk", "Test outgoing seed peers under Bun and Node");
    var previous: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = add_reference_command(b, .{
            .name = "test-seed-outgoing-sdk",
            .source = download_reference_source,
            .reference = reference orelse "",
        }, &.{ runtime, "sdk/tests/seed_outgoing_network.ts", runtime });
        command.step.dependOn(options.sdk);
        if (previous) |prior| command.step.dependOn(prior);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", options.addon);
        if (reference != null) options.all.dependOn(&command.step);
        step.dependOn(&command.step);
    }
}

fn add_creation_sdk_tests(b: *std.Build, options: struct {
    sdk: *std.Build.Step,
    all: *std.Build.Step,
    bun_unit: *std.Build.Step,
    node_unit: *std.Build.Step,
    addon: std.Build.LazyPath,
    cli: std.Build.LazyPath,
    reference: ?[]const u8 = null,
    file_paths_reference: ?[]const u8 = null,
}) void {
    const step = b.step("test-creation-sdk", "Test real file and directory creation under Bun and Node");
    const capacity = b.step("test-capacity-sdk", "Test configured native capacity under Bun and Node");
    const file_paths = b.step("test-file-paths-sdk", "Test mapped file transfers under Bun and Node");
    var previous_paths: ?*std.Build.Step = null;
    var previous: ?*std.Build.Step = null;
    var previous_capacity: ?*std.Build.Step = null;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        const command = b.addSystemCommand(&.{ runtime, "sdk/tests/creation_network.ts", runtime });
        command.step.dependOn(options.sdk);
        command.step.dependOn(options.bun_unit);
        command.step.dependOn(options.node_unit);
        if (previous) |prior| command.step.dependOn(prior);
        previous = &command.step;
        command.addPrefixedFileArg("--addon=", options.addon);
        command.addPrefixedFileArg("--cli=", options.cli);
        if (options.reference) |reference|
            command.addArg(b.fmt("--reference={s}", .{reference}));
        step.dependOn(&command.step);
        options.all.dependOn(&command.step);
        const capacity_command = b.addSystemCommand(&.{
            runtime, "sdk/tests/capacity_network.ts", runtime,
        });
        capacity_command.step.dependOn(&command.step);
        capacity_command.addPrefixedFileArg("--addon=", options.addon);
        if (options.reference) |reference|
            capacity_command.addArg(b.fmt("--reference={s}", .{reference}));
        if (previous_capacity) |prior| capacity_command.step.dependOn(prior);
        previous_capacity = &capacity_command.step;
        capacity.dependOn(&capacity_command.step);
        options.all.dependOn(&capacity_command.step);
        const paths_command = b.addSystemCommand(&.{
            runtime, "sdk/tests/file_paths_network.ts", runtime,
        });
        paths_command.step.dependOn(&capacity_command.step);
        paths_command.addPrefixedFileArg("--addon=", options.addon);
        if (options.file_paths_reference) |reference|
            paths_command.addArg(b.fmt("--reference={s}", .{reference}));
        if (previous_paths) |prior| paths_command.step.dependOn(prior);
        previous_paths = &paths_command.step;
        file_paths.dependOn(&paths_command.step);
        options.all.dependOn(&paths_command.step);
    }
}

fn add_rtc_peer_probe(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const probe = b.addExecutable(.{
        .name = "rtc-peer-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/rtc_peer_probe.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.step("rtc-peer-probe", "Build native RTC BitTorrent peer diagnostic")
        .dependOn(&b.addInstallArtifact(probe, .{}).step);
}

const SessionFeatureSdkTests = struct {
    sdk: *std.Build.Step,
    all: *std.Build.Step,
    addon: std.Build.LazyPath,
    cli: std.Build.LazyPath,
};

fn add_session_feature_sdk_tests(b: *std.Build, options: SessionFeatureSdkTests) void {
    const step = b.step(
        "test-session-features-sdk",
        "Test DHT data operations and session controls through the SDK",
    );
    const dht = b.addSystemCommand(&.{ "bun", "sdk/tests/dht_operations_network.ts", "bun" });
    dht.step.dependOn(options.sdk);
    dht.addPrefixedFileArg("--addon=", options.addon);
    dht.addPrefixedFileArg("--cli=", options.cli);
    step.dependOn(&dht.step);
    options.all.dependOn(&dht.step);
    var previous: *std.Build.Step = &dht.step;
    for ([_][]const u8{ "bun", "node" }) |runtime| {
        for ([_][]const u8{
            "sdk/tests/session_controls_network.ts",
            "sdk/tests/v2_wide_selection_network.ts",
            "sdk/tests/scale_network.ts",
            "sdk/tests/session_engine_network.ts",
            "sdk/tests/tofu_parity_network.ts",
            "sdk/tests/tofu_swarm_network.ts",
            "sdk/tests/utp_only_network.ts",
            "sdk/tests/tofu_transport_network.ts",
            "sdk/tests/v2_seed_lifecycle_network.ts",
            "sdk/tests/rtc_transfer_network.ts",
            "sdk/tests/seed_tracker_replace_network.ts",
            "sdk/tests/long_tracker_list_network.ts",
            "sdk/tests/super_seed_swarm_network.ts",
            "sdk/tests/dht_hostname_bootstrap_network.ts",
            "sdk/tests/proxy_seed_network.ts",
        }) |script| {
            const command = b.addSystemCommand(&.{ runtime, script, runtime });
            command.step.dependOn(options.sdk);
            command.step.dependOn(previous);
            previous = &command.step;
            command.addPrefixedFileArg("--addon=", options.addon);
            step.dependOn(&command.step);
            options.all.dependOn(&command.step);
        }
    }
}

const utp_reference_source = "tests/integration/utp_reference.cc";
const download_reference_source = "tests/reference/download_libtorrent.cc";

const ReferenceCommand = struct {
    name: []const u8,
    source: []const u8,
    reference: []const u8,
};

fn add_reference_command(
    b: *std.Build,
    options: ReferenceCommand,
    argv: []const []const u8,
) *std.Build.Step.Run {
    const run = b.addSystemCommand(&.{
        "python3",
        "-I",
        "tests/reference/reference_command.py",
    });
    run.has_side_effects = true;
    run.addArg(b.fmt("--name={s}", .{options.name}));
    run.addPrefixedFileArg("--source=", b.path(options.source));
    run.addPrefixedDirectoryArg("--cache=", std.Build.LazyPath.cache_root.path(b, "zt-reference"));
    if (options.reference.len != 0) run.addArg(b.fmt("--reference={s}", .{options.reference}));
    run.addArg("--");
    run.addArgs(argv);
    return run;
}

const LibtorrentInterop = struct {
    name: []const u8,
    suite: []const u8,
    probe: []const u8,
    source: []const u8,
    description: []const u8,
};

fn add_libtorrent_interop_steps(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const evidence = b.option(
        []const u8,
        "libtorrent-interop-evidence",
        "Directory receiving libtorrent interop JSON verdicts",
    );
    for ([_]LibtorrentInterop{
        .{
            .name = "test-libtorrent-mse",
            .suite = "mse",
            .probe = "src/mse_probe.zig",
            .source = "tests/reference/mse_libtorrent.cc",
            .description = "Run forced-RC4 MSE over TCP and uTP against libtorrent 2.1.2",
        },
        .{
            .name = "test-libtorrent-ip-filter",
            .suite = "ip-filter",
            .probe = "src/ip_filter_probe.zig",
            .source = "tests/reference/ip_filter_libtorrent.cc",
            .description = "Compare IP filter decisions against libtorrent 2.1.2",
        },
        .{
            .name = "test-libtorrent-holepunch",
            .suite = "holepunch",
            .probe = "src/holepunch_probe.zig",
            .source = "tests/reference/holepunch_libtorrent.cc",
            .description = "Relay Zig BEP 55 rendezvous frames through libtorrent 2.1.2",
        },
        .{
            .name = "test-libtorrent-resume",
            .suite = "resume",
            .probe = "src/resume_probe.zig",
            .source = "tests/reference/resume_libtorrent.cc",
            .description = "Round-trip resume files with libtorrent 2.1.2 read/write_resume_data",
        },
        .{
            .name = "test-libtorrent-settings",
            .suite = "settings",
            .probe = "src/settings_probe.zig",
            .source = "tests/reference/settings_libtorrent.cc",
            .description = "Round-trip settings_pack session params with libtorrent 2.1.2",
        },
        .{
            .name = "test-libtorrent-ssl",
            .suite = "ssl",
            .probe = "src/ssl_probe.zig",
            .source = "tests/reference/ssl_libtorrent.cc",
            .description = "Run SSL torrent transfers against libtorrent 2.1.2",
        },
    }) |interop| {
        const probe = b.addExecutable(.{
            .name = b.fmt("{s}-probe", .{interop.suite}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(interop.probe),
                .target = target,
                .optimize = optimize,
            }),
        });
        const run = b.addSystemCommand(&.{
            "python3",
            "-I",
            "tests/reference/libtorrent_interop.py",
            interop.suite,
        });
        run.has_side_effects = true;
        run.addPrefixedFileArg("--probe=", probe.getEmittedBin());
        run.addPrefixedFileArg("--source=", b.path(interop.source));
        run.addPrefixedFileArg("--script=", b.path("tests/reference/libtorrent_interop.py"));
        _ = run.addPrefixedOutputDirectoryArg("--work=", "work");
        if (evidence) |directory|
            run.addArg(b.fmt("--evidence={s}/{s}.json", .{ directory, interop.suite }));
        b.step(interop.name, interop.description).dependOn(&run.step);
    }
}
