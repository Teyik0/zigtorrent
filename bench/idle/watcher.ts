import { fixture_bytes, seed_fixture } from "./fixture.ts";

const [count_text = "0", root = "", address = ""] = process.argv.slice(2);
const [host = "127.0.0.1", port_text = "0"] = address.split(":");
const sockets: unknown[] = [];

function handshake(info_hash_hex: string, index: number): Uint8Array {
    const bytes = new Uint8Array(68);
    bytes[0] = 19;
    bytes.set(new TextEncoder().encode("BitTorrent protocol"), 1);
    bytes.set(Buffer.from(info_hash_hex, "hex"), 28);
    const peer_id = `-IW0001-${String(process.pid).padStart(6, "0")}${String(index).padStart(6, "0")}`;
    bytes.set(new TextEncoder().encode(peer_id.slice(0, 20)), 48);
    return bytes;
}

await Bun.sleep(Number(process.env.IDLE_WATCH_DELAY_MS ?? 3000));
for (let index = 0; index < Number(count_text); index += 1) {
    const fixture = seed_fixture(root, index, fixture_bytes());
    const info_hash = /btih:([0-9a-f]{40})/u.exec(fixture.magnet)?.[1] ?? "";
    const socket = await Bun.connect({
        hostname: host,
        port: Number(port_text),
        socket: {
            data(_s, d) { if (process.env.IDLE_DEBUG) process.stderr.write(`data ${d.length} ${Buffer.from(d).subarray(0, 80).toString("hex")}\n`); },
            close() {
                process.stderr.write(`t=${performance.now() | 0} `);
                process.stderr.write(`watcher ${index} closed\n`);
            },
            error() {},
        },
    });
    socket.write(handshake(info_hash, index));
    if (process.env.IDLE_WATCH_NI === "1") socket.write(new Uint8Array([0, 0, 0, 1, 3]));
    sockets.push(socket);
}
process.stdout.write("SEEDING\n");
setInterval(() => {
    for (const socket of sockets) (socket as { write(bytes: Uint8Array): void }).write(new Uint8Array(4));
}, 15_000);
