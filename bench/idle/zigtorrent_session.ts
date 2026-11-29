
import { join } from "node:path";
import type { Engine } from "../../sdk/src/index.ts";

type Sdk = typeof import("../../sdk/src/index.ts");

async function load_sdk(): Promise<Sdk> {
    const sdk_path = process.env.IDLE_SDK || new URL("../../sdk/src/index.ts", import.meta.url).pathname;
    return (await import(sdk_path)) as Sdk;
}
import { fixture_bytes, seed_fixture } from "./fixture.ts";

type Options = Readonly<{
    count: number;
    kind: "seed" | "pause" | "download" | "transfer";
    seeder_address?: string;
    root: string;
    native_path?: string;
    poll_ms: number;
    dht: boolean;
}>;

function unwrap<T>(result: { data: T; error: null } | { data: null; error: { code: string; message: string } }): T {
    if (result.error !== null) {
        throw new Error(`${result.error.code}: ${result.error.message}`);
    }
    return result.data as T;
}

let listen_port = 0;

async function open_session(options: Options): Promise<Engine> {
    const { alert_mask, create_engine } = await load_sdk();
    const engine = unwrap(
        await create_engine({
            ...(options.native_path ? { native_path: options.native_path } : {}),
            network_autostart: false,
            capacity: {
                active_transfers_max: 32,
                download_peers_max: 64,
                seed_peers_max: 128,
                transfers_max: 4096,
            },
        })
    );
    unwrap(
        await engine.apply_settings({
            alert_mask: alert_mask([
                "error",
                "status",
                "storage",
                "tracker",
                "file_progress",
                "piece_progress",
                "ip_block",
                "performance_warning",
            ]),
            allow_multiple_connections_per_ip: true,
            connections_limit: 200,
            enable_dht: options.dht,
            enable_incoming_tcp: true,
            enable_incoming_utp: true,
            enable_lsd: false,
            enable_natpmp: false,
            enable_outgoing_tcp: true,
            enable_outgoing_utp: true,
            enable_upnp: false,
            ...(process.env.IDLE_PLAINTEXT ? { out_enc_policy: "disabled", in_enc_policy: "disabled" } : {}),
        })
    );
    const listening = unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
    listen_port = Number(listening.bound_address?.split(":").pop() ?? 0);
    if (options.dht) {
        unwrap(await engine.dht_start({ listen_address: "127.0.0.1:0", bootstrap: "127.0.0.1:9" }));
    }
    return engine;
}

async function add_torrents(engine: Engine, options: Options): Promise<number[]> {
    const handles: number[] = [];
    for (let index = 0; index < options.count; index += 1) {
        const fixture = seed_fixture(options.root, index, fixture_bytes());
        if (options.kind === "seed" || options.kind === "pause") {
            handles.push(
                unwrap(
                    await engine.start_seed({ source_path: `${fixture.directory}/${fixture.name}`, torrent: fixture.torrent })
                )
            );
            continue;
        }
        const output = join(options.root, `download-${process.pid}-${index}`);

        handles.push(
            unwrap(
                await engine.start({
                    defer_storage: true,
                    dynamic_selection: true,
                    keep_discovering: true,
                    magnet: fixture.magnet,
                    output_path: output,
                    seed_after_download: {},
                    swarm: { peers_max: 64 },
                    timeout_ms: 4_294_967_295,
                    torrent: fixture.torrent,
                    transport: "auto",
                })
            )
        );
    }
    return handles;
}

async function wait_complete(engine: Engine, handles: number[], address: string): Promise<void> {
    const deadline = Date.now() + Number(process.env.IDLE_TRANSFER_TIMEOUT_MS ?? 120_000);
    for (const handle of handles) {
        while (true) {
            const snapshot = unwrap(await engine.snapshot(handle));
            if (snapshot.phase === "seeding" || snapshot.phase === "complete") break;
            if (snapshot.state === "failed") throw new Error(snapshot.error.message);
            if (snapshot.active_connections === 0) {
                await engine.connect_peer(handle, address);
            }
            if (Date.now() > deadline) {
                throw new Error(`transfer ${handle} timed out ${JSON.stringify(snapshot, (_, v) => (typeof v === "bigint" ? Number(v) : v))}`);
            }
            await Bun.sleep(Number(process.env.IDLE_WAIT_POLL_MS ?? 250));
        }
    }
}

export async function run_zigtorrent(
    options: Options
): Promise<{ close: () => Promise<void>; port: number }> {
    const engine = await open_session(options);
    const handles = await add_torrents(engine, options);
    for (const handle of handles) {
        if (options.kind === "pause") {
            unwrap(await engine.pause(handle));
            continue;
        }
        unwrap(await engine.set_auto_managed(handle, true));
        if (options.kind !== "seed") {
            await engine.admit_storage(handle);
        }
    }
    if (options.seeder_address) {
        await wait_complete(engine, handles, options.seeder_address);
    }
    let ticking = false;
    const timer =
        options.poll_ms > 0
            ? setInterval(async () => {
                  if (ticking) return;
                  ticking = true;
                  try {
                      await engine.post_torrent_updates();
                      const popped = await engine.pop_alerts();
                      if (process.env.IDLE_DEBUG && popped.data) {
                          for (const alert of popped.data.alerts) {
                              process.stderr.write(`alert ${JSON.stringify(alert, (_, v) => (typeof v === "bigint" ? Number(v) : v)).slice(0, 300)}\n`);
                          }
                      }
                  } finally {
                      ticking = false;
                  }
              }, options.poll_ms)
            : undefined;
    const close = async () => {
        if (timer) clearInterval(timer);
        await engine.close();
    };
    return { close, port: listen_port };
}
