import { create_engine } from "../../sdk/src/index";
import { createHash } from "node:crypto";
import {
    mkdtempSync, mkdirSync, rmSync, writeFileSync, openSync, readSync, writeSync, closeSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { resolve, join } from "node:path";

const [binary_arg, report_arg, size_arg] = process.argv.slice(2);
if (!binary_arg || !report_arg) {
    throw new Error("Usage: bun bench/handoff/run.ts ZIG_BINARY REPORT_JSON [SIZE_MIB]");
}
const rounds = Number(process.env.BENCH_ROUNDS ?? 5);
if (!Number.isInteger(rounds) || rounds < 1 || rounds > 20) throw new Error("Invalid rounds");
const size_mib = Number(size_arg ?? 256);
if (!Number.isInteger(size_mib) || size_mib < 16 || size_mib > 1024) {
    throw new Error("Invalid SIZE_MIB");
}
const binary = resolve(binary_arg);
const report_path = resolve(report_arg);
const workspace = mkdtempSync(join(tmpdir(), "zigtorrent-handoff-"));
const bytes_len = size_mib * 1024 * 1024;
const torrent_path = join(workspace, "fixture.torrent");
const source_dir = join(workspace, "source");
mkdirSync(source_dir);
let expected_hash = "";
let info_hash_hex = "";
const records: object[] = [];

function make_fixture() {
    const piece_len = 256 * 1024;
    const piece = Buffer.alloc(piece_len);
    const hashes = [];
    const hash = createHash("sha256");
    const descriptor = openSync(join(source_dir, "payload"), "wx");
    try {
        for (let offset = 0; offset < bytes_len; offset += piece_len) {
            for (let index = 0; index < piece.length; index++) {
                piece[index] = (offset + index) % 251;
            }
            hash.update(piece);
            hashes.push(createHash("sha1").update(piece).digest());
            writeSync(descriptor, piece);
        }
    } finally {
        closeSync(descriptor);
    }
    const info = `d6:lengthi${bytes_len}e4:name7:payload` +
        `12:piece lengthi${piece_len}e6:pieces${hashes.length * 20}:`;
    writeFileSync(torrent_path, Buffer.concat([
        Buffer.from(`d4:info${info}`), Buffer.concat(hashes), Buffer.from("ee"),
    ]));
    const info_dict = Buffer.concat([Buffer.from(info), Buffer.concat(hashes),
        Buffer.from("e")]);
    info_hash_hex = createHash("sha1").update(info_dict).digest("hex");
    return hash.digest("hex");
}

async function read_address(stream: ReadableStream<Uint8Array>) {
    const reader = stream.getReader();
    let text = "";
    try {
        while (!text.includes("\n")) {
            const chunk = await reader.read();
            if (chunk.done) throw new Error(`Seeder stopped before readiness: ${text}`);
            text += new TextDecoder().decode(chunk.value);
        }
    } finally {
        reader.releaseLock();
    }
    const match = text.match(/listening: 127\.0\.0\.1:(\d+)/);
    if (!match) throw new Error(`Unexpected seeder output: ${text}`);
    return match[1];
}

try {
    expected_hash = make_fixture();
    for (let round = 0; round < rounds; round++) {
        const opened = await create_engine({ native_path: process.env.BENCH_SDK_NATIVE });
        if (opened.error !== null || !opened.data) throw new Error("Engine unavailable");
        const engine = opened.data;
        const seed = Bun.spawn([binary, "seed", torrent_path, "127.0.0.1:0",
            join(source_dir, "payload"), "120000", "16"]);
        const readiness = setTimeout(() => seed.kill(), 120_000);
        try {
            const port = await read_address(seed.stdout);
            const magnet = `magnet:?xt=urn:btih:${info_hash_hex}&x.pe=127.0.0.1:${port}`;
            const started_ms = performance.now();
            const started = await engine.start({
                magnet,
                output_path: join(workspace, `output-${round}`),
                timeout_ms: 1_200_000,
                seed_after_download: { peer_timeout_ms: 5_000 },
            });
            if (started.error !== null) throw new Error(`start: ${started.error.code}`);
            const handle = started.data;
            let completed_offset_s: number | null = null;
            for (;;) {
                const { data, error } = await engine.snapshot(handle);
                if (error !== null) throw new Error(`snapshot: ${error.code}`);
                if (data.state === "failed") throw new Error(`failed: ${data.error.code}`);
                if (completed_offset_s === null && data.phase === "complete") {
                    completed_offset_s = (performance.now() - started_ms) / 1000;
                }
                if (data.listening && data.phase === "seeding") {
                    const elapsed = (performance.now() - started_ms) / 1000;
                    const output = await Bun.file(join(workspace, `output-${round}`)).arrayBuffer();
                    const actual_hash = createHash("sha256").update(new Uint8Array(output)).digest("hex");
                    if (actual_hash !== expected_hash) throw new Error("Handoff output hash mismatch");
                    records.push({ sha256: actual_hash, round, warmup: round === 0, completed_s: completed_offset_s,
                        seeding_s: elapsed,
                        handoff_ms: completed_offset_s === null ? null
                            : (elapsed - completed_offset_s) * 1000 });
                    console.log(JSON.stringify({ round, completed_s: completed_offset_s,
                        seeding_s: elapsed }));
                    break;
                }
            }
            const removed = await engine.remove(handle);
            if (removed.error !== null) throw new Error(`remove: ${removed.error.code}`);
            const closed = await engine.close();
            if (closed.error !== null) throw new Error(`close: ${closed.error.code}`);
        } finally {
            clearTimeout(readiness);
            seed.kill();
            await seed.exited;
        }
    }
} finally {
    if (!process.env.ZT_KEEP) {
        rmSync(workspace, { recursive: true, force: true });
    }
    writeFileSync(report_path, JSON.stringify({
        schema_version: 2, created_at: new Date().toISOString(), rounds,
        binary, bytes_len, expected_hash, records,
        scenario: "magnet download with seed_after_download, seeded listener wait",
        metric: "start to complete-phase and start to first seeding-listener snapshot",
    }, null, 2) + "\n");
}
