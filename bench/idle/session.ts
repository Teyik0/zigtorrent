import { rmSync } from "node:fs";

const [engine_name = "zigtorrent", count_text = "0", kind = "seed", root = "", poll_text = "0"] =
    process.argv.slice(2);
if (!root || !["seed", "pause", "download", "transfer"].includes(kind)) {
    throw new Error("Usage: bun session.ts zigtorrent|libtorrent COUNT seed|download ROOT POLL_MS");
}
const seeder_port = 20000 + (process.pid % 20000);
const seeder =
    kind === "transfer"
        ? Bun.spawn(["bun", `${import.meta.dir}/seeder.ts`, count_text, root, String(seeder_port)], {
              env: process.env,
              stderr: "inherit",
              stdout: "pipe",
          })
        : undefined;
if (seeder) {
    const reader = seeder.stdout.getReader();
    let seen = "";
    while (!seen.includes("SEEDING")) {
        const { value, done } = await reader.read();
        if (done) throw new Error("seeder exited");
        seen += new TextDecoder().decode(value);
    }
    await Bun.sleep(1000);
}
const shared = {
    count: Number(count_text),
    dht: process.env.IDLE_DHT !== "0",
    kind,
    poll_ms: Number(poll_text),
    root,
    seeder_address: seeder ? `127.0.0.1:${seeder_port}` : undefined,
} as const;
const opened =
    engine_name === "none"
        ? { close: async () => {}, port: 0 }
        : engine_name === "sdk"
          ? ((await import(process.env.IDLE_SDK || "../../sdk/src/index.ts")),
            { close: async () => {}, port: 0 })
        : engine_name === "libtorrent"
        ? await (await import("./libtorrent_session.ts")).run_libtorrent({
              ...shared,
              binding_path: process.env.LIBTORRENT_NODE ?? "",
          })
        : await (await import("./zigtorrent_session.ts")).run_zigtorrent({
              ...shared,
              native_path: process.env.ZIGTORRENT_NODE,
          });
if (seeder) {
    seeder.kill("SIGKILL");
    await seeder.exited;
}
const watcher =
    process.env.IDLE_WATCH === "1" && opened.port !== 0
        ? Bun.spawn(
              ["bun", `${import.meta.dir}/watcher.ts`, count_text, root, `127.0.0.1:${opened.port}`],
              { env: process.env, stderr: "inherit", stdout: "pipe" }
          )
        : undefined;
if (watcher) {
    const reader = watcher.stdout.getReader();
    let seen = "";
    while (!seen.includes("SEEDING")) {
        const { value, done } = await reader.read();
        if (done) throw new Error("watcher exited");
        seen += new TextDecoder().decode(value);
    }
}
Bun.gc(true);
process.stdout.write("READY\n");
const stop = async () => {
    watcher?.kill("SIGKILL");
    await opened.close();
    for (let index = 0; index < shared.count; index += 1) {
        rmSync(`${root}/download-${process.pid}-${index}`, { force: true, recursive: true });
    }
    process.exit(0);
};
process.on("SIGTERM", stop);
process.on("SIGINT", stop);
setInterval(() => {}, 1 << 30);
