import assert from "node:assert/strict";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { fixture } from "./large_v2_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { complete, exact, materialize } from "./v2_transport_fixture.ts";
import { Process } from "./v2_utp_fixture.ts";

const ipv6_listen_pattern = /^listening: (?<address>\[::1\]:[0-9]+)\n/u;

async function ipv6_address(source: Process): Promise<string> {
    for (const finish = Date.now() + 6000; Date.now() < finish; ) {
        const address = ipv6_listen_pattern.exec(source.output)?.groups?.address;
        if (address) {
            return address;
        }
        assert.equal(source.child.exitCode, null, source.errors);
        await delay(5);
    }
    throw new Error(`CppIpv6ListenDeadline:${source.errors}`);
}

function verify_source(source: Process, ipv6: boolean, total_bytes: number): void {
    const report: unknown = JSON.parse(source.errors);
    assert(report && typeof report === "object");
    assert("utp_only" in report && report.utp_only === true);
    assert("incoming_utp" in report && report.incoming_utp === true);
    assert("uploaded_bytes" in report && report.uploaded_bytes === total_bytes);
    if (ipv6) {
        assert("ipv6" in report && report.ipv6 === true);
    }
    console.log(
        "CppAutoSource",
        JSON.stringify({ errors: source.errors, ipv6, output: source.output })
    );
}

async function start_auto(
    engine: Engine,
    value: ReturnType<typeof fixture>,
    options: { address: string; output_path: string; generic: boolean; cached?: Uint8Array }
): Promise<number> {
    const common = {
        output_path: options.output_path,
        resume_existing: options.cached !== undefined,
        timeout_ms: 20_000,
        transport: "auto" as const,
    };
    const topic = value.hash_v1
        ? `btih:${value.hash_v1.toString("hex")}`
        : `btmh:1220${value.hash.toString("hex")}`;
    return unwrap(
        await (options.generic
            ? engine.start({
                  ...common,
                  magnet: `magnet:?xt=urn:${topic}&x.pe=${options.address}`,
                  torrent: options.cached,
              })
            : engine.start_v2({
                  ...common,
                  peer_address: options.address,
                  torrent: options.cached ?? value.torrent,
              }))
    );
}

async function run(
    engine: Engine,
    reference: string,
    options: { hybrid: boolean; ipv6: boolean; generic: boolean }
): Promise<void> {
    const { hybrid, ipv6, generic } = options;
    const value = fixture(4, hybrid);
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-auto-cpp-"));
    let source: Process | undefined;
    let receiver: number | undefined;
    try {
        const root = join(directory, "source");
        const expected = await materialize(join(root, "large"), value);
        const torrent = join(directory, "source.torrent");
        await writeFile(torrent, value.torrent);
        source = new Process(reference, [ipv6 ? "seed6" : "seed", torrent, root]);
        const address = ipv6 ? await ipv6_address(source) : await source.address();
        receiver = await start_auto(engine, value, {
            address,
            generic,
            output_path: join(directory, "output"),
        });
        await complete(engine, receiver, value.total_bytes);
        await exact(join(directory, "output"), expected);
        const exported = unwrap(await engine.export_torrent(receiver));
        unwrap(await engine.remove(receiver));
        receiver = undefined;
        source.child.stdin?.end("stop\n");
        assert.equal(await bounded(source.closed, 3000), 0, source.errors);
        verify_source(source, ipv6, value.total_bytes);
        receiver = await start_auto(engine, value, {
            address: generic ? address : "127.0.0.1:1",
            cached: exported,
            generic,
            output_path: join(directory, "output"),
        });
        await complete(engine, receiver, value.total_bytes, 0n);
        console.log(
            "SdkAutoCpp",
            JSON.stringify({ bytes: value.total_bytes, generic, hybrid, ipv6, offline_writes: 0 })
        );
    } finally {
        if (receiver !== undefined) {
            unwrap(await engine.remove(receiver));
        }
        if (source) {
            await source.stop();
        }
        await rm(directory, { force: true, recursive: true });
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
    assert(reference);
    const addon = resolve(
        process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    try {
        for (const hybrid of [false, true]) {
            for (const ipv6 of [false, true]) {
                for (const generic of process.argv.includes("--generic")
                    ? [false, true]
                    : [false]) {
                    await run(engine, reference, { generic, hybrid, ipv6 });
                }
            }
        }
    } finally {
        unwrap(await engine.close());
    }
}
await main();
