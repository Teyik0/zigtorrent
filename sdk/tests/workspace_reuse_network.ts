import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const payload_bytes = 8 * 1024 * 1024;
const piece_bytes = 65_536;
const read_bytes = 65_536;
const slow_bytes_s = 2 * 1024 * 1024;
const wait_ms_max = 60_000;
const rounds = 4;
const script = fileURLToPath(import.meta.url);

type Request = Readonly<{
    kind: "seed" | "restart_seed" | "download_part" | "download_rest" | "remove" | "close";
    address: string;
    round: number;
}>;
type Side = (request: Request) => Promise<string>;

const limits = (download_limit_bytes_s: number) => ({
    download_limit_bytes_s,
    upload_limit_bytes_s: -1,
});

function sha256(bytes: Uint8Array): string {
    return createHash("sha256").update(bytes).digest("hex");
}

function magnet_link(torrent: Uint8Array): string {
    const text = Buffer.from(torrent).toString("latin1");
    const start = text.indexOf("4:infod") + 6;
    assert(start >= 6 && torrent.at(-1) === 0x65);
    const info = torrent.subarray(start, torrent.length - 1);
    return `magnet:?xt=urn:btih:${createHash("sha1").update(info).digest("hex")}`;
}

class Peer {
    readonly engine: Engine;
    readonly folder: string;
    handle = 0;

    constructor(engine: Engine, folder: string) {
        this.engine = engine;
        this.folder = folder;
    }

    async run({ kind, address, round }: Request): Promise<string> {
        switch (kind) {
            case "seed":
                return await this.seed(round);
            case "restart_seed":
                return await this.restart_seed();
            case "download_part":
                return await this.download_part(round, address);
            case "download_rest":
                return await this.download_rest(round, address);
            case "remove":
                unwrap(await this.engine.remove(this.handle));
                return "";
            case "close":
                unwrap(await this.engine.close());
                return "";
            default:
                throw new Error("WorkspaceReuseRequestUnknown");
        }
    }

    path(name: string, round: number): string {
        return join(this.folder, `${name}-${round}.bin`);
    }

    async wait(
        label: string,
        ready: (snapshot: TransferSnapshot) => boolean
    ): Promise<TransferSnapshot> {
        let last: TransferSnapshot | null = null;
        for (const finish = performance.now() + wait_ms_max; performance.now() < finish; ) {
            last = unwrap(await this.engine.snapshot(this.handle));
            if (last.state === "failed") {
                throw new Error(`WorkspaceReuseFailed ${label}: ${last.error.message}`);
            }
            if (ready(last)) {
                return last;
            }
            await delay(10);
        }
        throw new Error(`WorkspaceReuseTimeout ${label}: ${last?.state} ${last?.verified_bytes}`);
    }

    async seed(round: number): Promise<string> {
        const source_path = this.path("source", round);
        await writeFile(source_path, randomBytes(payload_bytes));
        const torrent = unwrap(
            await this.engine.create_torrent({ path: source_path, piece_length_bytes: piece_bytes })
        );
        await writeFile(this.path("torrent", round), torrent);
        this.handle = unwrap(
            await this.engine.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                source_path,
                torrent,
            })
        );
        await this.seeding_address();
        return await this.restart_seed();
    }

    async seeding_address(): Promise<string> {
        const snapshot = await this.wait(
            "seed",
            (value) => value.listening && value.phase === "seeding"
        );
        assert(snapshot.bound_address);
        return snapshot.bound_address;
    }

    async restart_seed(): Promise<string> {
        unwrap(await this.engine.pause(this.handle));
        assert.equal(unwrap(await this.engine.snapshot(this.handle)).state, "paused");
        unwrap(await this.engine.resume(this.handle));
        return await this.seeding_address();
    }

    async download_part(round: number, address: string): Promise<string> {
        const torrent = new Uint8Array(await readFile(this.path("torrent", round)));
        unwrap(await this.engine.set_rate_limits(limits(slow_bytes_s)));
        this.handle = unwrap(
            await this.engine.start({
                dynamic_selection: true,
                keep_discovering: true,
                magnet: magnet_link(torrent),
                output_path: this.path("output", round),
                timeout_ms: 0xff_ff_ff_ff,
                torrent,
                transport: "tcp",
            })
        );
        unwrap(await this.engine.connect_peer(this.handle, address));
        await this.wait("part", (value) => value.verified_bytes > 0n);
        unwrap(await this.engine.pause(this.handle));
        const partial = unwrap(await this.engine.snapshot(this.handle)).verified_bytes;
        assert(partial > 0n && partial < BigInt(payload_bytes), `partial ${partial}`);
        return String(partial);
    }

    async download_rest(round: number, address: string): Promise<string> {
        unwrap(await this.engine.set_rate_limits(limits(-1)));
        unwrap(await this.engine.resume(this.handle));
        unwrap(await this.engine.connect_peer(this.handle, address));
        await this.wait("whole", (value) => value.verified_bytes === BigInt(payload_bytes));
        const expected = sha256(await readFile(this.path("source", round)));
        assert.equal(sha256(await this.read_all()), expected);
        unwrap(await this.engine.pause(this.handle));
        assert.equal(sha256(await readFile(this.path("output", round))), expected);
        return expected;
    }

    async read_all(): Promise<Uint8Array> {
        const chunks: Uint8Array[] = [];
        for (let offset = 0; offset < payload_bytes; offset += read_bytes) {
            chunks.push(
                unwrap(
                    await this.engine.read(this.handle, {
                        file_index: 0,
                        length_bytes: read_bytes,
                        offset_bytes: BigInt(offset),
                    })
                )
            );
        }
        return Buffer.concat(chunks);
    }
}

async function open_peer(runtime: string, native_path: string, folder: string): Promise<Peer> {
    const sdk = await import(runtime === "bun" ? "../src/index.ts" : "../dist/index.js");
    const engine = unwrap(
        await sdk.create_engine({
            capacity: {
                active_transfers_max: 1,
                download_peers_max: 64,
                seed_peers_max: 128,
                transfers_max: 8,
            },
            native_path,
            network_autostart: false,
        })
    ) as Engine;
    return new Peer(engine, folder);
}

async function serve_parent(peer: Peer): Promise<void> {
    process.stdout.write("ready\n");
    for await (const line of createInterface({ input: process.stdin })) {
        process.stdout.write(`${await peer.run(JSON.parse(line))}\n`);
    }
}

async function transfer(seeder: Side, leecher: Side, round: number): Promise<string> {
    const first = await seeder({ address: "", kind: "seed", round });
    const partial = await leecher({ address: first, kind: "download_part", round });
    const second = await seeder({ address: "", kind: "restart_seed", round });
    await leecher({ address: second, kind: "download_rest", round });
    await leecher({ address: "", kind: "remove", round });
    await seeder({ address: "", kind: "remove", round });
    return partial;
}

async function run_parent(runtime: string, native_path: string): Promise<void> {
    const folder = await mkdtemp(join(tmpdir(), "zt-reuse-"));
    const child = spawn(
        process.execPath,
        [script, runtime, `--addon=${native_path}`, `--shared=${folder}`],
        { stdio: ["pipe", "pipe", "inherit"] }
    );
    const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
    const answer = async () => {
        const line = await lines.next();
        assert(!line.done, "WorkspaceReuseChildExited");
        return line.value;
    };
    const remote: Side = async (request) => {
        child.stdin.write(`${JSON.stringify(request)}\n`);
        return await answer();
    };
    try {
        assert.equal(await answer(), "ready");
        const peer = await open_peer(runtime, native_path, folder);
        const local: Side = async (request) => await peer.run(request);
        for (let round = 0; round < rounds; round += 1) {
            const partial = await (round % 2 === 0
                ? transfer(local, remote, round)
                : transfer(remote, local, round));
            process.stdout.write(
                `SDK workspace reuse ${runtime}: round ${round} paused at ${partial} bytes, hash matches\n`
            );
        }
        await remote({ address: "", kind: "close", round: rounds });
        await local({ address: "", kind: "close", round: rounds });
    } finally {
        child.stdin.end();
        child.kill();
        await rm(folder, { force: true, maxRetries: 5, recursive: true });
    }
}

const argument = (name: string) =>
    process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
const runtime = process.argv[2] ?? "";
assert(runtime === "bun" || runtime === "node");
const native_path = resolve(
    argument("addon") ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const shared = argument("shared");
if (shared) {
    await serve_parent(await open_peer(runtime, native_path, shared));
} else {
    await run_parent(runtime, native_path);
}
