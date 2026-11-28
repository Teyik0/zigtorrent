import { mkdirSync } from "node:fs";
import { join } from "node:path";
import { alert_mask, create_engine, type Engine } from "../../sdk/src/index.ts";
import { seed_fixture } from "./fixture.ts";

type Options = Readonly<{
    count: number;
    kind: "seed" | "download";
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

async function open_session(options: Options): Promise<Engine> {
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
            connections_limit: 200,
            enable_dht: options.dht,
            enable_incoming_tcp: true,
            enable_incoming_utp: true,
            enable_lsd: false,
            enable_natpmp: false,
            enable_outgoing_tcp: true,
            enable_outgoing_utp: true,
            enable_upnp: false,
        })
    );
    unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
    if (options.dht) {
        unwrap(await engine.dht_start({ listen_address: "127.0.0.1:0", bootstrap: "127.0.0.1:9" }));
    }
    return engine;
}

async function add_torrents(engine: Engine, options: Options): Promise<number[]> {
    const handles: number[] = [];
    for (let index = 0; index < options.count; index += 1) {
        const fixture = seed_fixture(options.root, index, 4 * 1024 * 1024);
        if (options.kind === "seed") {
            handles.push(
                unwrap(
                    await engine.start_seed({ source_path: fixture.directory, torrent: fixture.torrent })
                )
            );
            continue;
        }
        const output = join(options.root, `download-${process.pid}-${index}`);
        mkdirSync(output, { recursive: true });
        handles.push(
            unwrap(
                await engine.start({
                    defer_storage: true,
                    dynamic_selection: true,
                    keep_discovering: true,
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

export async function run_zigtorrent(options: Options): Promise<() => Promise<void>> {
    const engine = await open_session(options);
    const handles = await add_torrents(engine, options);
    for (const handle of handles) {
        unwrap(await engine.set_auto_managed(handle, true));
    }
    let ticking = false;
    const timer =
        options.poll_ms > 0
            ? setInterval(async () => {
                  if (ticking) return;
                  ticking = true;
                  try {
                      await engine.post_torrent_updates();
                      await engine.pop_alerts();
                  } finally {
                      ticking = false;
                  }
              }, options.poll_ms)
            : undefined;
    return async () => {
        if (timer) clearInterval(timer);
        await engine.close();
    };
}
