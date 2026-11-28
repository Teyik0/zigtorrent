const { create_engine } = await import(
    process.env.BENCH_SDK_MODULE ?? new URL("../../sdk/dist/index.js", import.meta.url).href
);
import { createHash } from "node:crypto";
import { spawn } from "node:child_process";
import { once } from "node:events";
import {
    mkdtempSync,
    mkdirSync,
    writeFileSync,
    openSync,
    readSync,
    writeSync,
    closeSync,
    rmSync,
    statSync,
    renameSync,
    readFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { resolve, join } from "node:path";

const [binary_arg, report_arg, mode = "stream"] = process.argv.slice(2);
const rounds = Number(process.env.BENCH_ROUNDS ?? 4);
const pause_cycles = Number(process.env.BENCH_PAUSE_CYCLES ?? 1);
const pause_hold_ms = Number(process.env.BENCH_PAUSE_HOLD_MS ?? 100);
if (
    !binary_arg ||
    !report_arg ||
    !["stream", "concurrent", "control", "v2-stream", "hybrid-stream"].includes(mode) ||
    !Number.isInteger(rounds) ||
    rounds < 1 ||
    rounds > 8 ||
    !Number.isInteger(pause_cycles) || pause_cycles < 1 || pause_cycles > 8 ||
    !Number.isInteger(pause_hold_ms) || pause_hold_ms < 0 || pause_hold_ms > 1000
)
    throw new Error("Invalid SDK benchmark");
const binary = resolve(binary_arg);
if (!statSync(binary).isFile()) throw new Error("Binary must exist before fixture creation");
const report = resolve(report_arg);
const workspace = mkdtempSync(join(tmpdir(), "zt-sdk-bench-"));
const bytes_len = 64 * 1048576;
const source_root = join(workspace, "seed-root");
mkdirSync(source_root);
const source = join(source_root, "payload");
const variant = mode.startsWith("v2-") ? "v2" : mode.startsWith("hybrid-") ? "hybrid" : null;
const torrent = join(workspace, "fixture.torrent");
const records = [];
const reference = process.env.BENCH_REFERENCE;
if (mode === "control" && !reference)
    throw new Error("Control needs a persistent reference source");
const sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

async function fixture() {
    if (variant) {
        const { build_fixture } = await import(
            process.env.BENCH_V2_FIXTURE ?? new URL("../v2/fixture.ts", import.meta.url).href
        );
        const built = build_fixture({ workspace, bytes_len, piece_len: 262144, variant });
        renameSync(join(workspace, "source"), source);
        return { sha256: built.expected_sha256, info_hash: built.info_hash_sha256 };
    }
    const piece = Buffer.alloc(262144);
    const hashes = [];
    const whole = createHash("sha256");
    const fd = openSync(source, "wx");
    try {
        for (let offset = 0; offset < bytes_len; offset += piece.length) {
            for (let index = 0; index < piece.length; index++)
                piece[index] = (offset + index) % 251;
            hashes.push(createHash("sha1").update(piece).digest());
            whole.update(piece);
            let written = 0;
            while (written < piece.length) {
                const count = writeSync(fd, piece.subarray(written));
                if (count === 0) throw new Error("No write progress");
                written += count;
            }
        }
    } finally {
        closeSync(fd);
    }
    const info = Buffer.concat([
        Buffer.from(
            `d6:lengthi${bytes_len}e4:name7:payload` +
                `12:piece lengthi262144e6:pieces${hashes.length * 20}:`,
        ),
        Buffer.concat(hashes),
        Buffer.from("e"),
    ]);
    writeFileSync(torrent, Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]));
    return {
        sha256: whole.digest("hex"),
        info_hash: createHash("sha1").update(info).digest("hex"),
    };
}

function file_hash(path) {
    const fd = openSync(path, "r");
    const buffer = Buffer.alloc(65536);
    const hash = createHash("sha256");
    try {
        for (;;) {
            const count = readSync(fd, buffer);
            if (count === 0) return hash.digest("hex");
            hash.update(buffer.subarray(0, count));
        }
    } finally {
        closeSync(fd);
    }
}

async function ready(seed) {
    let text = "";
    for await (const chunk of seed.stdout) {
        text += chunk;
        const match = text.match(/listening: 127\.0\.0\.1:(\d+)/);
        if (match) return match[1];
        if (text.length > 4096) throw new Error("Invalid readiness");
    }
    throw new Error("Seeder exited before readiness");
}

function unwrap(result) {
    if (result.error !== null) throw new Error(result.error.code);
    return result.data;
}

async function read_priority(engine, handle, start_ms, priority_applied) {
    const range = { file_index: 0, offset_bytes: BigInt(bytes_len - 65536) };
    if (!priority_applied) {
        const priority = await engine.prioritize(handle, {
            ...range,
            length_bytes: 65536n,
        });
        if (priority.error === null) priority_applied = true;
        else if (!["MetadataNotReady", "TransferNotRunning"].includes(priority.error.code)) {
            throw new Error(priority.error.code);
        }
    }
    const read = await engine.read(handle, { ...range, length_bytes: 65536 });
    if (read.error === null) {
        const first_read_s = (performance.now() - start_ms) / 1000;
        const after_read = unwrap(await engine.snapshot(handle));
        const first_read_before_complete = after_read.verified_bytes < after_read.total_bytes;
        for (let index = 0; index < read.data.length; index++) {
            if (read.data[index] !== (bytes_len - 65536 + index) % 251) {
                throw new Error("Verified read mismatch");
            }
        }
        return { priority_applied, first_read_s, first_read_before_complete };
    } else if (!["MetadataNotReady", "RangeNotReady", "StorageNotReady"].includes(read.error.code))
        throw new Error(read.error.code);
    return { priority_applied, first_read_s: null, first_read_before_complete: null };
}

async function observe(engine, handles, start_ms) {
    let first_read_s = null;
    let first_read_before_complete = null;
    let pause_ms = null,
        resume_ms = null;
    let priority_applied = false;
    let completed_pause_cycles = 0;
    let observed_rss_bytes_max = process.memoryUsage().rss;
    let snapshot_latency_ms_max = 0;
    while (performance.now() - start_ms < 120000) {
        let complete = true;
        for (const handle of handles) {
            const call = performance.now();
            const snapshot = unwrap(await engine.snapshot(handle));
            snapshot_latency_ms_max = Math.max(snapshot_latency_ms_max, performance.now() - call);
            if (snapshot.state === "failed") throw new Error(snapshot.error.code);
            complete &&= snapshot.state === "complete";
            if (
                mode === "control" &&
                completed_pause_cycles < pause_cycles &&
                snapshot.phase === "transferring" &&
                snapshot.written_bytes > 0n
            ) {
                let call = performance.now();
                unwrap(await engine.pause(handle));
                pause_ms = performance.now() - call;
                if (pause_hold_ms > 0) await sleep(pause_hold_ms);
                call = performance.now();
                unwrap(await engine.resume(handle));
                resume_ms = performance.now() - call;
                completed_pause_cycles++;
            }
            if (mode.endsWith("stream") && first_read_s === null) {
                const read = await read_priority(engine, handle, start_ms, priority_applied);
                priority_applied = read.priority_applied;
                first_read_s = read.first_read_s;
                first_read_before_complete = read.first_read_before_complete;
            }
        }
        observed_rss_bytes_max = Math.max(observed_rss_bytes_max, process.memoryUsage().rss);
        if (complete)
            return {
                first_read_s,
                first_read_before_complete,
                priority_applied,
                pause_ms,
                resume_ms,
                completed_pause_cycles,
                observed_rss_bytes_max,
                snapshot_latency_ms_max,
            };
        await sleep(5);
    }
    throw new Error("SDK deadline exceeded");
}

async function validate_outputs(engine, handles, round, expected) {
    for (let index = 0; index < handles.length; index++) {
        if (
            file_hash(
                join(workspace, `output-${round}-${index}`, ...(variant ? ["payload"] : [])),
            ) !== expected.sha256
        ) {
            throw new Error("SDK output hash mismatch");
        }
        unwrap(await engine.remove(handles[index]));
        rmSync(join(workspace, `output-${round}-${index}`), { recursive: true });
    }
}

function start_source() {
    return spawn(
        mode === "control" ? reference : binary,
        mode === "control"
            ? ["seed", torrent, source_root]
            : [
                  variant ? "seed-v2" : "seed",
                  torrent,
                  "127.0.0.1:0",
                  variant ? source_root : source,
                  variant ? "60000" : "120000",
                  "16",
              ],
        { stdio: ["ignore", "pipe", "pipe"] },
    );
}

async function trial(round, expected) {
    const seed = start_source();
    const exited = once(seed, "exit");
    let seed_error = "";
    seed.stderr.on("data", (chunk) => {
        if (seed_error.length < 4096) seed_error += chunk.toString();
    });
    const timeout = setTimeout(() => seed.kill(), 120000);
    let engine;
    try {
        const port = await ready(seed).catch((error) => {
            throw new Error(`${error.message}: ${seed_error}`);
        });
        const factory = performance.now();
        engine = unwrap(await create_engine({ native_path: process.env.BENCH_SDK_NATIVE }));
        const factory_ms = performance.now() - factory;
        const cpu = process.cpuUsage();
        const start = performance.now();
        const handles = [];
        for (let index = 0; index < (mode === "concurrent" ? 2 : 1); index++) {
            const output_path = join(workspace, `output-${round}-${index}`);
            const started = variant
                ? await engine.start_v2({
                      torrent: new Uint8Array(readFileSync(torrent)),
                      peer_address: `127.0.0.1:${port}`,
                      output_path,
                      timeout_ms: 120000,
                  })
                : await engine.start({
                      magnet: `magnet:?xt=urn:btih:${expected.info_hash}&x.pe=127.0.0.1:${port}`,
                      output_path,
                      timeout_ms: 120000,
                  });
            handles.push(unwrap(started));
        }
        const observations = await observe(engine, handles, start);
        const elapsed_s = (performance.now() - start) / 1000;
        const used = process.cpuUsage(cpu);
        await validate_outputs(engine, handles, round, expected);
        if (mode === "control" && observations.completed_pause_cycles !== pause_cycles)
            throw new Error("Not all pause cycles observed");
        if (mode.endsWith("stream") && observations.first_read_s === null)
            throw new Error("No verified read");
        const result = {
            round,
            warmup: round === 0 && rounds > 1,
            mode,
            runtime: process.versions.bun ? "bun-ffi" : "node-api",
            factory_ms,
            elapsed_s,
            cpu_s: (used.user + used.system) / 1e6,
            total_bytes: handles.length * bytes_len,
            ...observations,
            sha256: expected.sha256,
        };
        records.push(result);
        console.log(JSON.stringify(result));
    } catch (cause) {
        console.error(`Source diagnostics: ${seed_error}`);
        throw cause;
    } finally {
        try {
            if (engine) unwrap(await engine.close());
        } finally {
            clearTimeout(timeout);
            seed.kill();
            await exited;
        }
    }
}

try {
    const expected = await fixture();
    for (let round = 0; round < rounds; round++) await trial(round, expected);
} finally {
    writeFileSync(
        report,
        JSON.stringify(
            {
                mode,
                rounds,
                pause_cycles,
                pause_hold_ms,
                bytes_len,
                records,
                scope: "SDK process includes observation; seeder excluded; RSS sampled",
                source: mode === "control" ? "libtorrent" : "zigtorrent",
            },
            null,
            2,
        ) + "\n",
    );
    rmSync(workspace, { recursive: true, force: true });
}
