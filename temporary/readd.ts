import { createHash, randomBytes } from "node:crypto";
import { createSocket, type RemoteInfo } from "node:dgram";
import { copyFileSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { createConnection } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { pathToFileURL } from "node:url";

const env = process.env;
const SDK = env.SDK ?? "";
const ADDON = env.ADDON ?? "";
const LABEL = env.LABEL ?? "unknown";
const COUNT = Number(env.COUNT ?? "300");
const DEAD = env.DEAD ?? "none";
const ORDER = env.ORDER ?? "live_first";
const MODE = env.MODE ?? "seed";
const KNOWN = env.KNOWN ?? "none";
const DEAD_NAMES = new Set(["none", "udp_start", "udp_later", "tcp_start", "tcp_later"]);
const ORDERS = new Set(["dead_first", "live_first"]);
const MODES = new Set(["seed", "download"]);
const KNOWN_NAMES = new Set(["none", "reconnect", "tracker"]);
const DOWNLOAD_COUNT = 10;
const DOWNLOAD_BYTES = 4 * 1024 * 1024;
const DOWNLOAD_PIECE_BYTES = 64 * 1024;
const DOWNLOAD_LIMIT_BYTES_S = 8192;
const HANDSHAKE_SAMPLE_COUNT = 10;
const INITIAL_TIMEOUT_MS = 90_000;
const RESUME_TIMEOUT_MS = 180_000;
const DHT_GRACE_MS = 5000;

if (SDK === "" || ADDON === "") {
    throw new Error("SDK and ADDON are required");
}
if (!DEAD_NAMES.has(DEAD)) throw new Error(`InvalidDeAD:${DEAD}`);
if (!ORDERS.has(ORDER)) throw new Error(`InvalidOrder:${ORDER}`);
if (!MODES.has(MODE)) throw new Error(`InvalidMode:${MODE}`);
if (!KNOWN_NAMES.has(KNOWN)) throw new Error(`InvalidKnown:${KNOWN}`);
if (!Number.isInteger(COUNT) || COUNT < 1) throw new Error(`InvalidCount:${COUNT}`);

const sdk = await import(pathToFileURL(SDK).href);

async function ok<T>(label: string, promise: Promise<{ data: T | null; error: any }>): Promise<T> {
    const result = await promise;
    if (result.error !== null) {
        throw new Error(`${label}: ${result.error.code ?? result.error.message}`);
    }
    return result.data as T;
}

function round1(value: number): number {
    return Math.round(value * 10) / 10;
}

function percentile(sorted: number[], fraction: number): number | null {
    if (sorted.length === 0) return null;
    const index = Math.min(sorted.length - 1, Math.max(0, Math.ceil(fraction * sorted.length) - 1));
    return round1(sorted[index] as number);
}

function median(sorted: number[]): number | null {
    if (sorted.length === 0) return null;
    const middle = Math.floor(sorted.length / 2);
    const value =
        sorted.length % 2 === 1
            ? (sorted[middle] as number)
            : ((sorted[middle - 1] as number) + (sorted[middle] as number)) / 2;
    return round1(value);
}

function summarize(values: number[], expected: number) {
    const sorted = [...values].sort((a, b) => a - b);
    return {
        median: median(sorted),
        p90: percentile(sorted, 0.9),
        max: sorted.length === 0 ? null : round1(sorted[sorted.length - 1] as number),
        missing: Math.max(0, expected - values.length),
    };
}

function summarize_basic(values: number[], expected: number) {
    const sorted = [...values].sort((a, b) => a - b);
    return {
        median: median(sorted),
        max: sorted.length === 0 ? null : round1(sorted[sorted.length - 1] as number),
        missing: Math.max(0, expected - values.length),
    };
}

function percent_decode(text: string): Buffer {
    const bytes: number[] = [];
    for (let index = 0; index < text.length; index += 1) {
        const code = text.charCodeAt(index);
        if (code === 37 && index + 2 < text.length) {
            bytes.push(Number.parseInt(text.slice(index + 1, index + 3), 16));
            index += 2;
        } else {
            bytes.push(code & 0xff);
        }
    }
    return Buffer.from(bytes);
}

function query_value(raw: string, name: string): Buffer | null {
    const question = raw.indexOf("?");
    if (question < 0) return null;
    for (const part of raw.slice(question + 1).split("&")) {
        const separator = part.indexOf("=");
        if (separator < 0) continue;
        if (part.slice(0, separator) !== name) continue;
        return percent_decode(part.slice(separator + 1));
    }
    return null;
}

function query_hex(raw: string, name: string): string | null {
    const value = query_value(raw, name);
    if (value === null || value.length !== 20) return null;
    return value.toString("hex");
}

function query_text(raw: string, name: string): string | null {
    const value = query_value(raw, name);
    return value === null ? null : value.toString("latin1");
}

function tracker_body(peer: Buffer | null): string {
    if (peer === null) return "d8:intervali1800e5:peers0:e";
    return `d8:intervali1800e5:peers${peer.length}:${peer.toString("latin1")}e`;
}

function compact_peer(address: string): Buffer {
    const separator = address.lastIndexOf(":");
    const host = address.slice(0, separator);
    const port = Number(address.slice(separator + 1));
    const octets = host.split(".").map((value) => Number(value));
    if (octets.length !== 4 || octets.some((value) => !Number.isInteger(value) || value < 0 || value > 255)) {
        throw new Error(`InvalidPeerAddress:${address}`);
    }
    const value = Buffer.from([octets[0], octets[1], octets[2], octets[3], 0, 0]);
    value.writeUInt16BE(port, 4);
    return value;
}

type TrackerEvent = Readonly<{
    info_hash: string;
    event: string;
    t: number;
    answered: boolean;
}>;

class HttpTracker {
    readonly role: "live" | "second";
    readonly behavior: "live" | "later" | "start";
    readonly server: Server;
    readonly sockets = new Set<any>();
    readonly requests: TrackerEvent[] = [];
    readonly peers = new Map<string, Buffer>();
    muted: boolean;
    url = "";
    failure: unknown = null;

    constructor(role: "live" | "second", behavior: "live" | "later" | "start") {
        this.role = role;
        this.behavior = behavior;
        this.muted = behavior === "start";
        this.server = createServer((request, response) => {
            try {
                this.handle(request, response);
            } catch (error) {
                this.failure ??= error;
                response.destroy();
            }
        });
        this.server.on("connection", (socket) => {
            this.sockets.add(socket);
            socket.on("error", () => undefined);
            socket.on("close", () => this.sockets.delete(socket));
        });
    }

    async listen(): Promise<void> {
        await new Promise<void>((resolve, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", () => {
                this.server.removeListener("error", reject);
                resolve();
            });
        });
        const address = this.server.address();
        if (address === null || typeof address !== "object") throw new Error("HttpTrackerAddress");
        this.url = `http://127.0.0.1:${address.port}/announce`;
    }

    private handle(request: IncomingMessage, response: ServerResponse): void {
        const raw = request.url ?? "";
        const info_hash = query_hex(raw, "info_hash") ?? "";
        const event = query_text(raw, "event") ?? "none";
        const t = performance.now();
        const answered = !this.muted;
        this.requests.push({ info_hash, event, t, answered });
        const socket = request.socket;
        this.sockets.add(socket);
        if (!answered) {
            socket.on("close", () => this.sockets.delete(socket));
            return;
        }
        const peer = this.role === "live" && info_hash !== "" ? this.peers.get(info_hash) : undefined;
        const body = tracker_body(peer ?? null);
        response.writeHead(200, {
            "connection": "close",
            "content-length": Buffer.byteLength(body, "latin1"),
            "content-type": "text/plain",
        });
        response.end(body, "latin1");
    }

    mute(): void {
        this.muted = true;
        for (const socket of this.sockets) socket.destroy();
        this.sockets.clear();
    }

    async close(): Promise<void> {
        this.muted = true;
        for (const socket of this.sockets) socket.destroy();
        this.sockets.clear();
        await new Promise<void>((resolve) => this.server.close(() => resolve()));
    }
}

type UdpPacket = Readonly<{
    action: number;
    info_hash: string | null;
    event: string | null;
    t: number;
    muted: boolean;
    remote_port: number;
}>;

class UdpTracker {
    readonly behavior: "start" | "later";
    readonly socket = createSocket("udp4");
    readonly packets: UdpPacket[] = [];
    muted: boolean;
    url = "";
    failure: unknown = null;
    readonly connection_id = 0x1234567890abcdefn;

    constructor(behavior: "start" | "later") {
        this.behavior = behavior;
        this.muted = behavior === "start";
        this.socket.on("error", (error) => {
            this.failure ??= error;
        });
        this.socket.on("message", (bytes, remote) => {
            try {
                this.receive(bytes, remote);
            } catch (error) {
                this.failure ??= error;
            }
        });
    }

    async listen(): Promise<void> {
        await new Promise<void>((resolve, reject) => {
            this.socket.once("error", reject);
            this.socket.bind(0, "127.0.0.1", () => {
                this.socket.removeListener("error", reject);
                resolve();
            });
        });
        this.url = `udp://127.0.0.1:${this.socket.address().port}/announce`;
    }

    private receive(bytes: Buffer, remote: RemoteInfo): void {
        if (bytes.length < 16) return;
        const t = performance.now();
        const action = bytes.readUInt32BE(8);
        const transaction = bytes.readUInt32BE(12);
        const muted = this.muted;
        if (action === 0) {
            this.packets.push({
                action,
                event: "connect",
                info_hash: null,
                muted,
                remote_port: remote.port,
                t,
            });
            if (!muted && bytes.length >= 16) {
                const response = Buffer.alloc(16);
                response.writeUInt32BE(0, 0);
                response.writeUInt32BE(transaction, 4);
                response.writeBigUInt64BE(this.connection_id, 8);
                this.socket.send(response, remote.port, remote.address);
            }
            return;
        }
        if (action !== 1 || bytes.length < 98) return;
        const info_hash = bytes.subarray(16, 36).toString("hex");
        const code = bytes.readUInt32BE(80);
        const event = code === 1 ? "completed" : code === 2 ? "started" : code === 3 ? "stopped" : "none";
        this.packets.push({
            action,
            event,
            info_hash,
            muted,
            remote_port: remote.port,
            t,
        });
        if (!muted) {
            const response = Buffer.alloc(20);
            response.writeUInt32BE(1, 0);
            response.writeUInt32BE(transaction, 4);
            response.writeUInt32BE(1800, 8);
            this.socket.send(response, remote.port, remote.address);
        }
    }

    mute(): void {
        this.muted = true;
    }

    async close(): Promise<void> {
        await new Promise<void>((resolve) => {
            this.socket.close(() => resolve());
        });
    }
}

type BValue = Buffer | number | BValue[] | Map<string, BValue>;

function bdecode(bytes: Buffer, offset = 0, depth = 0): [BValue, number] {
    if (depth > 16) throw new Error("BencodeDepth");
    if (offset >= bytes.length) throw new Error("BencodeTruncated");
    const tag = bytes[offset] as number;
    if (tag === 0x69) {
        const end = bytes.indexOf(0x65, offset + 1);
        if (end < 0) throw new Error("BencodeInteger");
        const value = Number(bytes.subarray(offset + 1, end).toString("ascii"));
        return [value, end + 1];
    }
    if (tag === 0x6c) {
        const values: BValue[] = [];
        let cursor = offset + 1;
        while (cursor < bytes.length && bytes[cursor] !== 0x65) {
            const [value, next] = bdecode(bytes, cursor, depth + 1);
            values.push(value);
            cursor = next;
        }
        if (cursor >= bytes.length) throw new Error("BencodeList");
        return [values, cursor + 1];
    }
    if (tag === 0x64) {
        const map = new Map<string, BValue>();
        let cursor = offset + 1;
        while (cursor < bytes.length && bytes[cursor] !== 0x65) {
            const [key, next] = bdecode(bytes, cursor, depth + 1);
            if (!Buffer.isBuffer(key)) throw new Error("BencodeKey");
            const [value, end] = bdecode(bytes, next, depth + 1);
            map.set(key.toString("latin1"), value);
            cursor = end;
        }
        if (cursor >= bytes.length) throw new Error("BencodeDict");
        return [map, cursor + 1];
    }
    if (tag >= 0x30 && tag <= 0x39) {
        const colon = bytes.indexOf(0x3a, offset);
        if (colon < 0) throw new Error("BencodeString");
        const length = Number(bytes.subarray(offset, colon).toString("ascii"));
        const start = colon + 1;
        if (!Number.isInteger(length) || length < 0 || start + length > bytes.length) {
            throw new Error("BencodeStringLength");
        }
        return [bytes.subarray(start, start + length), start + length];
    }
    throw new Error("BencodeTag");
}

function bencode_value(value: BValue): Buffer {
    if (Buffer.isBuffer(value)) {
        return Buffer.concat([Buffer.from(`${value.length}:`, "ascii"), value]);
    }
    if (typeof value === "number") {
        return Buffer.from(`i${value}e`, "ascii");
    }
    if (Array.isArray(value)) {
        return Buffer.concat([Buffer.from("l", "ascii"), ...value.map(bencode_value), Buffer.from("e", "ascii")]);
    }
    const entries = [...value.entries()].sort(([left], [right]) => (left < right ? -1 : left > right ? 1 : 0));
    return Buffer.concat([
        Buffer.from("d", "ascii"),
        ...entries.flatMap(([key, item]) => [bencode_value(Buffer.from(key, "latin1")), bencode_value(item)]),
        Buffer.from("e", "ascii"),
    ]);
}

function map_field(map: Map<string, BValue>, name: string): BValue | undefined {
    const value = map.get(name);
    return value;
}

type DhtEvent = Readonly<{ info_hash: string; method: string; t: number }>;

class FakeDhtNode {
    readonly socket = createSocket("udp4");
    readonly node_id = randomBytes(20);
    readonly token = Buffer.from("readd-token", "ascii");
    readonly events: DhtEvent[] = [];
    readonly packets: number[] = [];
    address = "";
    failure: unknown = null;

    constructor() {
        if (this.node_id.length !== 20) throw new Error("DhtNodeIdLength");
        this.socket.on("error", (error) => {
            this.failure ??= error;
        });
        this.socket.on("message", (bytes, remote) => {
            try {
                this.receive(bytes, remote);
            } catch (error) {
                this.failure ??= error;
            }
        });
    }

    async listen(): Promise<void> {
        await new Promise<void>((resolve, reject) => {
            this.socket.once("error", reject);
            this.socket.bind(0, "127.0.0.1", () => {
                this.socket.removeListener("error", reject);
                resolve();
            });
        });
        this.address = `127.0.0.1:${this.socket.address().port}`;
    }

    private receive(bytes: Buffer, remote: RemoteInfo): void {
        const t = performance.now();
        const [parsed] = bdecode(bytes);
        if (!(parsed instanceof Map)) return;
        const kind = map_field(parsed, "y");
        if (!Buffer.isBuffer(kind) || kind.toString("ascii") !== "q") return;
        const method = map_field(parsed, "q");
        const transaction = map_field(parsed, "t");
        const args = map_field(parsed, "a");
        if (!Buffer.isBuffer(method) || !Buffer.isBuffer(transaction) || !(args instanceof Map)) return;
        const name = method.toString("ascii");
        const hash = map_field(args, "info_hash");
        if (name === "get_peers" || name === "announce_peer") {
            if (Buffer.isBuffer(hash) && hash.length === 20) {
                this.events.push({ info_hash: hash.toString("hex"), method: name, t });
            }
        }
        const reply: Map<string, BValue> = new Map();
        reply.set("id", this.node_id);
        if (name === "get_peers") {
            reply.set("nodes", Buffer.alloc(0));
            reply.set("token", this.token);
        } else if (name === "find_node") {
            reply.set("nodes", Buffer.alloc(0));
        } else if (name !== "ping" && name !== "announce_peer") {
            return;
        }
        const response = bencode_value(
            new Map<string, BValue>([
                ["r", reply],
                ["t", transaction],
                ["y", Buffer.from("r", "ascii")],
            ])
        );
        this.socket.send(response, remote.port, remote.address, (error) => {
            if (error) this.failure ??= error;
        });
    }

    get packet_count(): number {
        return this.events.length;
    }

    async close(): Promise<void> {
        await new Promise<void>((resolve) => this.socket.close(() => resolve()));
    }
}

function tracker_urls(live: string, second: string): string[] {
    return ORDER === "dead_first" ? [second, live] : [live, second];
}

function seed_buffer(index: number): Buffer {
    const value = Buffer.alloc(16_384, index % 251);
    value.writeUInt32BE(index, 0);
    return value;
}

function download_buffer(index: number): Buffer {
    return Buffer.alloc(DOWNLOAD_BYTES, (index + 17) % 251);
}

function handshake_packet(info_hash: Buffer, peer_id: Buffer): Buffer {
    const header = Buffer.alloc(68);
    header[0] = 19;
    header.write("BitTorrent protocol", 1, "ascii");
    info_hash.copy(header, 28);
    peer_id.copy(header, 48);
    return header;
}

async function handshake_once(address: string, info_hash: Buffer, attempt_ms: number): Promise<boolean> {
    const separator = address.lastIndexOf(":");
    const host = address.slice(0, separator);
    const port = Number(address.slice(separator + 1));
    const peer_id = Buffer.from(`-RD0001-${Math.random().toString(36).slice(2, 14).padEnd(12, "0")}`).subarray(0, 20);
    return await new Promise<boolean>((resolve) => {
        const socket = createConnection({ host, port });
        let received = 0;
        let settled = false;
        const finish = (value: boolean) => {
            if (settled) return;
            settled = true;
            clearTimeout(timer);
            socket.destroy();
            resolve(value);
        };
        const timer = setTimeout(() => finish(false), attempt_ms);
        socket.on("error", () => finish(false));
        socket.on("connect", () => {
            socket.write(handshake_packet(info_hash, peer_id));
        });
        socket.on("data", (bytes) => {
            received += bytes.length;
            if (received >= 68) finish(true);
        });
    });
}

async function measure_handshake(address: string, info_hash: Buffer, t_resume: number, deadline: number): Promise<number | null> {
    while (performance.now() < deadline) {
        const before = performance.now();
        const ok = await handshake_once(address, info_hash, 400);
        const after = performance.now();
        if (ok) {
            return after - t_resume;
        }
        const remaining = 50 - (performance.now() - before);
        if (remaining > 0) await sleep(remaining);
        if (after < t_resume) await sleep(10);
    }
    return null;
}

async function wait_for<T>(label: string, timeout_ms: number, predicate: () => T | Promise<T>, accepts: (value: T) => boolean): Promise<T> {
    const deadline = performance.now() + timeout_ms;
    for (;;) {
        const value = await predicate();
        if (accepts(value)) return value;
        if (performance.now() >= deadline) throw new Error(`Timeout:${label}`);
        await sleep(25);
    }
}

async function main() {
    const directory = mkdtempSync(join(tmpdir(), `readd-${LABEL}-`));
    const dht = new FakeDhtNode();
    const live = new HttpTracker("live", "live");
    let second: HttpTracker | UdpTracker | undefined;
    if (DEAD === "none") {
        second = new HttpTracker("second", "live");
    } else if (DEAD === "udp_start") {
        second = new UdpTracker("start");
    } else if (DEAD === "udp_later") {
        second = new UdpTracker("later");
    } else if (DEAD === "tcp_start") {
        second = new HttpTracker("second", "start");
    } else {
        second = new HttpTracker("second", "later");
    }
    let main_engine: any = null;
    let seeder_engine: any = null;
    let main_handles: number[] = [];
    let result: any = null;
    try {
        await dht.listen();
        await live.listen();
        await second.listen();

        const seed_trackers = tracker_urls(live.url, second.url);
        const capacity = {
            active_transfers_max: Math.max(32, COUNT + DOWNLOAD_COUNT + 20),
            download_peers_max: 64,
            seed_peers_max: 128,
            transfers_max: Math.max(4096, COUNT + DOWNLOAD_COUNT + 64),
        };
        main_engine = await ok(
            "create",
            sdk.create_engine({ native_path: ADDON, network_autostart: false, capacity })
        );
        await ok(
            "settings",
            main_engine.apply_settings({
                alert_mask: 0x01_ff_ef_7f,
                announce_to_all_tiers: true,
                announce_to_all_trackers: true,
                connections_limit: 200,
                dht_bootstrap_nodes: dht.address,
                enable_dht: true,
                enable_lsd: false,
                enable_natpmp: false,
                enable_upnp: false,
                in_enc_policy: "disabled",
                out_enc_policy: "disabled",
                zt_enable_pcp: false,
            })
        );
        const listen = await ok("listen", main_engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
        const listen_address: string = listen.bound_address;
        if (!listen_address) throw new Error("ListenAddressMissing");
        await ok("dht_start", main_engine.dht_start({ listen_address: "127.0.0.1:0", bootstrap: dht.address }));
        const inspector = await ok("inspector", sdk.create_inspector({ native_path: ADDON }));

        const seed_hashes: string[] = [];
        for (let index = 0; index < COUNT; index += 1) {
            const path = join(directory, `seed-${index}`);
            writeFileSync(path, seed_buffer(index));
            const torrent = await ok(
                `create_torrent:${index}`,
                main_engine.create_torrent({
                    path,
                    piece_length_bytes: 16_384,
                    version: "v1",
                    trackers: seed_trackers,
                })
            );
            const inspected = inspector.inspect(torrent);
            if (inspected.error !== null) throw new Error(`inspect:${inspected.error.message}`);
            seed_hashes.push(inspected.data.info_hash);
            const handle = await ok(
                `start_seed:${index}`,
                main_engine.start_seed({
                    torrent,
                    source_path: path,
                    seed_mode: true,
                })
            );
            main_handles.push(handle);
        }

        type DownloadInfo = { handle: number; info_hash: string; bytes: Buffer; baseline: any; seeder_handle: number };
        const downloads: DownloadInfo[] = [];
        let seeder_address = "";
        if (MODE === "download") {
            const seeder_addon = join(directory, "seeder.node");
            copyFileSync(ADDON, seeder_addon);
            seeder_engine = await ok(
                "create_seeder",
                sdk.create_engine({
                    native_path: seeder_addon,
                    network_autostart: false,
                    capacity: {
                        active_transfers_max: Math.max(32, DOWNLOAD_COUNT + 8),
                        download_peers_max: 32,
                        seed_peers_max: 128,
                        transfers_max: Math.max(512, DOWNLOAD_COUNT + 64),
                    },
                })
            );
            await ok(
                "seeder_settings",
                seeder_engine.apply_settings({
                    alert_mask: 0x01_ff_ef_7f,
                    announce_to_all_tiers: true,
                    announce_to_all_trackers: true,
                    connections_limit: 200,
                    enable_dht: false,
                    enable_lsd: false,
                    enable_natpmp: false,
                    enable_upnp: false,
                    in_enc_policy: "disabled",
                    out_enc_policy: "disabled",
                    zt_enable_pcp: false,
                })
            );
            const seeder_listen = await ok(
                "seeder_listen",
                seeder_engine.listen_tcp({ listen_address: "127.0.0.1:0" })
            );
            seeder_address = seeder_listen.bound_address;
            if (!seeder_address) throw new Error("SeederAddressMissing");
            const download_inputs: Array<{ info_hash: string; bytes: Buffer; seeder_path: string; seeder_handle: number }> = [];
            for (let index = 0; index < DOWNLOAD_COUNT; index += 1) {
                const seeder_path = join(directory, `dl-${index}`);
                writeFileSync(seeder_path, download_buffer(index));
                const torrent = await ok(
                    `create_download_torrent:${index}`,
                    main_engine.create_torrent({
                        path: seeder_path,
                        piece_length_bytes: DOWNLOAD_PIECE_BYTES,
                        version: "v1",
                        trackers: seed_trackers,
                    })
                );
                const inspected = inspector.inspect(torrent);
                if (inspected.error !== null) throw new Error(`inspect_download:${inspected.error.message}`);
                const info_hash = inspected.data.info_hash;
                const seeder_handle = await ok(
                    `seeder_start:${index}`,
                    seeder_engine.start_seed({
                        torrent,
                        source_path: seeder_path,
                        seed_mode: true,
                        announce_trackers: false,
                        transport: "tcp",
                    })
                );
                download_inputs.push({ info_hash, bytes: torrent, seeder_path, seeder_handle });
            }
            if (KNOWN === "tracker") {
                const compact = compact_peer(seeder_address);
                for (const input of download_inputs) live.peers.set(input.info_hash, compact);
            }
            for (const input of download_inputs) {
                const output = join(directory, `out-${input.info_hash.slice(0, 8)}`);
                const handle = await ok(
                    `download_start:${input.info_hash.slice(0, 8)}`,
                    main_engine.start({
                        magnet: `magnet:?xt=urn:btih:${input.info_hash}`,
                        torrent: input.bytes,
                        output_path: output,
                        transport: "tcp",
                        timeout_ms: 0xff_ff_ff_ff,
                    })
                );
                await ok(
                    `download_rate:${handle}`,
                    main_engine.set_rate_limits(
                        { download_limit_bytes_s: DOWNLOAD_LIMIT_BYTES_S, upload_limit_bytes_s: -1 },
                        handle
                    )
                );
                await ok(`connect_peer:${handle}`, main_engine.connect_peer(handle, seeder_address));
                main_handles.push(handle);
                downloads.push({ handle, info_hash: input.info_hash, bytes: input.bytes, baseline: null, seeder_handle: input.seeder_handle });
            }
            await wait_for(
                "download_transfer_start",
                INITIAL_TIMEOUT_MS,
                async () => {
                    const statuses = await Promise.all(
                        downloads.map((item) => ok(`status:${item.handle}`, main_engine.torrent_status(item.handle)))
                    );
                    return statuses;
                },
                (statuses) => statuses.every((status: any) => status.num_peers > 0 && status.total_download_bytes > 0n)
            );
        }

        const download_hashes = downloads.map((item) => item.info_hash);
        const all_hashes = [...seed_hashes, ...download_hashes];
        const all_hash_set = new Set(all_hashes);
        const live_started_hashes = () =>
            new Set(
                live.requests
                    .filter((entry) => entry.event === "started" && all_hash_set.has(entry.info_hash))
                    .map((entry) => entry.info_hash)
            );

        const wait_ms = INITIAL_TIMEOUT_MS;
        await wait_for(
            "initial_live_started",
            wait_ms,
            () => live_started_hashes().size,
            (size) => size >= all_hashes.length
        );

        if (DEAD === "none") {
            await wait_for(
                "initial_second_started",
                wait_ms,
                () =>
                    new Set(
                        (second as HttpTracker).requests
                            .filter((entry) => entry.event === "started" && all_hash_set.has(entry.info_hash))
                            .map((entry) => entry.info_hash)
                    ).size,
                (size) => size >= all_hashes.length
            );
        } else if (DEAD === "udp_later" || DEAD === "tcp_later") {
            await wait_for(
                "initial_second_started",
                wait_ms,
                () => {
                    if (second instanceof HttpTracker) {
                        return new Set(
                            second.requests
                                .filter((entry) => entry.answered && entry.event === "started" && all_hash_set.has(entry.info_hash))
                                .map((entry) => entry.info_hash)
                        ).size;
                    }
                    return new Set(
                        (second as UdpTracker).packets
                            .filter((entry) => entry.action === 1 && entry.event === "started" && entry.info_hash !== null && all_hash_set.has(entry.info_hash))
                            .map((entry) => entry.info_hash)
                    ).size;
                },
                (size) => size >= all_hashes.length
            );
            if (env.MUTE !== "after_pause") second.mute();
        } else if (DEAD === "tcp_start") {
            await wait_for(
                "initial_dead_attempts",
                wait_ms,
                () =>
                    new Set(
                        (second as HttpTracker).requests
                            .filter((entry) => entry.info_hash !== null && all_hash_set.has(entry.info_hash))
                            .map((entry) => entry.info_hash)
                    ).size,
                (size) => size >= all_hashes.length
            );
        } else {
            await wait_for(
                "initial_dead_udp_attempts",
                wait_ms,
                () => (second as UdpTracker).packets.filter((entry) => entry.action === 0).length,
                (count) => count >= all_hashes.length
            );
        }

        const pause_handles = [...main_handles];
        const t_pause = performance.now();
        await Promise.all(pause_handles.map((handle) => ok(`pause:${handle}`, main_engine.pause(handle))));
        const pause_ms = round1(performance.now() - t_pause);
        if (env.MUTE === "after_pause") (second as HttpTracker | UdpTracker).mute();
        const connected_before_resume = (
            await Promise.all(
                downloads.map((item) => ok(`seeder_idle:${item.seeder_handle}`, seeder_engine.torrent_status(item.seeder_handle)))
            )
        ).filter((status: any) => status.num_peers > 0).length;
        const t_resume = performance.now();
        const resume_all = Promise.all(pause_handles.map((handle) => ok(`resume:${handle}`, main_engine.resume(handle))));
        const resume_timed = resume_all.then(() => round1(performance.now() - t_resume));
        const reconnect_task =
            MODE === "download" && KNOWN === "reconnect" && seeder_address !== ""
                ? resume_all.then(() =>
                      Promise.all(
                          downloads.map((item) => ok(`reconnect:${item.handle}`, main_engine.connect_peer(item.handle, seeder_address)))
                      )
                  )
                : Promise.resolve();

        const deadline = t_resume + RESUME_TIMEOUT_MS;
        const sample_count = Math.min(HANDSHAKE_SAMPLE_COUNT, seed_hashes.length);
        const sample_indices: number[] = [];
        for (let index = 0; index < sample_count; index += 1) {
            const selected =
                sample_count === 1 ? 0 : Math.floor((index * (seed_hashes.length - 1)) / (sample_count - 1));
            if (!sample_indices.includes(selected)) sample_indices.push(selected);
        }
        const seed_handshake_hashes = sample_indices.map((index) => seed_hashes[index] as string);
        const download_handshake_hashes = MODE === "download" ? downloads.map((item) => item.info_hash) : [];
        const handshake_task = Promise.all(
            [...seed_handshake_hashes, ...download_handshake_hashes].map(async (hash) => ({
                info_hash: hash,
                ms: await measure_handshake(listen_address, Buffer.from(hash, "hex"), t_resume, deadline),
            }))
        );

        const download_active_ms = new Map<string, number | null>();
        const download_task =
            MODE === "download"
                ? Promise.all(
                      downloads.map(async (item) => {
                          while (performance.now() < deadline) {
                              const status = await ok(`seeder_poll:${item.seeder_handle}`, seeder_engine.torrent_status(item.seeder_handle));
                              if (status.num_peers > 0) {
                                  download_active_ms.set(item.info_hash, performance.now() - t_resume);
                                  return;
                              }
                              await sleep(25);
                          }
                          download_active_ms.set(item.info_hash, null);
                      })
                  )
                : Promise.resolve();

        const wait_started_task = (async () => {
            while (performance.now() < deadline) {
                const seen = new Set(
                    live.requests
                        .filter((entry) => entry.event === "started" && entry.t >= t_resume && all_hash_set.has(entry.info_hash))
                        .map((entry) => entry.info_hash)
                );
                if (all_hashes.every((hash) => seen.has(hash))) break;
                await sleep(25);
            }
        })();

        const [resume_ms, handshake_results] = await Promise.all([resume_timed, handshake_task, download_task, wait_started_task, reconnect_task]);
        const resume_ms_value = resume_ms;

        const post_dht_deadline = Math.min(deadline, performance.now() + DHT_GRACE_MS);
        while (performance.now() < post_dht_deadline) {
            const covered = all_hashes.every((hash) =>
                dht.events.some((event) => event.info_hash === hash && event.t >= t_resume)
            );
            if (covered) break;
            await sleep(25);
        }

        const live_new_started = (hash: string): number | null => {
            const entry = live.requests.find(
                (item) => item.info_hash === hash && item.event === "started" && item.t >= t_resume
            );
            return entry ? entry.t - t_resume : null;
        };
        const live_events = (hashes: readonly string[]) => {
            const set = new Set(hashes);
            let started = 0;
            let stopped = 0;
            for (const entry of live.requests) {
                if (!set.has(entry.info_hash)) continue;
                if (entry.event === "started") started += 1;
                if (entry.event === "stopped") stopped += 1;
            }
            return { started, stopped };
        };
        const order_violations = (hashes: readonly string[]) => {
            let violations = 0;
            for (const hash of hashes) {
                const entries = live.requests.filter((item) => item.info_hash === hash);
                const started = entries.find((item) => item.event === "started" && item.t >= t_resume);
                if (!started) continue;
                for (const entry of entries) {
                    if (entry.event === "stopped" && entry.t > started.t) violations += 1;
                }
            }
            return violations;
        };
        const dht_stats = (hashes: readonly string[]) => {
            const values: number[] = [];
            let seen_before = 0;
            for (const hash of hashes) {
                const events_for = dht.events.filter((event) => event.info_hash === hash);
                if (events_for.some((event) => event.t < t_pause)) seen_before += 1;
                const post = events_for.find((event) => event.t >= t_resume);
                if (post) values.push(post.t - t_resume);
            }
            const summary = summarize_basic(values, hashes.length);
            return { ...summary, seen_before_pause: seen_before };
        };
        const live_stats = (hashes: readonly string[]) => {
            const values = hashes
                .map((hash) => live_new_started(hash))
                .filter((value): value is number => value !== null);
            return summarize(values, hashes.length);
        };
        const stats_for = (hashes: readonly string[]) => ({
            live_started_ms: live_stats(hashes),
            live_events: live_events(hashes),
            order_violations: order_violations(hashes),
            dht_ms: dht_stats(hashes),
        });

        const top = stats_for(seed_hashes);
        const seed_handshake_values = handshake_results
            .filter((item) => seed_handshake_hashes.includes(item.info_hash))
            .map((item) => item.ms)
            .filter((value): value is number => value !== null);
        const download_handshake_values = handshake_results
            .filter((item) => download_handshake_hashes.includes(item.info_hash))
            .map((item) => item.ms)
            .filter((value): value is number => value !== null);
        const result_downloads =
            MODE === "download"
                ? {
                      known: KNOWN,
                      ...stats_for(download_hashes),
                      connected_before_resume,
                      seeder_connected_ms: summarize_basic(
                          [...download_active_ms.values()].filter((value): value is number => value !== null),
                          downloads.length
                      ),
                      incoming_ms: summarize_basic(download_handshake_values, downloads.length),
                      finished: await Promise.all(
                          downloads.map(async (item) => {
                              const status = await ok(`status_final:${item.handle}`, main_engine.torrent_status(item.handle));
                              return status.total_wanted_done_bytes >= BigInt(DOWNLOAD_BYTES) ||
                                  status.state === "finished" ||
                                  status.state === "seeding";
                          })
                      ).then((values) => values.filter(Boolean).length),
                  }
                : undefined;

        let close_ms = 0;
        process.stdout.write(`EARLY ${JSON.stringify({ label: LABEL, mode: MODE, dead: DEAD, order: ORDER, count: COUNT, pause_ms, live_started_ms: top.live_started_ms, live_events: top.live_events, order_violations: top.order_violations, downloads: result_downloads })}\n`);
        if (env.MUTE === "after_pause") process.exit(0);
        {
            if (seeder_engine !== null) {
                await ok("close_seeder", seeder_engine.close());
                seeder_engine = null;
            }
            const close_started = performance.now();
            await ok("close", main_engine.close());
            close_ms = round1(performance.now() - close_started);
            main_engine = null;
        }
        const seed_incoming = summarize_basic(seed_handshake_values, seed_handshake_hashes.length);
        result = {
            label: LABEL,
            platform: process.platform,
            mode: MODE,
            dead: DEAD,
            order: ORDER,
            count: COUNT,
            pause_ms,
            resume_ms: resume_ms_value,
            live_started_ms: top.live_started_ms,
            live_events: top.live_events,
            order_violations: top.order_violations,
            incoming_ms: seed_incoming,
            dht_ms: top.dht_ms,
            close_ms,
            ...(MODE === "download" ? { downloads: result_downloads } : {}),
        };
        if (dht.failure) throw new Error(`DhtFailure:${String(dht.failure)}`);
        if (live.failure) throw new Error(`LiveTrackerFailure:${String(live.failure)}`);
        if (second.failure) throw new Error(`SecondTrackerFailure:${String(second.failure)}`);
    } finally {
        if (seeder_engine !== null) {
            try {
                await seeder_engine.close();
            } catch {}
        }
        if (main_engine !== null) {
            try {
                await main_engine.close();
            } catch {}
        }
        try {
            if (second instanceof HttpTracker) await second.close();
            else if (second !== undefined) await second.close();
        } catch {}
        try {
            await live.close();
        } catch {}
        try {
            await dht.close();
        } catch {}
        try {
            rmSync(directory, { recursive: true, force: true });
        } catch {}
    }
    process.stdout.write(`RESULT ${JSON.stringify(result)}\n`);
}

try {
    await main();
    process.exit(0);
} catch (error) {
    const message = error instanceof Error ? error.stack ?? error.message : String(error);
    process.stderr.write(`ERROR ${message}\n`);
    process.exit(1);
}
