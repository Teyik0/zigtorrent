import { setTimeout as delay } from "node:timers/promises";
import { create_engine, type Engine } from "@zigtorrent/sdk";

async function serve_until_stopped(
    engine: Engine,
    handle: number,
    stopped: () => boolean
): Promise<void> {
    let announced = false;
    while (!stopped()) {
        const { data: snapshot, error } = await engine.snapshot(handle);
        if (error !== null) {
            console.error(error.code, error.message);
            process.exitCode = 1;
            return;
        }
        if (snapshot.listening && !announced) {
            process.stdout.write(`listening: ${snapshot.bound_address}\n`);
            announced = true;
        }
        if (snapshot.state === "failed") {
            console.error(snapshot.error?.message);
            process.exitCode = 1;
            return;
        }
        if (snapshot.state === "complete") {
            return;
        }
        await delay(50);
    }
}

async function main(): Promise<void> {
    const [torrent_path, source_path, listen_address = "127.0.0.1:0", transport = "tcp"] =
        process.argv.slice(2);
    if (!(torrent_path && source_path)) {
        console.error("Usage: bun sdk/examples/seed.ts TORRENT SOURCE_PATH [ADDRESS] [tcp|utp]");
        process.exitCode = 1;
        return;
    }
    if (transport !== "tcp" && transport !== "utp") {
        throw new RangeError("InvalidTransport");
    }
    const bytes = await Bun.file(torrent_path).slice(0, 1_048_577).arrayBuffer();
    const { data: engine, error } = await create_engine();
    if (error !== null) {
        console.error(error.code, error.message);
        process.exitCode = 1;
        return;
    }
    let stopped = false;
    const stop = (): void => {
        stopped = true;
    };
    process.on("SIGINT", stop);
    process.on("SIGTERM", stop);
    try {
        const { data: handle, error: start_error } = await engine.start_seed({
            listen_address,
            source_path,
            torrent: new Uint8Array(bytes),
            transport,
        });
        if (start_error !== null) {
            console.error(start_error.code, start_error.message);
            process.exitCode = 1;
            return;
        }
        await serve_until_stopped(engine, handle, () => stopped);
    } finally {
        const { error: close_error } = await engine.close();
        process.off("SIGINT", stop);
        process.off("SIGTERM", stop);
        if (close_error !== null) {
            console.error(close_error.code, close_error.message);
            process.exitCode = 1;
        }
    }
}

try {
    await main();
} catch (error) {
    console.error(error);
    process.exitCode = 1;
}
