import { base64, bounded, check, type Fixture, gate, same } from "./browser_peer.ts";
import { verify_turn_pairs } from "./browser_turn_stats";
import type { Announce } from "./browser_webtorrent_reference.ts";

type Failure = { code: string; message: string; cause: unknown };
type Result<T> = { data: T; error: null } | { data: null; error: Failure };
type Snapshot = {
    phase: string;
    total_bytes: bigint;
    verified_bytes: bigint;
    written_bytes: bigint;
    resumed_bytes: bigint;
    received_bytes: bigint;
    piece_count: number;
    tracker_error: Failure | null;
};
type Download = {
    completion: Promise<Result<Snapshot>>;
    snapshot(): Result<Snapshot>;
    close(): Promise<Result<void>>;
};
type Metadata = Readonly<{
    name: string;
    info_hash: string;
    length_bytes: bigint;
    piece_length_bytes: bigint;
    piece_count: number;
    files: readonly Readonly<{
        length_bytes: bigint;
        offset_bytes: bigint;
        path: readonly string[];
    }>[];
}>;
type IceServer = Readonly<{
    urls: readonly string[];
    username?: string;
    credential?: string;
}>;
let ice_servers: readonly IceServer[] = [];
const relay_evidence: object[] = [];

type Sdk = {
    create_webtorrent_magnet_download(
        binary: ArrayBuffer,
        options: {
            magnet: string;
            tracker_url: string;
            create_storage(metadata: Metadata): Promise<Store>;
            signal?: AbortSignal;
            timeout_ms: number;
            peer_id: Uint8Array<ArrayBuffer>;
            ice_servers: readonly IceServer[];
            ice_transport_policy?: "all" | "relay";
            resume_existing?: boolean;
        }
    ): Promise<Result<Download>>;
    create_webtorrent_download(
        binary: ArrayBuffer,
        options: {
            torrent: Uint8Array<ArrayBuffer>;
            tracker_url: string;
            storage: Store;
            timeout_ms: number;
            peer_id: Uint8Array<ArrayBuffer>;
            ice_servers: readonly IceServer[];
            ice_transport_policy?: "all" | "relay";
            resume_existing?: boolean;
        }
    ): Promise<Result<Download>>;
};
type Torrent = {
    torrentFile: Uint8Array<ArrayBuffer>;
    infoHash: string;
    length: number;
    pieceLength: number;
    done: boolean;
    uploaded: number;
    files: { name: string; length: number }[];
    on(name: "wire", callback: (wire: { uploaded: number }) => void): void;
};
type Client = {
    seed(file: File, options: object, callback: (torrent: Torrent) => void): Torrent;
    on(name: string, callback: (error: Error) => void): void;
    destroy(callback: (error?: Error) => void): void;
};
type WebTorrentModule = { default: new (options: object) => Client };
const mode = new URL(location.href).searchParams.get("mode") ?? "torrent";
const relay_mode = mode === "relay-unavailable";
const turn_invalid = mode === "turn-invalid";
const turn_mode = mode === "turn" || turn_invalid;
const resume_mode = mode === "resume" || mode === "magnet-resume";
const magnet_mode = mode === "magnet" || mode === "magnet-abort" || mode === "magnet-resume";
const sdk_peer_byte =
    new Map([
        ["magnet-abort", 0x37],
        ["magnet-resume", 0x38],
    ]).get(mode) ?? 0x35;
const sdk_peer_hex = sdk_peer_byte.toString(16).repeat(20);
const seed_peer_hex = (
    new Map([
        ["magnet-abort", "62"],
        ["magnet-resume", "63"],
    ]).get(mode) ?? "61"
).repeat(20);
const sdk_announces: Record<string, unknown>[] = [];
const NativeConnection = RTCPeerConnection;
const NativeSocket = WebSocket;
const connections = new Set<RTCPeerConnection>();
const sockets = new Set<WebSocket>();
let channels_created = 0;
const reference_wires: { uploaded: number }[] = [];
globalThis.RTCPeerConnection = class extends NativeConnection {
    constructor(configuration?: RTCConfiguration) {
        if (turn_mode) {
            check(configuration?.iceServers?.length === 1, "TurnServerRequired");
            check(configuration.iceTransportPolicy === "relay", "TurnDirectCandidatesForbidden");
            const urls = configuration.iceServers[0]?.urls;
            check(Array.isArray(urls) && urls.length === 1, "TurnUrlBound");
            check(urls[0] === "turn:127.0.0.1:50047?transport=udp", "PublicTurnForbidden");
        } else {
            check(configuration?.iceServers?.length === 0, "PublicIceForbidden");
        }
        if (configuration?.iceTransportPolicy !== undefined) {
            check(
                configuration.iceTransportPolicy === (relay_mode || turn_mode ? "relay" : "all"),
                "SdkIcePolicy"
            );
        }
        super(configuration);
        check(connections.size < 2, "PeerConnectionBudget");
        connections.add(this);
    }
    override createDataChannel(label: string, options?: RTCDataChannelInit): RTCDataChannel {
        check(++channels_created === 1, "DataChannelBudget");
        return super.createDataChannel(label, options);
    }
};
globalThis.WebSocket = class extends NativeSocket {
    constructor(url: string | URL, protocols?: string | string[]) {
        const parsed = new URL(url);
        check(
            parsed.protocol === "ws:" && parsed.hostname === "127.0.0.1",
            "PublicTrackerForbidden"
        );
        super(url, protocols);
        check(sockets.size < 2, "WebSocketBudget");
        sockets.add(this);
    }
    override send(data: Parameters<WebSocket["send"]>[0]): ReturnType<WebSocket["send"]> {
        if (typeof data === "string") {
            const packet = JSON.parse(data) as Record<string, unknown>;
            if (packet.peer_id === String.fromCharCode(sdk_peer_byte).repeat(20)) {
                check(sdk_announces.length < 32, "SdkAnnounceBudget");
                sdk_announces.push(packet);
            }
        }
        return super.send(data);
    }
};
const run = crypto.randomUUID();
function path(name: string, extra = ""): string {
    return `/${name}?run=${run}${extra}`;
}
function unwrap<T>(result: Result<T>): T {
    if (result.error) {
        throw new Error(`${result.error.code}:${result.error.message}`);
    }
    return result.data;
}
async function delay(milliseconds: number): Promise<void> {
    await new Promise<void>((resolve) => setTimeout(resolve, milliseconds));
}
async function until(predicate: () => boolean): Promise<void> {
    await bounded(
        (async () => {
            while (!predicate()) {
                await delay(10);
            }
        })()
    );
}
class Store {
    readonly expected: Uint8Array<ArrayBuffer>;
    readonly bytes: Uint8Array<ArrayBuffer>;
    readonly entered = gate();
    readonly release = gate();
    writes = 0;
    reads = 0;
    flushed = 0;
    active = 0;

    constructor(expected: Uint8Array<ArrayBuffer>) {
        this.expected = expected;
        this.bytes = new Uint8Array(expected.length);
        if (resume_mode) {
            this.bytes.set(expected.subarray(0, 32_768));
            this.bytes.set(expected.subarray(98_304), 98_304);
        }
    }
    get network_bytes(): number {
        return resume_mode ? 65_536 : this.expected.length;
    }

    read_existing(offset: bigint, destination: Uint8Array<ArrayBuffer>): Promise<boolean> {
        this.reads += 1;
        if (offset === 65_536n) {
            return Promise.resolve(false);
        }
        destination.set(this.bytes.subarray(Number(offset), Number(offset) + destination.length));
        return Promise.resolve(true);
    }

    async write(offset: bigint, bytes: Uint8Array): Promise<void> {
        const start = Number(offset);
        check(
            Number.isSafeInteger(start) && start >= 0 && start < this.bytes.length,
            "StorageOffset"
        );
        check(++this.active === 1, "ConcurrentStorageWrites");
        same(bytes, this.expected.subarray(start, start + bytes.length), "VerifiedPiece");
        this.bytes.set(bytes, start);
        this.writes++;
        await delay(1);
        this.active--;
    }
    async flush(): Promise<void> {
        check(this.active === 0 && this.writes === (resume_mode ? 2 : 4), "FlushBeforeCommit");
        same(this.bytes, this.expected, "FlushPayload");
        this.flushed++;
        this.entered.release();
        await this.release.promise;
    }
}
async function records(peer: string): Promise<Announce[]> {
    return (await (await fetch(path("records", `&peer=${peer}`))).json()) as Announce[];
}
async function wait_records(peer: string, event: string): Promise<Announce[]> {
    return await bounded(
        (async () => {
            for (;;) {
                const entries = await records(peer);
                if (entries.some((entry) => entry.event === event)) {
                    return entries;
                }
                await delay(10);
            }
        })()
    );
}
async function seed(
    client: Client,
    source: Uint8Array<ArrayBuffer>,
    tracker: string
): Promise<Torrent> {
    return await bounded(
        new Promise<Torrent>((resolve) => {
            const torrent = client.seed(
                new File([source], "payload.bin"),
                {
                    announce: [tracker],
                    announceList: [[tracker]],
                    createdBy: "WebTorrent/3.0.21-reference",
                    creationDate: new Date(0),
                    destroyStoreOnDestroy: true,
                    pieceLength: 32_768,
                    storeCacheSlots: 4,
                    urlList: [],
                },
                resolve
            );
            torrent.on("wire", (wire) => {
                check(reference_wires.length === 0, "ReferenceWireBudget");
                reference_wires.push(wire);
            });
        })
    );
}
function verify_torrent(torrent: Torrent, fixture: Fixture): void {
    check(torrent.done && torrent.length === fixture.total, "SeederNotComplete");
    check(torrent.pieceLength === 32_768, "ReferencePieceLength");
    check(torrent.files.length === 1 && torrent.files[0]?.name === "payload.bin", "ReferenceFile");
    check(torrent.files[0]?.length === fixture.total, "ReferenceFileLength");
    check(torrent.torrentFile.length <= 65_536, "ReferenceMetainfoBound");
}
async function download(
    sdk: Sdk,
    binary: ArrayBuffer,
    torrent: Torrent,
    tracker: string,
    stored: Store
): Promise<Download> {
    return unwrap(
        await sdk.create_webtorrent_download(binary, {
            ice_servers: turn_invalid
                ? ice_servers.map((server) => ({ ...server, credential: "wrong-password" }))
                : ice_servers,
            ice_transport_policy: relay_mode || turn_mode ? "relay" : "all",
            peer_id: new Uint8Array(20).fill(sdk_peer_byte),
            resume_existing: resume_mode,
            storage: stored,
            timeout_ms: relay_mode || turn_invalid ? 2500 : 10_000,
            torrent: torrent.torrentFile,
            tracker_url: tracker,
        })
    );
}
async function verify_download(handle: Download, stored: Store, hash: string): Promise<void> {
    await bounded(stored.entered.promise);
    await wait_records(sdk_peer_hex, "update");
    if (magnet_mode) {
        await until(() =>
            sdk_announces.some(
                (entry) =>
                    !Object.hasOwn(entry, "event") &&
                    entry.left === 0 &&
                    entry.downloaded === stored.network_bytes
            )
        );
    }
    check(
        !(await records(sdk_peer_hex)).some((entry) => entry.event === "completed"),
        "CompletedBeforeFlushAck"
    );
    check(
        unwrap(handle.snapshot()).written_bytes === BigInt(stored.expected.length),
        "WrittenCounter"
    );
    if (turn_mode) {
        relay_evidence.push(...(await verify_turn_pairs(connections)));
    }
    stored.release.release();
    const snapshot = unwrap(await bounded(handle.completion));
    check(snapshot.phase === "complete" && snapshot.piece_count === 4, "CompletionState");
    check(snapshot.total_bytes === BigInt(stored.expected.length), "TotalBytes");
    check(
        snapshot.verified_bytes === snapshot.total_bytes &&
            snapshot.written_bytes === snapshot.total_bytes &&
            snapshot.received_bytes === BigInt(stored.network_bytes) &&
            snapshot.resumed_bytes === snapshot.total_bytes - snapshot.received_bytes,
        "CompletionCounters"
    );
    check(snapshot.tracker_error === null && stored.flushed === 1, "TrackerOrFlushFailure");
    same(stored.bytes, stored.expected, "ExactWebTorrentPayload");
    const entries = await wait_records(sdk_peer_hex, "stopped");
    check(entries[0]?.event === "started" && entries[0]?.offers === 1, "StartedOffer");
    const complete = entries.findIndex((entry) => entry.event === "completed");
    check(complete > 0 && entries[complete + 1]?.event === "stopped", "LifecycleOrder");
    for (const entry of entries) {
        check(entry.info_hash === hash, "ReferenceInfoHash");
    }
    for (const entry of entries.slice(complete)) {
        check(
            entry.left === 0 && entry.downloaded === stored.network_bytes && entry.uploaded === 0,
            "AnnounceCounters"
        );
    }
}
function verify_metadata(metadata: Metadata, torrent: Torrent): void {
    check(Object.isFrozen(metadata) && Object.isFrozen(metadata.files), "MutableMetadata");
    check(
        metadata.name === "payload.bin" && metadata.info_hash === torrent.infoHash,
        "UnauthenticatedMetadataIdentity"
    );
    check(
        metadata.length_bytes === BigInt(torrent.length) &&
            metadata.piece_length_bytes === 32768n &&
            metadata.piece_count === 4,
        "MetadataGeometry"
    );
    const [file] = metadata.files;
    check(
        metadata.files.length === 1 && file && Object.isFrozen(file) && Object.isFrozen(file.path),
        "MutableMetadataFiles"
    );
    check(
        file.offset_bytes === 0n &&
            file.length_bytes === metadata.length_bytes &&
            file.path.length === 1 &&
            file.path[0] === "payload.bin",
        "MetadataFileMapping"
    );
}
function verify_preparation(stored: Store, settled: boolean): void {
    check(!settled && stored.writes === 0 && stored.flushed === 0, "StoragePreparationRace");
    check(reference_wires[0]?.uploaded === 0, "DataBeforeStorageAck");
    const [first] = sdk_announces;
    check(first?.event === "started" && !Object.hasOwn(first, "left"), "UnknownLeftMustBeOmitted");
    check(!sdk_announces.some((entry) => entry.event === "completed"), "CompletedBeforeStorageAck");
}
function wait_preparing(
    preparing: Promise<void>,
    result: Promise<Result<Download>>
): Promise<void> {
    return bounded(
        Promise.race([
            preparing,
            result.then((value) => {
                unwrap(value);
                throw new Error("FactoryResolvedBeforeStorageAck");
            }),
        ])
    );
}
async function magnet_download(
    sdk: Sdk,
    binary: ArrayBuffer,
    torrent: Torrent,
    tracker: string,
    stored: Store
): Promise<Result<Download>> {
    const preparing = gate();
    const release = gate();
    const returned = gate();
    const controller = new AbortController();
    const state: { metadata?: Metadata; calls: number; settled: boolean } = {
        calls: 0,
        settled: false,
    };
    const magnet = `magnet:?xt=urn:btih:${torrent.infoHash}&dn=untrusted-label`;
    const result = sdk
        .create_webtorrent_magnet_download(binary, {
            create_storage: async (metadata) => {
                check(++state.calls === 1, "StorageFactoryCalls");
                verify_metadata(metadata, torrent);
                state.metadata = metadata;
                preparing.release();
                await release.promise;
                verify_metadata(metadata, torrent);
                returned.release();
                return stored;
            },
            ice_servers,
            magnet: `${magnet}&tr=ws%3A%2F%2Funtrusted.invalid`,
            peer_id: new Uint8Array(20).fill(sdk_peer_byte),
            resume_existing: resume_mode,
            signal: controller.signal,
            timeout_ms: 10_000,
            tracker_url: tracker,
        })
        .then((value) => {
            state.settled = true;
            return value;
        });
    try {
        await wait_preparing(preparing.promise, result);
        await delay(40);
        verify_preparation(stored, state.settled);
        if (mode === "magnet-abort") {
            controller.abort(new Error("InjectedMetadataPreparationAbort"));
            const canceled = await bounded(result, 1000);
            check(canceled.error?.code === "Canceled", "MetadataAbortCode");
            release.release();
            await bounded(returned.promise);
            await delay(50);
            check(stored.writes === 0 && stored.flushed === 0, "LateStorageCallbackStartedData");
            check(reference_wires[0]?.uploaded === 0, "DataAfterMetadataAbort");
            check(
                !sdk_announces.some((entry) => entry.event === "completed"),
                "CompletedAfterAbort"
            );
            check(state.metadata, "MetadataLostAfterAbort");
            verify_metadata(state.metadata, torrent);
            return canceled;
        }
        release.release();
        await bounded(returned.promise);
        return await bounded(result);
    } finally {
        release.release();
    }
}
async function destroy(client: Client): Promise<void> {
    await bounded(
        new Promise<void>((resolve, reject) =>
            client.destroy((error) => (error ? reject(error) : resolve()))
        )
    );
}
function reference_client(WebTorrent: WebTorrentModule["default"], failures: Error[]): Client {
    const client = new WebTorrent({
        dht: false,
        lsd: false,
        maxConns: 1,
        natPmp: false,
        natUpnp: false,
        peerId: seed_peer_hex,
        secure: 0,
        seedOutgoingConnections: true,
        tracker: {
            announce: [],
            getAnnounceOpts: () => ({ numwant: 0 }),
            rtcConfig: {
                iceServers: ice_servers,
                iceTransportPolicy: turn_mode ? "relay" : undefined,
            },
        },
        utPex: false,
        utp: false,
        webSeeds: false,
    });
    client.on("error", (error) => failures.push(error));
    client.on("warning", (error) => failures.push(error));
    return client;
}
async function cleanup(client: Client, stored: Store, handle?: Download): Promise<void> {
    stored.release.release();
    await handle?.close().then(unwrap);
    await handle?.close().then(unwrap);
    await destroy(client);
    await until(
        () =>
            [...connections].every((connection) => connection.connectionState === "closed") &&
            [...sockets].every((socket) => socket.readyState === WebSocket.CLOSED)
    );
    const valid_connections = connections.size === 2 || (turn_invalid && connections.size === 1);
    check(
        valid_connections && sockets.size === 2 && channels_created === 1,
        `ReferenceResourceBudget:${connections.size}:${sockets.size}:${channels_created}`
    );
}
async function suite(): Promise<object> {
    check(isSecureContext, "SecureContextRequired");
    await fetch(path("begin"), { method: "POST" });
    const tracker = (await (await fetch("/tracker.json")).json()) as {
        url: string;
        turn_configuration: { ice_servers: readonly IceServer[] } | null;
    };
    if (turn_mode) {
        check(tracker.turn_configuration !== null, "MissingTurnConfiguration");
        ({ ice_servers } = tracker.turn_configuration);
    }
    const fixture = (await (await fetch("/fixture.json")).json()) as Fixture;
    const binary = await (await fetch("/core.wasm")).arrayBuffer();
    const module_url = "/webtorrent.js";
    const { default: WebTorrent } = (await import(module_url)) as WebTorrentModule;
    const sdk_url = "/sdk.js";
    const sdk = (await import(sdk_url)) as Sdk;
    const failures: Error[] = [];
    const client = reference_client(WebTorrent, failures);
    const stored = new Store(base64(fixture.source));
    const owned: { handle?: Download } = {};
    try {
        const torrent = await seed(client, stored.expected, tracker.url);
        verify_torrent(torrent, fixture);
        await wait_records(seed_peer_hex, "completed");
        if (magnet_mode) {
            const result = await magnet_download(sdk, binary, torrent, tracker.url, stored);
            if (result.error) {
                check(result.error.code === "Canceled" && mode === "magnet-abort", "MagnetFailure");
                check(
                    failures.length === 0,
                    `AbortReferenceFailure:${failures.map(String).join(";")}`
                );
                return {
                    browser: navigator.userAgent,
                    cases: ["magnet_abort_preparing"],
                    info_hash: torrent.infoHash,
                    total_bytes: fixture.total,
                };
            }
            owned.handle = result.data;
        } else {
            owned.handle = await download(sdk, binary, torrent, tracker.url, stored);
        }
        if (relay_mode || turn_invalid) {
            const result = await bounded(owned.handle.completion);
            check(result.error?.code === "Timeout", "RelayMustTimeoutWithoutTurn");
            check(reference_wires.length === 0, "RelayDirectFallbackForbidden");
            const snapshot = unwrap(owned.handle.snapshot());
            check(snapshot.received_bytes === 0n, "RelayReceivedDirectBytes");
            check(snapshot.written_bytes === 0n && stored.flushed === 0, "RelayStorageTouched");
            return {
                browser: navigator.userAgent,
                cases: [
                    turn_invalid
                        ? "turn_invalid_credentials_no_direct_fallback"
                        : "relay_without_turn_no_direct_fallback",
                ],
                error: result.error.code,
            };
        }
        await verify_download(owned.handle, stored, torrent.infoHash);
        check(stored.reads === (resume_mode ? 4 : 0), "ResumeVerificationReads");
        check(failures.length === 0, `ReferenceFailure:${failures.map(String).join(";")}`);
        check(reference_wires[0]?.uploaded === stored.network_bytes, "WebTorrentPayloadCounter");
        check(torrent.uploaded >= stored.network_bytes, "WebTorrentWireCounter");
        return {
            browser: navigator.userAgent,
            cases: [mode],
            info_hash: torrent.infoHash,
            source: "WebTorrent/3.0.21",
            ...(turn_mode ? { relay_pairs: relay_evidence } : {}),
            total_bytes: fixture.total,
            uploaded_payload_bytes: reference_wires[0]?.uploaded,
            uploaded_wire_bytes: torrent.uploaded,
        };
    } finally {
        await cleanup(client, stored, owned.handle);
    }
}
suite()
    .then((report) =>
        fetch(path("result"), { body: JSON.stringify({ ok: true, report }), method: "POST" })
    )
    .catch((error: unknown) =>
        fetch(path("result"), {
            body: JSON.stringify({
                error:
                    error instanceof Error
                        ? { message: error.message, stack: error.stack }
                        : { message: String(error) },
                ok: false,
            }),
            method: "POST",
        })
    );
