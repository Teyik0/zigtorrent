import assert from "node:assert/strict";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Runtime } from "./metadata_persistence_fixture.ts";
import { fixture } from "./v2_file_policy_fixture.ts";
import { type Config, child, Provider, prepare, private_hash } from "./v2_pex_fixture.ts";
import { private_fixture, Relay } from "./v2_pex_peer.ts";
import { Process } from "./v2_utp_fixture.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../native/zigtorrent.node", import.meta.url))
);
const bridge_path = process.argv.find((value) => value.startsWith("--bridge="))?.slice(9);
const chosen = process.argv.find((value) => value.startsWith("--case="))?.slice(7) ?? "all";

type Case = Pick<Config, "hybrid" | "route" | "transport" | "mode" | "repair">;

function label(value: Case): string {
    const format = value.hybrid ? "hybrid" : "v2";
    const phase = value.repair ? "repair" : "fresh";
    return `${value.transport}/${format}/${value.route}/${phase}/${value.mode}`;
}

async function trace_failure(config: Config, relay: Relay | undefined, provider: Provider) {
    const provider_connections = await provider.connection_count().catch(() => -1);
    process.stderr.write(
        `V2PexRelay:${JSON.stringify({
            advertised: relay?.local_id,
            case: label(config),
            direct_configured: config.direct !== undefined,
            outgoing: relay?.outgoing,
            pex_flags: relay?.advertised_flags,
            provider_connections,
            relay_connections: relay?.connections,
            requests: provider.tcp.requests,
            reserved: relay?.supports_extensions,
        })}\n`
    );
}

async function scenario(runtime: Runtime, value: Case, directory: string): Promise<void> {
    await mkdir(directory, { recursive: true });
    const config: Config = {
        ...value,
        addon,
        output: join(directory, "download"),
        relay: "",
        report: join(directory, "report.json"),
        runtime,
        torrent: join(directory, "source.torrent"),
    };
    const data = fixture(value.hybrid);
    const torrent = value.mode === "private" ? private_fixture(value.hybrid) : data.torrent;
    const provider = new Provider(config, data);
    let relay: Relay | undefined;
    let bridge: Process | undefined;
    const positive = value.mode === "valid" || value.mode === "remap" || value.mode === "direct";
    try {
        await provider.listen(directory);
        if (value.mode === "direct") {
            config.direct = provider.address;
        }
        assert.equal(Object.hasOwn(config, "direct"), value.mode === "direct");
        const hash =
            value.mode === "private" ? private_hash(torrent, data.info) : data.hash.subarray(0, 20);
        relay = new Relay(hash, provider.address, value.mode, value.transport);
        await relay.listen();
        config.relay = relay.address;
        if (value.transport === "utp") {
            assert(bridge_path, "MissingBridge");
            bridge = new Process(resolve(bridge_path), [relay.address]);
            config.relay = await bridge.address();
        }
        await writeFile(config.torrent, torrent);
        await prepare(config, data);
        const report = await child(config, join(directory, "config.json"));
        relay.healthy();
        assert(relay.retired);
        assert.equal(relay.connections, 1);
        relay.published_only_provider();
        assert.equal(relay.local_id, value.mode === "private" ? 0 : 2);
        if (value.mode !== "private" && value.transport === "tcp") {
            assert(relay.listen_port !== null);
            assert(relay.listen_port > 0 && relay.listen_port <= 65_535);
            if (positive) {
                const port = Number(report.bound_address?.split(":").at(-1));
                assert(port > 0 && port <= 65_535, "MissingBoundTcpListener");
                assert.equal(relay.listen_port, port, "IncorrectAdvertisedTcpListenPort");
            }
        } else {
            assert.equal(relay.listen_port, null, "UnexpectedTcpListenPort");
        }
        assert.equal(report.listener_verified, positive && value.transport === "tcp");
        if (value.mode === "direct") {
            assert.equal(relay.advertised_flags, 0);
        }
        assert.equal(relay.data_requests, 0, "RelayMustNotProvideData");
        assert.equal(report.state, positive ? "complete" : "failed");
        await provider.verify(positive);
    } catch (error) {
        await trace_failure(config, relay, provider);
        throw error;
    } finally {
        try {
            await bridge?.stop();
        } finally {
            try {
                await relay?.close();
            } finally {
                await provider.close();
            }
        }
    }
}

function cases(): Case[] {
    const formats = [
        { hybrid: false, route: "btmh" },
        { hybrid: true, route: "btmh" },
        { hybrid: true, route: "btih" },
        { hybrid: true, route: "dual" },
    ] as const;
    const result: Case[] = (["tcp", "utp"] as const).flatMap((transport) =>
        formats.flatMap((format) =>
            [false, true].map((repair) => ({
                ...format,
                mode: "valid" as const,
                repair,
                transport,
            }))
        )
    );
    for (const transport of ["tcp", "utp"] as const) {
        for (const mode of ["remap", "wrong_id", "zero", "private"] as const) {
            result.push({ hybrid: false, mode, repair: false, route: "btmh", transport });
        }
        result.push({ hybrid: true, mode: "private", repair: false, route: "btih", transport });
    }
    for (const repair of [false, true]) {
        result.push({ hybrid: false, mode: "direct", repair, route: "btmh", transport: "utp" });
    }
    return result.filter(
        (value) => chosen === "all" || chosen === value.transport || chosen === label(value)
    );
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-pex-"));
    let count = 0;
    try {
        for (const value of cases()) {
            await scenario(runtime, value, join(directory, String(count++)));
            process.stdout.write(`SDK v2 PEX ${runtime} ${label(value)}: passed\n`);
        }
        assert(count > 0, `UnknownCase:${chosen}`);
    } finally {
        await rm(directory, { force: true, recursive: true });
    }
    process.stdout.write(`SDK v2 PEX ${runtime}: ${count} cases passed\n`);
}

await main();
