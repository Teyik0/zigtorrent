import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import {
    access,
    cp,
    mkdir,
    mkdtemp,
    open,
    readFile,
    rm,
    truncate,
    writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { engine, type Runtime } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { type Fixture, fixture, Source } from "./v2_file_policy_fixture.ts";
import {
    type Config,
    child,
    namespace,
    topic,
    validate_export,
} from "./v2_metadata_persistence_fixture.ts";
import { DataPeer, Discovery } from "./v2_metadata_persistence_peer.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../native/zigtorrent.node", import.meta.url))
);
const chosen = process.argv.find((value) => value.startsWith("--case="))?.slice(7) ?? "all";

async function admission(runtime: Runtime): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-persistence-admission-"));
    const api = await engine(runtime, addon);
    let handle: number | undefined;
    try {
        const value = fixture(false);
        handle = unwrap(
            await api.start({
                dynamic_selection: true,
                magnet: `${topic(value, "btmh")}&so=2`,
                output_path: join(directory, "output"),
                torrent: value.torrent,
            })
        );
        assert(handle > 0);
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await api.remove(handle));
            }
        } finally {
            unwrap(await api.close());
            await rm(directory, { force: true, recursive: true });
        }
    }
}

async function produce(config: Config, directory: string): Promise<void> {
    await mkdir(directory, { recursive: true });
    const api = await engine(config.runtime, addon);
    const source = new Source(config.hybrid, config.transport);
    try {
        await source.listen(api);
        source.allow([0, 1, 2, 3, 4, 5]);
        config.magnet = `${source.magnet(config.route)}${config.dynamic ? "&so=0" : ""}`;
        const report = await child(config, join(directory, "produce-config.json"));
        assert.notEqual(report.pid, process.pid);
        assert.equal(report.bitmap, config.dynamic ? 0xe0 : 0xfc);
        assert(source.watch.metadata_requests > 0);
        assert(source.watch.layer_requests > 0);
        source.healthy();
    } finally {
        try {
            await source.close();
        } finally {
            unwrap(await api.close());
        }
    }
    validate_export(await readFile(config.torrent), config);
}

async function offline(config: Config, directory: string): Promise<Config> {
    await produce(config, directory);
    const prior = JSON.parse(await readFile(config.report, "utf8")) as { pid: number };
    const selected = config.dynamic ? "&so=0" : "";
    const report = await child(
        {
            ...config,
            incoming: true,
            magnet: `${topic(fixture(config.hybrid), config.route)}${selected}`,
            phase: "offline",
            report: join(directory, "offline.json"),
        },
        join(directory, "offline-config.json")
    );
    assert.notEqual(report.pid, prior.pid);
    assert.notEqual(report.pid, process.pid);
    assert.equal(report.written, "0");
    return config;
}

async function damage(path: string): Promise<void> {
    const file = await open(join(path, "a"), "r+");
    try {
        const byte = Buffer.alloc(1);
        await file.read(byte, 0, 1, 0);
        byte[0] = ((byte[0] ?? 0) + 1) % 256;
        await file.write(byte, 0, 1, 0);
    } finally {
        await file.close();
    }
    await truncate(join(path, "a"), 131_073);
}

type HostileCase = { code: string; magnet: string; torrent: Buffer; dht: boolean };

function hostile_cases(value: Fixture): HostileCase[] {
    const private_info = Buffer.concat([value.info.subarray(0, -1), Buffer.from("7:privatei1ee")]);
    const private_hash = createHash("sha256").update(private_info).digest("hex");
    const offset = value.torrent.indexOf(value.info);
    const private_torrent = Buffer.concat([
        value.torrent.subarray(0, offset),
        private_info,
        value.torrent.subarray(offset + value.info.length),
    ]);
    const corrupt_layer = Buffer.from(value.torrent);
    const layer_offset = corrupt_layer.indexOf(value.trees[0].nodes.subarray(4 * 32, 7 * 32));
    assert(layer_offset > 0);
    corrupt_layer[layer_offset] = ((corrupt_layer[layer_offset] ?? 0) + 1) % 256;
    const entry = Buffer.concat([
        Buffer.from("32:"),
        value.trees[0].root,
        Buffer.from("96:"),
        value.trees[0].nodes.subarray(4 * 32, 7 * 32),
    ]);
    const entry_offset = value.torrent.indexOf(entry);
    assert(entry_offset > 0);
    const missing_layer = Buffer.concat([
        value.torrent.subarray(0, entry_offset),
        value.torrent.subarray(entry_offset + entry.length),
    ]);
    const cases: HostileCase[] = [
        {
            code: "InfoHashMismatch",
            dht: true,
            magnet: topic(value, "btmh").replace(value.hash.toString("hex"), "00".repeat(32)),
            torrent: value.torrent,
        },
        {
            code: "MerkleRootMismatch",
            dht: true,
            magnet: topic(value, "btmh"),
            torrent: corrupt_layer,
        },
        {
            code: "MissingPieceLayer",
            dht: true,
            magnet: topic(value, "btmh"),
            torrent: missing_layer,
        },
        {
            code: "PrivateTorrentDhtForbidden",
            dht: true,
            magnet: `magnet:?xt=urn:btmh:1220${private_hash}`,
            torrent: private_torrent,
        },
        {
            code: "PrivateTorrentUnsupported",
            dht: false,
            magnet: `magnet:?xt=urn:btmh:1220${private_hash}`,
            torrent: private_torrent,
        },
    ];
    if (value.hybrid) {
        cases.push({
            code: "InfoHashMismatch",
            dht: true,
            magnet: topic(value, "dual").replace(value.hash_v1.toString("hex"), "00".repeat(20)),
            torrent: value.torrent,
        });
    }
    return cases;
}

async function hostile(runtime: Runtime, peer: DataPeer, discovery: Discovery, directory: string) {
    const api = await engine(runtime, addon);
    const before = { connections: peer.connections, packets: discovery.packets };
    const routes = `&x.pe=${peer.address}&tr=${encodeURIComponent(discovery.url)}`;
    try {
        for (const [index, value] of hostile_cases(peer.value).entries()) {
            const output_path = join(directory, `hostile-${index}`);
            const result = await api.start({
                dht_bootstrap: value.dht ? discovery.address : undefined,
                magnet: `${value.magnet}${routes}`,
                output_path,
                torrent: value.torrent,
            });
            assert.equal(result.error?.code, value.code);
            await assert.rejects(access(output_path), { code: "ENOENT" });
            assert.equal(peer.connections, before.connections);
            assert.equal(discovery.packets, before.packets);
        }
    } finally {
        unwrap(await api.close());
    }
}

async function recovered(
    base: Config,
    directory: string,
    mode: "tracker" | "dht",
    activate: boolean
) {
    await mkdir(directory, { recursive: true });
    const value = fixture(base.hybrid);
    const peer = new DataPeer(value);
    try {
        await peer.listen();
        const primary = namespace(value, base.route);
        const other = primary.equals(value.hash_v1) ? value.hash.subarray(0, 20) : value.hash_v1;
        const mirror = base.hybrid ? other : undefined;
        const source = new Discovery(mode, primary, peer.address, mirror);
        try {
            await source.listen();
            await hostile(base.runtime, peer, source, directory);
            const output = join(directory, "download");
            await cp(base.output, output, { recursive: true });
            if (!activate) {
                await damage(output);
            }
            const mapped_index = base.hybrid && base.route !== "btmh" ? 2 : 1;
            const selected = base.dynamic ? `&so=${activate ? mapped_index : 0}` : "";
            const magnet = `${topic(value, base.route)}${selected}`;
            const report = await child(
                {
                    ...base,
                    dht_bootstrap: mode === "dht" ? source.address : undefined,
                    incoming: false,
                    magnet:
                        mode === "tracker"
                            ? `${magnet}&tr=${encodeURIComponent(source.url)}`
                            : magnet,
                    output,
                    phase: activate ? "activate" : "repair",
                    report: join(directory, "recovered.json"),
                    tracker: mode === "tracker" ? source.url : undefined,
                },
                join(directory, "recovered-config.json")
            );
            assert.equal(report.written, "262145");
            assert(source.queries > 0);
            assert(peer.connections > 0);
            assert.equal(peer.extensions, 0);
            assert.deepEqual(
                new Set(peer.requests.map((request) => request.piece)),
                new Set(activate ? [3, 4, 5] : [0, 1, 2])
            );
            assert.equal(
                peer.requests.reduce((sum, request) => sum + request.length, 0),
                262_145
            );
            assert.equal(peer.proofs, 0);
            source.healthy();
            peer.healthy();
        } finally {
            await source.close();
        }
    } finally {
        await peer.close();
    }
}

function configuration(
    runtime: Runtime,
    directory: string,
    hybrid: boolean,
    route: Config["route"],
    transport: Config["transport"],
    dynamic: boolean
): Config {
    return {
        addon,
        dynamic,
        hybrid,
        magnet: "",
        output: join(directory, "download"),
        phase: "produce",
        report: join(directory, "produce.json"),
        route,
        runtime,
        torrent: join(directory, "saved.torrent"),
        transport,
    };
}

type Scenario = Pick<Config, "hybrid" | "route" | "transport" | "dynamic">;

function label(value: Scenario): string {
    const format = value.hybrid ? "hybrid" : "v2";
    return `${value.transport}/${format}/${value.route}/${value.dynamic ? "dynamic" : "static"}`;
}

function matches(value: Scenario): boolean {
    if (chosen === "all" || chosen === label(value) || chosen === value.transport) {
        return true;
    }
    return (
        chosen === "repair" &&
        value.transport === "tcp" &&
        value.route === (value.hybrid ? "btih" : "btmh")
    );
}

function scenarios(): Scenario[] {
    const formats = [
        { hybrid: false, route: "btmh" },
        { hybrid: true, route: "btmh" },
        { hybrid: true, route: "btih" },
        { hybrid: true, route: "dual" },
    ] as const;
    return (["tcp", "utp"] as const)
        .flatMap((transport) =>
            formats.flatMap((format) =>
                [false, true].map((dynamic) => ({ ...format, dynamic, transport }))
            )
        )
        .filter(matches);
}

async function recoveries(config: Config, path: string): Promise<number> {
    if (
        (chosen !== "all" && chosen !== "repair") ||
        config.transport !== "tcp" ||
        config.route !== (config.hybrid ? "btih" : "btmh")
    ) {
        return 0;
    }
    const mode = config.dynamic ? "dht" : "tracker";
    await recovered(config, join(path, "repair"), mode, false);
    if (config.dynamic) {
        await recovered(config, join(path, "activate"), mode, true);
    }
    process.stdout.write(
        `SDK v2 metadata persistence ${config.runtime} ${label(config)}/${mode}/repair: passed\n`
    );
    return config.dynamic ? 2 : 1;
}

async function standalone_matrix(runtime: Runtime, directory: string): Promise<number> {
    let count = 0;
    for (const transport of ["tcp", "utp"] as const) {
        for (const hybrid of [false, true]) {
            const path = join(directory, `standalone-${transport}-${hybrid}`);
            const config = configuration(
                runtime,
                path,
                hybrid,
                hybrid ? "btih" : "btmh",
                transport,
                false
            );
            config.phase = "standalone";
            const value = fixture(hybrid);
            await mkdir(join(config.output, "nested"), { recursive: true });
            for (const [index, name] of ["a", "nested/c", "nested/empty"].entries()) {
                await writeFile(join(config.output, name), value.data[index] ?? Buffer.alloc(0));
            }
            await writeFile(config.torrent, value.torrent);
            const report = await child(config, join(path, "standalone-config.json"));
            assert.notEqual(report.pid, process.pid);
            count += 1;
            process.stdout.write(
                `SDK v2 metadata persistence ${runtime} ${transport}/${hybrid ? "hybrid" : "v2"}/standalone: passed\n`
            );
        }
    }
    return count;
}

async function matrix(runtime: Runtime, directory: string): Promise<number> {
    let count =
        chosen === "all" || chosen === "standalone"
            ? await standalone_matrix(runtime, directory)
            : 0;
    for (const value of scenarios()) {
        const path = join(directory, String(count));
        const config = configuration(
            runtime,
            path,
            value.hybrid,
            value.route,
            value.transport,
            value.dynamic
        );
        await offline(config, path);
        count += 1;
        process.stdout.write(`SDK v2 metadata persistence ${runtime} ${label(value)}: passed\n`);
        count += await recoveries(config, path);
    }
    assert(count > 0, `UnknownCase:${chosen}`);
    return count;
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    await admission(runtime);
    if (process.argv.includes("--admission-only")) {
        process.stdout.write(`SDK v2 metadata persistence ${runtime}: admission passed\n`);
        return;
    }
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-persistence-"));
    try {
        const count = await matrix(runtime, directory);
        process.stdout.write(`SDK v2 metadata persistence ${runtime}: ${count} cases passed\n`);
    } finally {
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
