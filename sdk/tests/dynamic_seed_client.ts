import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";

function argument(name: string): string {
    const value = process.argv.find((item) => item.startsWith(`--${name}=`));
    assert(value, `MissingArgument:${name}`);
    return value.slice(name.length + 3);
}

async function receive(api: Engine, handle: number): Promise<Buffer> {
    await until(
        async () => api.metadata(handle),
        (value) => value.error === null
    );
    const owner = unwrap(
        await api.reserve_range(handle, {
            file_index: Number(argument("file")),
            length_bytes: 257n,
            lookahead_bytes: 0,
            offset_bytes: 0n,
            ttl_ms: 30_000,
        })
    );
    const fence = unwrap(await api.request_read_fence(handle, owner.token));
    await until(
        async () => unwrap(await api.read_fence(handle, fence.ticket)),
        (value) => {
            assert.notEqual(value.status, "failed", value.error?.message ?? "FenceFailed");
            return value.status === "ready";
        }
    );
    return Buffer.from(
        unwrap(
            await api.read_reserved(handle, {
                fence: fence.ticket,
                length_bytes: 257n,
                offset_bytes: 0n,
                reservation: owner.token,
            })
        )
    );
}

async function start(api: Engine): Promise<number> {
    const options = {
        dynamic_selection: true,
        output_path: argument("output"),
        timeout_ms: 5000,
        transport: "utp" as const,
    };
    if (argument("format") === "v1") {
        return unwrap(
            await api.start({
                ...options,
                magnet: `magnet:?xt=urn:btih:${argument("hash")}&x.pe=${argument("address")}&so=2`,
            })
        );
    }
    return unwrap(
        await api.start_v2({
            ...options,
            peer_address: argument("address"),
            selected_files: [],
            torrent: await readFile(argument("torrent")),
        })
    );
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const backend = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const created: Engine = unwrap(
        await (runtime === "bun"
            ? backend.create_bun_engine(argument("addon"), { network_autostart: false })
            : backend.create_native_engine(argument("addon"), { network_autostart: false }))
    );
    const api = process.argv.includes("--plaintext") ? await plaintext(created) : created;
    let handle: number | undefined;
    try {
        handle = await start(api);
        const bytes = await receive(api, handle);
        process.stdout.write(`${JSON.stringify({ bytes_hex: bytes.toString("hex") })}\n`);
    } finally {
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        unwrap(await api.close());
    }
}

await main();
