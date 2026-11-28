import { create_engine, type Engine } from "@zigtorrent/sdk";

async function show_metadata(engine: Engine, handle: number): Promise<void> {
    const { data: metadata, error } = await engine.metadata(handle);
    if (error !== null) {
        throw error;
    }
    if (metadata.meta_version !== 2) {
        throw new Error("UnexpectedMetadataVersion");
    }
    console.log(`${metadata.info_hash_algorithm} ${metadata.info_hash}`);
    for (const file of metadata.files) {
        console.log(`${file.path.join("/")} ${file.length_bytes} ${file.pieces_root ?? "empty"}`);
    }
}

const [torrent_path, peer_address, output_path] = process.argv.slice(2);
if (!(torrent_path && peer_address && output_path)) {
    console.error("Usage: bun sdk/examples/download_v2.ts TORRENT PEER OUTPUT_DIRECTORY");
    process.exit(1);
}
const torrent = new Uint8Array(await Bun.file(torrent_path).slice(0, 1_048_577).arrayBuffer());
const { data: engine, error } = await create_engine();
if (error !== null) {
    console.error(error.code, error.message);
    process.exit(1);
}
try {
    const { data: handle, error: start_error } = await engine.start_v2({
        output_path,
        peer_address,
        torrent,
    });
    if (start_error === null) {
        await show_metadata(engine, handle);
        for (;;) {
            const { data: snapshot, error: snapshot_error } = await engine.snapshot(handle);
            if (snapshot_error !== null) {
                console.error(snapshot_error.code, snapshot_error.message);
                process.exitCode = 1;
                break;
            }
            process.stdout.write(
                `${snapshot.state} ${snapshot.phase} ` +
                    `${snapshot.verified_bytes}/${snapshot.total_bytes}\n`
            );
            if (snapshot.state === "failed") {
                console.error(snapshot.error?.message);
                process.exitCode = 1;
                break;
            }
            if (snapshot.state === "complete") {
                break;
            }
            await new Promise<void>((resolve) => setTimeout(resolve, 50));
        }
        const { error: remove_error } = await engine.remove(handle);
        if (remove_error !== null) {
            console.error(remove_error.code, remove_error.message);
            process.exitCode = 1;
        }
    } else {
        console.error(start_error.code, start_error.message);
        process.exitCode = 1;
    }
} finally {
    const { error: close_error } = await engine.close();
    if (close_error !== null) {
        console.error(close_error.code, close_error.message);
        process.exitCode = 1;
    }
}
