import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { cleanup_clients, until } from "./auto_seed_fixture.ts";
import {
    DynamicSource,
    type Factory,
    type Format,
    native_upload,
    observe,
    policy,
    rebind,
    type Transport,
} from "./dynamic_seed_fixture.ts";
import { Probe } from "./partial_seed_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const cli = resolve(
    process.argv.find((value) => value.startsWith("--cli="))?.slice(6) ??
        fileURLToPath(new URL("../../zig-out/bin/zigtorrent", import.meta.url))
);
const chosen = process.argv.find((value) => value.startsWith("--case="))?.slice(7) ?? "all";
type Case = {
    api: Engine;
    handle: number;
    source: DynamicSource;
    address: string;
    client_index: number;
};

async function stable(value: Case): Promise<void> {
    value.source.healthy();
    const snapshot = unwrap(await value.api.snapshot(value.handle));
    assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "TransferFailed");
    assert.equal(snapshot.listening, true);
    assert.equal(snapshot.bound_address, value.address);
    assert(snapshot.active_connections <= 4);
    assert(value.source.tracker.events.length > 0);
    for (const event of value.source.tracker.events) {
        assert.equal(event.port, Number(value.address.split(":").at(-1)));
        assert.notEqual(event.event, 1);
    }
}

async function global_left(value: Case, left: bigint): Promise<void> {
    await until(
        () => {
            value.source.healthy();
            return value.source.tracker.events;
        },
        (events) => events.some((event) => event.left === left)
    );
    await stable(value);
}

async function incoming(value: Case, mask: number, range: boolean): Promise<void> {
    const previous = unwrap(await value.api.snapshot(value.handle)).uploaded_bytes;
    if (value.source.transport === "tcp") {
        await tcp_incoming(value, mask, range);
    } else {
        await native_upload(
            addon,
            value.source,
            value.address,
            join(value.source.directory, `client-${value.client_index++}`),
            range
        );
    }
    await observe(value.api, value.handle, (snapshot) => snapshot.uploaded_bytes > previous);
    await stable(value);
}

async function tcp_incoming(value: Case, mask: number, range: boolean): Promise<void> {
    const peer = await Probe.connect(value.address, value.source.hash(), mask);
    try {
        await peer.block(range ? 3 : 0, value.source.expected(range));
        if (mask === 0x80 || mask === 0x90) {
            const hostile = await Probe.connect(value.address, value.source.hash(), mask);
            try {
                await hostile.unavailable(mask === 0x80 ? 3 : 1);
            } finally {
                await hostile.close();
            }
            await peer.block(range ? 3 : 0, value.source.expected(range));
        }
    } finally {
        await peer.close();
    }
}

async function initial(value: Case): Promise<void> {
    await until(
        () => value.source.requests(),
        (requests) => {
            value.source.healthy();
            return requests.filter((request) => request.piece === 0).length >= 8;
        }
    );
    await until(
        () => value.source.tracker.events,
        (events) => events.length > 0
    );
    await stable(value);
    await assert.rejects(
        stat(join(value.source.directory, "download", value.source.ignored_path())),
        { code: "ENOENT" }
    );
    value.source.allow([0]);
    await observe(value.api, value.handle, (snapshot) => snapshot.verified_bytes >= 131071n);
    const bytes = unwrap(
        await value.api.read(value.handle, {
            file_index: 0,
            length_bytes: 257,
            offset_bytes: 0n,
        })
    );
    assert.deepEqual(Buffer.from(bytes), value.source.expected().subarray(0, 257));
    assert.equal(unwrap(await value.api.snapshot(value.handle)).state, "running");
    await incoming(value, 0x80, false);
    await global_left(value, value.source.initial_left());
}

async function skipped(value: Case): Promise<void> {
    const held =
        value.source.transport === "tcp"
            ? await Probe.connect(value.address, value.source.hash(), 0x80)
            : undefined;
    try {
        await policy(value.api, value.handle, value.source.priorities(false));
        if (held) {
            await held.client.closed();
        }
        await observe(value.api, value.handle, (snapshot) => snapshot.state === "complete");
        await incoming(value, 0x80, false);
    } finally {
        await held?.close();
    }
}

async function reserved(value: Case): Promise<void> {
    const owner = unwrap(
        await value.api.reserve_range(value.handle, {
            file_index: value.source.range_file(),
            length_bytes: 257n,
            lookahead_bytes: 0,
            offset_bytes: 0n,
            ttl_ms: 30_000,
        })
    );
    const fence = unwrap(await value.api.request_read_fence(value.handle, owner.token));
    await until(
        () => value.source.requests(),
        (requests) => requests.some((request) => request.piece === 3)
    );
    assert.equal(unwrap(await value.api.read_fence(value.handle, fence.ticket)).status, "pending");
    value.source.allow([0, 3]);
    await until(
        async () => unwrap(await value.api.read_fence(value.handle, fence.ticket)),
        (next) => {
            assert.notEqual(next.status, "failed", next.error?.message ?? "FenceFailed");
            return next.status === "ready";
        }
    );
    const bytes = unwrap(
        await value.api.read_reserved(value.handle, {
            fence: fence.ticket,
            length_bytes: 257n,
            offset_bytes: 0n,
            reservation: owner.token,
        })
    );
    assert.deepEqual(Buffer.from(bytes), value.source.expected(true).subarray(0, 257));
    await incoming(value, 0x90, true);
    assert(unwrap(await value.api.release_range(value.handle, owner.token)));
    assert.equal(unwrap(await value.api.release_range(value.handle, owner.token)), false);
    assert.equal(
        unwrap(await value.api.read_fence(value.handle, fence.ticket)).status,
        "cancelled"
    );
    await observe(value.api, value.handle, (snapshot) => snapshot.state === "complete");
    await incoming(value, 0x90, true);
}

async function high(value: Case): Promise<void> {
    const before = value.source.requests().length;
    await policy(value.api, value.handle, value.source.priorities(true));
    const requests = await until(
        () => value.source.requests().slice(before),
        (entries) => entries.length >= 8
    );
    const wanted = value.source.format === "v1" ? [1, 2] : [4, 5];
    assert(requests.every((request) => wanted.includes(request.piece)));
    assert.equal(unwrap(await value.api.snapshot(value.handle)).state, "running");
    value.source.allow(value.source.format === "v1" ? [0, 1, 2, 3] : [0, 3, 4, 5]);
    await observe(value.api, value.handle, (snapshot) => snapshot.state === "complete");
    assert.deepEqual(
        await readFile(join(value.source.directory, "download", value.source.selected_path())),
        value.source.selected_expected()
    );
    await incoming(value, value.source.final_mask(), true);
    await global_left(value, value.source.final_left());
    const excluded = value.source.format === "v1" ? "b" : "nested/empty";
    await assert.rejects(stat(join(value.source.directory, "download", excluded)), {
        code: "ENOENT",
    });
    assert.deepEqual(started(value.source.tracker.events), mirrored(value, 1));
}

function started(events: readonly { event: number; primary: boolean }[]): [number, number] {
    const starts = events.filter((event) => event.event === 2);
    const primary = starts.filter((event) => event.primary).length;
    return [primary, starts.length - primary];
}

function mirrored(value: Case, count: number): number[] {
    return [count, value.source.tracker.mirror === undefined ? 0 : count];
}

async function restart(value: Case): Promise<void> {
    const cursor = value.source.tracker.events.length;
    await value.source.offline();
    const requests = value.source.requests().length;
    const before = unwrap(await value.api.snapshot(value.handle));
    const paused = unwrap(await value.api.pause(value.handle));
    assert.equal(paused.state, "paused");
    assert.equal(paused.listening, false);
    assert.equal(paused.active_connections, 0);
    unwrap(await value.api.resume(value.handle));
    await observe(
        value.api,
        value.handle,
        (snapshot) => snapshot.listening && snapshot.state === "complete"
    );
    await stable(value);
    const resumed = unwrap(await value.api.snapshot(value.handle));
    assert.equal(resumed.received_bytes, before.received_bytes);
    assert.equal(resumed.uploaded_bytes, before.uploaded_bytes);
    assert.equal(value.source.requests().length, requests);
    await resumed_tracking(value, cursor);
    await incoming(value, value.source.final_mask(), true);
    await global_left(value, value.source.final_left());
}

async function resumed_tracking(value: Case, cursor: number): Promise<void> {
    await until(
        () => {
            value.source.healthy();
            return value.source.tracker.events;
        },
        (events) => {
            const [primary, mirror] = started(events);
            assert(primary <= 2 && mirror <= 2, "DuplicateTrackerStartedAfterResume");
            return started(events).join() === mirrored(value, 2).join();
        }
    );
    await until(
        () => {
            value.source.healthy();
            return value.source.tracker.events.slice(cursor);
        },
        (events) =>
            events.some((event) => event.event !== 3 && event.left === value.source.final_left())
    );
    await stable(value);
}

async function start(api: Engine, source: DynamicSource): Promise<number> {
    const options = {
        dynamic_selection: true,
        output_path: join(source.directory, "download"),
        seed_after_download: { listen_address: "127.0.0.1:0", peer_timeout_ms: 3000 },
        timeout_ms: 8000,
        transport: source.transport,
    };
    if (source.format.endsWith("-direct")) {
        assert(source.source);
        return unwrap(
            await api.start_v2({
                ...options,
                peer_address: source.source.address,
                selected_files: [0],
                torrent: source.tracker.torrent(source.torrent()),
            })
        );
    }
    return unwrap(await api.start({ ...options, magnet: source.uri() }));
}

async function scenario(factory: Factory, directory: string, format: Format, transport: Transport) {
    const api = await factory();
    unwrap(await api.apply_settings({ min_announce_interval: 0 }));
    const source = new DynamicSource(format, transport, directory);
    let handle: number | undefined;
    try {
        await source.listen(api, cli);
        handle = await start(api, source);
        const ready = await observe(api, handle, (snapshot) => snapshot.listening);
        assert(ready.bound_address);
        const value = { address: ready.bound_address, api, client_index: 0, handle, source };
        await initial(value);
        await skipped(value);
        await reserved(value);
        await high(value);
        await restart(value);
        if (format === "hybrid" || format === "hybrid-direct") {
            unwrap(await api.close());
        } else {
            unwrap(await api.remove(handle));
        }
        handle = undefined;
        await rebind(value.address, transport);
    } finally {
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        await source.close();
        unwrap(await api.close());
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const factory: Factory = async () =>
        await plaintext(
            unwrap(
                await (runtime === "bun"
                    ? binding.create_bun_engine(addon, { network_autostart: false })
                    : binding.create_native_engine(addon, { network_autostart: false }))
            )
        );
    const directory = await mkdtemp(join(tmpdir(), "zt-dynamic-seed-"));
    let count = 0;
    try {
        for (const transport of ["tcp", "utp"] as const) {
            for (const format of ["v1", "v2", "hybrid", "v2-direct", "hybrid-direct"] as const) {
                const name = `${transport}/${format}`;
                if (chosen !== "all" && chosen !== name) {
                    continue;
                }
                await scenario(factory, join(directory, String(count++)), format, transport);
                process.stdout.write(`${name} dynamic seeding passed\n`);
            }
        }
        assert(count > 0, `UnknownCase:${chosen}`);
        process.stdout.write(`SDK dynamic seed ${runtime}: ${count} cases passed\n`);
    } finally {
        cleanup_clients();
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
