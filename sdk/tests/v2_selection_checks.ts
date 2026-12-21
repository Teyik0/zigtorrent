import assert from "node:assert/strict";
import { readdir, readFile, stat } from "node:fs/promises";
import { join, sep } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import type { Peer } from "./v2_peer_fixture.ts";
import type { Route } from "./v2_selection_fixture.ts";

export type Options = {
    selected: readonly number[];
    route: Route;
    hybrid: boolean;
    resume?: boolean;
    uri_indices?: readonly number[];
    tracker?: string;
    offline?: boolean;
};
export function total(selected: readonly number[]): bigint {
    return (selected.includes(0) ? 65_537n : 0n) + (selected.includes(1) ? 40_001n : 0n);
}
export function pieces(selected: readonly number[]): number {
    return (selected.includes(0) ? 3 : 0) + (selected.includes(1) ? 2 : 0);
}
export async function start(engine: Engine, remote: Peer, options: Options): Promise<number> {
    const output_path = join(remote.directory, "download");
    if (options.route === "direct") {
        const request = {
            output_path,
            peer_address: options.offline ? "127.0.0.1:1" : remote.address,
            resume_existing: options.resume,
            selected_files: options.selected,
            timeout_ms: 6000,
            torrent: new Uint8Array(await readFile(join(remote.directory, "v2.torrent"))),
        };
        return unwrap(await engine.start_v2(request));
    }
    const hash2 = await readFile(join(remote.directory, "v2.hash"), "utf8");
    const hash1 = await readFile(join(remote.directory, "v1.hash"), "utf8");
    const first = options.route === "btih" ? `xt=urn:btih:${hash1}` : `xt=urn:btmh:1220${hash2}`;
    const second = options.route === "dual" ? `&xt=urn:btih:${hash1}` : "";
    const v1 = options.hybrid && (options.route === "btih" || options.route === "dual");
    const selected =
        options.uri_indices ??
        options.selected.map((index) => (v1 ? ([0, 2, 3][index] ?? 4) : index));
    const source = options.tracker
        ? `&tr=${encodeURIComponent(options.tracker)}`
        : `&x.pe=${remote.address}`;
    return unwrap(
        await engine.start({
            magnet: `magnet:?${first}${second}${source}&so=${selected.join(",")}`,
            output_path,
            peer_timeout_ms: 4000,
            resume_existing: options.resume,
            source_timeout_ms: 4000,
            timeout_ms: 7000,
        })
    );
}

export async function observe(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => Promise<boolean> | boolean,
    failed = false
): Promise<TransferSnapshot> {
    let latest: TransferSnapshot | undefined;
    for (const deadline = Date.now() + 7000; Date.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        latest = value;
        if (!failed && value.state === "failed") {
            throw new Error(value.error.message);
        }
        if (await accepts(value)) {
            return value;
        }
        await delay(5);
    }
    const diagnostic = JSON.stringify(latest, (_key, value: unknown) =>
        typeof value === "bigint" ? `${value}n` : value
    );
    throw new Error(`SelectionDeadline:${diagnostic}`);
}

export async function marker(
    engine: Engine,
    handle: number,
    remote: Peer,
    name: string
): Promise<void> {
    await observe(engine, handle, async () => {
        try {
            await stat(join(remote.directory, name));
            return true;
        } catch (error) {
            if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
                throw error;
            }
            return false;
        }
    });
}

export async function catalogue(engine: Engine, handle: number, remote: Peer): Promise<void> {
    const metadata = unwrap(await engine.metadata(handle));
    assert(Object.isFrozen(metadata));
    assert(Object.isFrozen(metadata.files));
    for (const file of metadata.files) {
        assert(Object.isFrozen(file));
        assert(Object.isFrozen(file.path));
    }
    assert.equal(metadata.meta_version, 2);
    assert.equal(metadata.length_bytes, 105_538n);
    assert.equal(metadata.piece_count, 5);
    assert.equal(metadata.info_hash, await readFile(join(remote.directory, "v2.hash"), "utf8"));
    assert.deepEqual(
        metadata.files.map((file) => file.path),
        [["a"], ["nested", "c"], ["nested", "empty"]]
    );
}

export async function files(remote: Peer, selected: readonly number[]): Promise<void> {
    const names = ["a", "nested/c", "nested/empty"];
    for (const [index, name] of names.entries()) {
        const path = join(remote.directory, "download", name);
        if (selected.includes(index)) {
            assert.deepEqual(
                await readFile(path),
                await readFile(join(remote.directory, "expected", name))
            );
        } else {
            await assert.rejects(stat(path), { code: "ENOENT" });
        }
    }
    const entries = await readdir(join(remote.directory, "download"), { recursive: true });
    const expected = selected.includes(1) || selected.includes(2) ? ["nested"] : [];
    for (const [index, name] of names.entries()) {
        if (selected.includes(index)) {
            expected.push(name);
        }
    }
    const portable = entries.map((entry) => entry.split(sep).join("/"));
    assert.deepEqual(portable.sort(), expected.sort());
}

export async function excluded(engine: Engine, handle: number): Promise<void> {
    assert.equal(
        (await engine.read(handle, { file_index: 0, length_bytes: 1, offset_bytes: 0n })).error
            ?.code,
        "FileNotSelected"
    );
    assert.equal(
        (await engine.prioritize(handle, { file_index: 0, length_bytes: 1n, offset_bytes: 0n }))
            .error?.code,
        "FileNotSelected"
    );
}
