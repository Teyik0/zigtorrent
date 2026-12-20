import { expect, setDefaultTimeout, test } from "bun:test";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { create_bun_engine } from "../src/bun/index.ts";
import { create_torrent } from "../src/creation";
import { encode_creation_start } from "../src/creation_codec";
import type { EngineCommand } from "../src/engine_codec";
import { error_code_names } from "../src/error_codes";
import { create_inspector } from "../src/index.ts";
import { create_native_engine } from "../src/node/index.ts";
import { capture_async, native_error } from "../src/result";
import type { CreateTorrentOptions } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

function response(phase: number, job = 3, payload = new Uint8Array()): Uint8Array {
    const bytes = new Uint8Array(24 + payload.length);
    bytes.set([0x5a, 0x54, 0x43, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 7, true);
    view.setUint32(8, job, true);
    view.setUint32(12, phase, true);
    view.setUint32(16, payload.length, true);
    bytes.set(payload, 24);
    return bytes;
}

test("creation retries transient queue pressure without parallel polls or stale release", async () => {
    let starts = 0;
    let polls = 0;
    let releases = 0;
    const expected = new TextEncoder().encode("owned metainfo");
    const command: EngineCommand = (source, decode) => {
        const opcode = new DataView(source.buffer).getUint32(4, true);
        if (opcode === 38) {
            starts += 1;
            if (starts === 1) {
                throw new Error("QueueFull");
            }
            if (starts === 2) {
                throw native_error(error_code_names().indexOf("EngineBusy") + 1, "EngineBusy");
            }
            return decode(response(0));
        }
        if (opcode === 39) {
            polls += 1;
            if (polls === 1) {
                throw new Error("QueueFull");
            }
            return decode(polls === 2 ? response(0) : response(1, 3, expected));
        }
        releases += 1;
        return decode(response(2));
    };
    const bytes = await create_torrent({ closed: false, command, id: 7 }, { path: "/tmp/source" });
    expect(bytes).toEqual(expected);
    expect(starts).toBe(3);
    expect(polls).toBe(3);
    expect(releases).toBe(0);
});

test("creation failure releases its own job through queue pressure and preserves the error", async () => {
    let releases = 0;
    const command: EngineCommand = (source, decode) => {
        const view = new DataView(source.buffer);
        const opcode = view.getUint32(4, true);
        if (opcode === 38) {
            return decode(response(0));
        }
        expect(view.getUint32(8, true)).toBe(3);
        if (opcode === 39) {
            throw native_error(error_code_names().indexOf("SourceChanged") + 1, "SourceChanged");
        }
        releases += 1;
        if (releases === 1) {
            throw new Error("QueueFull");
        }
        return decode(response(2));
    };
    const result = await capture_async(() =>
        create_torrent({ closed: false, command, id: 7 }, { path: "/tmp/source" })
    );
    expect(result).toMatchObject({ data: null, error: { code: "SourceChanged" } });
    expect(releases).toBe(2);
});

test("creation cleanup failure retains both original and release failures", async () => {
    const command: EngineCommand = (source, decode) => {
        const opcode = new DataView(source.buffer).getUint32(4, true);
        if (opcode === 38) {
            return decode(response(0));
        }
        if (opcode === 39) {
            throw new Error("SourceChanged");
        }
        throw new Error("InputOutput");
    };
    const result = await capture_async(() =>
        create_torrent({ closed: false, command, id: 7 }, { path: "/tmp/source" })
    );
    expect(result.error).toMatchObject({
        cause: { cleanup: { message: "InputOutput" }, creation: { message: "SourceChanged" } },
        code: "CreationCleanupFailed",
    });
});

test("closed creation stops polling and leaves cancellation to the engine close command", async () => {
    let releases = 0;
    const session: { id: number; closed: boolean; command: EngineCommand } = {
        closed: false,
        command(source, decode) {
            const opcode = new DataView(source.buffer).getUint32(4, true);
            if (opcode === 38) {
                session.closed = true;
                return decode(response(0));
            }
            releases += 1;
            return decode(response(2));
        },
        id: 7,
    };
    const result = await capture_async(() => create_torrent(session, { path: "/tmp/source" }));
    expect(result).toMatchObject({ data: null, error: { code: "EngineClosed" } });
    expect(releases).toBe(0);
});

test("unexpected creation job identity releases the requested job", async () => {
    let released = 0;
    const command: EngineCommand = (source, decode) => {
        const view = new DataView(source.buffer);
        const opcode = view.getUint32(4, true);
        if (opcode === 38) {
            return decode(response(0));
        }
        if (opcode === 39) {
            return decode(response(0, 4));
        }
        released = view.getUint32(8, true);
        return decode(response(2));
    };
    const result = await capture_async(() =>
        create_torrent({ closed: false, command, id: 7 }, { path: "/tmp/source" })
    );
    expect(result).toMatchObject({ data: null, error: { code: "InvalidCreationSnapshot" } });
    expect(released).toBe(3);
});

const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);

test("creation start encodes torrent versions in the private flag word", () => {
    for (const [version, flags] of [
        [undefined, 0],
        ["v1", 0],
        ["v2", 2],
        ["hybrid", 4],
    ] as const) {
        const bytes = encode_creation_start(7, { path: "/a", version });
        expect(new DataView(bytes.buffer).getUint32(16, true)).toBe(flags);
    }
    const private_hybrid = encode_creation_start(7, {
        path: "/a",
        private_torrent: true,
        trackers: ["http://127.0.0.1:1/announce"],
        version: "hybrid",
    });
    expect(new DataView(private_hybrid.buffer).getUint32(16, true)).toBe(5);
    expect(() =>
        encode_creation_start(7, { path: "/a", version: "v3" } as unknown as CreateTorrentOptions)
    ).toThrow("InvalidCreationOptions");
});

test("creation start waits for a busy job pool instead of failing", async () => {
    let starts = 0;
    const command: EngineCommand = (source, decode) => {
        const opcode = new DataView(source.buffer).getUint32(4, true);
        if (opcode === 38) {
            starts += 1;
            if (starts < 3) {
                throw native_error(error_code_names().indexOf("CreationBusy") + 1, "CreationBusy");
            }
            return decode(response(0));
        }
        return decode(response(1, 3, new Uint8Array([0x64, 0x65])));
    };
    const bytes = await create_torrent({ closed: false, command, id: 7 }, { path: "/tmp/source" });
    expect(Array.from(bytes)).toEqual([0x64, 0x65]);
    expect(starts).toBe(3);
});

const many_files = 200;
const debug_creation_timeout_ms = 60_000;
setDefaultTimeout(debug_creation_timeout_ms);

async function many_file_source(): Promise<string> {
    const root = await mkdtemp(join(tmpdir(), "zt-creation-capacity-"));
    const source = join(root, "catalogue");
    for (let directory = 0; directory < 4; directory += 1) {
        await mkdir(join(source, `d${directory}`), { recursive: true });
    }
    await Promise.all(
        Array.from({ length: many_files }, (_value, index) =>
            writeFile(
                join(source, `d${index % 4}`, `file-${index}.bin`),
                new Uint8Array(1 + ((index * 977) % 40_000)).fill(index % 251)
            )
        )
    );
    return source;
}

for (const [name, create] of [
    [
        "bun-entry",
        () => create_bun_engine(native_path, { creation_jobs: 4, network_autostart: false }),
    ],
    ["node-api", () => create_native_engine(native_path, { creation_jobs: 4 })],
] as const) {
    test(`${name} creates v2 and hybrid torrents beyond the former 64 file cap`, async () => {
        const source = await many_file_source();
        const engine = unwrap(await create());
        const inspector = unwrap(await create_inspector({ native_path }));
        try {
            for (const version of ["v2", "hybrid"] as const) {
                const bytes = unwrap(
                    await engine.create_torrent({
                        path: source,
                        piece_length_bytes: 16_384,
                        version,
                    })
                );
                const metadata = unwrap(inspector.inspect(bytes));
                expect("meta_version" in metadata && metadata.meta_version).toBe(2);
                expect(metadata.files.length).toBe(many_files);
                expect("hybrid" in metadata && metadata.hybrid === true).toBe(version === "hybrid");
            }
            const v1 = unwrap(await engine.create_torrent({ path: source, version: "v1" }));
            expect(unwrap(inspector.inspect(v1)).files.length).toBe(many_files);
        } finally {
            unwrap(await engine.close());
            await rm(resolve(source, ".."), { force: true, recursive: true });
        }
    });

    test(`${name} runs creations beyond the former single job and queues past the pool`, async () => {
        const source = await many_file_source();
        const engine = unwrap(await create());
        try {
            const versions = ["v1", "v2", "hybrid", "v2", "hybrid", "v1", "v2", "hybrid"] as const;
            const results = await Promise.all(
                versions.map((version) => engine.create_torrent({ path: source, version }))
            );
            for (const result of results) {
                expect(result.error).toBeNull();
                expect(result.data?.length ?? 0).toBeGreaterThan(0);
            }
        } finally {
            unwrap(await engine.close());
            await rm(resolve(source, ".."), { force: true, recursive: true });
        }
    });
}
