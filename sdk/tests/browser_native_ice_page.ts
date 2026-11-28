import { bounded, check } from "./browser_peer";

const connections = new Set<RTCPeerConnection>();
const run_pattern = /^[\da-f]{32}$/u;
const dtls = new URL(location.href).searchParams.get("dtls") === "true";
const fault = new URL(location.href).searchParams.get("fault") ?? "none";
const sctp = (new URL(location.href).searchParams.get("sctp") ?? "none") !== "none";
const sctp_mode = new URL(location.href).searchParams.get("sctp") ?? "none";
const native_sdp = new URL(location.href).searchParams.get("native_sdp") === "true";
const native_server = new URL(location.href).searchParams.get("dtls_role") === "server";
const native_stream = native_server ? 1 : 0;
const browser_stream = 1 - native_stream;
const in_band = sctp_mode.startsWith("channel-");
const native_opens =
    sctp_mode.startsWith("channel-native") || sctp_mode.startsWith("channel-close-native");
const cancel_network = sctp_mode === "channel-cancel";
const close_association = sctp_mode.startsWith("channel-association");
const close_channel = sctp_mode.startsWith("channel-close-");
const native_closes = sctp_mode.startsWith("channel-close-native");
const reuse_stream = sctp_mode === "channel-close-reuse";
const send_data = sctp_mode.startsWith("duplex") || in_band;
const receive_data = sctp_mode.startsWith("receive") || send_data;
addEventListener("pagehide", () => {
    for (const connection of connections) {
        connection.close();
    }
});

type Native = {
    port: number;
    ufrag: string;
    password: string;
    host: string;
    kind?: "host" | "srflx" | "relay";
    related_port?: number;
    fingerprint?: string;
    dtls_role?: string;
    sdp?: string;
};

function endpoint(path: string): string {
    const run = new URL(location.href).searchParams.get("run");
    check(run !== null && run_pattern.test(run), "InvalidIceRun");
    return `${path}?run=${run}`;
}

function sdp_field(sdp: string, prefix: string): string {
    const fields = sdp.split("\r\n").filter((line) => line.startsWith(prefix));
    check(fields.length === 1, `IceSdpField:${prefix}`);
    return fields[0]?.slice(prefix.length) ?? "";
}

function answer(native: Native, fingerprint: string): string {
    if (dtls) {
        check(native.dtls_role === (native_server ? "server" : "client"), "NativeDtlsRoleMismatch");
    }
    const family = native.host.includes(":") ? "IP6" : "IP4";
    return [
        "v=0",
        `o=- 1 1 IN ${family} ${native.host}`,
        "s=-",
        "t=0 0",
        "a=group:BUNDLE 0",
        "a=msid-semantic: WMS",
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
        `c=IN ${family} ${native.host}`,
        "a=mid:0",
        `a=ice-ufrag:${native.ufrag}`,
        `a=ice-pwd:${native.password}`,
        `a=fingerprint:${fingerprint}`,
        native_server ? "a=setup:passive" : "a=setup:active",
        "a=sctp-port:5000",
        "a=max-message-size:65536",
        candidate_line(native),
        "a=end-of-candidates",
        "",
    ].join("\r\n");
}

function remote_sdp(native: Native, fingerprint: string): string {
    if (native_sdp) {
        check(typeof native.sdp === "string", "MissingNativeSdp");
        return native.sdp;
    }
    return answer(native, fingerprint);
}

function candidate_line(native: Native): string {
    const reflexive = native.kind === "srflx" || native.kind === "relay";
    const priorities = { host: 2_130_706_431, relay: 16_777_215, srflx: 1_694_498_815 };
    const priority = priorities[native.kind ?? "host"];
    const related = reflexive ? ` raddr ${native.host} rport ${native.related_port}` : "";
    return `a=candidate:1 1 UDP ${priority} ${native.host} ${native.port} typ ${native.kind ?? "host"}${related}`;
}

async function remote_fingerprint(connection: RTCPeerConnection): Promise<string | undefined> {
    const certificate = connection.sctp?.transport.getRemoteCertificates()[0];
    if (!certificate) {
        return undefined;
    }
    const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", certificate));
    const digest = Array.from(hash, (byte) => byte.toString(16).padStart(2, "0").toUpperCase());
    return `sha-256 ${digest.join(":")}`;
}

async function transport_ready(
    connection: RTCPeerConnection,
    state: string | undefined,
    fingerprint?: string
): Promise<boolean> {
    if (!dtls) {
        check(state === "new" || state === "connecting", "UnexpectedNativeDtls");
        return true;
    }
    check(state !== "failed", "NativeDtlsHandshakeFailed");
    if (state !== "connected" || !sctp_ready(connection)) {
        return false;
    }
    const actual = await remote_fingerprint(connection);
    if (!actual) {
        return false;
    }
    check(actual === fingerprint, "NativeFingerprintMismatch");
    return true;
}

function sctp_ready(connection: RTCPeerConnection): boolean {
    if (!sctp) {
        return true;
    }
    check(connection.sctp?.state !== "closed", "NativeSctpClosed");
    return connection.sctp?.state === "connected";
}

function selected_roles(transport: { iceRole?: unknown; dtlsRole?: unknown } | undefined): object {
    check(transport !== undefined, "MissingBrowserTransportStats");
    const conflict = new URL(location.href).searchParams.get("conflict") === "true";
    check(
        transport.iceRole === (conflict ? "controlled" : "controlling"),
        "UnexpectedBrowserIceRole"
    );
    if (dtls) {
        check(
            transport.dtlsRole === (native_server ? "client" : "server"),
            "UnexpectedBrowserDtlsRole"
        );
    }
    return { dtls_role: transport.dtlsRole, ice_role: transport.iceRole };
}

function expected_remote_kind(): string {
    const parameters = new URL(location.href).searchParams;
    if (parameters.get("turn") === "true") {
        return "relay";
    }
    if (parameters.get("gather") === "true") {
        return "srflx";
    }
    return "host";
}

async function selected(connection: RTCPeerConnection, fingerprint?: string): Promise<object> {
    return await bounded(
        (async () => {
            for (let attempt = 0; attempt < 160; attempt += 1) {
                const stats = await connection.getStats();
                const pair = [...stats.values()].find(
                    (item) =>
                        item.type === "candidate-pair" &&
                        item.state === "succeeded" &&
                        item.nominated === true
                );
                if (pair && ["connected", "completed"].includes(connection.iceConnectionState)) {
                    const remote = stats.get(pair.remoteCandidateId);
                    const transport = [...stats.values()].find((item) => item.type === "transport");
                    check(
                        remote?.candidateType === expected_remote_kind(),
                        "NativeIceUnexpectedCandidate"
                    );
                    if (!(await transport_ready(connection, transport?.dtlsState, fingerprint))) {
                        await new Promise<void>((resolve) => setTimeout(resolve, 25));
                        continue;
                    }
                    const roles = selected_roles(transport);
                    return {
                        dtls: transport.dtlsState,
                        ...roles,
                        nominated: pair.nominated,
                        remote_address: remote.address,
                        remote_port: remote.port,
                        remote_type: remote.candidateType,
                        sctp: sctp ? connection.sctp?.state : undefined,
                        state: pair.state,
                    };
                }
                await new Promise<void>((resolve) => setTimeout(resolve, 25));
            }
            throw new Error("NativeIcePairNotNominated");
        })(),
        6000
    );
}

async function rejected(connection: RTCPeerConnection): Promise<object> {
    if (fault === "browser-fingerprint") {
        await bounded(
            (async () => {
                for (let attempt = 0; attempt < 240; attempt += 1) {
                    const state = connection.sctp?.transport.state;
                    check(state !== "connected", "IncorrectFingerprintConnected");
                    if (state === "failed") {
                        return;
                    }
                    await new Promise<void>((resolve) => setTimeout(resolve, 25));
                }
                throw new Error("BrowserFingerprintNotRejected");
            })(),
            7000
        );
    }
    const response = await fetch(endpoint("/native-finished"));
    check(response.ok, "MissingNativeRejection");
    const result = (await response.json()) as { expected_rejection?: boolean };
    check(result.expected_rejection === true, "MissingNativeRejection");
    check(connection.sctp?.transport.state !== "connected", "IncorrectFingerprintConnected");
    return {
        browser: navigator.userAgent,
        datachannel_ready: false,
        dtls: connection.sctp?.transport.state,
        expected_rejection: true,
    };
}

async function suite(): Promise<object> {
    check(isSecureContext, "SecureContextRequired");
    const connection = new RTCPeerConnection({ iceCandidatePoolSize: 0, iceServers: [] });
    connections.add(connection);
    const channel_options: RTCDataChannelInit = { ordered: true };
    if (receive_data && !in_band) {
        channel_options.id = 1;
        channel_options.negotiated = true;
    }
    if (native_opens) {
        channel_options.id = 15;
        channel_options.negotiated = true;
    }
    const channel = connection.createDataChannel(
        in_band ? "zigtorrent-browser" : "ice-only",
        channel_options
    );
    const remote = Promise.withResolvers<RTCDataChannel>();
    remote.promise.catch(() => undefined);
    let receive_native: Promise<string> | undefined;
    let closed: Promise<void> | undefined;
    let close_events = 0;
    const observe_closed = (candidate: RTCDataChannel): Promise<void> =>
        new Promise<void>((resolve) => {
            candidate.addEventListener(
                "close",
                () => {
                    close_events += 1;
                    resolve();
                },
                { once: true }
            );
        });
    const observe = (candidate: RTCDataChannel): void => {
        closed = observe_closed(candidate);
        receive_native = send_data ? receive_native_payload(candidate) : undefined;
        receive_native?.catch(() => undefined);
        remote.resolve(candidate);
    };
    if (native_opens) {
        connection.addEventListener("datachannel", (event) => observe(event.channel), {
            once: true,
        });
    } else {
        observe(channel);
    }
    try {
        await connection.setLocalDescription(await connection.createOffer());
        const sdp = connection.localDescription?.sdp;
        check(typeof sdp === "string", "MissingLocalSdp");
        const response = await fetch(endpoint("/native"), {
            body: JSON.stringify(
                native_sdp
                    ? {
                          family: new URL(location.href).searchParams.get("family"),
                          sdp,
                      }
                    : {
                          family: new URL(location.href).searchParams.get("family"),
                          fingerprint: sdp_field(sdp, "a=fingerprint:"),
                          password: sdp_field(sdp, "a=ice-pwd:"),
                          ufrag: sdp_field(sdp, "a=ice-ufrag:"),
                      }
            ),
            method: "POST",
        });
        check(response.ok, `NativeProbeStart:${response.status}`);
        const native = (await response.json()) as Native;
        const fingerprint = dtls ? native.fingerprint : sdp_field(sdp, "a=fingerprint:");
        check(typeof fingerprint === "string", "MissingNativeFingerprint");
        await connection.setRemoteDescription({
            sdp: remote_sdp(native, fingerprint),
            type: "answer",
        });
        if (fault.endsWith("fingerprint")) {
            const result = await rejected(connection);
            check(channel.readyState !== "open", "IncorrectFingerprintOpenedChannel");
            return result;
        }
        const pair = await selected(connection, native.fingerprint);
        const transfer_channel = await bounded(remote.promise, 6000);
        if (in_band) {
            check(transfer_channel.negotiated === false, "ChannelMustUseDcep");
            check(
                transfer_channel.id === (native_opens ? native_stream : browser_stream),
                "ChannelStreamParity"
            );
            check(transfer_channel.ordered, "ChannelMustBeReliableOrdered");
            check(transfer_channel.maxRetransmits === null, "ChannelMustBeFullyReliable");
            check(transfer_channel.maxPacketLifeTime === null, "ChannelMustBeFullyReliable");
            check(
                transfer_channel.label ===
                    (native_opens ? "zigtorrent-native" : "zigtorrent-browser"),
                "ChannelLabelMismatch"
            );
        }
        if (cancel_network) {
            return await cancel_channel({
                channel: transfer_channel,
                closed,
                connection,
                pair,
            });
        }
        const receive_sha256 = receive_data
            ? await send_receive_payload(transfer_channel)
            : undefined;
        const send_sha256 = await receive_native;
        const { association_survived_close, stream_reused } = await finish_channel(
            connection,
            transfer_channel,
            closed,
            observe_closed
        );
        const association = close_association
            ? await association_closed(connection, transfer_channel)
            : {};
        const finished = await fetch(endpoint("/native-finished"));
        check(finished.ok, `NativeProbeFinish:${finished.status}`);
        if (!receive_data) {
            check(channel.readyState !== "open", "IceIsNotADataChannel");
        }
        return {
            ...association,
            association_survived_close,
            browser: navigator.userAgent,
            channel_id: transfer_channel.id,
            channel_negotiated: transfer_channel.negotiated,
            close_events,
            datachannel_ready: receive_data,
            pair,
            receive_sha256,
            send_sha256,
            stream_reused,
        };
    } finally {
        channel.close();
        connection.close();
    }
}

async function cancel_channel(options: {
    channel: RTCDataChannel;
    closed: Promise<void> | undefined;
    connection: RTCPeerConnection;
    pair: object;
}): Promise<object> {
    for (let attempt = 0; attempt < 200 && options.channel.readyState !== "open"; attempt += 1) {
        check(options.channel.readyState !== "closed", "CancelChannelClosedBeforeRequest");
        await new Promise<void>((resolve) => setTimeout(resolve, 10));
    }
    check(options.channel.readyState === "open", "CancelChannelNotOpen");
    options.channel.send("cancel-now");
    check(options.closed !== undefined, "MissingChannelCloseObserver");
    const state_after_close = await bounded(
        options.closed.then((): RTCDataChannelState => options.channel.readyState),
        6000
    );
    check(state_after_close === "closed", "CanceledChannelNotClosed");
    check(options.connection.sctp?.transport.state === "connected", "DtlsClosedBeforeCancel");
    const finished = await fetch(endpoint("/native-finished"));
    check(finished.ok, "NativeCancelFinishFailed");
    return { dtls_survived_cancel: true, network_canceled: true, pair: options.pair };
}

async function association_closed(
    connection: RTCPeerConnection,
    channel: RTCDataChannel
): Promise<object> {
    for (let attempt = 0; attempt < 500; attempt += 1) {
        const response = await fetch(endpoint("/native-shutdown"));
        check(response.ok, "NativeShutdownStatusFailed");
        const state = (await response.json()) as { complete_sent?: number };
        const expected = sctp_mode.endsWith("complete-loss") ? 2 : 1;
        if (typeof state.complete_sent === "number" && state.complete_sent >= expected) {
            check(
                connection.sctp?.transport.state === "connected",
                "DtlsClosedInsteadOfAssociation"
            );
            return {
                association_api_state: connection.sctp.state,
                association_protocol_closed: true,
                channel_api_state: channel.readyState,
                dtls_survived_shutdown: true,
            };
        }
        await new Promise<void>((resolve) => setTimeout(resolve, 10));
    }
    throw new Error("AssociationShutdownTimeout");
}

async function finish_channel(
    connection: RTCPeerConnection,
    channel: RTCDataChannel,
    closed: Promise<void> | undefined,
    observe_closed: (candidate: RTCDataChannel) => Promise<void>
): Promise<{ association_survived_close?: boolean; stream_reused: boolean }> {
    if (!close_channel) {
        return { stream_reused: false };
    }
    check(closed !== undefined, "MissingChannelCloseObserver");
    if (!native_closes) {
        channel.close();
    }
    await bounded(closed, 10_000);
    check(channel.readyState === "closed", "ChannelDidNotClose");
    check(connection.sctp?.state === "connected", "AssociationClosedInsteadOfStream");
    check(connection.sctp.transport.state === "connected", "DtlsClosedInsteadOfStream");
    if (reuse_stream) {
        const reused = connection.createDataChannel("zigtorrent-browser", {
            id: browser_stream,
            ordered: true,
        });
        const closed_again = observe_closed(reused);
        await probe_reused_channel(reused);
        reused.close();
        await bounded(closed_again, 6000);
        check(connection.sctp.state === "connected", "AssociationClosedInsteadOfStream");
        check(connection.sctp.transport.state === "connected", "DtlsClosedInsteadOfStream");
    }
    return { association_survived_close: true, stream_reused: reuse_stream };
}

async function probe_reused_channel(channel: RTCDataChannel): Promise<void> {
    const received = Promise.withResolvers<void>();
    channel.addEventListener(
        "message",
        (event: MessageEvent<unknown>) => {
            if (event.data === "reuse-ok") {
                received.resolve();
            } else {
                received.reject(new Error("ReusedChannelDataMismatch"));
            }
        },
        { once: true }
    );
    const opened = Promise.withResolvers<void>();
    channel.addEventListener("open", () => opened.resolve(), { once: true });
    await bounded(opened.promise, 6000);
    check(channel.id === browser_stream && !channel.negotiated, "ReusedChannelMustUseDcep");
    channel.send("reuse");
    await bounded(received.promise, 6000);
}

async function send_receive_payload(channel: RTCDataChannel): Promise<string> {
    return await bounded(
        (async () => {
            for (let attempt = 0; attempt < 200 && channel.readyState !== "open"; attempt += 1) {
                check(channel.readyState !== "closed", "ReceiveChannelClosed");
                await new Promise<void>((resolve) => setTimeout(resolve, 10));
            }
            check(channel.readyState === "open", "ReceiveChannelNotOpen");
            if (in_band) {
                channel.send("");
                channel.send("café / 漢");
                channel.send(new Uint8Array(0));
            }
            const bytes = new Uint8Array(524_288);
            for (let index = 0; index < bytes.length; index += 1) {
                bytes[index] = (index * 73 + 19) % 251;
            }
            const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
            for (let offset = 0; offset < bytes.length; offset += 65_536) {
                check(channel.readyState === "open", "ReceiveChannelClosed");
                channel.send(bytes.subarray(offset, offset + 65_536));
                while (channel.bufferedAmount > 65_536) {
                    check(channel.readyState === "open", "ReceiveChannelClosed");
                    await new Promise<void>((resolve) => setTimeout(resolve, 5));
                }
            }
            return Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
        })(),
        15_000
    );
}

async function receive_native_payload(channel: RTCDataChannel): Promise<string> {
    channel.binaryType = "arraybuffer";
    const bytes = new Uint8Array(524_288);
    let offset = 0;
    const small_seen = new Set<number>();
    const done = Promise.withResolvers<void>();
    channel.addEventListener("message", (event: MessageEvent<unknown>) => {
        try {
            if (in_band && typeof event.data === "string") {
                const flag = event.data === "" ? 1 : 2;
                check(event.data === "" || event.data === "café / 漢", "NativeTextMismatch");
                check(!small_seen.has(flag), "NativeDuplicateSmallMessage");
                small_seen.add(flag);
                return;
            }
            check(event.data instanceof ArrayBuffer, "NativeDataMustBeBinary");
            const message = new Uint8Array(event.data);
            if (in_band && message.length === 0) {
                check(!small_seen.has(4), "NativeDuplicateSmallMessage");
                small_seen.add(4);
                return;
            }
            check(message.length === 65_536, "NativeDataMessageSize");
            check(offset + message.length <= bytes.length, "NativeDataOverflow");
            for (const [index, byte] of message.entries()) {
                check(byte === ((offset + index) * 53 + 7) % 251, "NativeDataMismatch");
            }
            bytes.set(message, offset);
            offset += message.length;
            if (offset === bytes.length) {
                check(!in_band || small_seen.size === 3, "NativeMissingSmallMessages");
                done.resolve();
            }
        } catch (cause) {
            done.reject(cause);
        }
    });
    channel.addEventListener(
        "close",
        () => {
            if (offset !== bytes.length) {
                done.reject(new Error("NativeTransferCanceled"));
            }
        },
        { once: true }
    );
    await bounded(done.promise, 15_000);
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
    return Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

suite()
    .then((report) =>
        fetch(endpoint("/result"), {
            body: JSON.stringify({ ok: true, report }),
            method: "POST",
        })
    )
    .catch((cause: unknown) =>
        fetch(endpoint("/result"), {
            body: JSON.stringify({ error: String(cause), ok: false }),
            method: "POST",
        })
    );
