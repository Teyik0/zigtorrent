import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { cp, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 16_384;
const wanted_bytes = 3 * piece_bytes;
const unwanted_bytes = 1000;
const finished_ms_max = 30_000;
const versions = ["v1", "v2", "hybrid"] as const;
type Version = (typeof versions)[number];

function argument(name: string): string | undefined {
    return process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
}

function magnet(torrent: Uint8Array, version: Version): string {
    const bytes = Buffer.from(torrent);
    const start = bytes.indexOf("4:info") + 6;
    const layers = bytes.lastIndexOf("12:piece layers");
    const info = bytes.subarray(start, version === "v1" ? bytes.length - 1 : layers);
    const v1 = `xt=urn:btih:${createHash("sha1").update(info).digest("hex")}`;
    const v2 = `xt=urn:btmh:1220${createHash("sha256").update(info).digest("hex")}`;
    return `magnet:?${{ hybrid: `${v1}&${v2}`, v1, v2 }[version]}`;
}

async function wait_finished(engine: Engine, handle: number): Promise<void> {
    for (const finish = performance.now() + finished_ms_max; ; await delay(10)) {
        const status = unwrap(await engine.torrent_status(handle));
        if (status.is_finished && (status.state === "finished" || status.state === "seeding")) {
            return;
        }
        unwrap(await engine.snapshot(handle));
        assert(performance.now() < finish, `not finished: ${status.state}`);
    }
}

async function check(engine: Engine, root: string, version: Version): Promise<void> {
    const source = join(root, version, "source");
    const output = join(root, version, "output");
    await mkdir(source, { recursive: true });
    await writeFile(join(source, "a"), randomBytes(wanted_bytes));
    await writeFile(join(source, "b"), randomBytes(unwanted_bytes));
    await cp(source, output, { recursive: true });
    const torrent = unwrap(
        await engine.create_torrent({ path: source, piece_length_bytes: piece_bytes, version })
    );
    const foreign = randomBytes(unwanted_bytes + 1);
    for (const replaced of [false, true]) {
        if (replaced) {
            await writeFile(join(output, "b"), foreign);
        }
        const handle = unwrap(
            await engine.start({
                dynamic_selection: true,
                file_priorities: [4, 0],
                magnet: magnet(torrent, version),
                output_path: output,
                resume_existing: true,
                seed_after_download: { listen_address: "127.0.0.1:0" },
                torrent,
            })
        );
        await wait_finished(engine, handle);
        assert.equal(unwrap(await engine.have_piece(handle, 0)), true);
        if (replaced) {
            assert.equal(unwrap(await engine.have_piece(handle, 3)), false);
        }
        unwrap(await engine.remove(handle));
    }
    assert.deepEqual(await readFile(join(output, "b")), foreign);
    process.stdout.write(`SDK foreign file: ${version} finished beside it\n`);
}

const runtime = process.argv[2] ?? "";
assert(runtime === "bun" || runtime === "node");
const addon = argument("addon");
const sdk = await import(runtime === "bun" ? "../src/index.ts" : "../dist/index.js");
const engine: Engine = unwrap(
    await sdk.create_engine({
        network_autostart: false,
        ...(addon ? { native_path: resolve(addon) } : {}),
    })
);
const root = await mkdtemp(join(tmpdir(), "zt-foreign-file-"));
try {
    for (const version of versions) {
        await check(engine, root, version);
    }
} finally {
    await engine.close();
    await rm(root, { force: true, recursive: true });
}
