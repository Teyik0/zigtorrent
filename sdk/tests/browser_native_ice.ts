import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { Browser } from "./browser_cdp";
import { GatherProxy } from "./native_gather_proxy";
import { SdpReference } from "./native_sdp_reference";
import { TurnReference } from "./native_turn_reference";
import { bounded } from "./v2_peer_fixture";

type Event = { event: string; port?: number; [name: string]: unknown };
const dtls = process.argv.includes("--dtls");
const native_dtls_role =
    process.argv.find((value) => value.startsWith("--dtls-role="))?.slice(12) ?? "client";
assert(["client", "server"].includes(native_dtls_role));
assert(dtls || native_dtls_role === "client");
const native_stream = native_dtls_role === "server" ? 1 : 0;
const browser_stream = 1 - native_stream;
const inspect_sctp = process.argv.includes("--inspect-sctp");
const sctp_mode = process.argv.find((value) => value.startsWith("--sctp="))?.slice(7) ?? "none";
assert(
    [
        "none",
        "responder",
        "initiator",
        "drop-init-ack",
        "drop-cookie-ack",
        "receive",
        "receive-loss",
        "receive-reorder",
        "duplex",
        "duplex-loss",
        "duplex-reorder",
        "channel-browser",
        "channel-native",
        "channel-browser-loss",
        "channel-native-loss",
        "channel-close-browser",
        "channel-close-native",
        "channel-close-browser-loss",
        "channel-close-native-loss",
        "channel-close-reuse",
        "channel-cancel",
        "channel-association",
        "channel-association-data-loss",
        "channel-association-shutdown-loss",
        "channel-association-complete-loss",
    ].includes(sctp_mode)
);
const in_band = sctp_mode.startsWith("channel-");
const cancel_network = sctp_mode === "channel-cancel";
const close_association = sctp_mode.startsWith("channel-association");
const close_channel = sctp_mode.startsWith("channel-close-");
const send_data = sctp_mode.startsWith("duplex") || in_band;
const receive_data = sctp_mode.startsWith("receive") || send_data;
const fault = process.argv.find((value) => value.startsWith("--fault="))?.slice(8) ?? "none";
assert(["none", "native-fingerprint", "browser-fingerprint", "drop-first-dtls"].includes(fault));
assert(dtls || fault === "none");
assert(!inspect_sctp || (dtls && fault === "none"));
assert(
    sctp_mode === "none" ||
        (dtls && (fault === "none" || fault.endsWith("fingerprint")) && !inspect_sctp)
);
const expected_rejection = fault.endsWith("fingerprint");
const probe_path = resolve(
    process.argv.find((value) => value.startsWith("--probe="))?.slice(8) ??
        (dtls ? "zig-out/bin/webrtc-probe" : "zig-out/bin/ice-probe")
);
const browser_path = resolve(
    process.argv.find((value) => value.startsWith("--browser="))?.slice(10) ??
        "/Applications/Helium.app/Contents/MacOS/Helium"
);
const external_browser = process.argv.includes("--external-browser");
const sdp_probe = process.argv.find((value) => value.startsWith("--sdp-probe="))?.slice(12);
assert(sdp_probe === undefined || dtls);
let sdp_reference: SdpReference | undefined;
const gather_mode = process.argv.find((value) => value.startsWith("--gather="))?.slice(9);
const gather_output = resolve(
    process.argv.find((value) => value.startsWith("--evidence="))?.slice(11) ?? "/tmp/native-gather"
);
assert(gather_mode === undefined || ["forward", "loss"].includes(gather_mode));
assert(gather_mode === undefined || (dtls && in_band && !expected_rejection));
let gather_proxy: GatherProxy | undefined;
const turn_mode = process.argv.find((value) => value.startsWith("--turn="))?.slice(7);
assert(turn_mode === undefined || ["relay", "loss", "password", "permission"].includes(turn_mode));
assert(turn_mode === undefined || (dtls && in_band && !gather_mode));
let turn_reference: TurnReference | undefined;
const turn_start_failure = turn_mode === "password" || turn_mode === "permission";

class Probe {
    readonly ready = Promise.withResolvers<Event>();
    readonly exited = Promise.withResolvers<void>();
    readonly child: ChildProcess;
    readonly events: Event[] = [];
    stderr = "";
    private pending = "";
    private bytes = 0;

    constructor(args: string[]) {
        this.ready.promise.catch(() => undefined);
        this.exited.promise.catch(() => undefined);
        this.child = spawn(probe_path, args, { stdio: ["ignore", "pipe", "pipe"] });
        this.child.stdout?.on("data", (bytes: Buffer) => {
            try {
                this.accept(bytes);
            } catch (cause) {
                this.ready.reject(cause);
                this.exited.reject(cause);
                this.child.kill("SIGTERM");
            }
        });
        this.child.stderr?.on("data", (bytes: Buffer) => {
            this.stderr = (this.stderr + bytes.toString()).slice(0, 65_536);
        });
        this.child.once("error", (cause) => {
            this.ready.reject(cause);
            this.exited.reject(cause);
        });
        this.child.once("close", (code, signal) => {
            if (code === 0) {
                this.exited.resolve();
            } else {
                const error = new Error(`NativeProbeExit:${code}:${signal}:${this.stderr}`);
                this.ready.reject(error);
                this.exited.reject(error);
            }
        });
    }

    private accept(bytes: Buffer): void {
        this.bytes += bytes.length;
        assert(this.bytes <= 65_536, "NativeProbeOutputLimit");
        this.pending += bytes.toString();
        for (;;) {
            const index = this.pending.indexOf("\n");
            if (index < 0) {
                return;
            }
            assert(
                this.events.length < 16 + (turn_mode ? 2 : 0) + (gather_mode ? 1 : 0),
                "NativeProbeEventLimit"
            );
            const event = JSON.parse(this.pending.slice(0, index)) as Event;
            this.pending = this.pending.slice(index + 1);
            this.events.push(event);
            if (event.event === "listening") {
                this.ready.resolve(event);
            }
        }
    }

    async close(): Promise<void> {
        if (this.child.exitCode !== null || this.child.signalCode !== null) {
            return;
        }
        this.child.kill("SIGTERM");
        await bounded(
            this.exited.promise.catch(() => undefined),
            2000
        );
    }
}

const built = await Bun.build({
    entrypoints: [fileURLToPath(new URL("./browser_native_ice_page.ts", import.meta.url))],
    target: "browser",
});
assert(built.success, String(built.logs));
const page = await built.outputs[0]?.text();
assert(page);
let probe: Probe | undefined;
let starting = false;
let family = "ip4";
let role_conflict = false;
let run = "";
let completion = Promise.withResolvers<{
    ok: boolean;
    report?: Record<string, unknown>;
    error?: string;
}>();
type BrowserOffer = {
    ufrag: string;
    password: string;
    family: string;
    fingerprint?: string;
    sdp?: string;
};

const local = { password: randomBytes(24).toString("base64"), ufrag: "ztNative" };
async function start(request: Request): Promise<Response> {
    assert(!starting, "DuplicateNativeProbe");
    starting = true;
    const text = await request.text();
    assert(text.length <= (sdp_probe ? 65_536 : 1024), "NativeProbeRequestLimit");
    let remote = JSON.parse(text) as BrowserOffer;
    if (sdp_probe) {
        assert(typeof remote.sdp === "string" && remote.sdp.length <= 32_768);
        sdp_reference = new SdpReference({
            binary: resolve(sdp_probe),
            offer: remote.sdp,
            prefix: `${gather_output}/${family}-${role_conflict}`,
        });
        remote = { ...(await sdp_reference.inspect()), family: remote.family };
    }
    assert(remote.family === family && ["ip4", "ip6"].includes(family));
    assert(typeof remote.ufrag === "string" && remote.ufrag.length <= 64);
    assert(typeof remote.password === "string" && remote.password.length <= 256);
    const host = family === "ip6" ? "::1" : "127.0.0.1";
    const address = family === "ip6" ? "[::1]:0" : "127.0.0.1:0";
    if (gather_mode) {
        gather_proxy = await GatherProxy.start(
            family,
            `${gather_output}/${family}-${role_conflict}`,
            gather_mode === "loss"
        );
    }
    if (turn_mode) {
        turn_reference = await TurnReference.start(
            family,
            `${gather_output}/${family}-${role_conflict}`,
            turn_mode
        );
    }
    const args = probe_arguments(remote, address);
    probe = new Probe(args);
    const ready = await bounded(probe.ready.promise, gather_mode || turn_mode ? 12_000 : 4000);
    assert(typeof ready.port === "number" && ready.port > 0 && ready.port <= 65_535);
    if (dtls) {
        assert(ready.dtls_role === native_dtls_role);
        assert(typeof ready.fingerprint === "string" && ready.fingerprint.length === 103);
    }
    const fingerprint =
        fault === "browser-fingerprint" && typeof ready.fingerprint === "string"
            ? damaged(ready.fingerprint)
            : ready.fingerprint;
    const port = turn_reference
        ? relay_port(probe.events)
        : (gather_proxy?.back.address().port ?? ready.port);
    const sdp_answer = sdp_reference
        ? await native_answer({ fingerprint, host, port, ready })
        : undefined;
    return Response.json({
        dtls_role: native_dtls_role,
        fingerprint,
        host,
        kind: candidate_kind(),
        port,
        related_port: ready.port,
        sdp: sdp_answer,
        ...local,
    });
}

function native_answer(options: {
    host: string;
    port: number;
    fingerprint?: unknown;
    ready: Event;
}): Promise<string> {
    assert(sdp_reference && probe && typeof options.fingerprint === "string");
    const endpoint = (port: number) =>
        options.host.includes(":") ? `[${options.host}]:${port}` : `${options.host}:${port}`;
    const turn_ready = probe.events.find((event) => event.event === "turn-ready");
    const kind = candidate_kind();
    let related = "-";
    if (turn_ready) {
        assert(typeof turn_ready.mapped === "string");
        related = turn_ready.mapped;
    } else if (kind !== "host") {
        related = endpoint(Number(options.ready.port));
    }
    return sdp_reference.answer({
        address: endpoint(options.port),
        fingerprint: options.fingerprint,
        kind: kind === "srflx" ? "server_reflexive" : kind,
        password: local.password,
        related,
        setup: native_dtls_role === "server" ? "passive" : "active",
        ufrag: local.ufrag,
    });
}

function probe_arguments(remote: BrowserOffer, address: string): string[] {
    const args = [address, local.ufrag, local.password, remote.ufrag, remote.password];
    if (dtls) {
        assert(typeof remote.fingerprint === "string" && remote.fingerprint.length === 103);
        args.push(
            fault === "native-fingerprint" ? damaged(remote.fingerprint) : remote.fingerprint
        );
    }
    args.push("18000");
    if (role_conflict) {
        args.push("controlling", "18446744073709551615");
    } else if (
        fault === "drop-first-dtls" ||
        inspect_sctp ||
        sctp_mode !== "none" ||
        native_dtls_role === "server"
    ) {
        args.push("controlled", "2");
    }
    if (fault === "drop-first-dtls") {
        args.push("drop-first-dtls");
    } else if (inspect_sctp) {
        args.push("inspect-sctp");
    } else if (sctp_mode !== "none") {
        args.push(`sctp-${sctp_mode}`);
    }
    if (native_dtls_role === "server" || gather_proxy || turn_reference) {
        if (args.length === 9) {
            args.push("dtls-only");
        }
        args.push(native_dtls_role);
    }
    if (gather_proxy) {
        args.push(gather_proxy.endpoint("front"));
    }
    if (turn_reference) {
        args.push(
            turn_reference.endpoint(),
            turn_reference.username,
            turn_mode === "password" ? "wrong-fixture-password" : turn_reference.password,
            turn_reference.peer_endpoint()
        );
    }
    return args;
}

function candidate_kind(): "relay" | "srflx" | "host" {
    if (turn_mode) {
        return "relay";
    }
    if (gather_mode) {
        return "srflx";
    }
    return "host";
}

function relay_port(events: Event[]): number {
    const ready = events.find((event) => event.event === "turn-ready");
    assert(typeof ready?.relayed === "string");
    const port = Number(ready.relayed.slice(ready.relayed.lastIndexOf(":") + 1));
    assert(Number.isInteger(port) && port > 0 && port <= 65_535);
    return port;
}

async function verify_turn_start_failure(result: { ok: boolean; error?: string }): Promise<void> {
    assert(probe && turn_reference);
    assert(!result.ok && result.error?.includes("NativeProbeStart:400"));
    assert(
        await bounded(
            probe.exited.promise.then(
                () => false,
                () => true
            ),
            15_000
        )
    );
    const expected = turn_mode === "password" ? "TurnAuthenticationFailed" : "TurnPermissionDenied";
    assert.equal(probe.stderr, `error: ${expected}\n`);
    assert.equal(probe.events.length, 0);
    const data = turn_reference.packets.filter(
        (packet) => packet.direction === "native" && packet.hex.startsWith("0016")
    );
    assert.equal(data.length, 0);
    process.stdout.write(
        `${JSON.stringify({
            browser_error: result.error,
            expected_failure: expected,
            family,
            native: probe.events,
            native_stderr: probe.stderr,
            role_conflict,
        })}\n`
    );
}

function damaged(fingerprint: string): string {
    const digit = fingerprint[8] === "0" ? "1" : "0";
    return `${fingerprint.slice(0, 8)}${digit}${fingerprint.slice(9)}`;
}
const server = Bun.serve({
    async fetch(request) {
        try {
            const url = new URL(request.url);
            if (url.pathname === "/") {
                return new Response('<script type="module" src="/page.js"></script>', {
                    headers: { "Content-Type": "text/html" },
                });
            }
            if (url.pathname === "/page.js") {
                return new Response(page, {
                    headers: { "Content-Type": "text/javascript" },
                });
            }
            if (url.searchParams.get("run") !== run) {
                return new Response("stale run", { status: 409 });
            }
            if (url.pathname === "/native") {
                return await start(request);
            }
            if (url.pathname === "/native-shutdown") {
                return Response.json({
                    complete_sent:
                        probe?.events.filter(
                            (event) => event.event === "shutdown-sent" && event.kind === 14
                        ).length ?? 0,
                });
            }
            if (url.pathname === "/native-finished") {
                assert(probe);
                if (expected_rejection) {
                    const succeeded = await bounded(
                        probe.exited.promise.then(
                            () => true,
                            () => false
                        ),
                        20_000
                    );
                    assert(!succeeded, "ExpectedNativeRejection");
                    return Response.json({ expected_rejection: true });
                }
                await bounded(probe.exited.promise, 20_000);
                return new Response("ok");
            }
            if (url.pathname === "/result") {
                const text = await request.text();
                assert(text.length <= 32_768);
                completion.resolve(JSON.parse(text));
                return new Response("ok");
            }
            return new Response("not found", { status: 404 });
        } catch (cause) {
            if (!turn_start_failure) {
                completion.reject(cause);
            }
            return new Response(String(cause), { status: 400 });
        }
    },
    hostname: "127.0.0.1",
    idleTimeout: 30,
    port: 0,
});
let browser: Browser | undefined;
try {
    const cases =
        fault === "none" &&
        !sctp_mode.startsWith("drop-") &&
        !sctp_mode.startsWith("receive-") &&
        !sctp_mode.startsWith("duplex-") &&
        !sctp_mode.endsWith("-loss")
            ? [
                  { conflict: false, family: "ip4" },
                  { conflict: false, family: "ip6" },
                  { conflict: true, family: "ip4" },
              ]
            : [{ conflict: false, family: "ip4" }];
    for (const next of cases) {
        ({ family } = next);
        const { conflict } = next;
        role_conflict = conflict;
        run = randomBytes(16).toString("hex");
        completion = Promise.withResolvers();
        starting = false;
        const parameters = new URLSearchParams({
            conflict: String(role_conflict),
            dtls: String(dtls),
            dtls_role: native_dtls_role,
            family,
            fault,
            gather: String(Boolean(gather_mode)),
            native_sdp: String(Boolean(sdp_probe)),
            run,
            sctp: sctp_mode,
            turn: String(Boolean(turn_mode)),
        });
        const url = `${server.url.href}?${parameters}`;
        if (external_browser) {
            process.stdout.write(`${JSON.stringify({ event: "awaiting-browser", url })}\n`);
        } else {
            browser = await Browser.start(browser_path);
            await browser.visit(url);
        }
        const result = await bounded(completion.promise, external_browser ? 120_000 : 25_000);
        if (turn_start_failure) {
            await verify_turn_start_failure(result);
            await turn_reference?.stop();
            turn_reference = undefined;
            await browser?.close();
            browser = undefined;
            probe = undefined;
            continue;
        }
        assert(result.ok, result.error ?? "NativeIceBrowserFailure");
        assert(probe);
        const rejection = await bounded(
            probe.exited.promise.then(
                () => undefined,
                (cause: unknown) => {
                    if (!expected_rejection) {
                        throw cause;
                    }
                    return String(cause);
                }
            ),
            20_000
        );
        if (expected_rejection) {
            assert(rejection, "ExpectedNativeRejection");
            if (fault === "native-fingerprint") {
                assert(rejection.includes("DtlsFingerprintMismatch"), rejection);
            }
            assert(!probe.events.some((event) => event.event === "dtls-connected"));
        }
        assert(
            probe.events.some(
                (event) =>
                    event.event === "nominated" &&
                    event.role === (conflict ? "controlling" : "controlled")
            )
        );
        if (role_conflict) {
            assert(
                probe.events.some(
                    (event) => event.event === "finished" && Number(event.role_conflicts_sent) > 0
                )
            );
        }
        if (dtls && !expected_rejection) {
            const pair = result.report?.pair as { dtls_role?: unknown } | undefined;
            assert(pair?.dtls_role === (native_dtls_role === "server" ? "client" : "server"));
            assert(
                probe.events.some(
                    (event) =>
                        event.event === "dtls-connected" && event.dtls_role === native_dtls_role
                )
            );
            if (native_dtls_role === "server") {
                assert(
                    probe.events.some(
                        (event) =>
                            event.event === "dtls-connected" && Number(event.cookie_challenges) > 0
                    )
                );
            }
            assert(
                probe.events.some(
                    (event) => event.event === "finished" && Number(event.application_bytes) > 0
                )
            );
            if (sctp_mode !== "none") {
                assert(probe.events.some((event) => event.event === "sctp-established"));
                if (cancel_network) {
                    const canceled = probe.events.find(
                        (event) => event.event === "network-canceled"
                    );
                    assert(
                        canceled?.cleared === true &&
                            canceled.generated === 1 &&
                            canceled.acked === 0
                    );
                    assert(result.report?.network_canceled === true);
                    assert(result.report?.dtls_survived_cancel === true);
                    assert(!probe.events.some((event) => event.event === "data-acked"));
                } else if (receive_data) {
                    const received = probe.events.find((event) => event.event === "data-received");
                    assert(received && received.bytes === 524_288 && received.messages === 8);
                    assert(received.sha256 === result.report?.receive_sha256);
                    assert(result.report?.datachannel_ready === true);
                    if (sctp_mode.startsWith("receive-")) {
                        assert(received.fault_used === true);
                    }
                    if (send_data) {
                        const acked: Event | undefined = probe.events.find(
                            (event) => event.event === "data-acked"
                        );
                        assert(acked && acked.bytes === 524_288 && acked.messages === 8);
                        assert(acked.sha256 === result.report?.send_sha256);
                        if (
                            (!(close_channel || close_association) &&
                                sctp_mode.endsWith("-loss")) ||
                            sctp_mode === "duplex-reorder"
                        ) {
                            assert(acked.fault_used === true);
                        }
                        if (!(close_channel || close_association) && sctp_mode.endsWith("-loss")) {
                            assert(Number(acked.retransmitted) > 0);
                        }
                        if (in_band) {
                            assert(received.small_messages === 3 && acked.small_messages === 3);
                            assert(result.report?.channel_negotiated === false);
                            const opened = probe.events.find(
                                (event) => event.event === "dcep-ready"
                            );
                            const native_opens =
                                sctp_mode.startsWith("channel-native") ||
                                sctp_mode.startsWith("channel-close-native");
                            assert(opened && opened.local_opener === native_opens);
                            assert(
                                opened.stream === (native_opens ? native_stream : browser_stream)
                            );
                            assert(result.report?.channel_id === opened.stream);
                            if (native_opens) {
                                assert(opened.ack_received === true);
                            }
                            if (
                                !(close_channel || close_association) &&
                                sctp_mode.endsWith("-loss")
                            ) {
                                assert(acked.dropped_control === true);
                                assert(Number(acked.timeout_errors_peak) > 0);
                            }
                            if (close_channel) {
                                const expected = sctp_mode.endsWith("reuse") ? 2 : 1;
                                const closed = probe.events.filter(
                                    (event) => event.event === "channel-closed"
                                );
                                assert(closed.length === expected);
                                assert(result.report?.close_events === expected);
                                assert(result.report?.association_survived_close === true);
                                assert(
                                    probe.events.some(
                                        (event) =>
                                            event.event === "sctp-established" &&
                                            event.reconfiguration === true
                                    )
                                );
                                for (const event of closed) {
                                    assert(event.receiver_ssn === 0 && event.sender_ssn === 0);
                                }
                                if (sctp_mode.endsWith("-loss")) {
                                    assert(closed.at(-1)?.dropped === 2);
                                }
                                if (sctp_mode === "channel-close-native-loss") {
                                    assert(Number(closed.at(-1)?.retransmitted) >= 2);
                                }
                                if (expected === 2) {
                                    assert(result.report?.stream_reused === true);
                                    assert(
                                        probe.events.filter((event) => event.event === "dcep-ready")
                                            .length === 2
                                    );
                                }
                            }
                        }
                    }
                } else {
                    assert(
                        probe.events.some(
                            (event) => event.event === "dcep-open" && event.ppid === 50
                        )
                    );
                }
                if (close_association) {
                    assert(result.report?.association_protocol_closed === true);
                    assert(result.report?.dtls_survived_shutdown === true);
                    assert(
                        probe.events.some(
                            (event) =>
                                event.event === "association-closed" && event.graceful === true
                        )
                    );
                    const pending = probe.events.find(
                        (event) => event.event === "shutdown-pending"
                    );
                    assert(Number(pending?.retained_chunks) > 0);
                    const shutdown = probe.events.filter(
                        (event) => event.event === "shutdown-sent"
                    );
                    assert(shutdown.some((event) => event.kind === 7));
                    assert(shutdown.some((event) => event.kind === 14));
                    assert(shutdown.every((event: Event) => event.acked_messages === 8));
                    if (
                        sctp_mode.endsWith("shutdown-loss") ||
                        sctp_mode.endsWith("complete-loss")
                    ) {
                        assert(shutdown.filter((event) => event.dropped === true).length === 1);
                    }
                    if (sctp_mode.endsWith("complete-loss")) {
                        assert(shutdown.filter((event) => event.kind === 14).length >= 2);
                    }
                    if (sctp_mode.endsWith("data-loss")) {
                        const acked: Event | undefined = probe.events.find(
                            (event) => event.event === "data-acked"
                        );
                        assert(acked?.fault_used === true && Number(acked.retransmitted) > 0);
                    }
                }
                if (sctp_mode.startsWith("drop-")) {
                    assert(
                        probe.events.some(
                            (event) =>
                                event.event === "sctp-established" &&
                                event.dropped_handshake === true
                        )
                    );
                }
            }
            if (inspect_sctp) {
                assert(
                    probe.events.some(
                        (event) =>
                            event.event === "sctp-init" &&
                            event.source_port === 5000 &&
                            event.destination_port === 5000 &&
                            Number(event.initiate_tag) > 0 &&
                            Number(event.receiver_window_bytes) >= 1500 &&
                            typeof event.hex === "string"
                    )
                );
            }
            if (fault === "drop-first-dtls") {
                assert(
                    probe.events.some(
                        (event) => event.event === "finished" && event.dropped_dtls === 1
                    )
                );
            }
        }
        if (!expected_rejection) {
            assert(
                probe.events.some(
                    (event) =>
                        event.event === "finished" &&
                        event.pool_used === 0 &&
                        event.pool_calls_after_start === 0 &&
                        (cancel_network || event.consent_renewed === true)
                ),
                JSON.stringify(probe.events)
            );
        }
        gather_proxy?.verify(probe.events, result.report?.pair);
        turn_reference?.verify(
            probe.events,
            result.report?.pair,
            cancel_network || expected_rejection
        );
        process.stdout.write(
            `${JSON.stringify({
                family,
                fault,
                native_dtls_role,
                role_conflict,
                sctp_mode,
                ...result.report,
                native: probe.events,
                rejection,
            })}\n`
        );
        await gather_proxy?.stop();
        gather_proxy = undefined;
        await turn_reference?.stop();
        turn_reference = undefined;
        await browser?.close();
        browser = undefined;
        probe = undefined;
    }
} catch (cause) {
    process.stderr.write(
        `${JSON.stringify({
            family,
            native: probe?.events,
            role_conflict,
            stderr: probe?.stderr,
        })}\n`
    );
    throw cause;
} finally {
    await turn_reference?.stop();
    await gather_proxy?.stop();
    await browser?.close();
    await probe?.close();
    await server.stop(true);
}
