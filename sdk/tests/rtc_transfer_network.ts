import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { RtcWsTracker } from "./rtc_ws_tracker_fixture.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 16_384;
const content_bytes = 512 * 1024;
const deadline_ms = 30_000;

type Runtime = "bun" | "node";
type Variant = "plain" | "throttled" | "reconnect" | "own_listener";

const admit_delay_ms: Record<Variant, number> = {
    own_listener: 0,
    plain: 0,
    reconnect: 4000,
    throttled: 0,
};

function content(): Buffer {
    return Buffer.from(Array.from({ length: content_bytes }, (_, index) => (index * 31 + 7) % 251));
}

function torrent_for(data: Buffer): { torrent: Buffer; info_hash: Buffer } {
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
        Buffer.from(`d6:lengthi${data.length}e4:name7:rtc.bin12:piece lengthi${piece_bytes}e`),
        Buffer.from(`6:pieces${pieces.length}:`),
        pieces,
        Buffer.from("e"),
    ]);
    const info_hash = createHash("sha1").update(info).digest();
    return { info_hash, torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]) };
}

async function open(runtime: Runtime, addon: string): Promise<Engine> {
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    return unwrap(
        await (runtime === "bun"
            ? binding.create_bun_engine(addon, { network_autostart: false })
            : binding.create_native_engine(addon, { network_autostart: false }))
    );
}

async function rtc_peer(api: Engine, handle: number): Promise<boolean> {
    const peers = unwrap(await api.peer_info(handle));
    return peers.some((peer) => peer.connection_type === "rtc");
}

async function seed_child(
    addon: string,
    args: Readonly<Partial<Record<string, string>>>
): Promise<void> {
    const api = await open(args.runtime as Runtime, addon);
    let seen = false;
    try {
        const own_listener = args.variant === "own_listener";
        const throttled = args.variant !== "plain";
        if (!own_listener) {
            unwrap(await api.listen_tcp({ listen_address: "0.0.0.0:0" }));
        }
        assert.equal(
            unwrap(await api.set_rtc_trackers({ trackers: [args.tracker ?? ""] })).trackers,
            1
        );
        const torrent = await readFile(args.torrent ?? "");
        const seed = unwrap(
            await api.start_seed({
                source_path: args.source ?? "",
                torrent,
                ...(throttled ? { listen_address: "0.0.0.0:0" } : {}),
            })
        );
        process.stdout.write("ready\n");
        let stopping = false;
        process.stdin.on("data", () => {
            stopping = true;
        });
        process.stdin.on("end", () => {
            stopping = true;
        });
        while (!stopping) {
            seen ||= await rtc_peer(api, seed);
            await delay(20);
        }
        unwrap(await api.remove(seed));
    } finally {
        unwrap(await api.close());
    }
    process.stdout.write(`seed_rtc=${seen}\n`);
}

class SeedProcess {
    readonly child: ChildProcess;
    readonly closed: Promise<number | null>;
    output = "";
    errors = "";

    constructor(args: string[]) {
        const script = fileURLToPath(import.meta.url);
        this.child = spawn(process.execPath, [script, ...args], {
            stdio: ["pipe", "pipe", "pipe"],
        });
        this.child.stdout?.on("data", (bytes: Buffer) => {
            this.output = (this.output + bytes.toString()).slice(-4096);
        });
        this.child.stderr?.on("data", (bytes: Buffer) => {
            this.errors = (this.errors + bytes.toString()).slice(-16_384);
        });
        this.closed = new Promise((finished, reject) => {
            this.child.once("error", reject);
            this.child.once("close", finished);
        });
    }

    async ready(): Promise<void> {
        for (const finish = Date.now() + 10_000; Date.now() < finish; ) {
            if (this.output.includes("ready\n")) {
                return;
            }
            assert.equal(this.child.exitCode, null, this.errors);
            await delay(10);
        }
        throw new Error(`RtcSeedDeadline:${this.errors}`);
    }

    async stop(): Promise<string> {
        this.child.stdin?.end("stop\n");
        const timer = setTimeout(() => this.child.kill("SIGKILL"), 10_000);
        const code = await this.closed;
        clearTimeout(timer);
        assert.equal(code, 0, this.errors);
        return this.output;
    }
}

async function start_leecher(
    leecher: Engine,
    variant: Variant,
    value: { torrent: Buffer; info_hash: Buffer },
    output_path: string
): Promise<number> {
    const magnet = `magnet:?xt=urn:btih:${value.info_hash.toString("hex")}`;
    if (variant === "plain" || variant === "own_listener") {
        return unwrap(await leecher.start({ magnet, output_path, torrent: value.torrent }));
    }
    unwrap(
        await leecher.set_rate_limits({
            download_limit_bytes_s: 131_072,
            upload_limit_bytes_s: -1,
        })
    );
    const handle = unwrap(
        await leecher.start({
            defer_storage: true,
            dynamic_selection: true,
            keep_discovering: true,
            magnet,
            output_path,
            seed_after_download: {},
            torrent: value.torrent,
        })
    );
    await delay(admit_delay_ms[variant]);
    unwrap(await leecher.admit_storage(handle));
    return handle;
}

async function scenario(
    runtime: Runtime,
    addon: string,
    directory: string,
    variant: Variant
): Promise<void> {
    const data = content();
    const value = torrent_for(data);
    const source_path = join(directory, "source");
    const torrent_path = join(directory, "rtc.torrent");
    const output_path = join(directory, "output");
    await writeFile(source_path, data);
    await writeFile(torrent_path, value.torrent);
    const tracker = new RtcWsTracker();
    const url = await tracker.listen();
    const seeder = new SeedProcess([
        runtime,
        `--addon=${addon}`,
        "--role=seed",
        `--variant=${variant}`,
        `--tracker=${url}`,
        `--torrent=${torrent_path}`,
        `--source=${source_path}`,
    ]);
    let leecher: Engine | undefined;
    try {
        await seeder.ready();
        leecher = await open(runtime, addon);
        if (variant !== "plain" && variant !== "own_listener") {
            unwrap(await leecher.listen_tcp({ listen_address: "0.0.0.0:0" }));
        }
        assert.equal(unwrap(await leecher.set_rtc_trackers({ trackers: [url] })).trackers, 1);
        const handle = await start_leecher(leecher, variant, value, output_path);
        await transferred(leecher, handle);
        assert.deepEqual(await readFile(output_path), data);
        const status = unwrap(await leecher.rtc_snapshot());
        assert(status.bytes_inbound >= BigInt(content_bytes));
        if (variant === "reconnect") {
            const sessions = status.sessions_connected;
            assert(sessions >= 2n, `RTC session never reconnected: ${sessions}`);
        }
        unwrap(await leecher.remove(handle));
        const report = await seeder.stop();
        assert(report.includes("seed_rtc=true"), `seed never reported an rtc peer: ${report}`);
        console.log(
            `SDK RTC transfer ${runtime} ${variant}: ${content_bytes} bytes over WebRTC passed`
        );
    } finally {
        if (leecher) {
            unwrap(await leecher.close());
        }
        seeder.child.kill("SIGKILL");
        await tracker.close();
    }
}

async function transferred(api: Engine, handle: number): Promise<void> {
    let download_rtc = false;
    const finish = Date.now() + deadline_ms;
    for (;;) {
        download_rtc ||= await rtc_peer(api, handle);
        const snapshot = unwrap(await api.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "RtcFailed");
        if (snapshot.state === "complete" || snapshot.phase === "seeding") {
            break;
        }
        if (Date.now() > finish) {
            const status = unwrap(await api.rtc_snapshot());
            throw new Error(
                `RtcTransferDeadline verified=${snapshot.verified_bytes} ` +
                    `connected=${status.sessions_connected} in=${status.bytes_inbound}`
            );
        }
        await delay(20);
    }
    assert(download_rtc, "download never reported an rtc peer");
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const options = Object.fromEntries(
    process.argv
        .filter((arg) => arg.startsWith("--") && arg.includes("="))
        .map((arg) => [arg.slice(2, arg.indexOf("=")), arg.slice(arg.indexOf("=") + 1)])
);
if (options.role === "seed") {
    await seed_child(addon, { ...options, runtime });
} else {
    const variants: Variant[] = options.variant
        ? [options.variant as Variant]
        : ["plain", "own_listener", "throttled", "reconnect"];
    for (const variant of variants) {
        const directory = await mkdtemp(join(tmpdir(), "zt-rtc-transfer-"));
        try {
            await scenario(runtime, addon, directory, variant);
        } finally {
            await rm(directory, { force: true, recursive: true });
        }
    }
}
