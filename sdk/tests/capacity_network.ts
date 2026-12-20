import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { observe, Process } from "./v2_utp_fixture.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
const root = await mkdtemp(join(tmpdir(), `zt-capacity-${runtime}-`));
console.log(JSON.stringify({ phase: "starting", root, runtime }));
const source = join(root, "payload.bin");
const data = Buffer.alloc(262_161);
for (let index = 0; index < data.length; index += 1) {
    data[index] = (index * 37 + Math.floor(index / 251)) % 256;
}
await writeFile(source, data);
const engine = unwrap(
    await module.create_engine({ native_path: addon, network_autostart: false, transfers_limit: 5 })
);
const handles: number[] = [];

async function reference_download(address: string, index: number): Promise<void> {
    assert(reference);
    assert(address.startsWith("127.0.0.1:"));
    const output = join(root, `cpp-${index}`);
    await mkdir(output);
    const child = new Process(reference, [
        join(root, "source.torrent"),
        output,
        address.slice(address.lastIndexOf(":") + 1),
    ]);
    try {
        assert.equal(await bounded(child.closed, 20_000), 0, child.errors);
        assert.deepEqual(await readFile(join(output, "payload.bin")), data);
    } finally {
        await writeFile(join(root, `cpp-${index}.stdout.log`), child.output);
        await writeFile(join(root, `cpp-${index}.stderr.log`), child.errors);
        await child.stop();
    }
}

async function fill_slots(value: Engine, torrent: Uint8Array): Promise<void> {
    const addresses: string[] = [];
    for (let index = 0; index < 5; index += 1) {
        const handle = unwrap(
            await value.start_seed({ announce_trackers: false, source_path: source, torrent })
        );
        handles.push(handle);
        const ready = await observe(value, handle, (snapshot) => snapshot.listening, 10_000);
        assert(ready.bound_address);
        addresses.push(ready.bound_address);
    }
    const options = { announce_trackers: false, source_path: source, torrent };
    assert.equal((await value.start_seed(options)).error?.code, "TransferCapacityExceeded");
    unwrap(await value.set_rate_limits({ download_limit_bytes_s: -1, upload_limit_bytes_s: -1 }));
    if (reference) {
        await Promise.all(addresses.map((address, index) => reference_download(address, index)));
    }
    const [paused] = handles;
    assert(paused);
    unwrap(await value.pause(paused));
    assert.equal((await value.start_seed(options)).error?.code, "TransferCapacityExceeded");
    const stale = handles.shift();
    assert(stale);
    unwrap(await value.remove(stale));
    const replacement = unwrap(await value.start_seed(options));
    handles.push(replacement);
    assert.notEqual(stale, replacement);
    assert.equal((await value.snapshot(stale)).error?.code, "InvalidTransferHandle");
}

try {
    const torrent = unwrap(
        await engine.create_torrent({ path: source, piece_length_bytes: 16_384 })
    );
    await writeFile(join(root, "source.torrent"), torrent);
    await fill_slots(engine, torrent);
    assert.deepEqual(await readFile(source), data);
    await writeFile(
        join(root, "outcome.json"),
        `${JSON.stringify(
            {
                cpp_interop: Boolean(reference),
                exact_bytes: data.length,
                result: "passed",
                retained_pause: true,
                runtime,
                simultaneous_seeds: 5,
                stale_handle: true,
            },
            null,
            2
        )}\n`
    );
    console.log(JSON.stringify({ result: "configured capacity passed", root, runtime }));
} finally {
    unwrap(await engine.close());
}
