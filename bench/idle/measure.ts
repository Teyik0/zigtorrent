import { dlopen, ptr } from "bun:ffi";
import { mkdirSync } from "node:fs";

const libproc = dlopen("/usr/lib/libSystem.B.dylib", {
    proc_pid_rusage: { args: ["i32", "i32", "ptr"], returns: "i32" },
});
const rusage_info_v4 = 4;

type Usage = { idle_wakeups: number; interrupt_wakeups: number; footprint_bytes: number };

function usage(pid: number): Usage {
    const buffer = new BigUint64Array(64);
    const status = libproc.symbols.proc_pid_rusage(pid, rusage_info_v4, ptr(buffer));
    if (status !== 0) throw new Error(`proc_pid_rusage failed for ${pid}`);
    return {
        footprint_bytes: Number(buffer[9]),
        idle_wakeups: Number(buffer[4]),
        interrupt_wakeups: Number(buffer[5]),
    };
}

async function text(command: string[]): Promise<string> {
    const child = Bun.spawn(command, { stderr: "pipe", stdout: "pipe" });
    const output = await new Response(child.stdout).text();
    await child.exited;
    return output;
}

function megabytes(value: string): number {
    const match = /([\d.]+)([KMG]?)/u.exec(value);
    if (!match) return 0;
    const scale = { "": 1 / (1024 * 1024), G: 1024, K: 1 / 1024, M: 1 }[match[2] as "" | "K" | "M" | "G"];
    return Number(match[1]) * scale;
}

function vm_allocate(summary: string) {
    const line = summary.split("\n").find((row) => row.startsWith("VM_ALLOCATE "));
    if (!line) return { virtual_mb: 0, resident_mb: 0, dirty_mb: 0, swapped_mb: 0, regions: 0 };
    const fields = line.slice("VM_ALLOCATE".length).trim().split(/\s+/u);
    return {
        dirty_mb: megabytes(fields[2] ?? "0"),
        regions: Number(fields.at(-1)),
        resident_mb: megabytes(fields[1] ?? "0"),
        swapped_mb: megabytes(fields[3] ?? "0"),
        virtual_mb: megabytes(fields[0] ?? "0"),
    };
}

async function cpu_and_threads(pid: number, seconds: number) {
    const output = await text([
        "top", "-l", "2", "-s", String(seconds), "-pid", String(pid), "-stats", "pid,cpu,th",
    ]);
    const rows = output.split("\n").filter((row) => row.trim().startsWith(`${pid} `));
    const fields = (rows.at(-1) ?? "").trim().split(/\s+/u);
    return { cpu_percent: Number(fields[1]), threads: Number.parseInt(fields[2] ?? "0", 10) };
}

async function measure(engine: string, count: number, kind: string, poll_ms: number) {
    const root = process.env.IDLE_ROOT ?? "/tmp/zigtorrent-idle";
    mkdirSync(root, { recursive: true });
    const child = Bun.spawn(
        ["bun", `${import.meta.dir}/session.ts`, engine, String(count), kind, root, String(poll_ms)],
        { env: process.env, stderr: "inherit", stdout: "pipe" }
    );
    const reader = child.stdout.getReader();
    let seen = "";
    while (!seen.includes("READY")) {
        const { value, done } = await reader.read();
        if (done) throw new Error(`session exited before READY (${engine} ${count})`);
        seen += new TextDecoder().decode(value);
    }
    const settle_s = Number(process.env.IDLE_SETTLE_S ?? 20);
    const window_s = Number(process.env.IDLE_WINDOW_S ?? 20);
    await Bun.sleep(settle_s * 1000);
    const before = usage(child.pid);
    const sampled = await cpu_and_threads(child.pid, window_s);
    const after = usage(child.pid);
    const elapsed_s = window_s;
    const summary = await text(["vmmap", "-summary", String(child.pid)]);
    if (process.env.IDLE_VMMAP_DIR) {
        await Bun.write(`${process.env.IDLE_VMMAP_DIR}/${engine}-${kind}-${count}-${poll_ms}.vmmap`,
            await text(["vmmap", "-noCoalesce", String(child.pid)]));
    }
    const result = {
        count,
        engine,
        kind,
        poll_ms,
        footprint_mb: after.footprint_bytes / (1024 * 1024),
        idle_wakeups_per_s: (after.idle_wakeups - before.idle_wakeups) / elapsed_s,
        interrupt_wakeups_per_s: (after.interrupt_wakeups - before.interrupt_wakeups) / elapsed_s,
        ...sampled,
        vm_allocate: vm_allocate(summary),
    };
    child.kill("SIGTERM");
    await child.exited;
    return result;
}

const [engines = "zigtorrent", counts = "0,1,8,32", kind = "seed", poll = "0"] = process.argv.slice(2);
for (const engine of engines.split(",")) {
    for (const count of counts.split(",").map(Number)) {
        const result = await measure(engine, count, kind, Number(poll));
        process.stdout.write(`${JSON.stringify(result)}\n`);
    }
}
