import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";
import { stop } from "./v2_peer_fixture.ts";
import {
    dispose,
    EmptyPeer,
    HydrationGate,
    type Kind,
    tracker,
} from "./v2_selection_announce_fixture.ts";
import { catalogue, files, marker, type Options, observe, start } from "./v2_selection_checks.ts";
import { finish, peer, type Route, stats } from "./v2_selection_fixture.ts";
import type { Session } from "./v2_selection_tracker.ts";

async function topics(
    directory: string,
    hybrid: boolean,
    route: Route
): Promise<[Buffer, Buffer | null]> {
    const read = async (name: string) =>
        Buffer.from(await readFile(join(directory, name), "utf8"), "hex").subarray(0, 20);
    const hash = await read(route === "btih" ? "v1.hash" : "v2.hash");
    const mirror = hybrid ? await read(route === "btih" ? "v2.hash" : "v1.hash") : null;
    return [hash, mirror];
}

function cycle(session: Session, resumed: boolean, finished: boolean): void {
    assert(session.events.length >= 3);
    assert.equal(session.events[0]?.event, 2);
    if (resumed) {
        assert.equal(session.events[0]?.left, 105_538n);
    } else {
        assert((session.events[0]?.left ?? 0n) > 0n);
    }
    assert.equal(session.events.at(-1)?.event, 3);
    let previous_left = 105_538n;
    for (const event of session.events.slice(1, -1)) {
        assert.equal(event.event, 0);
        assert(event.left === previous_left || (finished && event.left === 65_537n));
        assert.equal(event.downloaded, 105_538n - event.left);
        previous_left = event.left;
    }
    assert.equal(session.events.at(-1)?.left, finished ? 65_537n : 105_538n);
    assert.equal(session.events.at(-1)?.downloaded, finished ? 40_001n : 0n);
    assert(session.events.every((event) => event.event !== 1));
}

async function run(engine: Engine, hybrid: boolean, route: Route, kind: Kind): Promise<void> {
    const remote = await peer("pause", hybrid, [1], route);
    const [hash, mirror] = await topics(remote.directory, hybrid, route);
    const announcer = tracker(
        kind,
        hash,
        Number(remote.address.split(":").at(-1)),
        () => {
            throw new Error("PartialSelectionCompletedAnnounce");
        },
        mirror
    );
    let handle: number | undefined;
    try {
        await announcer.listen();
        const options: Options = { hybrid, route, selected: [1], tracker: announcer.url };
        handle = await start(engine, remote, options);
        await marker(engine, handle, remote, "peer.pending");
        await observe(engine, handle, (value) => value.tracker.announces >= 2);
        const metadata = unwrap(await engine.metadata(handle));
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert.equal(paused.total_bytes, 40_001n);
        await tracker_stopped(() => announcer.sessions[0]?.events);
        assert(announcer.sessions[0]);
        cycle(announcer.sessions[0], false, false);
        assert.deepEqual(unwrap(await engine.metadata(handle)), metadata);
        unwrap(await engine.resume(handle));
        await marker(engine, handle, remote, "peer.resumed");
        await observe(engine, handle, (value) => value.tracker.announces >= 2);
        remote.child.stdin?.write("data\n");
        const complete = await observe(engine, handle, (value) => value.state === "complete");
        assert.equal(complete.total_bytes, 40_001n);
        assert.equal(complete.piece_count, 2);
        assert.equal(complete.received_bytes, 40_001n);
        await finish(remote);
        await files(remote, [1]);
        await catalogue(engine, handle, remote);
        await tracker_stopped(() => announcer.sessions[1]?.events);
        assert(announcer.sessions[1]);
        cycle(announcer.sessions[1], true, true);
        assert.equal(announcer.sessions.length, 2);
        assert.equal(announcer.failure, null);
        const record = await stats(remote);
        assert.equal(record.connections, 4);
        assert.equal(record.hash_queries, 2);
        assert.deepEqual(record.initial, ["00", "00"]);
        assert.deepEqual([...record.haves].sort(), [3, 4]);
        assert(
            record.identities
                .slice(0, 3)
                .every((id) => id === announcer.sessions[0]?.identity.toString("hex"))
        );
        assert.equal(record.identities[3], announcer.sessions[1]?.identity.toString("hex"));
    } catch (error) {
        process.stderr.write(
            `Selection pause ${kind}/${hybrid ? "hybrid" : "pure"}/${route}: ${remote.stderr()}\n`
        );
        throw error;
    } finally {
        await dispose([
            () => remove_handle(engine, handle),
            () => announcer.close(),
            () => stop(remote),
        ]);
    }
}

function exact_completed(directory: string): void {
    for (const name of ["a", "nested/c", "nested/empty"]) {
        assert.deepEqual(
            readFileSync(join(directory, "download", name)),
            readFileSync(join(directory, "expected", name))
        );
    }
}

function final_events(session: Session, total: bigint, selected: bigint): void {
    assert.equal(session.events[0]?.event, 2);
    assert((session.events[0]?.left ?? 0n) > 0n);
    assert.equal(session.events.at(-1)?.event, 3);
    const last = session.events.at(-1);
    assert.equal(last?.left, total - selected);
    assert.equal(last?.downloaded, selected);
    const completed = session.events.filter((entry) => entry.event === 1);
    if (selected === total && total !== 0n) {
        assert.equal(completed.length, 1);
        assert.equal(completed[0]?.left, 0n);
        assert.equal(completed[0]?.downloaded, total);
        assert.equal(session.events.at(-2)?.event, 1);
    } else {
        assert.equal(completed.length, 0);
    }
}

async function selection_case(
    engine: Engine,
    hybrid: boolean,
    route: Route,
    kind: Kind,
    full: boolean
): Promise<void> {
    const selected = full ? [0, 1, 2] : [2];
    const remote = await peer("serve", hybrid, selected, route);
    const gate = new HydrationGate(Number(remote.address.split(":").at(-1)));
    const [hash, mirror] = await topics(remote.directory, hybrid, route);
    let handle: number | undefined;
    let announcer: ReturnType<typeof tracker> | undefined;
    try {
        await gate.listen();
        announcer = tracker(
            kind,
            hash,
            Number(gate.address.split(":").at(-1)),
            () => {
                assert(full, "EmptySelectionCompletedAnnounce");
                exact_completed(remote.directory);
            },
            mirror
        );
        await announcer.listen();
        handle = await start(engine, remote, {
            hybrid,
            route,
            selected,
            tracker: announcer.url,
        });
        if (!full) {
            await unknown(engine, handle, gate, announcer.sessions);
        }
        gate.release();
        const complete = await observe(engine, handle, (value) => value.state === "complete");
        assert.equal(complete.total_bytes, full ? 105_538n : 0n);
        assert.equal(complete.verified_bytes, complete.total_bytes);
        assert.equal(complete.written_bytes, complete.total_bytes);
        await files(remote, selected);
        await catalogue(engine, handle, remote);
        await finish(remote, !full);
        assert.equal(announcer.failure, null);
        assert.equal(gate.failure, null);
        assert.equal(announcer.sessions.length, 1);
        await tracker_stopped(() => announcer?.sessions[0]?.events);
        const [session] = announcer.sessions;
        assert(session);
        final_events(session, 105_538n, full ? 105_538n : 0n);
    } finally {
        await dispose([
            () => remove_handle(engine, handle),
            async () => {
                await announcer?.close();
            },
            () => gate.close(),
            () => stop(remote),
        ]);
    }
}

async function unknown(
    engine: Engine,
    handle: number,
    gate: HydrationGate,
    sessions: Session[]
): Promise<void> {
    await until(
        () => gate.requests,
        (count) => count === 1
    );
    const snapshot = await observe(engine, handle, (value) => value.tracker.announces >= 2);
    assert.equal(snapshot.phase, "verifying");
    assert.equal(snapshot.total_bytes, 0n);
    assert.equal(snapshot.verified_bytes, 0n);
    assert.equal((await engine.metadata(handle)).error?.code, "MetadataNotReady");
    assert.equal(gate.failure, null);
    const [session] = sessions;
    assert(session && session.events.length >= 2);
    for (const event of session.events) {
        assert(event.event === 0 || event.event === 2);
        assert(event.left > 0n);
        assert.equal(event.downloaded, 0n);
    }
}

async function zero_total(
    engine: Engine,
    hybrid: boolean,
    route: Route,
    kind: Kind
): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-zero-tracker-"));
    const remote = new EmptyPeer(hybrid);
    const v2_topic = remote.hash_v2.subarray(0, 20);
    const [topic, other] =
        route === "btih" ? [remote.hash_v1, v2_topic] : [v2_topic, remote.hash_v1];
    const mirror = hybrid ? other : null;
    try {
        await remote.listen();
        const endpoint = Number(remote.address.split(":").at(-1));
        const actual = tracker(
            kind,
            topic,
            endpoint,
            () => {
                throw new Error("ZeroLengthCompletedAnnounce");
            },
            mirror
        );
        await zero_transfer(engine, remote, actual, directory, route);
        assert.equal(remote.failure, null);
    } finally {
        await dispose([
            () => remote.close(),
            () => rm(directory, { force: true, recursive: true }),
        ]);
    }
}

async function zero_transfer(
    engine: Engine,
    remote: EmptyPeer,
    announcer: ReturnType<typeof tracker>,
    directory: string,
    route: Route
): Promise<void> {
    let handle: number | undefined;
    try {
        await announcer.listen();
        const v1 = remote.hash_v1.toString("hex");
        const v2 = remote.hash_v2.toString("hex");
        const first = route === "btih" ? `xt=urn:btih:${v1}` : `xt=urn:btmh:1220${v2}`;
        const dual = route === "dual" ? `&xt=urn:btih:${v1}` : "";
        handle = unwrap(
            await engine.start({
                magnet: `magnet:?${first}${dual}&tr=${encodeURIComponent(announcer.url)}`,
                output_path: join(directory, "download"),
            })
        );
        const complete = await observe(engine, handle, (value) => value.state === "complete");
        assert.equal(complete.total_bytes, 0n);
        assert.equal(complete.written_bytes, 0n);
        assert.equal(complete.received_bytes, 0n);
        assert.equal(unwrap(await engine.metadata(handle)).length_bytes, 0n);
        assert.equal((await readFile(join(directory, "download", "empty"))).length, 0);
        assert.equal(announcer.failure, null);
        await tracker_stopped(() => announcer?.sessions[0]?.events);
        const [session] = announcer.sessions;
        assert(session);
        final_events(session, 0n, 0n);
        assert.equal(remote.requests, 1);
    } finally {
        await dispose([() => remove_handle(engine, handle), () => announcer.close()]);
    }
}

export async function check_selection_trackers(engine: Engine): Promise<void> {
    const choice = process.argv.find((value) => value.startsWith("--tracker-case="))?.slice(15);
    assert(
        choice === undefined || ["all", "hydrating", "partial", "full", "zero"].includes(choice)
    );
    const accepts = (name: string) => choice === undefined || choice === "all" || choice === name;
    for (const kind of ["udp", "http"] as const) {
        for (const [hybrid, route] of [
            [false, "btmh"],
            [true, "btih"],
            [true, "dual"],
        ] as const) {
            if (accepts("partial")) {
                await run(engine, hybrid, route, kind);
            }
            if (accepts("hydrating")) {
                await selection_case(engine, hybrid, route, kind, false);
            }
            if (accepts("full")) {
                await selection_case(engine, hybrid, route, kind, true);
            }
            if (accepts("zero")) {
                await zero_total(engine, hybrid, route, kind);
            }
        }
    }
}

async function remove_handle(engine: Engine, handle: number | undefined): Promise<void> {
    if (handle !== undefined) {
        unwrap(await engine.remove(handle));
    }
}
