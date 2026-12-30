import { renameSync, writeFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { Worker, isMainThread } from "node:worker_threads";
import { replace_file } from "../sdk/tests/replace_file.ts";
if (isMainThread) {
    writeFileSync("race", "0");
    const worker = new Worker(new URL(import.meta.url));
    let stop = false;
    worker.on("message", (line) => console.log(`RACE ${line}`));
    worker.on("exit", () => { stop = true; });
    let reads = 0;
    while (!stop) {
        await readFile("race", "utf8").catch(() => null);
        reads += 1;
    }
    console.log(`RACE reads ${reads}`);
} else {
    const { parentPort } = await import("node:worker_threads");
    for (const [name, swap] of [["renameSync", renameSync], ["replace_file", replace_file]] as const) {
        const codes: Record<string, number> = {};
        for (let index = 0; index < 5000; index += 1) {
            writeFileSync("race.tmp", `${index}`);
            try { swap("race.tmp", "race"); } catch (cause) {
                const code = String((cause as NodeJS.ErrnoException).code);
                codes[code] = (codes[code] ?? 0) + 1;
            }
        }
        parentPort?.postMessage(`${name} 5000 swaps, refused ${JSON.stringify(codes)}`);
    }
}
