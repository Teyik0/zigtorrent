import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { copyFile, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine } from "../src/types.ts";

const payload_bytes =
    Number(process.argv.find((value) => value.startsWith("--mib="))?.slice(6) ?? "4") * 1024 * 1024;
const piece_bytes = 16_384;
const finished_ms_max = 15_000;
const settle_ms = 500;

type Outcome<T> =
    | { data: T; error: null }
    | { data: null; error: { code?: string; message: string } };
type AnyEngine = {
    readonly [Name in keyof Engine]: (...values: never[]) => Promise<Outcome<never>>;
};
type Status = { state: string; is_finished: boolean; pieces_verified: number };

function argument(name: string): string | undefined {
    return process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
}

function log(text: string): void {
    process.stdout.write(`[complete-priorities] ${text}\n`);
}

async function call<T>(label: string, work: Promise<Outcome<T>>): Promise<T> {
    const result = await work;
    if (result.error !== null) {
        throw new Error(`${label}: ${result.error.message}`);
    }
    return result.data;
}

function info_hash(torrent: Uint8Array): string {
    const text = Buffer.from(torrent).toString("latin1");
    const start = text.indexOf("4:infod") + 6;
    assert(start >= 6 && torrent.at(-1) === 0x65);
    return createHash("sha1")
        .update(torrent.subarray(start, torrent.length - 1))
        .digest("hex");
}

async function prioritize(engine: AnyEngine, handle: number): Promise<void> {
    for (const finish = performance.now() + 10_000; ; await delay(25)) {
        const applied = await engine.set_file_priorities(
            handle as never,
            [4] as never,
            { first_last: false } as never
        );
        if (applied.error?.code !== "FilePolicyBusy" || performance.now() > finish) {
            await call("set_file_priorities", Promise.resolve(applied));
            return;
        }
    }
}

async function start(engine: AnyEngine, torrent: Uint8Array, output: string): Promise<number> {
    const handle = (await call(
        "start",
        engine.start({
            defer_storage: true,
            dynamic_selection: true,
            file_priorities: [4],
            keep_discovering: true,
            magnet: `magnet:?xt=urn:btih:${info_hash(torrent)}`,
            output_path: output,
            resume_existing: true,
            seed_after_download: {},
            swarm: { peers_max: 64 },
            timeout_ms: 0xff_ff_ff_ff,
            torrent,
        } as never)
    )) as number;
    await call("set_auto_managed", engine.set_auto_managed(handle as never, true as never));
    await call("admit_storage", engine.admit_storage(handle as never));
    await prioritize(engine, handle);
    const resumed = await engine.resume(handle as never);
    assert(resumed.error === null || resumed.error.code === "TransferNotPaused");
    await call("set_auto_managed", engine.set_auto_managed(handle as never, true as never));
    return handle;
}

type Watch = { elapsed_ms: number; unfinished: string | null };

async function watch(engine: AnyEngine, handle: number, settle_ms: number): Promise<Watch> {
    const started = performance.now();
    let last = "";
    let seeded_ms = -1;
    for (const finish = started + finished_ms_max; ; await delay(1)) {
        const status = (await call(
            "torrent_status",
            engine.torrent_status(handle as never)
        )) as Status;
        const elapsed_ms = Math.round(performance.now() - started);
        const shown = `${status.state} finished=${status.is_finished} pieces=${status.pieces_verified}`;
        if (shown !== last) {
            log(`${elapsed_ms} ms: ${shown}`);
            last = shown;
        }
        if (!status.is_finished && status.state !== "checking_files") {
            return { elapsed_ms, unfinished: shown };
        }
        if (seeded_ms < 0 && status.is_finished && status.state === "seeding") {
            seeded_ms = elapsed_ms;
        }
        if (seeded_ms >= 0 && elapsed_ms - seeded_ms >= settle_ms) {
            return { elapsed_ms: seeded_ms, unfinished: null };
        }
        if (performance.now() > finish) {
            return { elapsed_ms: -1, unfinished: null };
        }
    }
}

async function round(engine: AnyEngine, handle: number, index: number): Promise<boolean> {
    const restarted = await watch(engine, handle, 0);
    if (restarted.unfinished !== null || restarted.elapsed_ms < 0) {
        log(`round ${index}: restart ${restarted.unfinished ?? "not seeding"}`);
        return false;
    }
    await prioritize(engine, handle);
    const changed = await watch(engine, handle, settle_ms);
    if (changed.unfinished !== null || changed.elapsed_ms < 0) {
        log(`round ${index}: same priorities ${changed.unfinished ?? "not seeding"}`);
        return false;
    }
    log(`round ${index}: seeding after ${restarted.elapsed_ms} ms and stayed finished`);
    return true;
}

async function main(rounds: number): Promise<number> {
    const runtime = process.argv[2] ?? "";
    assert(runtime === "bun" || runtime === "node");
    const addon = argument("addon");
    const sdk = await import(
        argument("sdk") ?? (runtime === "bun" ? "../src/index.ts" : "../dist/index.js")
    );
    const engine = (await call(
        "create_engine",
        sdk.create_engine({
            capacity: {
                active_transfers_max: 32,
                download_peers_max: 64,
                seed_peers_max: 128,
                transfers_max: 4096,
            },
            network_autostart: false,
            ...(addon ? { native_path: resolve(addon) } : {}),
        })
    )) as AnyEngine;
    const shared = await mkdtemp(join(tmpdir(), "zt-complete-priorities-"));
    try {
        await call(
            "apply_settings",
            engine.apply_settings({
                enable_dht: false,
                enable_lsd: false,
                enable_natpmp: false,
                enable_upnp: false,
                zt_enable_pcp: false,
            } as never)
        );
        await call("listen_tcp", engine.listen_tcp({ listen_address: "127.0.0.1:0" } as never));
        const source = join(shared, "source.bin");
        await writeFile(source, randomBytes(payload_bytes));
        const torrent = (await call(
            "create_torrent",
            engine.create_torrent({ path: source, piece_length_bytes: piece_bytes } as never)
        )) as Uint8Array;
        let passed = 0;
        for (let index = 1; index <= rounds; index += 1) {
            const output = join(shared, `output${index}.bin`);
            await copyFile(source, output);
            const handle = await start(engine, torrent, output);
            passed += (await round(engine, handle, index)) ? 1 : 0;
            await call("remove", engine.remove(handle as never));
        }
        return passed;
    } finally {
        await engine.close();
        await rm(shared, { force: true, recursive: true });
    }
}

const rounds = Number(argument("rounds") ?? "5");
assert(Number.isInteger(rounds) && rounds > 0 && rounds <= 100, "CompletePrioritiesRounds");
const passed = await main(rounds);
process.stdout.write(`SDK complete priorities: ${passed}/${rounds} finished\n`);
process.exit(passed === rounds ? 0 : 1);
