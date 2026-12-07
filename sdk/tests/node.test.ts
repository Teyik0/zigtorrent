import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { resolve } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { Worker } from "node:worker_threads";
import { create_engine, create_inspector } from "@zigtorrent/sdk";
import { create_native_engine, create_native_inspector } from "@zigtorrent/sdk/node";
import { create_wasm_inspector } from "@zigtorrent/sdk/wasm";
import { error_code_names } from "../src/error_codes.ts";
import { assert_inspector } from "./inspector_fixture.ts";
import { unwrap } from "./unwrap.ts";

const addon_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const source = Buffer.from(
    "d8:announce1:x4:infod6:lengthi3e4:name1:a12:piece lengthi3e" +
        "6:pieces20:01234567890123456789ee"
);

test("compiled SDK runs under Node with identical native and WASM results", async () => {
    const native = unwrap(create_native_inspector(addon_path));
    const wasm_path =
        process.argv.find((value) => value.startsWith("--wasm="))?.slice(7) ??
        process.env.ZIGTORRENT_WASM ??
        new URL("../../zig-out/lib/zigtorrent.wasm", import.meta.url);
    const wasm = unwrap(await create_wasm_inspector(await readFile(wasm_path)));
    const expected = unwrap(native.inspect(source));
    assert.equal(expected.length_bytes, 3n);
    assert.deepEqual(unwrap(wasm.inspect(source)), expected);
    const backing = Buffer.alloc(source.length + 8);
    source.copy(backing, 4);
    assert.deepEqual(unwrap(native.inspect(backing.subarray(4, source.length + 4))), expected);
    assert.throws(() => unwrap(native.inspect(source.subarray(0, 10))));
    assert.throws(() => unwrap(native.inspect(new Uint8Array(new SharedArrayBuffer(20)))));
});

test("native workers preserve output identity or report bounded contention", async () => {
    const tasks = Array.from(
        { length: 4 },
        (_, index) =>
            new Promise<{ success: number; busy: number }>((resolve, reject) => {
                const worker = new Worker(
                    `
            const { parentPort, workerData } = require("node:worker_threads");
            const addon = require(workerData.addon_path);
            const name = String.fromCharCode(97 + workerData.index);
            const input = Buffer.from(workerData.source.replace("name1:a", "name1:" + name));
            let success = 0;
            let busy = 0;
            for (let index = 0; index < 500; index++) {
                try {
                    const encoded = addon.inspect(input);
                    const start = encoded.readUInt32LE(12);
                    const end = encoded.readUInt32LE(16);
                    if (input.subarray(start, end).toString() !== name) {
                        throw Error("CorruptedMetadata");
                    }
                    success++;
                } catch (error) {
                    if (error.message !== "EngineBusy") throw error;
                    busy++;
                }
            }
            parentPort.postMessage({ success, busy });
        `,
                    { eval: true, workerData: { addon_path, index, source: source.toString() } }
                );
                worker.once("message", resolve);
                worker.once("error", reject);
                worker.once("exit", (code) => {
                    if (code !== 0) {
                        reject(new Error(`WorkerExit:${code}`));
                    }
                });
            })
    );
    const results = await Promise.all(tasks);
    assert.equal(
        results.reduce((sum, result) => sum + result.success + result.busy, 0),
        2000
    );
    assert.ok(results.reduce((sum, result) => sum + result.success, 0) > 0);
});

test("package root selects Node-API under Node and includes native artifacts", async () => {
    const automatic = unwrap(await create_inspector());
    const expected = unwrap(unwrap(create_native_inspector(addon_path)).inspect(source));
    assert.deepEqual(unwrap(automatic.inspect(source)), expected);
});

test("compiled engine selects Node-API and releases its exclusive native session", async () => {
    const engine = unwrap(
        await create_engine({ native_path: addon_path, network_autostart: false })
    );
    try {
        await assert.rejects(async () => unwrap(await create_native_engine(addon_path)), {
            message: "EngineAlreadyOpen",
        });
        await assert.rejects(async () => unwrap(await engine.snapshot(0)), {
            message: "InvalidHandle",
        });
        await assert.rejects(async () => unwrap(await engine.snapshot(1)));
        await assert.rejects(async () => unwrap(await engine.metadata(1)), {
            message: "InvalidTransferHandle",
        });
        await assert.rejects(
            async () =>
                unwrap(
                    await engine.prioritize(1, {
                        file_index: 0,
                        length_bytes: 1n,
                        offset_bytes: 0n,
                    })
                ),
            { message: "InvalidTransferHandle" }
        );
        await assert.rejects(
            async () =>
                unwrap(
                    await engine.read(1, {
                        file_index: 0,
                        length_bytes: 1,
                        offset_bytes: 0n,
                    })
                ),
            { message: "InvalidTransferHandle" }
        );
    } finally {
        unwrap(await engine.close());
    }
    unwrap(await engine.close());
    await assert.rejects(async () => unwrap(await engine.snapshot(1)), { message: "EngineClosed" });
    const replacement = unwrap(await create_native_engine(addon_path));
    unwrap(await replacement.close());
});

test("terminating a JavaScript worker releases its native engine owner", async () => {
    const worker = new Worker(
        `
        const { parentPort, workerData } = require("node:worker_threads");
        const addon = require(workerData);
        addon.engine_open(() => parentPort.postMessage("ready"));
        const command = Buffer.alloc(40);
        command.write("ZTE1");
        addon.engine_submit(command, 1);
    `,
        { eval: true, workerData: addon_path }
    );
    try {
        await new Promise<void>((resolve_ready, reject) => {
            worker.once("message", () => resolve_ready());
            worker.once("error", reject);
        });
        assert.equal((await create_native_engine(addon_path)).error?.code, "EngineAlreadyOpen");
    } finally {
        await worker.terminate();
    }
    const replacement = unwrap(await create_native_engine(addon_path));
    unwrap(await replacement.close());
});

test("native queue owns submitted buffers and rejects requests beyond its capacity", async () => {
    const addon = createRequire(import.meta.url)(addon_path);
    assert.throws(() => addon.engine_open(null), { message: "InvalidCallback" });
    const pending = new Map<number, (value: { status: number; bytes: Buffer }) => void>();
    const capacity: number = addon.engine_open(
        (id: number, status: number, _message: string, bytes: Uint8Array) => {
            pending.get(id)?.({ bytes: Buffer.from(bytes), status });
            pending.delete(id);
        }
    );
    function command(opcode: number, session = 0): Buffer {
        const bytes = Buffer.alloc(40);
        bytes.write("ZTE1");
        bytes.writeUInt32LE(opcode, 4);
        bytes.writeUInt32LE(1, 8);
        bytes.writeUInt32LE(session, 36);
        return bytes;
    }
    function submit(bytes: Buffer, id: number) {
        return new Promise<{ status: number; bytes: Buffer }>((resolve_reply) => {
            pending.set(id, resolve_reply);
            addon.engine_submit(bytes, id);
        });
    }
    const opened = await submit(command(0), 1);
    assert.equal(opened.status, 0);
    const session = opened.bytes.readUInt32LE(4);
    const replies = Array.from({ length: capacity }, (_, index) => {
        const bytes = command(2, session);
        const reply = submit(bytes, index + 2);
        bytes.fill(0);
        return reply;
    });
    try {
        assert.throws(() => addon.engine_submit(command(2, session), capacity + 2), {
            message: "QueueFull",
        });
        const results = await Promise.all(replies);
        for (const result of results) {
            assert.equal(result.status, error_code_names().indexOf("InvalidTransferHandle") + 1);
        }
    } finally {
        await Promise.allSettled(replies);
        const closed = await submit(command(6, session), capacity + 3);
        assert.equal(closed.status, 0);
    }
});

for (const hybrid of [false, true]) {
    test(`compiled native inspector admits real ${hybrid ? "hybrid" : "v2"} metadata`, async () => {
        await assert_inspector(unwrap(create_native_inspector(addon_path)), hybrid);
    });
}
