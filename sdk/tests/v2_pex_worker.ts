import assert from "node:assert/strict";
import { access, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { until } from "./auto_seed_fixture.ts";
import { engine } from "./metadata_persistence_fixture.ts";
import { Probe } from "./partial_seed_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { fixture } from "./v2_file_policy_fixture.ts";
import { type Config, type Report, topic } from "./v2_pex_fixture.ts";

async function run(config: Config): Promise<void> {
    const api = await engine(config.runtime, config.addon);
    let handle: number | undefined;
    let report: Report | undefined;
    const positive = config.mode === "valid" || config.mode === "remap" || config.mode === "direct";
    try {
        const value = fixture(config.hybrid);
        const torrent = new Uint8Array(await readFile(config.torrent));
        const options = {
            dynamic_selection: true,
            output_path: config.output,
            resume_existing: config.repair,
            seed_after_download: { listen_address: "127.0.0.1:0" },
            timeout_ms: 5000,
            transport: config.transport,
        };
        const direct = config.direct === undefined ? "" : `&x.pe=${config.direct}`;
        handle = unwrap(
            await (config.mode === "private"
                ? api.start_v2({
                      ...options,
                      peer_address: config.relay,
                      selected_files: [0],
                      torrent,
                  })
                : api.start({
                      ...options,
                      magnet: `${topic(value, config.route)}&x.pe=${config.relay}${direct}&so=0`,
                      torrent,
                  }))
        );
        const snapshot = await until(
            async () => unwrap(await api.snapshot(handle ?? 0)),
            (state) => {
                if (positive) {
                    assert.notEqual(state.state, "failed", state.error?.message ?? "PexFailed");
                }
                return state.state === (positive ? "complete" : "failed");
            }
        );
        if (positive) {
            assert.deepEqual(await readFile(join(config.output, "a")), value.data[0]);
            await assert.rejects(access(join(config.output, "nested/c")), { code: "ENOENT" });
            const bytes = unwrap(
                await api.read(handle, { file_index: 0, length_bytes: 257, offset_bytes: 0n })
            );
            assert.deepEqual(Buffer.from(bytes), value.data[0].subarray(0, 257));
            assert.equal(snapshot.written_bytes, config.repair ? 131_073n : 262_145n);
            assert.equal(unwrap(await api.availability(handle)).piece_bits[0], 0xe0);
        }
        let listener_verified = false;
        if (positive && config.transport === "tcp") {
            assert(snapshot.bound_address);
            const probe = await Probe.connect(
                snapshot.bound_address,
                value.hash.subarray(0, 20),
                0xe0
            );
            try {
                await probe.block(0, value.data[0]);
                listener_verified = true;
            } finally {
                await probe.close();
            }
        }
        report = {
            bound_address: snapshot.bound_address,
            error: snapshot.error?.code ?? null,
            listener_verified,
            state: snapshot.state,
            written: snapshot.written_bytes.toString(),
        };
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await api.remove(handle));
            }
        } finally {
            unwrap(await api.close());
        }
    }
    assert(report);
    await writeFile(config.report, JSON.stringify(report));
}

const [, , path] = process.argv;
assert(path);
await run(JSON.parse(await readFile(path, "utf8")) as Config);
