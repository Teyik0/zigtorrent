import { rmSync } from "node:fs";
import { createRequire } from "node:module";
import { fixture_bytes, seed_fixture } from "./fixture.ts";

type Binding = {
    open(options_json: string): object;
    command(session: object, request_json: string): string;
    poll(session: object): string;
};

const [count_text = "0", root = "", address = ""] = process.argv.slice(2);
const [host = "127.0.0.1", port_text = "0"] = address.split(":");
const binding = createRequire(import.meta.url)(process.env.LIBTORRENT_NODE ?? "") as Binding;
const session = binding.open(
    JSON.stringify({
        bindAddress: "127.0.0.1",
        dht: false,
        lsd: false,
        natPmp: false,
        natUpnp: false,
        utp: false,
    })
);
const count = Number(count_text);
for (let index = 0; index < count; index += 1) {
    const fixture = seed_fixture(root, index, fixture_bytes());
    const id = `l${index}`;
    binding.command(
        session,
        JSON.stringify({
            id,
            op: "add",
            savePath: `${root}/leech-${process.pid}-${index}`,
            source: Buffer.from(fixture.torrent).toString("base64"),
        })
    );
    binding.command(session, JSON.stringify({ id, op: "admit" }));
    binding.command(session, JSON.stringify({ host, id, op: "connectPeer", port: Number(port_text) }));
}
process.stdout.write("LEECHING\n");
const pending = new Set(Array.from({ length: count }, (_, index) => `l${index}`));
while (pending.size > 0) {
    binding.poll(session);
    for (const id of pending) {
        const snapshot = JSON.parse(binding.command(session, JSON.stringify({ id, op: "snapshotTorrent" }))) as {
            done: boolean;
            numPeers: number;
        };
        if (snapshot.done) pending.delete(id);
        else if (snapshot.numPeers === 0) {
            binding.command(session, JSON.stringify({ host, id, op: "connectPeer", port: Number(port_text) }));
        }
    }
    await Bun.sleep(50);
}
for (let index = 0; index < count; index += 1) {
    rmSync(`${root}/leech-${process.pid}-${index}`, { force: true, recursive: true });
}
process.stdout.write("DONE\n");
process.exit(0);
