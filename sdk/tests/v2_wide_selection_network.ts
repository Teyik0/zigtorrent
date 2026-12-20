import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { unwrap } from "./unwrap.ts";
import { observe } from "./v2_utp_fixture.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const files_count = 130;
const selected = [0, 70, 129] as const;
const root = await mkdtemp(join(tmpdir(), `zt-wide-selection-${runtime}-`));
const source = join(root, "seed");

function file_name(index: number): string {
    return `f${String(index).padStart(4, "0")}`;
}

function file_data(index: number): Buffer {
    return Buffer.from([97 + (index % 26), index % 251]);
}

async function missing(path: string): Promise<void> {
    await assert.rejects(stat(path), { code: "ENOENT" });
}

await mkdir(source);
for (let index = 0; index < files_count; index += 1) {
    await writeFile(join(source, file_name(index)), file_data(index));
}
const engine = unwrap(
    await module.create_engine({ native_path: addon, network_autostart: false, transfers_limit: 3 })
);
try {
    const torrent = unwrap(
        await engine.create_torrent({ path: source, piece_length_bytes: 16_384, version: "v2" })
    );
    const seed = unwrap(
        await engine.start_seed({ announce_trackers: false, source_path: source, torrent })
    );
    const ready = await observe(engine, seed, (snapshot) => snapshot.listening, 10_000);
    assert(ready.bound_address);
    const output_path = join(root, "download");
    const handle = unwrap(
        await engine.start_v2({
            output_path,
            peer_address: ready.bound_address,
            selected_files: [...selected],
            timeout_ms: 20_000,
            torrent,
        })
    );
    await observe(engine, handle, (snapshot) => snapshot.state === "complete", 20_000);
    const policy = unwrap(await engine.file_policy(handle));
    assert.equal(policy.file_count, files_count);
    for (let index = 0; index < files_count; index += 1) {
        assert.equal(
            policy.priorities[index] !== 0,
            selected.some((value) => value === index)
        );
    }
    for (const index of selected) {
        assert.deepEqual(await readFile(join(output_path, file_name(index))), file_data(index));
    }
    await missing(join(output_path, file_name(1)));
    await missing(join(output_path, file_name(128)));
    const invalid = await engine.start_v2({
        output_path: join(root, "invalid"),
        peer_address: ready.bound_address,
        selected_files: [files_count],
        torrent,
    });
    assert.equal(invalid.error?.code, "InvalidFileIndex");
    unwrap(await engine.remove(handle));
    unwrap(await engine.remove(seed));
    console.log(JSON.stringify({ result: "v2 wide selection passed", runtime }));
} finally {
    unwrap(await engine.close());
    await rm(root, { force: true, recursive: true });
}
