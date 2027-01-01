import { readFile } from "node:fs/promises";
import { createInterface } from "node:readline";

const [sdk_path, native_path, torrent_path, magnet, output_path] = process.argv.slice(2);
const { create_engine } = await import(sdk_path);

function unwrap<T>(result: { data: T; error: unknown }): T {
    if (result.error) throw new Error(JSON.stringify(result.error));
    return result.data;
}

const engine = unwrap(await create_engine({ native_path }));
unwrap(
    await engine.apply_settings({
        allow_multiple_connections_per_ip: true,
        out_enc_policy: "disabled",
    })
);
const listener = unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
const torrent = new Uint8Array(await readFile(torrent_path));
const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
console.log(JSON.stringify({ address: listener.bound_address }));

const peers = String((await lines.next()).value).split(" ");
const handle = unwrap(
    await engine.start({
        dynamic_selection: true,
        keep_discovering: true,
        magnet,
        output_path,
        seed_after_download: {},
        timeout_ms: 600_000,
        torrent,
    })
);
for (const peer of peers) unwrap(await engine.connect_peer(handle, peer));
const received = new Map<string, number>();
while (true) {
    const snapshot = unwrap(await engine.snapshot(handle));
    if (snapshot.error) throw new Error(JSON.stringify(snapshot.error));
    for (const peer of unwrap(await engine.peer_info(handle))) {
        const key = `${peer.endpoint?.address}:${peer.endpoint?.port}`;
        received.set(key, Math.max(received.get(key) ?? 0, Number(peer.downloaded_bytes)));
    }
    if (Math.random() < .05) console.error(JSON.stringify(unwrap(await engine.peer_info(handle)), (_, v) => typeof v === "bigint" ? Number(v) : v));
    if (snapshot.total_bytes > 0n && snapshot.verified_bytes === snapshot.total_bytes) break;
    await Bun.sleep(50);
}
console.log(JSON.stringify({ received: Object.fromEntries(received) }));
await lines.next();
await engine.close();
process.exit(0);
