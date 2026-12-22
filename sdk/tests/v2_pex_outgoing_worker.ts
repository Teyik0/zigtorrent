import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { access, readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { until } from "./auto_seed_fixture.ts";
import { field } from "./dht_listener_fixture.ts";
import { engine, type Runtime } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { fixture } from "./v2_file_policy_fixture.ts";

export type Config = {
    addon: string;
    hybrid: boolean;
    path: string;
    peer: string;
    private_torrent: boolean;
    role: "origin" | "relay" | "recipient";
    runtime: Runtime;
    transport: "tcp" | "utp";
};

const [, , path] = process.argv;
assert(path);
const config = JSON.parse(await readFile(path, "utf8")) as Config;
const api = await engine(config.runtime, config.addon);
let handle = 0;
const report_path = join(config.path, `${config.role}-report.json`);

async function replace_report(): Promise<void> {
    for (let attempts = 1; ; attempts += 1) {
        try {
            await rename(`${report_path}.tmp`, report_path);
            return;
        } catch (error) {
            const { code } = error as NodeJS.ErrnoException;
            if (attempts === 200 || (code !== "EPERM" && code !== "EACCES" && code !== "EBUSY")) {
                throw error;
            }
            await delay(5);
        }
    }
}

async function report() {
    const value = unwrap(await api.snapshot(handle));
    await writeFile(
        `${report_path}.tmp`,
        JSON.stringify(value, (_key, item) => (typeof item === "bigint" ? item.toString() : item))
    );
    await replace_report();
    return value;
}

try {
    const torrent = new Uint8Array(await readFile(join(config.path, "source.torrent")));
    if (config.role === "origin") {
        handle = unwrap(
            await api.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                source_path: join(config.path, "source"),
                torrent,
                transport: config.transport,
            })
        );
    } else if (config.role === "relay") {
        unwrap(await api.set_rate_limits({ download_limit_bytes_s: 0, upload_limit_bytes_s: -1 }));
        handle = unwrap(
            await api.start_v2({
                dynamic_selection: true,
                output_path: join(config.path, "relay"),
                peer_address: config.peer,
                seed_after_download: { listen_address: "127.0.0.1:0" },
                timeout_ms: 20_000,
                torrent,
                transport: config.transport,
            })
        );
    } else {
        const info = field(Buffer.from(torrent), "info");
        assert(info);
        const hash = createHash("sha256").update(info).digest("hex");
        const options = {
            output_path: join(config.path, "recipient"),
            selected_files: [0],
            timeout_ms: 6000,
            torrent,
            transport: config.transport,
        };
        handle = unwrap(
            await (config.private_torrent
                ? api.start_v2({ ...options, peer_address: config.peer })
                : api.start({
                      ...options,
                      magnet: `magnet:?xt=urn:btmh:1220${hash}&x.pe=${config.peer}&so=0`,
                      peer_timeout_ms: 500,
                  }))
        );
    }
    if (config.role === "recipient") {
        const terminal = await until(report, (value) =>
            ["complete", "failed"].includes(value.state)
        );
        if (config.private_torrent) {
            assert.equal(terminal.state, "failed");
        } else {
            assert.equal(terminal.state, "complete", terminal.error?.message ?? "TransferFailed");
            const [expected] = fixture(config.hybrid).data;
            assert.deepEqual(await readFile(join(config.path, "recipient/a")), expected);
            assert.equal(terminal.written_bytes, BigInt(expected.length));
        }
    } else {
        const listening = await until(report, (value) => value.listening);
        assert(listening.bound_address);
        process.stdout.write(`listening: ${listening.bound_address}\n`);
        let stopped = false;
        for (const finish = Date.now() + 20_000; Date.now() < finish; ) {
            await report();
            try {
                await access(join(config.path, `${config.role}-stop`));
                stopped = true;
                break;
            } catch (error) {
                assert.equal((error as NodeJS.ErrnoException).code, "ENOENT");
            }
            await delay(25);
        }
        assert(stopped, "OutgoingPexWorkerLifetime");
        await report();
    }
} finally {
    unwrap(await api.close());
}
