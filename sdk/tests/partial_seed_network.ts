import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { cleanup_clients, data, info_hash, Origin, torrent, until } from "./auto_seed_fixture.ts";
import { endpoint, listening, probe } from "./partial_seed_fixture.ts";
import { PartialTracker } from "./partial_seed_tracker.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { type Route, Source } from "./v2_file_policy_fixture.ts";

type Transport = "tcp" | "utp";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const chosen = process.argv.find((arg) => arg.startsWith("--case="))?.slice(7) ?? "all";
const seed = { listen_address: "127.0.0.1:0", peer_timeout_ms: 3000 };

async function missing(path: string): Promise<void> {
    await assert.rejects(stat(path), { code: "ENOENT" });
}

function drained(api: Engine, handle: number): Promise<TransferSnapshot> {
    return until(
        async () => unwrap(await api.snapshot(handle)),
        (value) => value.active_connections === 0
    );
}

async function restart(api: Engine, handle: number, previous: TransferSnapshot) {
    const paused = unwrap(await api.pause(handle));
    assert.equal(paused.state, "paused");
    assert.equal(paused.listening, false);
    assert.equal(paused.active_connections, 0);
    unwrap(await api.resume(handle));
    const resumed = await listening(api, handle);
    assert.equal(resumed.received_bytes, previous.received_bytes);
    assert.equal(resumed.written_bytes, previous.written_bytes);
    assert.equal(resumed.verified_bytes, previous.verified_bytes);
    assert.equal(resumed.uploaded_bytes, previous.uploaded_bytes);
    return resumed;
}

function transferred(api: Engine, handle: number): Promise<TransferSnapshot> {
    return until(
        async () => unwrap(await api.snapshot(handle)),
        (value) => {
            assert.notEqual(value.state, "failed", value.error?.message ?? "TransferFailed");
            return value.state === "complete";
        }
    );
}

async function v1_source(api: Engine, directory: string, transport: Transport) {
    const origin = new Origin();
    if (transport === "tcp") {
        await origin.listen();
        return { close: () => origin.close(), uri: origin.uri };
    }
    const output = join(directory, "origin");
    await mkdir(join(output, "nested"), { recursive: true });
    const entries = [
        ["a", 0, 5000],
        ["nested/b", 5000, 12_000],
        ["empty", 0, 0],
        ["nested/c", 12_000, data.length],
    ] as const;
    for (const [name, first, end] of entries) {
        await writeFile(join(output, name), data.subarray(first, end));
    }
    const handle = unwrap(
        await api.start_seed({
            announce_trackers: false,
            source_path: output,
            torrent,
            transport,
        })
    );
    const ready = await until(
        async () => unwrap(await api.snapshot(handle)),
        (value) => {
            assert.notEqual(value.state, "failed");
            return value.listening;
        }
    );
    assert(ready.bound_address);
    const address = ready.bound_address;
    return {
        close: async () => {
            unwrap(await api.remove(handle));
        },
        uri: `magnet:?xt=urn:btih:${info_hash.toString("hex")}&x.pe=${address}`,
    };
}

async function v1_consumer(api: Engine, handle: number, output: string, empty: boolean) {
    const address = endpoint(await listening(api, handle));
    const second = unwrap(
        await api.start({
            magnet:
                `magnet:?xt=urn:btih:${info_hash.toString("hex")}&x.pe=${address}` +
                `&so=${empty ? 2 : 0}`,
            output_path: output,
            timeout_ms: 5000,
            transport: "utp",
        })
    );
    try {
        await transferred(api, second);
        if (!empty) {
            assert.deepEqual(await readFile(join(output, "a")), data.subarray(0, 5000));
        }
        await missing(join(output, "nested/b"));
    } finally {
        unwrap(await api.remove(second));
    }
}

async function v1_case(api: Engine, directory: string, transport: Transport, empty: boolean) {
    await mkdir(directory, { recursive: true });
    const source = await v1_source(api, directory, transport);
    const output = join(directory, "output");
    const tracker = new PartialTracker(info_hash);
    let handle: number | undefined;
    let source_closed = false;
    try {
        await tracker.listen();
        handle = unwrap(
            await api.start({
                magnet: `${source.uri}&so=${empty ? 2 : 0}&tr=${encodeURIComponent(tracker.url)}`,
                output_path: output,
                seed_after_download: seed,
                timeout_ms: 5000,
                transport,
            })
        );
        const initial = await listening(api, handle);
        const metadata = unwrap(await api.metadata(handle));
        assert.equal(metadata.info_hash, info_hash.toString("hex"));
        assert.equal(metadata.files.length, 4);
        await tracker.announced(endpoint(initial), empty ? 40001n : 7233n);
        assert.equal(initial.written_bytes, empty ? 0n : 32768n);
        if (!empty) {
            assert.deepEqual(await readFile(join(output, "a")), data.subarray(0, 5000));
        }
        await missing(join(output, "nested/b"));
        await missing(join(output, "nested/c"));
        await source.close();
        source_closed = true;
        await v1_upload(api, handle, directory, transport, empty);
        const before = await drained(api, handle);
        assert.equal(before.uploaded_bytes > 0n, !empty);
        const resumed = await restart(api, handle, before);
        await tracker.announced(endpoint(resumed), empty ? 40001n : 7233n);
        await v1_upload(api, handle, directory, transport, empty, "resumed");
        await missing(join(output, "nested/b"));
    } finally {
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        if (!source_closed) {
            await source.close();
        }
        await tracker.close();
    }
}

async function v1_upload(
    api: Engine,
    handle: number,
    directory: string,
    transport: Transport,
    empty: boolean,
    name = "client"
) {
    if (transport === "tcp") {
        await probe(api, handle, info_hash, empty ? 0 : 0x80, data, 1);
    } else {
        await v1_consumer(api, handle, join(directory, name), empty);
    }
}

async function v2_start(
    api: Engine,
    source: Source,
    route: Route,
    output: string,
    empty: boolean,
    tracker: PartialTracker
) {
    const options = {
        output_path: output,
        seed_after_download: seed,
        timeout_ms: 6000,
        transport: source.transport,
    };
    return unwrap(
        await (route === "direct"
            ? api.start_v2({
                  ...options,
                  peer_address: source.address,
                  selected_files: [empty ? 2 : 0],
                  torrent: tracker.torrent(source.value.torrent),
              })
            : api.start({
                  ...options,
                  magnet:
                      `${source.magnet(route)}&so=${empty ? 2 : 0}` +
                      `&tr=${encodeURIComponent(tracker.url)}`,
              }))
    );
}

async function v2_consumer(
    api: Engine,
    handle: number,
    source: Source,
    output: string,
    empty: boolean
) {
    const second = unwrap(
        await api.start_v2({
            output_path: output,
            peer_address: endpoint(await listening(api, handle)),
            selected_files: [empty ? 2 : 0],
            timeout_ms: 5000,
            torrent: source.value.torrent,
            transport: "utp",
        })
    );
    try {
        await transferred(api, second);
        if (!empty) {
            assert.deepEqual(await readFile(join(output, "a")), source.value.data[0]);
        }
        await missing(join(output, "nested/c"));
    } finally {
        unwrap(await api.remove(second));
    }
}

async function v2_case(
    api: Engine,
    transport: Transport,
    hybrid: boolean,
    route: Route,
    empty: boolean
) {
    const source = new Source(hybrid, transport);
    const v2_hash = source.value.hash.subarray(0, 20);
    const hash = route === "btih" ? source.value.hash_v1 : v2_hash;
    const mirror = route === "btih" ? v2_hash : source.value.hash_v1;
    const tracker = new PartialTracker(hash, hybrid ? mirror : undefined);
    let handle: number | undefined;
    try {
        await tracker.listen();
        await source.listen(api);
        source.allow([0, 1, 2, 3, 4, 5]);
        const output = join(source.directory, "output");
        handle = await v2_start(api, source, route, output, empty, tracker);
        const initial = await listening(api, handle);
        const metadata = unwrap(await api.metadata(handle));
        assert.equal(metadata.info_hash, source.value.hash.toString("hex"));
        assert.equal(metadata.files.length, 3);
        await tracker.announced(endpoint(initial), empty ? 524290n : 262145n);
        assert.equal(initial.written_bytes, empty ? 0n : 262145n);
        if (!empty) {
            assert.deepEqual(await readFile(join(output, "a")), source.value.data[0]);
        }
        await missing(join(output, "nested/c"));
        await source.offline();
        await v2_upload(api, handle, source, route, empty, "client");
        const before = await drained(api, handle);
        assert.equal(before.uploaded_bytes > 0n, !empty);
        const resumed = await restart(api, handle, before);
        await tracker.announced(endpoint(resumed), empty ? 524290n : 262145n);
        await v2_upload(api, handle, source, route, empty, "resumed");
        await missing(join(output, "nested/c"));
        source.healthy();
    } finally {
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        await source.close();
        await tracker.close();
    }
}

async function v2_upload(
    api: Engine,
    handle: number,
    source: Source,
    route: Route,
    empty: boolean,
    name: string
) {
    if (source.transport === "utp") {
        await v2_consumer(api, handle, source, join(source.directory, name), empty);
    } else {
        const hash = route === "btih" ? source.value.hash_v1 : source.value.hash.subarray(0, 20);
        await probe(api, handle, hash, empty ? 0 : 0xe0, source.value.data[0], 3);
    }
}

type Scenario = { name: string; run: (api: Engine, directory: string) => Promise<void> };

function scenarios(): Scenario[] {
    const cases: Scenario[] = [];
    for (const transport of ["tcp", "utp"] as const) {
        for (const empty of [false, true]) {
            cases.push({
                name: `v1/${transport}/${empty ? "empty" : "partial"}`,
                run: (api, directory) => v1_case(api, directory, transport, empty),
            });
        }
        for (const hybrid of [false, true]) {
            const routes: Route[] = hybrid
                ? ["direct", "btmh", "dual", "btih"]
                : ["direct", "btmh"];
            for (const route of routes) {
                cases.push({
                    name: `v2/${transport}/${hybrid ? "hybrid" : "pure"}/${route}`,
                    run: (api) => v2_case(api, transport, hybrid, route, false),
                });
            }
        }
        cases.push({
            name: `v2/${transport}/pure/empty`,
            run: (api) => v2_case(api, transport, false, "btmh", true),
        });
    }
    return cases.filter((value) => chosen === "all" || chosen === value.name);
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const api: Engine = await plaintext(
        unwrap(
            await (runtime === "bun"
                ? binding.create_bun_engine(addon, { network_autostart: false })
                : binding.create_native_engine(addon, { network_autostart: false }))
        )
    );
    const directory = await mkdtemp(join(tmpdir(), "zt-partial-seed-"));
    const cases = scenarios();
    try {
        assert(cases.length > 0, `UnknownCase:${chosen}`);
        for (const [index, value] of cases.entries()) {
            await value.run(api, join(directory, String(index)));
            process.stdout.write(`${value.name} passed\n`);
        }
        process.stdout.write(`SDK partial seed ${runtime}: ${cases.length} cases passed\n`);
    } finally {
        unwrap(await api.close());
        cleanup_clients();
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
