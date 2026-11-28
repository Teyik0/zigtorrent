import { analyze, type Sample } from "./analyze";
import { createHash } from "node:crypto";
import {
    mkdtempSync, mkdirSync, rmSync, writeFileSync, openSync, readSync, writeSync, closeSync,
    copyFileSync, truncateSync, fsyncSync, statSync, renameSync,
} from "node:fs";
import { tmpdir, platform, release, cpus } from "node:os";
import { resolve, join } from "node:path";

const [binary_arg, reference_arg, library_arg, report_arg,
    size_arg, piece_arg, mode_arg, seeder_arg] =
    process.argv.slice(2);
if (!binary_arg || !reference_arg || !library_arg || !report_arg || platform() !== "darwin") {
    throw new Error("Usage (macOS): bun bench/v1/run.ts " +
        "ZIG_BINARY LIBTORRENT_BINARY LIBTORRENT_DYLIB REPORT_JSON " +
        "[SIZE_MIB PIECE_KIB MODE SEEDER]");
}
const mode = mode_arg ?? "fresh";
if (!["fresh", "half", "complete", "corrupt-one", "corrupt-many", "multi64"].includes(mode)) {
    throw new Error("Invalid MODE");
}
const seeder = seeder_arg ?? "zig";
if (!["zig", "libtorrent"].includes(seeder)) throw new Error("Invalid SEEDER");
const measure_seed = process.env.BENCH_SEED_USAGE === "1";
const instrumented = process.env.BENCH_PHASES === "1";
const profile_dir = process.env.BENCH_PROFILE_DIR;
const rounds = Number(process.env.BENCH_ROUNDS ?? 6);
if (!Number.isInteger(rounds) || rounds < 1 || rounds > 8) throw new Error("Invalid rounds");
if (instrumented && seeder !== "libtorrent") throw new Error("Phases require libtorrent seeder");
if (profile_dir && (!instrumented || mode !== "complete" || rounds !== 1)) {
    throw new Error("Profiles require instrumented complete mode and one round");
}
const size_mib = Number(size_arg ?? 256);
const piece_kib = Number(piece_arg ?? 256);
if (!Number.isInteger(size_mib) || size_mib < 16 || size_mib > 4096 ||
    !Number.isInteger(piece_kib) || piece_kib < 16 || piece_kib > 1024 ||
    (piece_kib & (piece_kib - 1)) !== 0 || Boolean(size_arg) !== Boolean(piece_arg)) {
    throw new Error("Expected SIZE_MIB 16..4096 and power-of-two PIECE_KIB 16..1024");
}
if (size_mib * 1024 / piece_kib * 20 + 128 > 1024 * 1024) {
    throw new Error("Fixture piece hashes exceed the CLI metadata budget");
}
const binary = resolve(binary_arg);
const reference = resolve(reference_arg);
const library = resolve(library_arg);
const report_path = resolve(report_arg);
const binary_sha256 = digest_file(binary);
const reference_sha256 = digest_file(reference);
const library_sha256 = digest_file(library);
const workspace = mkdtempSync(join(tmpdir(), "zigtorrent-bench-"));
const bytes_len = size_mib * 1024 * 1024;
const piece_len = piece_kib * 1024;
const torrent_path = join(workspace, "fixture.torrent");
let expected_hash = "";
let file_manifest: ReturnType<typeof fixture_layout> = [];
const records: object[] = [];

function write_all(descriptor: number, buffer: Uint8Array) {
    let written = 0;
    while (written < buffer.length) {
        const count = writeSync(descriptor, buffer.subarray(written));
        if (count === 0) throw new Error("File write made no progress");
        written += count;
    }
}

function digest_files(paths: string[]) {
    const buffer = Buffer.alloc(65536);
    const hash = createHash("sha256");
    for (const path of paths) {
        const descriptor = openSync(path, "r");
        try {
            for (;;) {
                const count = readSync(descriptor, buffer);
                if (count === 0) break;
                hash.update(buffer.subarray(0, count));
            }
        } finally {
            closeSync(descriptor);
        }
    }
    return hash.digest("hex");
}

function digest_file(path: string) {
    return digest_files([path]);
}

function fixture_layout() {
    const count = mode === "multi64" ? 64 : 1;
    let offset = 0;
    return Array.from({ length: count }, (_, index) => {
        const length = index === count - 1 ? bytes_len - offset : bytes_len / count + 17;
        const path = count === 1 ? "payload" : `payload/part-${String(index).padStart(2, "0")}`;
        const result = { path, length, offset };
        offset += length;
        return result;
    });
}

function make_source_files() {
    const root = join(workspace, "native-source");
    mkdirSync(root);
    const layout = fixture_layout();
    if (mode !== "multi64") {
        renameSync(join(workspace, "source"), join(root, "payload"));
        return layout;
    }
    mkdirSync(join(root, "payload"));
    const source = openSync(join(workspace, "source"), "r");
    const buffer = Buffer.alloc(65536);
    try {
        for (const file of layout) {
            const target = openSync(join(root, file.path), "wx");
            try {
                let offset = 0;
                while (offset < file.length) {
                    const count = readSync(source, buffer, 0,
                        Math.min(buffer.length, file.length - offset), file.offset + offset);
                    if (count === 0) throw new Error("Truncated fixture source");
                    write_all(target, buffer.subarray(0, count));
                    offset += count;
                }
            } finally {
                closeSync(target);
            }
        }
    } finally {
        closeSync(source);
    }
    if (digest_files(layout.map(file => join(root, file.path))) !== expected_hash) {
        throw new Error("Multi-file fixture hash mismatch");
    }
    return layout;
}

function make_fixture() {
    const piece = Buffer.alloc(piece_len);
    const hashes = [];
    const hash = createHash("sha256");
    const descriptor = openSync(join(workspace, "source"), "wx");
    try {
        for (let offset = 0; offset < bytes_len; offset += piece_len) {
            for (let index = 0; index < piece.length; index++) {
                piece[index] = (offset + index) % 251;
            }
            hashes.push(createHash("sha1").update(piece).digest());
            hash.update(piece);
            write_all(descriptor, piece);
        }
    } finally {
        closeSync(descriptor);
    }
    const files = fixture_layout().map(file => {
        const name = file.path.split("/").at(-1)!;
        return `d6:lengthi${file.length}e4:pathl${name.length}:${name}ee`;
    }).join("");
    const prefix = mode === "multi64" ? `d5:filesl${files}e` : `d6:lengthi${bytes_len}e`;
    const info = Buffer.concat([
        Buffer.from(`${prefix}4:name7:payload12:piece lengthi${piece_len}e` +
            `6:pieces${hashes.length * 20}:`), Buffer.concat(hashes), Buffer.from("e"),
    ]);
    writeFileSync(torrent_path, Buffer.concat([
        Buffer.from("d4:info"), info, Buffer.from("e"),
    ]));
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

function parse_usage(text: string) {
    const time = text.match(/([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys/);
    const memory = text.match(/(\d+)\s+maximum resident set size/);
    if (!time || !memory) throw new Error(`Unrecognized time output: ${text}`);
    return { user_s: Number(time[2]), system_s: Number(time[3]), rss_bytes: Number(memory[1]) };
}

function prepare_output(output: string) {
    const corrupted_pieces: number[] = [];
    if (mode === "fresh" || mode === "multi64") {
        return { existing_bytes: 0, expected_missing_bytes: bytes_len,
            initial_sha256: null, corrupted_pieces };
    }
    const target = join(output, "payload");
    copyFileSync(join(workspace, "native-source", "payload"), target);
    const existing_bytes = mode === "half"
        ? Math.floor(bytes_len / 2 / piece_len) * piece_len : bytes_len;
    truncateSync(target, existing_bytes);
    const descriptor = openSync(target, "r+");
    try {
        if (mode.startsWith("corrupt-")) {
            const count = mode === "corrupt-one" ? 1 : 16;
            const pieces = bytes_len / piece_len;
            for (let index = 0; index < count; index++) {
                const piece = count === 1 ? Math.floor(pieces / 2)
                    : Math.floor(index * (pieces - 1) / (count - 1));
                const offset = piece * piece_len + 7;
                const byte = Buffer.alloc(1);
                if (readSync(descriptor, byte, 0, 1, offset) !== 1) {
                    throw new Error("Cannot read corruption target");
                }
                byte[0] ^= 255;
                if (writeSync(descriptor, byte, 0, 1, offset) !== 1) {
                    throw new Error("Cannot corrupt target");
                }
                corrupted_pieces.push(piece);
            }
        }
        fsyncSync(descriptor);
    } finally {
        closeSync(descriptor);
    }
    return { existing_bytes, initial_sha256: digest_file(target), corrupted_pieces,
        expected_missing_bytes: bytes_len - existing_bytes + corrupted_pieces.length * piece_len };
}

async function stop_seeder(
    seed: Bun.Subprocess<"pipe", "pipe", "pipe">,
    expected_bytes: number,
) {
    if (seeder === "zig" && !measure_seed) {
        seed.kill();
        await seed.exited;
        return { uploaded_bytes: null, usage: null };
    }
    if (seeder !== "zig") {
        seed.stdin.write("stop\n");
        await seed.stdin.flush();
        seed.stdin.end();
    }
    const [code, stderr] = await Promise.all([
        seed.exited, new Response(seed.stderr).text(),
    ]);
    if (code !== 0) throw new Error(`Seeder failed (${code}): ${stderr}`);
    const line = stderr.match(/^\{"uploaded_bytes":\d+\}$/m)?.[0];
    const uploaded_bytes = seeder === "zig" ? null : JSON.parse(line ?? "null")?.uploaded_bytes;
    if (seeder !== "zig" && uploaded_bytes !== expected_bytes) {
        throw new Error(`Unexpected uploaded payload: ${stderr}, expected ${expected_bytes}`);
    }
    return { uploaded_bytes, usage: measure_seed ? parse_usage(stderr) : null };
}

function kill_seed(seed: Bun.Subprocess<"pipe", "pipe", "pipe">) {
    if (seed.exitCode !== null) return;
    if (measure_seed) {
        Bun.spawnSync(["/usr/bin/pkill", "-TERM", "-P", String(seed.pid)]);
    }
    seed.kill();
}

function start_profile(pid: number, engine: string, round: number) {
    mkdirSync(profile_dir!, { recursive: true });
    return Bun.spawn(["/usr/bin/sample", String(pid), "5", "1", "-mayDie", "-file",
        resolve(profile_dir!, `${engine}-${round}.txt`)], { stdout: "ignore", stderr: "inherit" });
}

async function measure_client(options: { command: string[]; engine: string; round: number }) {
    const started_ms = performance.now();
    const measured_command = profile_dir ? options.command
        : ["/usr/bin/time", "-l", ...options.command];
    const child = Bun.spawn(measured_command, {
        stdout: "pipe", stderr: "pipe", timeout: 130_000,
    });
    const profiler = profile_dir ? start_profile(child.pid, options.engine, options.round) : null;
    const [stdout, stderr, code] = await Promise.all([
        new Response(child.stdout).text(), new Response(child.stderr).text(), child.exited,
    ]);
    const elapsed_s = (performance.now() - started_ms) / 1000;
    if (profiler && await profiler.exited !== 0) throw new Error("Profiler failed");
    return { stdout, stderr, code, elapsed_s };
}

async function run_trial(engine: string, round: number) {
    const output = join(workspace, `${engine}-${round}`);
    mkdirSync(output);
    const initial = prepare_output(output);
    const source = join(workspace, "native-source");
    const steady = process.env.BENCH_STEADY === "1";
    const seed_command = seeder === "libtorrent"
        ? [reference, steady ? "seed-steady" : "seed", torrent_path, source]
        : [binary, "seed", torrent_path, "127.0.0.1:0", join(source, "payload"), "120000"];
    const timed_seed = measure_seed ? ["/usr/bin/time", "-l", ...seed_command] : seed_command;
    const seed = Bun.spawn(timed_seed, { stdin: "pipe", stdout: "pipe", stderr: "pipe" });
    const readiness_timeout = setTimeout(() => kill_seed(seed), 120_000);
    try {
        const port = await read_address(seed.stdout);
        const command = engine === "zigtorrent"
            ? [binary, ["fresh", "multi64"].includes(mode) ? "fetch" : "resume",
                torrent_path, `127.0.0.1:${port}`,
                join(output, "payload"), "120000"]
            : [reference, torrent_path, output, port, ...(instrumented ? ["phases"] : [])];
        if (profile_dir) command.push("64");
        const measurement = await measure_client({ command, engine, round });
        const { stdout, stderr, code, elapsed_s } = measurement;
        if (code !== 0) {
            seed.kill();
            const seed_error = await new Response(seed.stderr).text();
            throw new Error(
                `${engine} failed (${code}): ${stderr} ${stdout} Seeder: ${seed_error}`);
        }
        const seed_metrics = await stop_seeder(seed, initial.expected_missing_bytes);
        const { uploaded_bytes } = seed_metrics;
        for (const file of file_manifest) {
            if (statSync(join(output, file.path)).size !== file.length) {
                throw new Error(`Output length mismatch: ${file.path}`);
            }
        }
        const actual_hash = digest_files(file_manifest.map(file => join(output, file.path)));
        if (actual_hash !== expected_hash) throw new Error(`${engine}: output hash mismatch`);
        const telemetry: { samples: Sample[]; version: string } | null = instrumented
            ? JSON.parse(stdout) : null;
        const analysis = telemetry ? analyze(telemetry.samples,
            process.env.BENCH_REQUIRE_WINDOW === "1", mode !== "complete") : null;
        const usage = profile_dir ? null : parse_usage(stderr);
        const result = { engine, round, warmup: round === 0 && rounds > 1, elapsed_s,
            mib_s: mode === "complete" ? null
                : initial.expected_missing_bytes / 1048576 / elapsed_s,
            ...initial, uploaded_bytes, ...(usage ?? {}), usage, source_usage: seed_metrics.usage,
            sha256: actual_hash, profiled: Boolean(profile_dir), analysis,
            version: telemetry?.version ??
                (engine === "libtorrent" ? JSON.parse(stdout).version : null),
            samples: telemetry?.samples ?? null };
        records.push(result);
        console.log(JSON.stringify({ ...result, samples: telemetry?.samples.length ?? 0 }));
    } finally {
        clearTimeout(readiness_timeout);
        kill_seed(seed);
        await seed.exited;
        rmSync(output, { recursive: true, force: true });
    }
}

try {
    expected_hash = make_fixture();
    file_manifest = make_source_files();
    for (let round = 0; round < rounds; round++) {
        const engines = round % 2 ? ["libtorrent", "zigtorrent"] : ["zigtorrent", "libtorrent"];
        for (const engine of engines) await run_trial(engine, round);
    }
} finally {
    try {
        writeFileSync(report_path, JSON.stringify({
            schema_version: 2, created_at: new Date().toISOString(),
            os: `${platform()} ${release()}`,
            cpu: cpus()[0]?.model, bun: Bun.version, bytes_len, piece_len, mode, seeder,
            file_manifest, instrumented, rounds, measure_seed,
            source_upload_limit_bytes_s: process.env.BENCH_STEADY === "1" ? 134217728 : 0,
            binary, binary_sha256, reference, reference_sha256, library, library_sha256,
            scenario: "single TCP peer on loopback, warm cache, verified output and fsync",
            rate_basis: "expected missing bytes divided by full process wall time",
            records,
        }, null, 2) + "\n");
    } finally {
        rmSync(workspace, { recursive: true, force: true });
    }
}
