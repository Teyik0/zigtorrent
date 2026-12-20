import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { data, piece_bytes } from "./auto_seed_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { exact, fixture, magnet, observe } from "./v2_utp_fixture.ts";

const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const selected_case = process.argv.find((arg) => arg.startsWith("--case="))?.slice(7);
const repetitions = Number(process.argv.find((arg) => arg.startsWith("--repeat="))?.slice(9) ?? 1);
assert(Number.isInteger(repetitions) && repetitions >= 1 && repetitions <= 32);
let cases_started = 0;

function accepts_case(label: string): boolean {
    return selected_case === undefined || selected_case === label;
}

async function transfer(
    engine: Engine,
    source: number,
    options: {
        uri: string;
        torrent: Uint8Array;
        output_path: string;
        imported: boolean;
        label: string;
    },
    verify: () => Promise<void>
): Promise<void> {
    console.log(`GenericAutoCase starting ${options.label}`);
    cases_started += 1;
    const handle = unwrap(
        await engine.start({
            magnet: options.uri,
            output_path: options.output_path,
            seed_after_download: options.imported ? {} : undefined,
            torrent: options.imported ? options.torrent : undefined,
            transport: "auto",
        })
    );
    try {
        const state = await observe(
            engine,
            handle,
            (value) => value.state === "complete" || (value.phase === "seeding" && value.listening)
        );
        assert.equal(state.verified_bytes, state.total_bytes);
        await verify();
        const exported = unwrap(await engine.export_torrent(handle));
        if (state.state === "running") {
            unwrap(await engine.pause(handle));
            unwrap(await engine.resume(handle));
            await observe(
                engine,
                handle,
                (value) =>
                    value.state === "complete" || (value.phase === "seeding" && value.listening)
            );
        }
        unwrap(await engine.remove(handle));
        unwrap(await engine.remove(source));
        const offline = unwrap(
            await engine.start({
                magnet: options.uri,
                output_path: options.output_path,
                resume_existing: true,
                torrent: exported,
                transport: "auto",
            })
        );
        try {
            const resumed = await observe(engine, offline, (value) => value.state === "complete");
            assert.equal(resumed.verified_bytes, state.total_bytes);
            assert.equal(resumed.written_bytes, 0n);
            await verify();
        } finally {
            unwrap(await engine.remove(offline));
        }
    } catch (error) {
        console.error("GenericAutoCase failed", options.label, {
            receiver: await engine.snapshot(handle),
            source: await engine.snapshot(source),
        });
        await engine.remove(handle);
        await engine.remove(source);
        throw error;
    }
}

async function v1(engine: Engine, ipv6: boolean, imported: boolean): Promise<void> {
    if (!accepts_case(`v1/ipv6=${ipv6}/import=${imported}`)) {
        return;
    }
    const directory = await mkdtemp(join(tmpdir(), "zt-generic-auto-v1-"));
    try {
        const hashes = Buffer.concat(
            [data.subarray(0, piece_bytes), data.subarray(piece_bytes)].map((piece) =>
                createHash("sha1").update(piece).digest()
            )
        );
        const info = Buffer.concat([
            Buffer.from(`d6:lengthi${data.length}e4:name4:data12:piece lengthi32768e6:pieces40:`),
            hashes,
            Buffer.from("e"),
        ]);
        const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);
        const source_path = join(directory, "source");
        await writeFile(source_path, data);
        const source = unwrap(
            await engine.start_seed({
                listen_address: ipv6 ? "[::1]:0" : "127.0.0.1:0",
                source_path,
                torrent,
                transport: "utp",
            })
        );
        const state = await observe(engine, source, (value) => value.listening);
        assert(state.bound_address);
        const uri =
            `magnet:?xt=urn:btih:${createHash("sha1").update(info).digest("hex")}` +
            `&x.pe=${state.bound_address}`;
        const output_path = join(directory, "download");
        await transfer(
            engine,
            source,
            { imported, label: `v1/ipv6=${ipv6}/import=${imported}`, output_path, torrent, uri },
            async () => assert.deepEqual(await readFile(output_path), data)
        );
    } finally {
        await rm(directory, { force: true, recursive: true });
    }
}

async function v2(engine: Engine, ipv6: boolean, hybrid: boolean): Promise<void> {
    const value = await fixture(hybrid);
    try {
        const routes = hybrid ? (["btmh", "dual", "btih"] as const) : (["btmh"] as const);
        for (const route of routes) {
            for (const imported of [false, true]) {
                const label = `v2/hybrid=${hybrid}/ipv6=${ipv6}/${route}/import=${imported}`;
                if (!accepts_case(label)) {
                    continue;
                }
                const source = unwrap(
                    await engine.start_seed({
                        listen_address: ipv6 ? "[::1]:0" : "127.0.0.1:0",
                        source_path: join(value.directory, "expected"),
                        torrent: value.torrent,
                        transport: "utp",
                    })
                );
                const state = await observe(engine, source, (snapshot) => snapshot.listening);
                assert(state.bound_address);
                const output_path = join(value.directory, `${route}-${imported}`);
                await transfer(
                    engine,
                    source,
                    {
                        imported,
                        label,
                        output_path,
                        torrent: value.torrent,
                        uri: magnet(value, state.bound_address, route),
                    },
                    () => exact(value, output_path)
                );
            }
        }
    } finally {
        await rm(value.directory, { force: true, recursive: true });
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    try {
        for (let repetition = 0; repetition < repetitions; repetition += 1) {
            console.log(`GenericAutoPass ${repetition + 1}/${repetitions}`);
            for (const ipv6 of [false, true]) {
                for (const imported of [false, true]) {
                    await v1(engine, ipv6, imported);
                }
                for (const hybrid of [false, true]) {
                    await v2(engine, ipv6, hybrid);
                }
            }
        }
        assert(cases_started > 0, "UnknownGenericAutoCase");
        assert.equal(cases_started, repetitions * (selected_case === undefined ? 20 : 1));
        console.log(`GenericAutoCompleted ${runtime}: ${cases_started} cases passed`);
    } finally {
        unwrap(await engine.close());
    }
}

await main();
