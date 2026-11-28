import assert from "node:assert/strict";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { create_engine } from "@zigtorrent/sdk";

const engine_rounds = 12;
const ticks_per_engine = 200;
const idle_cycles = 200;
const gap_ms_max = 40;
const deadline_ms = 10_000;
let answered = 0;
let gap_state = 1;

interface Reply<T> {
    data: T | null;
    error: unknown;
}

function next_gap_ms(): number {
    gap_state = (gap_state * 48_271) % 2_147_483_647;
    return gap_state % gap_ms_max;
}

async function answer<T>(label: string, promise: Promise<Reply<T>>): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const late = new Promise<never>((_resolve, reject) => {
        timer = setTimeout(
            () => reject(new Error(`UnansweredCommand:${label}:${answered}`)),
            deadline_ms
        );
    });
    try {
        const reply = await Promise.race([promise, late]);
        assert.equal(reply.error, null, label);
        answered += 1;
        return reply.data as T;
    } finally {
        clearTimeout(timer);
    }
}

async function open() {
    const api = await answer("open", create_engine({ network_autostart: false }));
    assert(api);
    return api;
}

async function stress(root: string, round: number): Promise<void> {
    const api = await open();
    const source_path = join(root, `source-${round}`);
    await writeFile(source_path, new Uint8Array(100_000).fill(round + 1));
    await answer("listen", api.listen_tcp({ listen_address: "127.0.0.1:0" }));
    const torrent = await answer(
        "create",
        api.create_torrent({ path: source_path, piece_length_bytes: 16_384 })
    );
    const handle = await answer("start_seed", api.start_seed({ source_path, torrent }));
    for (let tick = 0; tick < ticks_per_engine; tick += 1) {
        await answer("post", api.post_torrent_updates());
        await answer("pop", api.pop_alerts());
        await answer("status", api.torrent_status(handle));
        await Promise.all([
            answer("availability", api.availability(handle)),
            answer("file_progress", api.file_progress(handle)),
            answer("peer_info", api.peer_info(handle)),
            answer("trackers", api.trackers(handle)),
        ]);
        await answer("session_stats", api.session_stats());
        await delay(next_gap_ms());
    }
    await answer("close", api.close());
}

const root = await mkdtemp(join(tmpdir(), "zt-command-wakeup-"));
try {
    for (let cycle = 0; cycle < idle_cycles; cycle += 1) {
        const api = await open();
        await delay(next_gap_ms() / 8);
        await answer("close", api.close());
    }
    for (let round = 0; round < engine_rounds; round += 1) {
        await stress(root, round);
    }
    console.log(JSON.stringify({ answered, idle_cycles, result: "passed" }));
} catch (cause) {
    console.error(cause);
    process.exit(1);
} finally {
    await rm(root, { force: true, recursive: true });
}
