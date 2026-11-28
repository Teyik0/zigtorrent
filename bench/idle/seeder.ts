import { createRequire } from "node:module";
import { fixture_bytes, seed_fixture } from "./fixture.ts";

type Binding = {
    open(options_json: string): object;
    command(session: object, request_json: string): string;
    poll(session: object): string;
};

const [count_text = "0", root = "", port_text = "0", watch_address = ""] = process.argv.slice(2);
const binding = createRequire(import.meta.url)(process.env.LIBTORRENT_NODE ?? "") as Binding;
const session = binding.open(
    JSON.stringify({
        bindAddress: "127.0.0.1",
        dht: false,
        listenPort: Number(port_text) || 30000 + (process.pid % 20000),
        lsd: false,
        natPmp: false,
        natUpnp: false,
        utp: false,
    })
);
for (let index = 0; index < Number(count_text); index += 1) {
    const fixture = seed_fixture(root, index, fixture_bytes());
    const id = `s${index}`;
    binding.command(
        session,
        JSON.stringify({
            id,
            op: "add",
            readOnly: watch_address !== "",
            savePath: watch_address ? `${root}/watch-${process.pid}-${index}` : fixture.directory,
            source: Buffer.from(fixture.torrent).toString("base64"),
        })
    );
    binding.command(session, JSON.stringify({ id, op: "admit" }));
    if (watch_address) {
        const [host, port] = watch_address.split(":");
        binding.command(session, JSON.stringify({ host, id, op: "connectPeer", port: Number(port) }));
    }
}
process.stdout.write("SEEDING\n");
setInterval(() => {
    binding.poll(session);
    if (!watch_address) return;
    const [host, port] = watch_address.split(":");
    for (let index = 0; index < Number(count_text); index += 1) {
        const id = `s${index}`;
        const snapshot = JSON.parse(
            binding.command(session, JSON.stringify({ id, op: "snapshotTorrent" }))
        ) as { numPeers: number };
        if (process.env.IDLE_DEBUG) process.stderr.write(`${id} peers ${snapshot.numPeers}\n`);
        if (snapshot.numPeers === 0) {
            binding.command(session, JSON.stringify({ host, id, op: "connectPeer", port: Number(port) }));
        }
    }
}, 1000);
