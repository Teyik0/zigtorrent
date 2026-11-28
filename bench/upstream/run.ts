import { mkdirSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { resolve, join } from "node:path";
import { createHash } from "node:crypto";

const [source_arg, build_arg, output_arg, reuse_arg] = process.argv.slice(2);
if (!source_arg || !build_arg || !output_arg || (reuse_arg && reuse_arg !== "--reuse-build")) {
    throw new Error("Usage: bun bench/upstream/run.ts SOURCE BUILD OUTPUT [--reuse-build]");
}
const source = resolve(source_arg);
const build = resolve(build_arg);
const output = resolve(output_arg);
mkdirSync(output, { recursive: true });
const revision = Bun.spawnSync(["git", "-C", source, "rev-parse", "HEAD"]);
const dirty = Bun.spawnSync(["git", "-C", source, "status", "--porcelain"]);
if (revision.exitCode !== 0 || dirty.exitCode !== 0 || dirty.stdout.length !== 0) {
    throw new Error("Official tests require a clean pinned upstream checkout");
}
const commit = revision.stdout.toString().trim();
if (commit !== "6da363d2994f17c0b3c0450d124cf73a31a73847") {
    throw new Error("Unreviewed libtorrent revision");
}
const steps: object[] = [];
async function execute(name: string, command: string[]) {
    const logfile = Bun.file(join(output, `${name}.log`));
    const start = performance.now();
    const process = Bun.spawn(command, {
        stdout: logfile,
        stderr: logfile,
        timeout: 3_600_000,
    });
    const exit_code = await process.exited;
    steps.push({ name, command, exit_code, elapsed_s: (performance.now() - start) / 1000 });
    return exit_code;
}
try {
    if (!reuse_arg) {
        if (
            (await execute("configure", [
                "cmake",
                "-S",
                "bench/upstream",
                "-B",
                build,
                `-DUPSTREAM_SOURCE=${source}`,
                "-DCMAKE_BUILD_TYPE=Release",
            ])) !== 0
        ) {
            throw new Error("Official test configuration failed");
        }
        if ((await execute("build", ["cmake", "--build", build, "-j2"])) !== 0) {
            throw new Error("Official test build failed");
        }
    }
    const discovery = Bun.spawnSync(["ctest", "--test-dir", build, "--show-only=json-v1"]);
    if (discovery.exitCode !== 0) throw new Error("CTest discovery failed");
    writeFileSync(join(output, "discovery.json"), discovery.stdout);
    process.exitCode = await execute("ctest", [
        "ctest",
        "--test-dir",
        build,
        "--output-on-failure",
        "--timeout",
        "180",
        "-j2",
        "--output-junit",
        join(output, "ctest.xml"),
    ]);
} finally {
    const cache = join(build, "CMakeCache.txt");
    const cmake = existsSync(cache) ? readFileSync(cache) : null;
    writeFileSync(
        join(output, "manifest.json"),
        JSON.stringify(
            {
                source,
                commit,
                source_clean: true,
                build,
                reused_build: Boolean(reuse_arg),
                steps,
                cmake_cache_sha256: cmake ? createHash("sha256").update(cmake).digest("hex") : null,
                scope: "unmodified C++ tests with their own static library; WebTorrent OFF",
                proves_zig_compatibility: false,
            },
            null,
            2,
        ) + "\n",
    );
    if (cmake) writeFileSync(join(output, "CMakeCache.txt"), cmake);
}
