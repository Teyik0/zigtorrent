import { Relay, relay_modes, parse_relay_delay, type RelayMode } from "./relay";
import { parse_usage } from "./usage";
import { trial_order, parse_order_offset } from "./order";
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
    statfsSync,
    renameSync,
} from "node:fs";
import { tmpdir, platform, release, cpus } from "node:os";
import { resolve, join } from "node:path";

const [binary_arg, report_arg, size_arg, piece_arg, mode_arg, lt_arg] = process.argv.slice(2);
if (!binary_arg || !report_arg || platform() !== "darwin") {
    throw new Error(
        "Usage (macOS): bun bench/utp/run.ts " +
            "ZIG_BINARY REPORT_JSON [SIZE_MIB PIECE_KIB MODE LIBTORRENT_CLIENT]",
    );
}
const ipv6 = process.env.BENCH_IPV6 === "1";
const endpoint_ip = ipv6 ? "[::1]" : "127.0.0.1";
const mode = mode_arg ?? "fresh";
if (!["fresh", "half"].includes(mode)) throw new Error("Invalid MODE");
const rounds = Number(process.env.BENCH_ROUNDS ?? 7);
const order_offset = parse_order_offset(process.env.BENCH_ORDER_OFFSET);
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
if (((size_mib * 1024) / piece_kib) * 20 + 128 > 1024 * 1024) {
    throw new Error("Fixture piece hashes exceed the CLI metadata budget");
}
const binary = resolve(binary_arg);
const reference = lt_arg ? resolve(lt_arg) : null;
const measure_seed = process.env.BENCH_MEASURE_SEED === "1";
if (measure_seed && (!reference || ipv6 || mode !== "fresh")) {
    throw new Error("Source measurement requires a native reference, IPv4 and fresh mode");
}
const seeder = process.env.BENCH_UTP_SOURCE ?? "zig";
if (!["zig", "libtorrent"].includes(seeder)) throw new Error("Invalid uTP source");
if (seeder === "libtorrent" && (!reference || ipv6)) {
    throw new Error("The independent source currently requires IPv4 and a reference binary");
}
const seed_binary =
    seeder === "libtorrent" ? reference! : resolve(process.env.BENCH_UTP_SEED_BINARY ?? binary);
const seed_binary_sha256 = digest_file(seed_binary);
const report_path = resolve(report_arg);
const binary_sha256 = digest_file(binary);
const phases_binary = process.env.BENCH_UTP_PHASES ? resolve(process.env.BENCH_UTP_PHASES) : null;
const phases_binary_sha256 = phases_binary ? digest_file(phases_binary) : null;
if (phases_binary && ipv6) throw new Error("Instrumented reference currently requires IPv4");
const reference_sha256 = reference ? digest_file(reference) : null;
const alternate_arg = process.env.BENCH_UTP_COMPARE_BINARY;
const alternate_binary = alternate_arg ? resolve(alternate_arg) : null;
if (alternate_binary && (measure_seed || phases_binary || ipv6 ||
    seeder !== "libtorrent" || !reference)) {
    throw new Error("Binary comparison requires an uninstrumented IPv4 native libtorrent source");
}
const alternate_binary_sha256 = alternate_binary ? digest_file(alternate_binary) : null;
const relay_mode = process.env.BENCH_UDP_RELAY;
if (relay_mode && !relay_modes.some((mode) => mode === relay_mode)) {
    throw new Error("Invalid relay mode");
}
if (relay_mode && ipv6) throw new Error("Relay is IPv4-only");
const relay_delay_ms = parse_relay_delay(process.env.BENCH_UDP_DELAY_MS, relay_mode);
const bytes_len = size_mib * 1024 * 1024;
const piece_len = piece_kib * 1024;
const temporary_path = tmpdir();
const filesystem = statfsSync(temporary_path);
const available_bytes = filesystem.bavail * filesystem.bsize;
const required_bytes = bytes_len * 2 + 256 * 1024 * 1024;
if (available_bytes < required_bytes) {
    throw new Error(
        `Insufficient benchmark disk space: need ${required_bytes} bytes, ` +
            `${available_bytes} available in ${temporary_path}`,
    );
}
const workspace = mkdtempSync(join(temporary_path, "zigtorrent-bench-utp-"));
const torrent_path = join(workspace, "fixture.torrent");
const source_path = join(workspace, "source-root", "payload");
let expected_hash = "";
const records: object[] = [];
const failed_trials: object[] = [];
const transports = alternate_binary
    ? ["utp", "utp-alt", "lt-utp"]
    : measure_seed
    ? ["lt-utp"]
    : relay_mode
    ? reference
        ? ["utp", "lt-utp"]
        : ["utp"]
    : reference
      ? ["utp", "tcp", "lt-utp"]
      : ["utp", "tcp"];

function write_all(descriptor: number, buffer: Uint8Array) {
    let written = 0;
    while (written < buffer.length) {
        const count = writeSync(descriptor, buffer.subarray(written));
        if (count === 0) throw new Error("File write made no progress");
        written += count;
    }
}

function digest_file(path: string) {
    const buffer = Buffer.alloc(65536);
    const hash = createHash("sha256");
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
    return hash.digest("hex");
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
    writeFileSync(
        torrent_path,
        Buffer.concat([
            Buffer.from(
                `d4:info${
                    `d6:lengthi${bytes_len}e4:name7:payload` +
                    `12:piece lengthi${piece_len}e6:pieces${hashes.length * 20}:`
                }`,
            ),
            Buffer.concat(hashes),
            Buffer.from("ee"),
        ]),
    );
    mkdirSync(join(workspace, "source-root"));
    renameSync(join(workspace, "source"), source_path);
    return hash.digest("hex");
}

function prepare_output(transport: string, trial: string) {
    const output = join(workspace, trial, "output");
    const target = join(output, "payload");
    mkdirSync(output, { recursive: true });
    if (mode === "half") {
        copyFileSync(source_path, target);
        const existing_bytes = Math.floor(bytes_len / 2 / piece_len) * piece_len;
        truncateSync(target, existing_bytes);
        const descriptor = openSync(target, "r+");
        try {
            fsyncSync(descriptor);
        } finally {
            closeSync(descriptor);
        }
        return {
            existing_bytes,
            expected_missing_bytes: bytes_len - existing_bytes,
        };
    }
    if (mode === "half") copyFileSync(source_path, target);
    return { existing_bytes: 0, expected_missing_bytes: bytes_len };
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
    const match = text.match(ipv6 ? /listening: \[::1\]:(\d+)/ : /listening: 127\.0\.0\.1:(\d+)/);
    if (!match) throw new Error(`Unexpected seeder output: ${text}`);
    return match[1];
}

function commands(transport: string, trial: string, port: string) {
    const utp = transport !== "tcp";
    const seed_command =
        seeder === "libtorrent"
            ? [reference!, utp ? "seed-utp" : "seed", torrent_path, join(workspace, "source-root")]
            : utp
              ? [seed_binary, "seed-utp", torrent_path, `${endpoint_ip}:0`, source_path, "60000"]
              : [seed_binary, "seed", torrent_path, `${endpoint_ip}:0`, source_path, "120000"];
    const output = join(workspace, trial, "output", "payload");
    const client_command =
        transport === "lt-utp"
            ? [
                  reference!,
                  torrent_path,
                  join(workspace, trial, "output"),
                  port,
                  phases_binary ? "utp-phases" : ipv6 ? "utp6" : "utp",
              ]
            : utp
              ? [
                    phases_binary ?? (transport === "utp-alt" ? alternate_binary! : binary),
                    mode === "fresh" ? "fetch-utp" : "resume-utp",
                    torrent_path,
                    `${endpoint_ip}:${port}`,
                    output,
                    "60000",
                ]
              : [
                    binary,
                    mode === "fresh" ? "fetch" : "resume",
                    torrent_path,
                    `${endpoint_ip}:${port}`,
                    output,
                    "120000",
                ];
    return { seed_command, client_command };
}

async function stop_seeder(seed: Bun.Subprocess<"pipe", "pipe", "pipe">, expected_bytes: number) {
    if (measure_seed) return stop_measured_seeder(seed);
    if (seeder === "libtorrent") {
        seed.stdin.write("stop\n");
        await seed.stdin.flush();
        seed.stdin.end();
        const [code, stderr] = await Promise.all([seed.exited, new Response(seed.stderr).text()]);
        if (code !== 0) throw new Error(`Source failed (${code}): ${stderr}`);
        const uploaded = stderr.match(/^\{"uploaded_bytes":(\d+)\}$/m)?.[1];
        if (uploaded === undefined || Number(uploaded) !== expected_bytes) {
            throw new Error(`Unexpected source payload: ${stderr}`);
        }
        return {
            uploaded_bytes: Number(uploaded),
            usage: null,
            time_report: null,
            exit_code: code,
            stop_requested: false,
        };
    }
    abort_seeder(seed);
    const code = await seed.exited;
    return {
        uploaded_bytes: null,
        usage: null,
        time_report: null,
        exit_code: code,
        stop_requested: true,
    };
}

async function stop_measured_seeder(seed: Bun.Subprocess<"pipe", "pipe", "pipe">) {
    let stop_requested = false;
    if (seed.exitCode === null) {
        try {
            process.kill(-seed.pid, "SIGINT");
            stop_requested = true;
        } catch (cause) {
            if ((cause as NodeJS.ErrnoException).code !== "ESRCH") throw cause;
        }
    }
    const timeout = setTimeout(() => abort_seeder(seed), 1000);
    try {
        const [code, stderr] = await Promise.all([seed.exited, new Response(seed.stderr).text()]);
        if (code !== 0 && !(stop_requested && code === 130)) {
            throw new Error(`Measured source failed (${code}): ${stderr}`);
        }
        return {
            uploaded_bytes: null,
            usage: parse_usage(stderr),
            time_report: stderr,
            exit_code: code,
            stop_requested,
        };
    } finally {
        clearTimeout(timeout);
    }
}

function abort_seeder(seed: Bun.Subprocess<"pipe", "pipe", "pipe">) {
    if (seed.exitCode !== null) return;
    if (!measure_seed) {
        seed.kill();
        return;
    }
    try {
        process.kill(-seed.pid, "SIGKILL");
    } catch (cause) {
        if ((cause as NodeJS.ErrnoException).code !== "ESRCH") throw cause;
    }
}

async function measure_client(command: string[]) {
    const started_wall_ms = Date.now();
    const started_ms = performance.now();
    const child = Bun.spawn(["/usr/bin/time", "-l", ...command], {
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
    const wall_clock_s = (Date.now() - started_wall_ms) / 1000;
    if (Math.abs(elapsed_s - wall_clock_s) > 1) {
        throw new Error("Host clock discontinuity or sleep");
    }
    return { stdout, stderr, code, elapsed_s, wall_clock_s };
}

function parse_phases(stdout: string) {
    const phases = JSON.parse(stdout);
    if (
        !Array.isArray(phases.samples) ||
        phases.samples.length < 2 ||
        phases.samples.length > 16384
    )
        throw new Error("Invalid phase sample count");
    let wall_s = 0;
    let cpu_s = 0;
    for (const sample of phases.samples) {
        if (
            !Number.isFinite(sample.wall_s) ||
            !Number.isFinite(sample.cpu_s) ||
            sample.wall_s < wall_s ||
            sample.cpu_s < cpu_s ||
            !Number.isSafeInteger(sample.bytes) ||
            sample.bytes < 0 ||
            sample.bytes > bytes_len ||
            typeof sample.phase !== "string"
        ) {
            throw new Error("Invalid phase observation");
        }
        wall_s = sample.wall_s;
        cpu_s = sample.cpu_s;
    }
    const last = phases.samples.at(-1);
    if (last.phase !== "completed" || last.bytes !== bytes_len) {
        throw new Error("Incomplete instrumented transfer");
    }
    return phases;
}

type TrialContext = {
    transport: string;
    round: number;
    trial: string;
    port: string;
    initial: ReturnType<typeof prepare_output>;
    seed_started_ms: number;
    seed_started_wall_ms: number;
    relay?: Relay;
};

async function complete_trial(
    seed: Bun.Subprocess<"pipe", "pipe", "pipe">,
    context: TrialContext,
) {
    const { transport, round, trial, port, initial, relay } = context;
    const { seed_started_ms, seed_started_wall_ms } = context;
    const client_command = commands(transport, trial, port).client_command;
    const { stdout, stderr, code, elapsed_s, wall_clock_s } = await measure_client(
        client_command,
    );
    if (code !== 0) {
        abort_seeder(seed);
        await seed.exited;
        const seed_error = await new Response(seed.stderr).text();
        failed_trials.push({
            transport, round, exit_code: code, elapsed_s,
            client_stderr: stderr, client_stdout: stdout, source_stderr: seed_error,
            relay: relay ? { mode: relay_mode, ...relay.statistics } : null,
        });
        throw new Error(
            `${transport} client failed (${code}): ${stderr} ${stdout} ` +
                `Seeder: ${seed_error}`,
        );
    }
    const source = await stop_seeder(seed, initial.expected_missing_bytes);
    const source_elapsed_s = (performance.now() - seed_started_ms) / 1000;
    const source_wall_clock_s = (Date.now() - seed_started_wall_ms) / 1000;
    if (measure_seed && Math.abs(source_elapsed_s - source_wall_clock_s) > 1) {
        throw new Error("Source clock discontinuity or sleep");
    }
    const output_file = join(workspace, trial, "output", "payload");
    if (statSync(output_file).size !== bytes_len) {
        throw new Error(`Output length mismatch for ${transport}`);
    }
    const actual_hash = digest_file(output_file);
    if (actual_hash !== expected_hash) throw new Error(`${transport}: output hash mismatch`);
    const usage = parse_usage(stderr);
    const phases = transport !== "tcp" && phases_binary ? parse_phases(stdout) : null;
    const result = {
        transport,
        client_binary: client_command[0],
        client_binary_sha256: transport === "lt-utp"
            ? reference_sha256
            : transport === "utp-alt"
              ? alternate_binary_sha256
              : transport === "utp" && phases_binary
                ? phases_binary_sha256
                : binary_sha256,
        round,
        warmup: round === 0 && rounds > 1,
        elapsed_s,
        wall_clock_s,
        mib_s: initial.expected_missing_bytes / 1048576 / elapsed_s,
        expected_missing_bytes: initial.expected_missing_bytes,
        uploaded_bytes: source.uploaded_bytes,
        source_usage: source.usage,
        source_time_report: source.time_report,
        source_exit_code: source.exit_code,
        source_stop_requested: source.stop_requested,
        source_elapsed_s: measure_seed ? source_elapsed_s : null,
        source_wall_clock_s: measure_seed ? source_wall_clock_s : null,
        usage,
        time_report: stderr,
        instrumented: phases !== null,
        phases,
        relay: relay ? { mode: relay_mode, ...relay.statistics } : null,
        sha256: actual_hash,
        version: transport === "lt-utp" ? JSON.parse(stdout).version : null,
    };
    return result;
}

async function run_trial(transport: string, round: number) {
    const trial = `${transport}-${round}`;
    const initial = prepare_output(transport, trial);
    const { seed_command } = commands(transport, trial, "0");
    const seed_started_ms = performance.now();
    const seed_started_wall_ms = Date.now();
    const measured_seed_command = measure_seed
        ? ["/usr/bin/time", "-l", ...seed_command]
        : seed_command;
    const seed = Bun.spawn(measured_seed_command, {
        stdin: "pipe",
        stdout: "pipe",
        stderr: "pipe",
        detached: measure_seed,
    });
    const readiness_timeout = setTimeout(() => abort_seeder(seed), 120_000);
    let relay: Relay | undefined;
    try {
        let port = await read_address(seed.stdout).catch(async (error: Error) => {
            const seed_error = await new Response(seed.stderr).text();
            throw new Error(`Seeder readiness failed (${error.message}): ${seed_error}`);
        });
        if (relay_mode) {
            relay = new Relay(Number(port), relay_mode as RelayMode, {
                delay_ms: relay_mode === "delay" ? relay_delay_ms : undefined,
            });
            port = String(await relay.start());
        }
        const result = await complete_trial(seed, {
            transport,
            round,
            trial,
            port,
            initial,
            seed_started_ms,
            seed_started_wall_ms,
            relay,
        });
        records.push(result);
        console.log(JSON.stringify(result));
    } finally {
        clearTimeout(readiness_timeout);
        try {
            if (relay) await relay.close();
        } finally {
            abort_seeder(seed);
            await seed.exited;
            rmSync(join(workspace, trial), { recursive: true, force: true });
        }
    }
}

try {
    expected_hash = make_fixture();
    for (let round = 0; round < rounds; round++) {
        const order = trial_order(transports, order_offset + Math.max(0, round - 1));
        for (const transport of order) await run_trial(transport, round);
    }
    if (
        digest_file(binary) !== binary_sha256 ||
        (alternate_binary && digest_file(alternate_binary) !== alternate_binary_sha256) ||
        digest_file(seed_binary) !== seed_binary_sha256 ||
        (phases_binary && digest_file(phases_binary) !== phases_binary_sha256) ||
        (reference && digest_file(reference) !== reference_sha256)
    ) {
        throw new Error("A benchmark input binary changed during collection");
    }
} finally {
    try {
        writeFileSync(
            report_path,
            JSON.stringify(
                {
                    schema_version: alternate_binary ? 4 : 3,
                    created_at: new Date().toISOString(),
                    os: `${platform()} ${release()}`,
                    cpu: cpus()[0]?.model,
                    bun: Bun.version,
                    bytes_len,
                    piece_len,
                    mode,
                    relay_mode: relay_mode ?? null,
                    relay_delay_ms: relay_mode === "delay" ? relay_delay_ms : null,
                    storage_preflight: { available_bytes, required_bytes },
                    binary,
                    binary_sha256,
                    alternate_binary,
                    alternate_binary_sha256,
                    comparison_policy: alternate_binary
                        ? "three native clients share the same source fixture in each block"
                        : null,
                    phases_binary,
                    phases_binary_sha256,
                    reference,
                    reference_sha256,
                    seeder,
                    measure_seed,
                    source_measurement: measure_seed
                        ? "native process through receiver exit; " +
                          "SIGINT stop without waiting for teardown"
                        : null,
                    seed_binary,
                    seed_binary_sha256,
                    rounds,
                    order_policy: "six permutations after warmup; alternating for pairs",
                    order_offset,
                    ipv6,
                    scenario: "single loopback peer, warm cache, verified output and fsync",
                    rate_basis: "expected missing bytes divided by full process wall time",
                    records,
                    failed_trials,
                },
                null,
                2,
            ) + "\n",
        );
    } finally {
        rmSync(workspace, { recursive: true, force: true });
    }
}
