import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { until } from "./auto_seed_fixture.ts";
import type { Runtime } from "./metadata_persistence_fixture.ts";
import { fixture } from "./v2_file_policy_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { contents } from "./v2_pex_fixture.ts";
import type { Config } from "./v2_pex_outgoing_worker.ts";
import { private_fixture } from "./v2_pex_peer.ts";
import { Process } from "./v2_utp_fixture.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const chosen = process.argv.find((value) => value.startsWith("--case="))?.slice(7) ?? "all";
const output = process.argv.find((value) => value.startsWith("--output="))?.slice(9);
type Case = Pick<Config, "transport" | "hybrid" | "private_torrent">;
type Report = {
    connections_accepted: number;
    state: string;
    uploaded_bytes: string;
    verified_bytes: string;
    written_bytes: string;
};

function label(value: Case): string {
    return `${value.transport}/${value.hybrid ? "hybrid" : "v2"}/${value.private_torrent ? "private" : "public"}`;
}

async function report(path: string, role: Config["role"]): Promise<Report> {
    return JSON.parse(await readFile(join(path, `${role}-report.json`), "utf8")) as Report;
}

async function worker(config: Config): Promise<Process> {
    const path = join(config.path, `${config.role}-config.json`);
    await writeFile(path, JSON.stringify(config));
    return new Process(process.execPath, [
        fileURLToPath(new URL("./v2_pex_outgoing_worker.ts", import.meta.url)),
        path,
    ]);
}

async function scenario(runtime: Runtime, options: Case, path: string): Promise<void> {
    await mkdir(path, { recursive: true });
    const value = fixture(options.hybrid);
    await contents(join(path, "source"), value);
    await writeFile(
        join(path, "source.torrent"),
        options.private_torrent ? private_fixture(options.hybrid) : value.torrent
    );
    const config = { ...options, addon, path, runtime };
    const peers: Process[] = [];
    try {
        const origin = await worker({ ...config, peer: "", role: "origin" });
        peers.push(origin);
        const origin_address = await origin.address();
        const relay = await worker({ ...config, peer: origin_address, role: "relay" });
        peers.push(relay);
        const relay_address = await relay.address();
        await until(
            async () => await report(path, "origin"),
            (s) => s.connections_accepted === 1
        );
        const recipient = await worker({ ...config, peer: relay_address, role: "recipient" });
        peers.push(recipient);
        assert.equal(await bounded(recipient.closed, 10_000), 0, recipient.errors);
        await writeFile(join(path, "relay-stop"), "stop");
        assert.equal(await bounded(relay.closed, 3000), 0, relay.errors);
        await writeFile(join(path, "origin-stop"), "stop");
        assert.equal(await bounded(origin.closed, 3000), 0, origin.errors);
        const source = await report(path, "origin");
        const forwarded = await report(path, "relay");
        const downloaded = await report(path, "recipient");
        assert.equal(source.connections_accepted, options.private_torrent ? 1 : 2);
        assert.equal(forwarded.state, "running");
        assert.equal(forwarded.written_bytes, "0");
        assert.equal(forwarded.verified_bytes, "0");
        assert.equal(forwarded.uploaded_bytes, "0");
        assert.equal(downloaded.state, options.private_torrent ? "failed" : "complete");
        process.stdout.write(
            `SDK outgoing v2 PEX ${runtime} ${label(options)}: ${JSON.stringify({
                origin_connections: source.connections_accepted,
                recipient_bytes: downloaded.written_bytes,
                recipient_state: downloaded.state,
                relay_bytes: forwarded.written_bytes,
                relay_uploaded: forwarded.uploaded_bytes,
            })}\n`
        );
    } catch (error) {
        const errors = peers.map((peer) => peer.errors.slice(0, 2000)).join("\n");
        process.stderr.write(`OutgoingPexFailure ${label(options)}\n${errors}\n`);
        throw error;
    } finally {
        for (const [index, peer] of peers.entries()) {
            await writeFile(join(path, `peer-${index}.stdout.log`), peer.output);
            await writeFile(join(path, `peer-${index}.stderr.log`), peer.errors);
            await peer.stop();
        }
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const directory = output ? resolve(output) : await mkdtemp(join(tmpdir(), "zt-outgoing-v2-pex-"));
let count = 0;
try {
    for (const transport of ["tcp", "utp"] as const) {
        for (const hybrid of [false, true]) {
            for (const private_torrent of [false, true]) {
                const options = { hybrid, private_torrent, transport };
                if (chosen === "all" || chosen === label(options)) {
                    await scenario(runtime, options, join(directory, String(count++)));
                }
            }
        }
    }
    assert(count > 0);
} finally {
    if (!output) {
        await rm(directory, { force: true, recursive: true });
    }
}
process.stdout.write(`SDK outgoing v2 PEX ${runtime}: ${count} cases passed\n`);
