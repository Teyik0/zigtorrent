import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 16_384;
const content_bytes = piece_bytes * 8 - 999;
const deadline_ms = 30_000;

type Runtime = "bun" | "node";

function fixture(): { data: Buffer; torrent: Buffer; info_hash: string } {
    const data = Buffer.from(Array.from({ length: content_bytes }, (_, i) => (i * 13 + 5) % 251));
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
        Buffer.from(`d6:lengthi${data.length}e4:name6:ss.bin12:piece lengthi${piece_bytes}e`),
        Buffer.from(`6:pieces${pieces.length}:`),
        pieces,
        Buffer.from("e"),
    ]);
    return {
        data,
        info_hash: createHash("sha1").update(info).digest("hex"),
        torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]),
    };
}

async function open(runtime: Runtime, addon: string): Promise<Engine> {
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    return unwrap(
        await (runtime === "bun"
            ? binding.create_bun_engine(addon, { network_autostart: false })
            : binding.create_native_engine(addon, { network_autostart: false }))
    );
}

async function line(child: Downloader, prefix: string): Promise<string> {
    const finish = Date.now() + deadline_ms;
    for (;;) {
        const found = child.output.split("\n").find((value) => value.startsWith(prefix));
        if (found) {
            return found.slice(prefix.length);
        }
        assert.equal(child.child.exitCode, null, child.errors);
        assert(Date.now() < finish, `SuperSeedDeadline ${prefix} ${child.errors}`);
        await delay(10);
    }
}

async function downloader_child(
    addon: string,
    args: Readonly<Partial<Record<string, string>>>
): Promise<void> {
    const api = await open(args.runtime as Runtime, addon);
    try {
        const listener = unwrap(await api.listen_tcp({ listen_address: "127.0.0.1:0" }));
        process.stdout.write(`listening=${listener.bound_address}\n`);
        const peers = await new Promise<string[]>((done) => {
            let input = "";
            process.stdin.on("data", (bytes: Buffer) => {
                input += bytes.toString();
                if (input.includes("\n")) {
                    done(input.trim().split(" "));
                }
            });
        });
        const handle = unwrap(
            await api.start({
                keep_discovering: true,
                magnet: `magnet:?xt=urn:btih:${args.info_hash}`,
                output_path: args.output ?? "",
                torrent: await readFile(args.torrent ?? ""),
            })
        );
        for (const peer of peers) {
            unwrap(await api.connect_peer(handle, peer));
        }
        for (const finish = Date.now() + deadline_ms; ; ) {
            const snapshot = unwrap(await api.snapshot(handle));
            assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "Failed");
            if (snapshot.verified_bytes === BigInt(content_bytes)) {
                break;
            }
            assert(Date.now() < finish, `DownloadDeadline verified=${snapshot.verified_bytes}`);
            await delay(20);
        }
        process.stdout.write("complete=1\n");
        await new Promise<void>((done) => process.stdin.once("end", done));
        unwrap(await api.remove(handle));
    } finally {
        unwrap(await api.close());
    }
}

class Downloader {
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

    async stop(): Promise<void> {
        this.child.stdin?.end();
        const timer = setTimeout(() => this.child.kill("SIGKILL"), 10_000);
        const code = await this.closed;
        clearTimeout(timer);
        assert.equal(code, 0, this.errors);
    }
}

async function scenario(runtime: Runtime, addon: string, directory: string): Promise<void> {
    const value = fixture();
    const source_path = join(directory, "source");
    const torrent_path = join(directory, "ss.torrent");
    await writeFile(source_path, value.data);
    await writeFile(torrent_path, value.torrent);
    const api = await open(runtime, addon);
    const children = [0, 1].map(
        (index) =>
            new Downloader([
                runtime,
                `--addon=${addon}`,
                "--role=download",
                `--info_hash=${value.info_hash}`,
                `--torrent=${torrent_path}`,
                `--output=${join(directory, `out${index}`)}`,
            ])
    );
    try {
        const listener = unwrap(await api.listen_tcp({ listen_address: "127.0.0.1:0" }));
        const seed = unwrap(
            await api.start_seed({ announce_trackers: false, source_path, torrent: value.torrent })
        );
        for (const finish = Date.now() + deadline_ms; ; ) {
            if (unwrap(await api.snapshot(seed)).listening) {
                break;
            }
            assert(Date.now() < finish, "SeedListenDeadline");
            await delay(10);
        }
        assert.equal(unwrap(await api.set_super_seeding(seed, true)), true);
        const addresses = await Promise.all(children.map((child) => line(child, "listening=")));
        for (const [index, child] of children.entries()) {
            child.child.stdin?.write(`${listener.bound_address} ${addresses[1 - index]}\n`);
        }
        await Promise.all(children.map((child) => line(child, "complete=")));
        for (const index of [0, 1]) {
            assert.deepEqual(await readFile(join(directory, `out${index}`)), value.data);
        }
        const uploaded = unwrap(await api.snapshot(seed)).uploaded_bytes;
        assert(uploaded < BigInt(2 * content_bytes), `seed uploaded ${uploaded} bytes`);
        await Promise.all(children.map((child) => child.stop()));
        unwrap(await api.remove(seed));
        console.log(`SDK super seed swarm ${runtime}: seed uploaded ${uploaded} bytes passed`);
    } finally {
        for (const child of children) {
            child.child.kill("SIGKILL");
        }
        unwrap(await api.close());
    }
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
if (options.role === "download") {
    await downloader_child(addon, { ...options, runtime });
} else {
    const directory = await mkdtemp(join(tmpdir(), "zt-super-seed-"));
    try {
        await scenario(runtime, addon, directory);
    } finally {
        await rm(directory, { force: true, recursive: true });
    }
}
