import { dlopen, ptr } from "bun:ffi";
import { rmSync } from "node:fs";

const [engine = "zigtorrent", count_text = "1", mode = "download", root = ""] = process.argv.slice(2);
if (!root || !["download", "upload"].includes(mode)) {
    throw new Error("Usage: IDLE_BYTES=N bun throughput.ts zigtorrent|libtorrent COUNT download|upload ROOT");
}
const libproc = dlopen("/usr/lib/libSystem.B.dylib", {
    proc_pid_rusage: { args: ["i32", "i32", "ptr"], returns: "i32" },
});
function usage() {
    const buffer = new BigUint64Array(64);
    libproc.symbols.proc_pid_rusage(process.pid, 4, ptr(buffer));
    return { footprint: Number(buffer[9]), wakeups: Number(buffer[5]) };
}
const count = Number(count_text);
const bytes = Number(process.env.IDLE_BYTES ?? 4 * 1024 * 1024);
const port = 20000 + (process.pid % 20000);

async function wait_line(child: { stdout: ReadableStream<Uint8Array> }, marker: string) {
    const reader = child.stdout.getReader();
    let seen = "";
    while (!seen.includes(marker)) {
        const { value, done } = await reader.read();
        if (done) throw new Error(`peer exited before ${marker}`);
        seen += new TextDecoder().decode(value);
    }
    reader.releaseLock();
}

const peer_options = { env: process.env, stderr: "inherit" as const, stdout: "pipe" as const };
const seeder =
    mode === "download"
        ? Bun.spawn(["bun", `${import.meta.dir}/seeder.ts`, count_text, root, String(port)], peer_options)
        : undefined;
if (seeder) {
    await wait_line(seeder, "SEEDING");
    await Bun.sleep(1000);
}
const shared = {
    count,
    dht: false,
    kind: mode === "download" ? ("transfer" as const) : ("seed" as const),
    poll_ms: 250,
    root,
    seeder_address: seeder ? `127.0.0.1:${port}` : undefined,
};
let peak = 0;
const sampler = setInterval(() => {
    peak = Math.max(peak, usage().footprint);
}, 50);
const start_usage = usage();
const cpu_start = process.cpuUsage();
const started = performance.now();
const opened =
    engine === "libtorrent"
        ? await (await import("./libtorrent_session.ts")).run_libtorrent({
              ...shared,
              binding_path: process.env.LIBTORRENT_NODE ?? "",
          })
        : await (await import("./zigtorrent_session.ts")).run_zigtorrent({
              ...shared,
              native_path: process.env.ZIGTORRENT_NODE,
          });
if (mode === "upload") {
    const leecher = Bun.spawn(
        ["bun", `${import.meta.dir}/leecher.ts`, count_text, root, `127.0.0.1:${opened.port}`],
        peer_options
    );
    await wait_line(leecher, "DONE");
    await leecher.exited;
}
const elapsed_ms = performance.now() - started;
const cpu = process.cpuUsage(cpu_start);
const end_usage = usage();
clearInterval(sampler);
peak = Math.max(peak, end_usage.footprint);
seeder?.kill("SIGKILL");
await seeder?.exited;
const total_mb = (count * bytes) / (1024 * 1024);
process.stdout.write(
    `${JSON.stringify({
        engine,
        mode,
        count,
        total_mb,
        elapsed_ms: Math.round(elapsed_ms),
        throughput_mb_s: Number((total_mb / (elapsed_ms / 1000)).toFixed(1)),
        cpu_ms: Math.round((cpu.user + cpu.system) / 1000),
        cpu_ms_per_mb: Number(((cpu.user + cpu.system) / 1000 / total_mb).toFixed(2)),
        peak_footprint_mb: Number((peak / (1024 * 1024)).toFixed(1)),
        wakeups: end_usage.wakeups - start_usage.wakeups,
    })}\n`
);
if (process.env.IDLE_THREAD_DIR) {
    const dir = process.env.IDLE_THREAD_DIR;
    const ps = Bun.spawn(["ps", "-M", "-p", String(process.pid)], { stdout: "pipe" });
    await Bun.write(`${dir}/${engine}-${mode}.ps`, await new Response(ps.stdout).text());
    const sampled = Bun.spawn(["sample", String(process.pid), "1", "-file", `${dir}/${engine}-${mode}.sample`], {
        stdout: "ignore",
    });
    await sampled.exited;
}
await opened.close();
for (let index = 0; index < count; index += 1) {
    rmSync(`${root}/download-${process.pid}-${index}`, { force: true, recursive: true });
}
process.exit(0);
