import { base64, bounded, check, concat, type Fixture, gate, same } from "./browser_peer.ts";
import { verify_turn_pairs } from "./browser_turn_stats";
import type { Announce } from "./browser_webtorrent_reference.ts";

type Failure = { code: string; message: string; cause: unknown };
type Result<T> = { data: T; error: null } | { data: null; error: Failure };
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
type Snapshot = {
    phase: string;
    total_bytes: bigint;
    verified_bytes: bigint;
    uploaded_bytes: bigint;
    piece_count: number;
    peers_connected: number;
    close_reason: string;
    error: Failure | null;
    tracker_error: Failure | null;
};
type Seed = {
    metadata: Metadata;
    completion: Promise<Result<Snapshot>>;
    snapshot(): Result<Snapshot>;
    close(): Promise<Result<void>>;
};
type IceServer = Readonly<{
    urls: readonly string[];
    username?: string;
    credential?: string;
}>;
let ice_servers: readonly IceServer[] = [];
const relay_evidence: object[] = [];

type Sdk = {
    create_webtorrent_seed(
        binary: ArrayBuffer,
        options: {
            torrent: Uint8Array<ArrayBuffer>;
            tracker_url: string;
            storage: Source;
            timeout_ms: number;
            peer_id: Uint8Array<ArrayBuffer>;
            ice_servers: readonly IceServer[];
            ice_transport_policy?: "all" | "relay";
        }
    ): Promise<Result<Seed>>;
};
type File = {
    name: string;
    path: string;
    offset: number;
    length: number;
    arrayBuffer(): Promise<ArrayBuffer>;
};
type Wire = { downloaded: number; uploaded: number };
type Torrent = {
    infoHash: string;
    length: number;
    done: boolean;
    files: File[];
    on(name: "wire", callback: (wire: Wire) => void): void;
    on(name: "metadata" | "done", callback: () => void): void;
    on(name: "warning" | "error", callback: (error: Error) => void): void;
};
type Client = {
    add(magnet: string, options: object): Torrent;
    on(name: "error" | "warning", callback: (error: Error) => void): void;
    destroy(callback: (error?: Error) => void): void;
};
type WebTorrentModule = { default: new (options: object) => Client };
const mode = new URL(location.href).searchParams.get("mode") ?? "transfer";
const relay_mode = mode === "relay-unavailable";
const turn_invalid = mode === "turn-invalid";
const turn_mode = mode === "turn" || turn_invalid;
const run = crypto.randomUUID();
const native_connection = RTCPeerConnection;
const native_socket = WebSocket;
const connections = new Set<RTCPeerConnection>();
const sockets = new Set<WebSocket>();
const wires: Wire[] = [];
const failures: Error[] = [];
const seed_announces: Record<string, unknown>[] = [];
const channel_errors: object[] = [];
const inbound: { pending: Uint8Array<ArrayBuffer>; frames: number[]; state: Set<string> } = {
    frames: [],
    pending: new Uint8Array(0),
    state: new Set(),
};
function trace_input(bytes: ArrayBuffer): void {
    check(inbound.pending.length + bytes.byteLength <= 65_536, "TraceInputBound");
    inbound.pending = concat([inbound.pending, new Uint8Array(bytes)]);
    if (!inbound.state.has("handshake")) {
        if (inbound.pending.length < 68) {
            return;
        }
        inbound.pending = inbound.pending.slice(68);
        inbound.state.add("handshake");
    }
    while (inbound.pending.length >= 4) {
        const view = new DataView(inbound.pending.buffer, inbound.pending.byteOffset);
        const length = view.getUint32(0);
        check(length <= 65_532 && inbound.frames.length < 64, "TraceFrameBound");
        if (inbound.pending.length < length + 4) {
            return;
        }
        inbound.frames.push(length === 0 ? -1 : (inbound.pending[4] ?? -2));
        inbound.pending = inbound.pending.slice(length + 4);
    }
}
let channels = 0;
const source_state: { current?: Source } = {};
function verified_source(): void {
    check(
        source_state.current?.initial_bytes === 99_019 && source_state.current.active === 0,
        "NetworkBeforeSourceVerification"
    );
}
globalThis.RTCPeerConnection = class extends native_connection {
    constructor(configuration?: RTCConfiguration) {
        verified_source();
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
        this.addEventListener("datachannel", (event) => {
            event.channel.addEventListener("error", (failure) => {
                check(channel_errors.length < 4, "ChannelErrorBound");
                const { error } = failure as RTCErrorEvent;
                channel_errors.push({
                    code: error.sctpCauseCode,
                    detail: error.errorDetail,
                    message: error.message,
                    state: event.channel.readyState,
                });
            });
            event.channel.addEventListener("message", (message: MessageEvent<ArrayBuffer>) => {
                trace_input(message.data);
            });
        });
    }
    override createDataChannel(label: string, options?: RTCDataChannelInit): RTCDataChannel {
        check(++channels === 1, "DataChannelBudget");
        return super.createDataChannel(label, options);
    }
};
globalThis.WebSocket = class extends native_socket {
    constructor(url: string | URL, protocols?: string | string[]) {
        verified_source();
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
            if (packet.peer_id === "5".repeat(20)) {
                check(seed_announces.length < 32, "SeedAnnounceQuota");
                seed_announces.push(packet);
            }
        }
        return super.send(data);
    }
};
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
class Source {
    readonly bytes: Uint8Array<ArrayBuffer>;
    readonly entered = gate();
    readonly release = gate();
    readonly returned = gate();
    ready: boolean;
    active = 0;
    calls = 0;
    readonly reads: { offset: number; length: number; ready: boolean }[] = [];
    operational_calls = 0;
    initial_bytes = 0;
    borrowed: Uint8Array<ArrayBuffer> | undefined;
    copy: Uint8Array<ArrayBuffer> | undefined;

    constructor(bytes: Uint8Array<ArrayBuffer>) {
        this.bytes = bytes;
        this.ready = false;
    }
    async read(offset: bigint, destination: Uint8Array<ArrayBuffer>): Promise<void> {
        const initial = !this.ready;
        const start = Number(offset);
        check(
            Number.isSafeInteger(start) &&
                start >= 0 &&
                start + destination.length <= this.bytes.length,
            "SourceRange"
        );
        check(destination.length <= 1_048_576 && destination.length > 0, "SourceReadBound");
        check(++this.calls <= 32 && ++this.active === 1, "SourceReadConcurrency");
        this.reads.push({ length: destination.length, offset: start, ready: this.ready });
        destination.set(this.bytes.subarray(start, start + destination.length));
        if (this.ready && ++this.operational_calls === 1 && mode !== "corrupt-ready") {
            this.borrowed = destination;
            this.copy = Uint8Array.from(destination);
            this.entered.release();
            await this.release.promise;
            same(destination, this.copy, "ReadBorrowMutatedBeforeAck");
        }
        await delay(1);
        this.active--;
        if (initial) {
            this.initial_bytes += destination.length;
        }
        if (destination === this.borrowed) {
            this.returned.release();
        }
    }
}
type StoreCallback = (error: Error | null, bytes?: Uint8Array<ArrayBuffer>) => void;
class BoundedStore {
    readonly chunkLength: number;
    readonly bytes: Uint8Array<ArrayBuffer>;
    readonly present = new Uint8Array(4);
    closed: boolean;
    static puts = 0;

    constructor(chunk_bytes: number, options: { length: number }) {
        check(chunk_bytes === 32_768 && options.length === 99_019, "ReferenceStoreGeometry");
        this.closed = false;
        this.chunkLength = chunk_bytes;
        this.bytes = new Uint8Array(options.length);
    }
    put(index: number, bytes: Uint8Array<ArrayBuffer>, callback: StoreCallback): void {
        check(!this.closed && Number.isInteger(index) && index >= 0 && index < 4, "StorePutIndex");
        const start = index * this.chunkLength;
        check(
            bytes.length === Math.min(this.chunkLength, this.bytes.length - start),
            "StorePutLength"
        );
        check(++BoundedStore.puts <= 4, "StorePutQuota");
        this.bytes.set(bytes, start);
        this.present[index] = 1;
        queueMicrotask(() => callback(null));
    }
    get(
        index: number,
        options: { offset?: number; length?: number } | StoreCallback | undefined,
        callback?: StoreCallback
    ): void {
        const complete = typeof options === "function" ? options : callback;
        check(complete, "StoreCallbackMissing");
        if (this.closed || this.present[index] !== 1) {
            queueMicrotask(() => complete(new Error("ChunkUnavailable")));
            return;
        }
        const range = typeof options === "object" ? options : {};
        const offset = range.offset ?? 0;
        const start = index * this.chunkLength;
        const piece_bytes = Math.min(this.chunkLength, this.bytes.length - start);
        const length = range.length ?? piece_bytes - offset;
        check(
            Number.isSafeInteger(offset) &&
                Number.isSafeInteger(length) &&
                offset >= 0 &&
                length >= 0 &&
                offset + length <= piece_bytes,
            "StoreGetRange"
        );
        queueMicrotask(() =>
            complete(null, this.bytes.subarray(start + offset, start + offset + length))
        );
    }
    close(callback: StoreCallback): void {
        this.closed = true;
        queueMicrotask(() => callback(null));
    }
    destroy(callback: StoreCallback): void {
        this.bytes.fill(0);
        this.close(callback);
    }
}
function metadata(seed: Seed, fixture: Fixture): void {
    const value = seed.metadata;
    check(Object.isFrozen(value) && Object.isFrozen(value.files), "MutableSeedMetadata");
    check(
        value.info_hash === fixture.info_hash && value.name === "browser",
        "SeedMetadataIdentity"
    );
    check(
        value.length_bytes === BigInt(fixture.total) && value.piece_count === 4,
        "SeedMetadataLength"
    );
    check(value.files.length === 4, "SeedFileCount");
    for (let index = 0; index < 4; index++) {
        const actual = value.files[index];
        const expected = fixture.files[index];
        check(
            actual && expected && Object.isFrozen(actual) && Object.isFrozen(actual.path),
            "SeedFileFrozen"
        );
        check(
            actual.length_bytes === BigInt(expected.length) &&
                actual.offset_bytes === BigInt(expected.offset),
            "SeedFileExtent"
        );
        check(actual.path.join("/") === expected.path.join("/"), "SeedFilePath");
    }
}
function client_module(WebTorrent: WebTorrentModule["default"]): Client {
    let announces = 0;
    const client = new WebTorrent({
        dht: false,
        lsd: false,
        maxConns: 1,
        natPmp: false,
        natUpnp: false,
        peerId: "61".repeat(20),
        secure: 0,
        tracker: {
            announce: [],
            getAnnounceOpts: () => {
                check(++announces <= 32, "ReferenceAnnounceQuota");
                return { numwant: announces === 1 ? 1 : 0 };
            },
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
function add(client: Client, fixture: Fixture, tracker: string): Torrent {
    const torrent = client.add(`magnet:?xt=urn:btih:${fixture.info_hash}`, {
        announce: [tracker],
        destroyStoreOnDestroy: true,
        store: BoundedStore,
        storeCacheSlots: 0,
        strategy: "sequential",
        urlList: [],
    });
    torrent.on("wire", (wire) => {
        check(wires.length === 0, "SingleWireRequired");
        wires.push(wire);
    });
    torrent.on("error", (error) => failures.push(error));
    torrent.on("warning", (error) => failures.push(error));
    return torrent;
}
async function records(event?: string): Promise<Announce[]> {
    return await bounded(
        (async () => {
            for (;;) {
                const values = (await (
                    await fetch(path("records", `&peer=${"35".repeat(20)}`))
                ).json()) as Announce[];
                if (!event || values.some((entry) => entry.event === event && !entry.answer)) {
                    return values;
                }
                await delay(10);
            }
        })()
    );
}
async function verify_tracker(uploaded: number): Promise<void> {
    const values = await records("stopped");
    for (const packet of seed_announces.filter((entry) => !entry.answer)) {
        check(Object.hasOwn(packet, "left") && packet.left === 0, "SeedKnownLeftMissing");
        check(packet.downloaded === 0, "SeedDownloadedCounter");
    }
    const [first] = values;
    check(first && first.event === "started" && first.offers === 0, "SeedStartedPassive");
    check(!values.some((entry) => entry.event === "completed"), "SeedCompletedAnnounceForbidden");
    for (const value of values) {
        check(value.left === 0 && value.downloaded === 0, "SeedTrackerCounters");
    }
    check(values.at(-1)?.uploaded === uploaded, "SeedTrackerUploaded");
}
async function destroy(client: Client): Promise<void> {
    await bounded(
        new Promise<void>((resolve, reject) =>
            client.destroy((error) => (error ? reject(error) : resolve()))
        )
    );
}
async function verify_files(torrent: Torrent, fixture: Fixture): Promise<void> {
    check(torrent.files.length === 4 && torrent.length === fixture.total, "DownloadedFileCount");
    check(torrent.infoHash === fixture.info_hash, "DownloadedInfoHash");
    const bytes = new Uint8Array(fixture.total);
    for (const file of torrent.files) {
        const expected = fixture.files.find(
            (entry) =>
                entry.offset === file.offset &&
                entry.length === file.length &&
                `browser/${entry.path.join("/")}` === file.path
        );
        check(expected, `UnknownReferenceFile:${file.path}`);
        const actual = new Uint8Array(await file.arrayBuffer());
        check(actual.length === file.length, "ReferenceFileLength");
        bytes.set(actual, file.offset);
    }
    same(bytes, base64(fixture.source), "DownloadedPayload");
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-1", bytes));
    const hex = Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
    check(hex === "1a3a520d81d0dacc50370e93791f74bb80d87727", "DownloadedSha1");
}
function wait_read(seed: Seed, source: Source): Promise<void> {
    return bounded(
        Promise.race([
            source.entered.promise,
            seed.completion.then((result) => {
                unwrap(result);
                throw new Error("SeederClosedBeforeRead");
            }),
        ])
    ).catch((error: unknown) => {
        const { phase } = unwrap(seed.snapshot());
        throw new Error(
            `ReadGate:${phase}:wires${wires.length}:${String(error)}:` +
                `frames${JSON.stringify(inbound.frames)}:${failures.map(String)}`,
            { cause: error }
        );
    });
}
async function successful(
    seed: Seed,
    source: Source,
    torrent: Torrent,
    fixture: Fixture
): Promise<void> {
    await wait_read(seed, source);
    await records("update");
    await delay(40);
    check(source.active === 1 && source.operational_calls === 1, "ReadBackpressureLost");
    check(wires[0]?.downloaded === 0 && BoundedStore.puts === 0, "PayloadBeforeReadAck");
    check(unwrap(seed.snapshot()).uploaded_bytes === 0n, "UploadedBeforeReadAck");
    source.release.release();
    await until(() => torrent.done);
    await verify_files(torrent, fixture);
    check(wires[0]?.downloaded === fixture.total, "ReferencePayloadCounter");
    const snapshot = unwrap(seed.snapshot());
    check(
        snapshot.phase === "seeding" && snapshot.uploaded_bytes === BigInt(fixture.total),
        "SeedStoppedEarly"
    );
    check(
        snapshot.verified_bytes === BigInt(fixture.total) && snapshot.peers_connected === 1,
        "SeedVerifiedCounter"
    );
    check(snapshot.error === null && snapshot.tracker_error === null, "UnexpectedSeedError");
    check(failures.length === 0, `ReferenceFailure:${failures.map(String).join(";")}`);
}
async function failing(seed: Seed, source: Source): Promise<void> {
    if (mode === "cancel-read") {
        await wait_read(seed, source);
        check(source.borrowed && source.copy, "ReadBorrowMissing");
        unwrap(await seed.close());
        const result = await bounded(seed.completion, 1000);
        check(
            result.error?.code === "Canceled",
            `SeedCancelCode:${result.error?.code}:${result.error?.message}`
        );
        same(source.borrowed, source.copy, "ReadBorrowChangedAfterClose");
        source.release.release();
        await bounded(source.returned.promise);
    } else {
        const result = await bounded(seed.completion);
        check(
            result.error?.code === "HashMismatch",
            `CorruptReadCode:${result.error?.code}:${result.error?.message}`
        );
    }
    await delay(40);
    check(
        wires[0]?.downloaded === 0 && BoundedStore.puts === 0,
        `PayloadAfterSeedFailure:wire${wires[0]?.downloaded}:puts${BoundedStore.puts}:` +
            `uploaded${unwrap(seed.snapshot()).uploaded_bytes}:reads${JSON.stringify(source.reads)}`
    );
    check(unwrap(seed.snapshot()).uploaded_bytes === 0n, "UploadedAfterSeedFailure");
    await verify_tracker(0);
}
async function cleanup(source: Source, seed?: Seed, client?: Client): Promise<void> {
    source.release.release();
    if (seed) {
        unwrap(await seed.close());
        unwrap(await seed.close());
    }
    if (client) {
        await destroy(client);
    }
    await until(
        () =>
            [...connections].every((connection) => connection.connectionState === "closed") &&
            [...sockets].every((socket) => socket.readyState === WebSocket.CLOSED)
    );
    check(source.active === 0, "ReadStillBorrowedAfterCleanup");
    const expected = mode === "corrupt-startup" ? 0 : 2;
    check(connections.size === expected && sockets.size === expected, "SeedResourceBudget");
    check(channels === (expected ? 1 : 0), "SeedDataChannelBudget");
}
async function peer_eof(seed: Seed): Promise<Snapshot> {
    const result = await bounded(seed.completion);
    if (result.error) {
        const snapshot = unwrap(seed.snapshot());
        throw new Error(
            `PeerEOF:${result.error.code}:${result.error.message}:` +
                `cause${String(result.error.cause)}:phase${snapshot.phase}:` +
                `${snapshot.close_reason}:` +
                `rtc${JSON.stringify(channel_errors)}:frames${JSON.stringify(inbound.frames)}`
        );
    }
    return result.data;
}
async function seed_peer(
    owned: { seed?: Seed; client?: Client },
    source: Source,
    fixture: Fixture,
    tracker_url: string
): Promise<object> {
    const { seed } = owned;
    check(seed !== undefined, "SeedHandleMissing");
    source.ready = true;
    if (mode === "corrupt-ready") {
        for (let offset = 0; offset < fixture.total; offset += fixture.piece_bytes) {
            source.bytes[offset] = ((source.bytes[offset] ?? 0) + 1) % 256;
        }
    }
    const reference_url = "/webtorrent.js";
    const { default: WebTorrent } = (await import(reference_url)) as WebTorrentModule;
    owned.client = client_module(WebTorrent);
    const torrent = add(owned.client, fixture, tracker_url);
    if (relay_mode || turn_invalid) {
        const result = await bounded(seed.completion);
        check(result.error?.code === "Timeout", "RelayMustTimeoutWithoutTurn");
        check(wires.length === 0 && BoundedStore.puts === 0, "RelayDirectFallbackForbidden");
        check(unwrap(seed.snapshot()).uploaded_bytes === 0n, "RelayUploadedDirectBytes");
        return {
            browser: navigator.userAgent,
            cases: [
                turn_invalid
                    ? "seed_turn_invalid_credentials_no_direct_fallback"
                    : "seed_relay_without_turn_no_direct_fallback",
            ],
            error: result.error.code,
        };
    }
    if (mode === "transfer" || turn_mode) {
        await successful(seed, source, torrent, fixture);
        if (turn_mode) {
            relay_evidence.push(...(await verify_turn_pairs(connections)));
        }
        await destroy(owned.client);
        owned.client = undefined;
        const ended = await peer_eof(seed);
        check(ended.phase === "closed" && ended.close_reason === "peer_closed", "PeerEofReason");
        await verify_tracker(fixture.total);
    } else {
        await failing(seed, source);
    }
    return {
        browser: navigator.userAgent,
        cases: [mode],
        source_reads: source.calls,
        ...(turn_mode ? { relay_pairs: relay_evidence } : {}),
        total_bytes: fixture.total,
        uploaded_bytes: Number(unwrap(seed.snapshot()).uploaded_bytes),
    };
}

async function suite(): Promise<object> {
    check(isSecureContext, "SecureContextRequired");
    await fetch(path("begin"), { method: "POST" });
    const fixture = (await (await fetch("/fixture.json")).json()) as Fixture;
    const tracker = (await (await fetch("/tracker.json")).json()) as {
        url: string;
        turn_configuration: { ice_servers: readonly IceServer[] } | null;
    };
    if (turn_mode) {
        check(tracker.turn_configuration !== null, "MissingTurnConfiguration");
        ({ ice_servers } = tracker.turn_configuration);
    }
    const binary = await (await fetch("/core.wasm")).arrayBuffer();
    const sdk_url = "/sdk.js";
    const sdk = (await import(sdk_url)) as Sdk;
    const source = new Source(base64(fixture.source));
    source_state.current = source;
    const owned: { seed?: Seed; client?: Client } = {};
    try {
        if (mode === "corrupt-startup") {
            source.bytes[0] = ((source.bytes[0] ?? 0) + 1) % 256;
        }
        const result = await sdk.create_webtorrent_seed(binary, {
            ice_servers: turn_invalid
                ? ice_servers.map((server) => ({ ...server, credential: "wrong-password" }))
                : ice_servers,
            ice_transport_policy: relay_mode || turn_mode ? "relay" : "all",
            peer_id: new Uint8Array(20).fill(0x35),
            storage: source,
            timeout_ms: relay_mode || turn_invalid ? 2500 : 10_000,
            torrent: base64(fixture.torrent),
            tracker_url: tracker.url,
        });
        if (mode === "corrupt-startup") {
            check(
                result.error?.code === "HashMismatch",
                `StartupCorruptionCode:${result.error?.code}:${result.error?.message}`
            );
            check(connections.size === 0 && sockets.size === 0, "NetworkBeforeStartupVerify");
            return { cases: [mode], startup_reads: source.calls };
        }
        owned.seed = unwrap(result);
        metadata(owned.seed, fixture);
        check(unwrap(owned.seed.snapshot()).phase === "waiting", "SeedNotWaiting");
        return await seed_peer(owned, source, fixture, tracker.url);
    } finally {
        await cleanup(source, owned.seed, owned.client);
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
