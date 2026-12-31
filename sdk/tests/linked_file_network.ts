import assert from "node:assert/strict";
import { type ChildProcess, fork } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { once } from "node:events";
import { link, mkdir, mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { inspect } from "node:util";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 16_384;
const answer_ms_max = 60_000;
const alert_mask_all = 0x01_ff_ef_7f;
const versions = ["v1", "v2", "hybrid"] as const;
type Version = (typeof versions)[number];
type Method = Extract<keyof Engine, string>;
type Answer<Name extends Method> = Extract<
    Awaited<ReturnType<Engine[Name]>>,
    { error: null }
>["data"];
type Request = { method: Method; values: readonly unknown[] };
type Reply = { data?: unknown; error?: string };

function magnet(torrent: Uint8Array, version: Version): string {
    const bytes = Buffer.from(torrent);
    const start = bytes.indexOf("4:info") + 6;
    const layers = bytes.lastIndexOf("12:piece layers");
    const info = bytes.subarray(start, version === "v1" ? bytes.length - 1 : layers);
    const v1 = `xt=urn:btih:${createHash("sha1").update(info).digest("hex")}`;
    const v2 = `xt=urn:btmh:1220${createHash("sha256").update(info).digest("hex")}`;
    return `magnet:?${{ hybrid: `${v1}&${v2}`, v1, v2 }[version]}`;
}

async function serve(runtime: string, addon: string | undefined): Promise<void> {
    process.once("disconnect", () => process.exit(1));
    const sdk = await import(runtime === "bun" ? "../src/index.ts" : "../dist/index.js");
    const engine: Engine = unwrap(
        await sdk.create_engine({
            network_autostart: false,
            ...(addon ? { native_path: resolve(addon) } : {}),
        })
    );
    unwrap(
        await engine.apply_settings({
            alert_mask: alert_mask_all,
            enable_dht: false,
            enable_lsd: false,
            enable_natpmp: false,
            enable_upnp: false,
            zt_enable_pcp: false,
        })
    );
    process.on("message", async ({ method, values }: Request) => {
        const run = engine[method] as (...input: readonly unknown[]) => Promise<{
            data: unknown;
            error: { message: string } | null;
        }>;
        const { data, error } = await run(...values);
        process.send?.(error === null ? { data } : { error: error.message });
    });
    process.send?.({ data: "ready" });
}

class Host {
    readonly child: ChildProcess;
    address = "";

    constructor() {
        this.child = fork(fileURLToPath(import.meta.url), [...process.argv.slice(2), "--child"], {
            serialization: "advanced",
        });
        hosts.add(this);
    }

    static async open(): Promise<Host> {
        const host = new Host();
        await host.reply("ready");
        const listener = await host.call("listen_tcp", { listen_address: "127.0.0.1:0" });
        assert(listener.bound_address);
        host.address = listener.bound_address;
        return host;
    }

    private async reply(label: string): Promise<unknown> {
        const waiting = new AbortController();
        const { signal } = waiting;
        const late = delay(answer_ms_max, [{ error: "no answer" }], { signal });
        const gone = once(this.child, "exit", { signal }).then(() => [{ error: "ended" }]);
        const answers = [once(this.child, "message", { signal }), gone, late];
        const [reply] = (await Promise.race(answers)) as [Reply];
        waiting.abort();
        await Promise.allSettled(answers);
        assert.equal(reply.error, undefined, label);
        return reply.data;
    }

    async call<Name extends Method>(
        method: Name,
        ...values: Parameters<Engine[Name]>
    ): Promise<Answer<Name>> {
        const reply = this.reply(method);
        this.child.send({ method, values });
        return (await reply) as Answer<Name>;
    }

    async end(): Promise<void> {
        await this.call("close");
        const ended = once(this.child, "exit");
        this.child.kill("SIGKILL");
        await ended;
        hosts.delete(this);
    }
}

const hosts = new Set<Host>();

async function start(host: Host, torrent: Uint8Array, version: Version, output_path: string) {
    return await host.call("start", {
        dynamic_selection: true,
        file_priorities: [4, 0],
        keep_discovering: true,
        magnet: magnet(torrent, version),
        output_path,
        resume_existing: true,
        seed_after_download: {},
        timeout_ms: 0xff_ff_ff_ff,
        torrent,
    });
}

async function wait_finished(host: Host, handle: number, label: string): Promise<void> {
    for (const finish = performance.now() + answer_ms_max; ; await delay(20)) {
        const status = await host.call("torrent_status", handle);
        assert.equal(status.error, null, label);
        if (status.is_finished && status.total_wanted_done_bytes === status.total_wanted_bytes) {
            assert(status.total_wanted_bytes > 0n);
            return;
        }
        assert(performance.now() < finish, `${label}: ${status.state} ${status.progress_ppm}`);
    }
}

async function wait_refused(host: Host, handle: number, label: string): Promise<void> {
    for (const finish = performance.now() + answer_ms_max; ; await delay(20)) {
        const { error, state } = await host.call("torrent_status", handle);
        if (error !== null) {
            assert.equal(error, "HardLinkUnsupported", label);
            return;
        }
        if (performance.now() > finish) {
            const seen = await host.call("snapshot", handle);
            assert.fail(`${label}: ${state} ${inspect(seen)}`);
        }
    }
}

async function linked_folder(root: string, name: string, bytes: Uint8Array): Promise<string> {
    const folder = join(root, name);
    await mkdir(folder);
    await writeFile(join(folder, "a"), bytes);
    await link(join(folder, "a"), join(root, `${name}-library`));
    return folder;
}

async function identity(path: string) {
    const { ino, mtimeNs, nlink, size } = await stat(path, { bigint: true });
    return { bytes: await readFile(path), ino, mtimeNs, nlink, size };
}

async function open_source(root: string, version: Version) {
    const source = join(root, "source");
    await mkdir(source, { recursive: true });
    const tail_bytes = version === "v1" ? piece_bytes / 2 : 0;
    const wanted = randomBytes(3 * piece_bytes + tail_bytes);
    await writeFile(join(source, "a"), wanted);
    await writeFile(join(source, "b"), randomBytes(piece_bytes + tail_bytes));
    const seed = await Host.open();
    const torrent = await seed.call("create_torrent", {
        path: source,
        piece_length_bytes: piece_bytes,
        version,
    });
    await seed.call("start_seed", { announce_trackers: false, source_path: source, torrent });
    return { seed, torrent, wanted };
}

async function check_damage(
    host: Host,
    options: { offset: number; peer?: string; root: string; torrent: Uint8Array; version: Version },
    wanted: Uint8Array
): Promise<void> {
    const { offset, peer, root, torrent, version } = options;
    const label = `${version} damaged byte ${offset}`;
    const damaged = Buffer.from(wanted);
    damaged[offset] = 255 - damaged.readUInt8(offset);
    const folder = await linked_folder(root, `damaged-${offset}`, damaged);
    const before = await identity(`${folder}-library`);
    await host.call("pop_alerts");
    const handle = await start(host, torrent, version, folder);
    if (peer !== undefined) {
        await host.call("connect_peer", handle, peer);
    }
    await wait_refused(host, handle, label);
    if (peer !== undefined) {
        const { alerts } = await host.call("pop_alerts");
        const failed = alerts.find((alert) => alert.type === "file_error");
        assert(failed?.type === "file_error", label);
        assert.equal(failed.file_index, 0, label);
    }
    await host.call("remove", handle);
    assert.deepEqual(await identity(`${folder}-library`), before, label);
    process.stdout.write(`SDK linked file: ${label} refused\n`);
}

async function check(root: string, version: Version): Promise<void> {
    const { seed, torrent, wanted } = await open_source(root, version);
    const folder = await linked_folder(root, "linked", wanted);
    const before = await identity(`${folder}-library`);
    assert.equal(before.nlink, 2n);
    const linked = await Host.open();
    const first = await start(linked, torrent, version, folder);
    await linked.call("connect_peer", first, seed.address);
    await wait_finished(linked, first, `${version} linked`);
    await linked.call("remove", first);
    const damage = { root, torrent, version };
    if (version === "v1") {
        const offset = wanted.length - 1;
        await check_damage(linked, { ...damage, offset, peer: seed.address }, wanted);
    }
    await seed.end();
    await check_damage(linked, { ...damage, offset: 1 }, wanted);
    const again = await start(linked, torrent, version, folder);
    await wait_finished(linked, again, `${version} linked again`);
    const client = await Host.open();
    const output = join(root, "client");
    const copy = await start(client, torrent, version, output);
    await client.call("connect_peer", copy, linked.address);
    await wait_finished(client, copy, `${version} client`);
    await client.end();
    await linked.end();
    assert.deepEqual(await readFile(join(output, "a")), wanted);
    assert.deepEqual(await identity(`${folder}-library`), before);
    process.stdout.write(`SDK linked file: ${version} served by the linked file alone\n`);
}

const runtime = process.argv[2] ?? "";
assert(runtime === "bun" || runtime === "node");
const addon = process.argv.find((value) => value.startsWith("--addon="))?.slice(8);
if (process.argv.includes("--child")) {
    await serve(runtime, addon);
} else {
    const root = await mkdtemp(join(tmpdir(), "zt-linked-file-"));
    try {
        for (const version of versions) {
            await check(join(root, version), version);
        }
    } finally {
        for (const host of hosts) {
            host.child.kill("SIGKILL");
        }
        await rm(root, { force: true, maxRetries: 10, recursive: true });
    }
}
