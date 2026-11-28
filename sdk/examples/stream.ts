import { setTimeout as delay } from "node:timers/promises";
import { create_engine } from "../src/index.ts";
import type { Engine, PriorityRange, ReadRange, ResolvedTorrentMetadata } from "../src/types.ts";

async function metadata_ready(engine: Engine, handle: number): Promise<ResolvedTorrentMetadata> {
    for (;;) {
        const { data, error } = await engine.metadata(handle);
        if (error === null) {
            return data;
        }
        if (error.code !== "MetadataNotReady") {
            throw new Error(error.message, { cause: error });
        }
        await ensure_transfer(engine, handle);
        await delay(25);
    }
}

async function ensure_transfer(engine: Engine, handle: number): Promise<void> {
    const { data: snapshot, error } = await engine.snapshot(handle);
    if (error !== null) {
        throw new Error(error.message, { cause: error });
    }
    if (snapshot.state === "failed") {
        throw new Error(snapshot.error?.message ?? "TransferFailed");
    }
}

async function read_ready(
    engine: Engine,
    handle: number,
    range: ReadRange
): Promise<Uint8Array<ArrayBuffer>> {
    for (;;) {
        const { data, error } = await engine.read(handle, range);
        if (error === null) {
            return data;
        }
        if (error.code !== "RangeNotReady" && error.code !== "StorageNotReady") {
            throw new Error(error.message, { cause: error });
        }
        await ensure_transfer(engine, handle);
        await delay(25);
    }
}

async function prioritize_running(
    engine: Engine,
    handle: number,
    range: PriorityRange
): Promise<void> {
    const { error } = await engine.prioritize(handle, range);
    if (error === null) {
        return;
    }
    const snapshot = await engine.snapshot(handle);
    if (
        error.code !== "TransferNotRunning" ||
        snapshot.error !== null ||
        snapshot.data.state !== "complete"
    ) {
        throw new Error(error.message, { cause: error });
    }
}

function file_stream(
    engine: Engine,
    handle: number,
    file_index: number,
    metadata: ResolvedTorrentMetadata
): ReadableStream<Uint8Array> {
    const file = metadata.files[file_index];
    if (!file) {
        throw new RangeError("InvalidFileIndex");
    }
    let offset_bytes = 0n;
    return new ReadableStream<Uint8Array>({
        async pull(controller): Promise<void> {
            if (offset_bytes === file.length_bytes) {
                controller.close();
                return;
            }
            const remaining = file.length_bytes - offset_bytes;
            const length_bytes = Number(remaining < 65_536n ? remaining : 65_536n);
            await prioritize_running(engine, handle, {
                file_index,
                length_bytes: BigInt(length_bytes),
                offset_bytes,
            });
            const bytes = await read_ready(engine, handle, {
                file_index,
                length_bytes,
                offset_bytes,
            });
            offset_bytes += BigInt(bytes.byteLength);
            controller.enqueue(bytes);
        },
        type: "bytes",
    });
}

const [magnet, output_path, file_argument = "0", transport = "tcp"] = process.argv.slice(2);
if (!(magnet && output_path)) {
    throw new Error("Usage: bun sdk/examples/stream.ts MAGNET OUTPUT_PATH [FILE_INDEX] [tcp|utp]");
}
if (transport !== "tcp" && transport !== "utp") {
    throw new RangeError("InvalidTransport");
}
const file_index = Number(file_argument);
if (!Number.isInteger(file_index) || file_index < 0) {
    throw new RangeError("InvalidFileIndex");
}
const { data: engine, error } = await create_engine();
if (error !== null) {
    console.error(error.code, error.message);
    process.exit(1);
}
try {
    const { data: handle, error: start_error } = await engine.start({
        magnet,
        output_path,
        timeout_ms: 60_000,
        transport,
    });
    if (start_error !== null) {
        throw new Error(start_error.message, { cause: start_error });
    }
    const metadata = await metadata_ready(engine, handle);
    await Bun.write(Bun.stdout, new Response(file_stream(engine, handle, file_index, metadata)));
    for (;;) {
        const { data, error: snapshot_error } = await engine.snapshot(handle);
        if (snapshot_error !== null) {
            throw new Error(snapshot_error.message, { cause: snapshot_error });
        }
        if (data.state === "complete") {
            break;
        }
        await ensure_transfer(engine, handle);
        await delay(25);
    }
} finally {
    const { error: close_error } = await engine.close();
    if (close_error !== null) {
        console.error(close_error.code, close_error.message);
        process.exitCode = 1;
    }
}
