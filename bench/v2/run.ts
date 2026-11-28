import { build_fixture, type Variant } from "./fixture";
import { createHash } from "node:crypto";
import {
    mkdtempSync,
    mkdirSync,
    rmSync,
    writeFileSync,
    openSync,
    readSync,
    writeSync,
    closeSync,
    copyFileSync,
    truncateSync,
    fsyncSync,
    statSync,
    renameSync,
} from "node:fs";
import { tmpdir, platform, release, cpus } from "node:os";
import { resolve, join } from "node:path";

const [
    binary_arg,
    reference_arg,
    library_arg,
    report_arg,
    size_arg,
    piece_arg,
    mode_arg,
    seeder_arg,
    variant_arg,
] = process.argv.slice(2);
if (!binary_arg || !reference_arg || !library_arg || !report_arg || platform() !== "darwin") {
    throw new Error(
        "Usage (macOS): bun bench/v2/run.ts " +
            "ZIG_BINARY LIBTORRENT_BINARY LIBTORRENT_DYLIB REPORT_JSON " +
            "[SIZE_MIB PIECE_KIB MODE SEEDER VARIANT]",
    );
}
const utp = process.env.BENCH_V2_UTP === "1";
const mode = mode_arg ?? "fresh";
if (!["fresh", "half", "complete"].includes(mode)) throw new Error("Invalid MODE");
const seeder = seeder_arg ?? "zig";
if (!["zig", "libtorrent"].includes(seeder)) throw new Error("Invalid SEEDER");
const variant =
    variant_arg === "hybrid"
        ? ("hybrid" as const)
        : variant_arg === "v2" || variant_arg === undefined
          ? ("v2" as const)
          : null;
if (!variant) throw new Error("Invalid VARIANT");
const rounds = Number(process.env.BENCH_ROUNDS ?? 6);
if (!Number.isInteger(rounds) || rounds < 1 || rounds > 8) throw new Error("Invalid rounds");
const size_mib = Number(size_arg ?? 256);
const piece_kib = Number(piece_arg ?? 256);
if (
    !Number.isInteger(size_mib) ||
    size_mib < 16 ||
    size_mib > 4096 ||
    !Number.isInteger(piece_kib) ||
    piece_kib < 16 ||
    piece_kib > 1024 ||
    (piece_kib & (piece_kib - 1)) !== 0 ||
    Boolean(size_arg) !== Boolean(piece_arg)
) {
    throw new Error("Expected SIZE_MIB 16..4096 and power-of-two PIECE_KIB 16..1024");
}
const binary = resolve(binary_arg);
const reference = resolve(reference_arg);
const library = resolve(library_arg);
const report_path = resolve(report_arg);
const binary_sha256 = digest_file(binary);
const reference_sha256 = digest_file(reference);
const library_sha256 = digest_file(library);
const workspace = mkdtempSync(join(tmpdir(), "zigtorrent-bench-v2-"));
const bytes_len = size_mib * 1024 * 1024;
const piece_len = piece_kib * 1024;
const torrent_path = join(workspace, "fixture.torrent");
const source_root = join(workspace, "source-root");
let fixture: ReturnType<typeof build_fixture> | null = null;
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
    if (!fixture) throw new Error("Missing fixture");
    return fixture.layout;
}

function make_source_root() {
    mkdirSync(source_root);
    renameSync(join(workspace, "source"), join(source_root, "payload"));
}

async function read_address(stream: ReadableStream<Uint8Array>) {
    const reader = stream.getReader();
    let text = "";
    try {
        while (!text.includes("\n")) {
            const chunk = await reader.read();
            if (chunk.done) throw new Error(`Seeder stopped before readiness: ${text}`);
            text += new TextDecoder().decode(chunk.value);
            const match = text.match(/listening: 127\.0\.0\.1:(\d+)/);
            if (match) return match[1];
        }
    } finally {
        reader.releaseLock();
    }
    throw new Error(`Unexpected seeder output: ${text}`);
}

function parse_usage(text: string) {
    const time = text.match(/([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys/);
    const memory = text.match(/(\d+)\s+maximum resident set size/);
    if (!time || !memory) throw new Error(`Unrecognized time output: ${text}`);
    return { user_s: Number(time[2]), system_s: Number(time[3]), rss_bytes: Number(memory[1]) };
}

function prepare_output(output: string) {
    if (mode === "fresh") {
        return { existing_bytes: 0, expected_missing_bytes: bytes_len };
    }
    const target = join(output, "payload");
    copyFileSync(join(source_root, "payload"), target);
    const existing_bytes =
        mode === "half" ? Math.floor(bytes_len / 2 / piece_len) * piece_len : bytes_len;
    truncateSync(target, existing_bytes);
    const descriptor = openSync(target, "r+");
    try {
        fsyncSync(descriptor);
    } finally {
        closeSync(descriptor);
    }
    return { existing_bytes, expected_missing_bytes: bytes_len - existing_bytes };
}

async function stop_seeder(seed: Bun.Subprocess<"pipe", "pipe", "pipe">, expected_bytes: number) {
    if (seeder === "zig") {
        seed.kill();
        await seed.exited;
        return null;
    }
    if (!seed.stdin || typeof seed.stdin === "number") throw new Error("No seeder control");
    seed.stdin.write("stop\n");
    await seed.stdin.flush();
    seed.stdin.end();
    const [code, stderr] = await Promise.all([seed.exited, new Response(seed.stderr).text()]);
    if (code !== 0) throw new Error(`Seeder failed (${code}): ${stderr}`);
    const statistics = JSON.parse(stderr.trim().split("\n").at(-1)!);
    if (statistics.uploaded_bytes !== expected_bytes) {
        throw new Error(`Unexpected uploaded payload: ${stderr}, expected ${expected_bytes}`);
    }
    return statistics.uploaded_bytes;
}

async function measure_client(options: { command: string[] }) {
    const started_ms = performance.now();
    const measured_command = ["/usr/bin/time", "-l", ...options.command];
    const child = Bun.spawn(measured_command, {
        stdout: "pipe",
        stderr: "pipe",
        timeout: 130_000,
    });
    const [stdout, stderr, code] = await Promise.all([
        new Response(child.stdout).text(),
        new Response(child.stderr).text(),
        child.exited,
    ]);
    const elapsed_s = (performance.now() - started_ms) / 1000;
    return { stdout, stderr, code, elapsed_s };
}

async function run_trial(engine: string, round: number) {
    const output = join(workspace, `${engine}-${round}`);
    if (engine !== "zigtorrent" || mode !== "fresh") mkdirSync(output);
    const initial = prepare_output(output);
    const seed_command =
        seeder === "libtorrent"
            ? [reference, utp ? "seed-utp" : "seed", torrent_path, source_root]
            : [binary, "seed-v2", torrent_path, "127.0.0.1:0", source_root, "60000"];
    if (utp && seeder === "zig") seed_command.push("--transport=utp");
    const seed = Bun.spawn(seed_command, { stdin: "pipe", stdout: "pipe", stderr: "pipe" });
    const readiness_timeout = setTimeout(() => seed.kill(), 120_000);
    try {
        const port = await read_address(seed.stdout);
        const subcommand = mode === "fresh" ? "fetch-v2" : "resume-v2";
        const command =
            engine === "zigtorrent"
                ? [binary, subcommand, torrent_path, `127.0.0.1:${port}`, output, "60000"]
                : [reference, torrent_path, output, port, ...(utp ? ["utp"] : [])];
        if (utp && engine === "zigtorrent") command.push("--transport=utp");
        const measurement = await measure_client({ command });
        const { stdout, stderr, code, elapsed_s } = measurement;
        if (code !== 0) {
            seed.kill();
            const seed_error = await new Response(seed.stderr).text();
            throw new Error(
                `${engine} failed (${code}): ${stderr} ${stdout} Seeder: ${seed_error}`,
            );
        }
        const uploaded_bytes = await stop_seeder(seed, initial.expected_missing_bytes);
        for (const file of file_manifest) {
            if (statSync(join(output, file.path)).size !== file.length) {
                throw new Error(`Output length mismatch: ${file.path}`);
            }
        }
        if (!fixture) throw new Error("Missing fixture");
        const actual_hash = digest_files(file_manifest.map((file) => join(output, file.path)));
        if (actual_hash !== fixture.expected_sha256) {
            throw new Error(`${engine}: output hash mismatch`);
        }
        const usage = parse_usage(stderr);
        const result = {
            engine,
            round,
            warmup: round === 0 && rounds > 1,
            elapsed_s,
            mib_s:
                mode === "complete" ? null : initial.expected_missing_bytes / 1048576 / elapsed_s,
            ...initial,
            uploaded_bytes,
            usage,
            sha256: actual_hash,
            version: engine === "libtorrent" ? JSON.parse(stdout).version : null,
        };
        records.push(result);
        console.log(JSON.stringify(result));
    } finally {
        clearTimeout(readiness_timeout);
        seed.kill();
        await seed.exited;
        rmSync(output, { recursive: true, force: true });
    }
}

try {
    fixture = build_fixture({ workspace, bytes_len, piece_len, variant });
    file_manifest = fixture_layout();
    make_source_root();
    for (let round = 0; round < rounds; round++) {
        const engines = round % 2 ? ["libtorrent", "zigtorrent"] : ["zigtorrent", "libtorrent"];
        for (const engine of engines) await run_trial(engine, round);
    }
} finally {
    try {
        writeFileSync(
            report_path,
            JSON.stringify(
                {
                    schema_version: 2,
                    created_at: new Date().toISOString(),
                    os: `${platform()} ${release()}`,
                    cpu: cpus()[0]?.model,
                    bun: Bun.version,
                    bytes_len,
                    piece_len,
                    mode,
                    seeder,
                    variant,
                    file_manifest,
                    rounds,
                    transport: utp ? "utp" : "tcp",
                    binary,
                    binary_sha256,
                    reference,
                    reference_sha256,
                    library,
                    library_sha256,
                    info_hash_sha256: fixture?.info_hash_sha256 ?? null,
                    scenario: `single ${utp ? "uTP" : "TCP"} peer on loopback, warm cache, verified output and fsync`,
                    rate_basis: "expected missing bytes divided by full process wall time",
                    records,
                },
                null,
                2,
            ) + "\n",
        );
    } finally {
        rmSync(workspace, { recursive: true, force: true });
    }
}
