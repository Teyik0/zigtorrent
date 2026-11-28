import { createHash } from "node:crypto";
import {
    mkdirSync,
    existsSync,
    readFileSync,
    writeFileSync,
    openSync,
    readSync,
    closeSync,
    copyFileSync,
    readdirSync,
    statfsSync,
} from "node:fs";
import { resolve, join } from "node:path";
import { pathToFileURL } from "node:url";
import { cpus, totalmem, loadavg, platform, release } from "node:os";
import { cases, coverage, type Case } from "./cases";
import { statistics } from "./summary";

const [binary_arg, reference_arg, library_arg, output_arg] = process.argv.slice(2);
if (!binary_arg || !reference_arg || !library_arg || !output_arg || platform() !== "darwin") {
    throw new Error("Usage (macOS): bun bench/suite/run.ts ZIG_BINARY REFERENCE DYLIB OUTPUT");
}
const binary = resolve(binary_arg),
    reference = resolve(reference_arg),
    library = resolve(library_arg);
const output = resolve(output_arg);
const phase_binary = resolve(binary, "..", "zig-phases");
const engine_phase_binary = resolve(binary, "..", "zig-engine-phases");
const rounds = Number(process.env.BENCH_ROUNDS ?? 4);
if (!Number.isInteger(rounds) || rounds < 2 || rounds > 8) throw new Error("Invalid rounds");
if (existsSync(output)) throw new Error("Use a new output directory");
const requested = process.env.BENCH_CASES?.split(",");
if (requested?.some((id) => !cases.some((value) => value.id === id))) {
    throw new Error("Unknown benchmark case");
}
const selected_cases = cases.filter((value) => !requested || requested.includes(value.id));
mkdirSync(join(output, "artifacts/sdk"), { recursive: true });
writeFileSync(join(output, "artifacts/package.json"), '{"type":"module"}\n');
mkdirSync(join(output, "logs"), { recursive: true });
const sdk_native = join(output, "artifacts/zigtorrent.node");
copyFileSync("sdk/native/zigtorrent.node", sdk_native);
for (const file of readdirSync("sdk/dist")) {
    if (file.endsWith(".js"))
        copyFileSync(join("sdk/dist", file), join(output, "artifacts/sdk", file));
}
const handoff = await Bun.build({
    entrypoints: ["bench/handoff/run.ts"],
    target: "bun",
    outdir: join(output, "artifacts"),
    naming: "handoff.js",
});
const fixture_build = await Bun.build({
    entrypoints: ["bench/v2/fixture.ts"],
    target: "node",
    outdir: join(output, "artifacts"),
    naming: "fixture.js",
});
if (!fixture_build.success) throw new Error("Fixture bundling failed");
if (!handoff.success) throw new Error("Handoff bundling failed");
const inputs = [
    binary,
    phase_binary,
    ...(selected_cases.some((value) => value.runner === "phases" && value.variant === "engine")
        ? [engine_phase_binary] : []),
    reference,
    library,
    sdk_native,
    join(output, "artifacts/fixture.js"),
    join(output, "artifacts/handoff.js"),
    join(output, "artifacts/package.json"),
    ...readdirSync(join(output, "artifacts/sdk")).map((file) =>
        join(output, "artifacts/sdk", file),
    ),
    ...source_paths("bench").filter((path) => !path.includes("/results/")),
    resolve("bench/suite/method.json"),
];
const fingerprints = inputs.map((path) => ({ path, sha256: hash(path) }));
const snapshot = Bun.spawnSync(["python3", "bench/suite/snapshot.py", output]);
if (snapshot.exitCode !== 0) throw new Error(snapshot.stderr.toString());
const results: object[] = [];
const auxiliary: object[] = [];
const host_load_start = loadavg();
const awake = Bun.spawn(["/usr/bin/caffeinate", "-is", "-w", String(process.pid)], {
    stdout: "ignore",
    stderr: "ignore",
});
const toolchain = [
    ["zig", "version"],
    [process.execPath, "--version"],
    ["node", "--version"],
    ["c++", "--version"],
    ["cmake", "--version"],
].map((command) => {
    const result = Bun.spawnSync(command);
    return {
        command,
        exit_code: result.exitCode,
        stdout: result.stdout.toString(),
        stderr: result.stderr.toString(),
    };
});

function source_paths(root: string): string[] {
    return readdirSync(root, { recursive: true })
        .map((path) => join(root, String(path)))
        .filter((path) => /\.(ts|mjs|zig|cc|hpp|py)$/.test(path));
}

function verify_inputs() {
    for (const input of fingerprints) {
        if (hash(input.path) !== input.sha256) throw new Error(`Input changed: ${input.path}`);
    }
}

function hash(path: string) {
    const fd = openSync(path, "r"),
        bytes = Buffer.alloc(65536),
        digest = createHash("sha256");
    try {
        for (;;) {
            const count = readSync(fd, bytes);
            if (count === 0) return digest.digest("hex");
            digest.update(bytes.subarray(0, count));
        }
    } finally {
        closeSync(fd);
    }
}

function command_for(value: Case, report: string) {
    const common = [
        binary,
        reference,
        library,
        report,
        String(value.size_mib),
        String(value.piece_kib),
        value.mode,
    ];
    if (value.runner === "phases")
        return [
            process.execPath,
            "bench/v1/run.ts",
            value.variant === "engine" ? engine_phase_binary : phase_binary,
            ...common.slice(1),
            "libtorrent",
        ];
    if (value.runner === "v1" || value.runner === "v2") {
        return [
            process.execPath,
            `bench/${value.runner}/run.ts`,
            ...common,
            value.seeder!,
            ...(value.variant ? [value.variant] : []),
        ];
    }
    if (value.runner === "utp")
        return [
            process.execPath,
            "bench/utp/run.ts",
            binary,
            report,
            String(value.size_mib),
            String(value.piece_kib),
            value.mode,
            reference,
        ];
    if (value.runner === "sdk" || value.runner === "cached") {
        const [runtime, mode] = value.mode.split(":");
        return [
            runtime === "bun" ? process.execPath : "node",
            `bench/sdk/${value.runner === "cached" ? "cached" : "run"}.mjs`,
            ...(value.runner === "cached" ? [] : [binary]),
            report,
            mode,
            ...(value.runner === "cached" ? [String(value.size_mib)] : []),
        ];
    }
    return [
        process.execPath,
        join(output, "artifacts/handoff.js"),
        binary,
        report,
        String(value.size_mib),
    ];
}

function summarize(report: { records: Record<string, unknown>[] }, expected_groups: number) {
    if (!Array.isArray(report.records) || report.records.length === 0)
        throw new Error("No samples");
    const groups = new Map<string, Record<string, unknown>[]>();
    for (const record of report.records) {
        if (record.warmup === true || (record.warmup === undefined && record.round === 0)) continue;
        const name = String(record.engine ?? record.transport ?? record.runtime ?? "SDK");
        const group = groups.get(name) ?? [];
        group.push(record);
        groups.set(name, group);
    }
    if (groups.size !== expected_groups) throw new Error("Missing comparison group");
    return [...groups].map(([name, rows]) => {
        if (rows.length !== rounds - 1) throw new Error(`Missing measured samples for ${name}`);
        if (
            rows.some(
                (row) =>
                    row.mode &&
                    String(row.mode).endsWith("stream") &&
                    (!row.priority_applied || !row.first_read_before_complete),
            )
        ) {
            throw new Error("Live prioritized reading was not observed");
        }
        const metrics: Record<string, unknown> = {};
        for (const key of [
            "elapsed_s",
            "export_ms",
            "mib_s",
            "cpu_s",
            "first_read_s",
            "handoff_ms",
            "seeding_s",
            "pause_ms",
            "resume_ms",
            "snapshot_latency_ms_max",
            "observed_rss_bytes_max",
        ]) {
            const values = rows
                .map((row) => row[key])
                .filter((value): value is number => typeof value === "number");
            if (values.length > 0) metrics[key] = statistics(values);
        }
        for (const field of ["usage", "source_usage"]) {
            const usages = rows.map((row) => row[field] as Record<string, number> | null);
            if (usages.every((value) => value)) {
                for (const key of ["user_s", "system_s", "rss_bytes"]) {
                    metrics[`${field}.${key}`] = statistics(usages.map((value) => value![key]));
                }
            }
        }
        for (const key of ["mib_s", "cpu_s_per_gib"]) {
            const values = rows
                .map(
                    (row) =>
                        (
                            row.analysis as {
                                window?: Record<string, number> | null;
                            } | null
                        )?.window?.[key],
                )
                .filter((value): value is number => value !== undefined);
            if (values.length > 0) metrics[`window.${key}`] = statistics(values);
        }
        return { name, metrics };
    });
}

async function run_auxiliary() {
    if (selected_cases.every((value) => value.runner === "cached")) return;
    for (const target of ["bench", "bench-rarest", "audit-io"]) {
        const command = ["zig", "build", target, "-Doptimize=ReleaseFast", "-j1"];
        const logfile = Bun.file(join(output, "logs", `${target}.log`));
        const child = Bun.spawn(command, {
            stdout: logfile,
            stderr: Bun.file(join(output, "logs", `${target}.stderr.log`)),
            timeout: 600000,
        });
        const exit_code = await child.exited;
        auxiliary.push({
            target,
            command,
            exit_code,
            scope:
                target === "audit-io"
                    ? "resource audit, not throughput"
                    : "internal microbenchmark",
        });
        console.log(`${exit_code === 0 ? "PASSED" : "FAILED"} ${target}`);
    }
}

async function execute(value: Case) {
    verify_inputs();
    const space = statfsSync(output);
    if (
        space.bavail * space.bsize <
        value.size_mib *
            1048576 *
            (value.runner === "cached" ? 1 : value.runner === "phases" ? 2 : 4) +
            268435456
    ) {
        return { id: value.id, status: "blocked-resources" };
    }
    const report = join(output, `${value.id}.json`),
        command = command_for(value, report);
    console.log(`START ${value.id}`);
    const started_wall_ms = Date.now();
    const started = performance.now();
    const logfile = Bun.file(join(output, "logs", `${value.id}.log`));
    const child = Bun.spawn(command, {
        stdout: logfile,
        stderr: Bun.file(join(output, "logs", `${value.id}.stderr.log`)),
        timeout: 900000,
        env: {
            ...process.env,
            BENCH_ROUNDS: String(rounds),
            BENCH_PHASES: value.runner === "phases" ? "1" : "0",
            BENCH_STEADY: value.runner === "phases" ? "1" : "0",
            BENCH_PROFILE_DIR: "",
            BENCH_REQUIRE_WINDOW:
                value.runner === "phases" && value.size_mib >= 1024 && value.mode === "fresh"
                    ? "1" : "0",
            BENCH_UDP_RELAY: value.relay ?? "",
            BENCH_IPV6: value.ipv6 ? "1" : "0",
            BENCH_V2_UTP: value.utp ? "1" : "0",
            BENCH_SEED_USAGE: value.source_usage ? "1" : "0",
            BENCH_SDK_NATIVE: sdk_native,
            BENCH_REFERENCE: reference,
            BENCH_V2_FIXTURE: pathToFileURL(join(output, "artifacts/fixture.js")).href,
            BENCH_SDK_MODULE: pathToFileURL(join(output, "artifacts/sdk/index.js")).href,
        },
    });
    const exit_code = await child.exited;
    const wall_s = (performance.now() - started) / 1000;
    const wall_clock_s = (Date.now() - started_wall_ms) / 1000;
    verify_inputs();
    let summary = null,
        error = null;
    if (exit_code === 0) {
        try {
            const expected_groups =
                value.runner === "utp"
                    ? value.relay
                        ? 2
                        : 3
                    : ["v1", "v2", "phases"].includes(value.runner)
                      ? 2
                      : 1;
            summary = summarize(JSON.parse(readFileSync(report, "utf8")), expected_groups);
        } catch (cause) {
            error = String(cause);
        }
    }
    if (Math.abs(wall_clock_s - wall_s) > 1) error = "Host clock discontinuity or sleep";
    const status = exit_code === 0 && error === null ? "passed" : "failed";
    console.log(`${status.toUpperCase()} ${value.id}`);
    return {
        id: value.id,
        ...(value.runner === "phases" ? {
            native_client_scope: value.variant === "engine" ? "native-engine" : "one-peer-client",
        } : {}),
        command,
        exit_code,
        status,
        error,
        summary,
        wall_s,
        wall_clock_s,
    };
}

try {
    await run_auxiliary();
    for (const value of selected_cases) {
        results.push(await execute(value));
        writeFileSync(join(output, "results.json"), JSON.stringify(results, null, 2) + "\n");
    }
} finally {
    awake.kill();
    await awake.exited;
    writeFileSync(
        join(output, "manifest.json"),
        JSON.stringify(
            {
                created_at: new Date().toISOString(),
                methodology: "Bun-style bounded sequential workloads",
                cpu: cpus()[0]?.model,
                cores: cpus().length,
                ram_bytes: totalmem(),
                os: `${platform()} ${release()}`,
                load_at_start: host_load_start,
                load_at_end: loadavg(),
                rounds,
                selected_cases: selected_cases.map((value) => value.id),
                toolchain,
                fingerprints,
                coverage,
                auxiliary,
                results,
            },
            null,
            2,
        ) + "\n",
    );
}
if (
    auxiliary.some((value) => (value as { exit_code: number }).exit_code !== 0) ||
    results.some((result) => (result as { status: string }).status !== "passed")
)
    process.exitCode = 1;
