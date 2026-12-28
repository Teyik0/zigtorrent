import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type RemoteInfo } from "node:dgram";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { AnnounceEntry, Engine, TrackerEdit, TransferSnapshot } from "../src/types.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 16_384;
const deadline_ms = 45_000;
const trackers_max = 64;

type Scenario = Readonly<{
    name: string;
    tiers: number;
    per_tier: number;
    working: number;
    hybrid?: boolean;
    private_torrent?: boolean;
}>;

const scenarios: readonly Scenario[] = [
    { name: "22 single-tracker tiers", per_tier: 1, tiers: 22, working: 20 },
    { name: "one tier with 22 URLs", per_tier: 22, tiers: 1, working: 20 },
    { name: "300 tiers past the capacity", per_tier: 1, tiers: 300, working: 1 },
    {
        hybrid: true,
        name: "hybrid with 22 single-tracker tiers",
        per_tier: 1,
        tiers: 22,
        working: 20,
    },
    { name: "private with 70 tiers", per_tier: 1, private_torrent: true, tiers: 70, working: 20 },
];

const dead_tracker = createServer((_, response) => response.writeHead(404).end());
await new Promise<void>((done) => dead_tracker.listen(0, "127.0.0.1", done));
const dead_url = `http://127.0.0.1:${(dead_tracker.address() as AddressInfo).port}/announce`;

const magnet_urls = Array.from({ length: 50 }, (_, index) => `${dead_url}?magnet=${index}`);

class UdpTracker {
    readonly socket = createSocket("udp4");
    readonly ports = new Set<number>();
    found = 0;

    async listen(): Promise<string> {
        this.socket.on("message", (bytes, remote) => this.reply(bytes, remote));
        report_socket_errors(this.socket, (error) => {
            throw error;
        });
        await new Promise<void>((done) => this.socket.bind(0, "127.0.0.1", done));
        return `udp://127.0.0.1:${this.socket.address().port}/announce`;
    }

    private reply(bytes: Buffer, remote: RemoteInfo): void {
        if (bytes.length < 16) {
            return;
        }
        const action = bytes.readUInt32BE(8);
        const body = action === 0 ? connection() : this.announce(bytes);
        const header = Buffer.alloc(8);
        header.writeUInt32BE(action, 0);
        bytes.copy(header, 4, 12, 16);
        this.socket.send(Buffer.concat([header, body]), remote.port, remote.address);
    }

    private announce(bytes: Buffer): Buffer {
        const port = bytes.readUInt16BE(96);
        const peers = [...this.ports].filter((known) => known !== port);
        if (bytes.readBigUInt64BE(64) === 0n) {
            this.ports.add(port);
        }
        this.found += peers.length;
        const body = Buffer.alloc(12 + peers.length * 6);
        body.writeUInt32BE(1800, 0);
        peers.forEach((known, index) => {
            body.set([127, 0, 0, 1], 12 + index * 6);
            body.writeUInt16BE(known, 16 + index * 6);
        });
        return body;
    }
}

function connection(): Buffer {
    const body = Buffer.alloc(8);
    body.writeBigUInt64BE(0x41_72_7a_74n, 0);
    return body;
}

function text(value: string): Buffer {
    return Buffer.from(`${Buffer.byteLength(value)}:${value}`);
}

function fixture(scenario: Scenario, url: string) {
    const seed = scenarios.indexOf(scenario) + 7;
    const data = Buffer.from(
        Array.from({ length: 3 * piece_bytes + 77 }, (_, i) => (i * seed) % 253)
    );
    const hashes: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += piece_bytes) {
        hashes.push(
            createHash("sha1")
                .update(data.subarray(offset, offset + piece_bytes))
                .digest()
        );
    }
    const pieces = Buffer.concat(hashes);
    const info = Buffer.concat([
        Buffer.from(`d6:lengthi${data.length}e4:name6:tr.bin12:piece lengthi${piece_bytes}e`),
        Buffer.from(`6:pieces${pieces.length}:`),
        pieces,
        Buffer.from(scenario.private_torrent ? "7:privatei1ee" : "e"),
    ]);
    const urls = Array.from({ length: scenario.tiers * scenario.per_tier }, (_, index) =>
        index === scenario.working ? url : `${dead_url}?dead=${index}`
    );
    const tiers = Array.from({ length: scenario.tiers }, (_, tier) =>
        Buffer.concat([
            Buffer.from("l"),
            ...urls.slice(tier * scenario.per_tier, (tier + 1) * scenario.per_tier).map(text),
            Buffer.from("e"),
        ])
    );
    return {
        data,
        topics: `xt=urn:btih:${createHash("sha1").update(info).digest("hex")}`,
        torrent: Buffer.concat([
            Buffer.from("d13:announce-listl"),
            ...tiers,
            Buffer.from("e4:info"),
            info,
            Buffer.from("e"),
        ]),
        urls,
    };
}

async function hybrid_torrent(api: Engine, path: string, trackers: readonly string[]) {
    const torrent = Buffer.from(
        unwrap(
            await api.create_torrent({
                path,
                piece_length_bytes: piece_bytes,
                trackers,
                version: "hybrid",
            })
        )
    );
    const info = torrent.subarray(
        torrent.indexOf("4:info") + 6,
        torrent.indexOf("12:piece layers")
    );
    const digest = (algorithm: string) => createHash(algorithm).update(info).digest("hex");
    return {
        topics: `xt=urn:btih:${digest("sha1")}&xt=urn:btmh:1220${digest("sha256")}`,
        torrent,
    };
}

async function until(
    read: () => Promise<TransferSnapshot>,
    accepts: (value: TransferSnapshot) => boolean
): Promise<void> {
    const finish = Date.now() + deadline_ms;
    for (;;) {
        const value = await read();
        assert.notEqual(value.state, "failed", value.error?.message ?? "TransferFailed");
        if (accepts(value)) {
            return;
        }
        assert(Date.now() < finish, `LongTrackerListDeadline phase=${value.phase}`);
        await delay(10);
    }
}

async function check_listing(api: Engine, handle: number, urls: readonly string[]): Promise<void> {
    const listed = unwrap(await api.trackers(handle));
    assert.deepEqual(unique(listed), new Set(urls.slice(0, trackers_max)));
}

function unique(trackers: readonly { url: string }[]): Set<string> {
    return new Set(trackers.map((entry) => entry.url));
}

async function replace_when_ready(
    api: Engine,
    handle: number,
    trackers: readonly TrackerEdit[]
): Promise<readonly AnnounceEntry[]> {
    const finish = Date.now() + deadline_ms;
    for (;;) {
        const replaced = await api.replace_trackers(handle, trackers);
        if (replaced.error?.code !== "TrackerUpdatePending") {
            return unwrap(replaced);
        }
        assert(Date.now() < finish, "TrackerReplaceDeadline");
        await delay(10);
    }
}

async function check_replace(api: Engine, handle: number): Promise<void> {
    const full = Array.from({ length: trackers_max }, (_, tier) => ({
        tier,
        url: `${dead_url}?replaced=${tier}`,
    }));
    assert.deepEqual(unique(unwrap(await api.replace_trackers(handle, full))), unique(full));
    const added = await api.add_tracker(handle, `${dead_url}?extra`);
    assert.equal(added.error?.code, "TooManyTrackers");
    const first = { url: "udp://127.0.0.1:1" };
    const over = [...full.map((entry) => ({ ...entry, tier: entry.tier + 1 })), first];
    const listed = await replace_when_ready(api, handle, over);
    assert.deepEqual(unique(listed), unique([first, ...full.slice(0, -1)]));
}

async function run(api: Engine, base: string, scenario: Scenario): Promise<void> {
    const directory = join(base, String(scenarios.indexOf(scenario)));
    await mkdir(directory);
    const tracker = new UdpTracker();
    const address = await tracker.listen();
    try {
        await run_transfer(api, directory, scenario, tracker, address);
    } finally {
        tracker.socket.close();
    }
}

async function run_transfer(
    api: Engine,
    directory: string,
    scenario: Scenario,
    tracker: UdpTracker,
    address: string
): Promise<void> {
    const base_value = fixture(scenario, address);
    const source_path = join(directory, "source");
    const output_path = join(directory, "output");
    const downloaded_path = scenario.hybrid ? join(output_path, "tr.bin") : output_path;
    if (scenario.hybrid) {
        await mkdir(source_path);
    }
    const data_path = scenario.hybrid ? join(source_path, "tr.bin") : source_path;
    await writeFile(data_path, base_value.data);
    const value = scenario.hybrid
        ? { ...base_value, ...(await hybrid_torrent(api, data_path, base_value.urls)) }
        : base_value;
    const listed_by_magnet = scenario.private_torrent ? value.urls : magnet_urls;
    const merged = [...value.urls, ...listed_by_magnet];
    const seed = unwrap(
        await api.start_seed({ announce_trackers: true, source_path, torrent: value.torrent })
    );
    try {
        const finish = Date.now() + deadline_ms;
        while (tracker.ports.size === 0) {
            assert(Date.now() < finish, "SeedAnnounceDeadline");
            await delay(10);
        }
        await check_listing(api, seed, value.urls);
        const options = {
            magnet: `magnet:?${value.topics}${listed_by_magnet
                .map((url) => `&tr=${encodeURIComponent(url)}`)
                .join("")}`,
            output_path,
            torrent: value.torrent,
        };
        const handle = unwrap(await api.start(options));
        await until(
            async () => unwrap(await api.snapshot(handle)),
            (snapshot) => snapshot.state === "complete"
        );
        assert.deepEqual(await readFile(downloaded_path), value.data);
        assert(tracker.found > 0, "PeerNotFoundThroughTracker");
        await check_listing(api, handle, merged);
        const resume_data = unwrap(await api.save_resume_data(handle));
        unwrap(await api.remove(handle));
        const resumed = unwrap(await api.start({ ...options, resume_data, resume_existing: true }));
        await until(
            async () => unwrap(await api.snapshot(resumed)),
            (snapshot) => snapshot.state === "complete"
        );
        await check_listing(api, resumed, merged);
        unwrap(await api.remove(resumed));
        await check_replace(api, seed);
        console.log(`SDK long tracker list: ${scenario.name} passed`);
    } finally {
        unwrap(await api.remove(seed));
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
const api: Engine = unwrap(
    await (runtime === "bun"
        ? binding.create_bun_engine(addon, { network_autostart: false })
        : binding.create_native_engine(addon, { network_autostart: false }))
);
const directory = await mkdtemp(join(tmpdir(), "zt-long-tracker-list-"));
try {
    for (const scenario of scenarios) {
        await run(api, directory, scenario);
    }
} finally {
    dead_tracker.close();
    try {
        unwrap(await api.close());
    } finally {
        await rm(directory, { force: true, recursive: true });
    }
}
