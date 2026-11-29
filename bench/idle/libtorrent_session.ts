import { createRequire } from "node:module";
import { fixture_bytes, seed_fixture } from "./fixture.ts";

type Binding = {
    open(options_json: string): object;
    command(session: object, request_json: string): string;
    poll(session: object): string;
    close(session: object): Promise<void>;
};

type Options = Readonly<{
    count: number;
    kind: "seed" | "pause" | "download" | "transfer";
    seeder_address?: string;
    root: string;
    binding_path: string;
    poll_ms: number;
    dht: boolean;
}>;

export async function run_libtorrent(
    options: Options
): Promise<{ close: () => Promise<void>; port: number }> {
    const binding = createRequire(import.meta.url)(options.binding_path) as Binding;
    const session = binding.open(
        JSON.stringify({
            bindAddress: "127.0.0.1",
            dht: options.dht,
            dhtBootstrapNodes: "127.0.0.1:9",
            lsd: false,
            maxConnections: 200,
            natPmp: false,
            natUpnp: false,
            utp: true,
        })
    );
    for (let index = 0; index < options.count; index += 1) {
        const fixture = seed_fixture(options.root, index, fixture_bytes());
        const id = `t${index}`;
        const save_path =
            options.kind === "seed" || options.kind === "pause"
                ? fixture.directory
                : `${options.root}/download-${process.pid}-${index}`;
        binding.command(
            session,
            JSON.stringify({
                id,
                op: "add",
                savePath: save_path,
                source: Buffer.from(fixture.torrent).toString("base64"),
            })
        );
        binding.command(session, JSON.stringify({ id, op: "admit" }));
        if (options.kind === "pause") binding.command(session, JSON.stringify({ id, op: "pause" }));
        if (options.seeder_address) {
            const [host, port] = options.seeder_address.split(":");
            binding.command(session, JSON.stringify({ host, id, op: "connectPeer", port: Number(port) }));
        }
    }
    if (options.seeder_address) {
        const deadline = Date.now() + 300_000;
        for (let index = 0; index < options.count; index += 1) {
            while (true) {
                binding.poll(session);
                const snapshot = JSON.parse(
                    binding.command(session, JSON.stringify({ id: `t${index}`, op: "snapshotTorrent" }))
                ) as { done: boolean };
                if (snapshot.done) break;
                if (Date.now() > deadline) throw new Error(`transfer t${index} timed out`);
                await Bun.sleep(Number(process.env.IDLE_WAIT_POLL_MS ?? 100));
            }
        }
    }
    const timer =
        options.poll_ms > 0
            ? setInterval(() => {
                  binding.poll(session);
                  binding.command(session, JSON.stringify({ op: "snapshot" }));
              }, options.poll_ms)
            : undefined;
    const snapshot = JSON.parse(binding.command(session, JSON.stringify({ op: "snapshot" }))) as {
        localPort: number;
    };
    const close = async () => {
        if (timer) clearInterval(timer);
        await binding.close(session);
    };
    return { close, port: snapshot.localPort };
}
