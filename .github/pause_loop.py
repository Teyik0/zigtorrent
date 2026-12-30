import sys
root = sys.argv[1]
p = root + "/sdk/tests/large_piece_network.ts"
s = open(p, encoding="utf-8").read()
def swap(old, new):
    global s
    assert s.count(old) == 1, (s.count(old), old)
    s = s.replace(old, new)
a = s.index("        for (const options of cases.filter(")
b = s.index("    } finally {\n        unwrap(await engine.close());")
s = s[:a] + '''        const rounds = Number(process.env.ROUNDS);
        let failures = 0;
        let slow = 0;
        let longest_ms = 0;
        let round = 0;
        for (; round < rounds && failures + slow < 3; round += 1) {
            for (const mode of round % 5 === 0 ? ["corrupt", "pause"] : ["pause"]) {
                const before = performance.now();
                trace.length = 0;
                try {
                    await run(engine, { mode, size: 4 });
                } catch (cause) {
                    failures += 1;
                    console.log(`LOOP round ${round} ${mode} FAILED ${String(cause).slice(0, 200)} steps ${trace.join(" ")}`);
                }
                const elapsed_ms = Math.round(performance.now() - before);
                if (mode === "pause") longest_ms = Math.max(longest_ms, elapsed_ms);
                if (mode === "pause" && elapsed_ms > 2000) {
                    slow += 1;
                    console.log(`LOOP round ${round} SLOW ${elapsed_ms}ms steps ${trace.join(" ")}`);
                }
            }
        }
        console.log(`LOOP done ${round} rounds, ${failures} failures, ${slow} slow, longest ${longest_ms}ms`);
''' + s[b:]
swap('type Options = {', '''const trace: string[] = [];
function mark(name: string): void {
    trace.push(`${name}@${Math.round(performance.now())}`);
}
const plain = (value: unknown): string =>
    JSON.stringify(value, (_, item) => (typeof item === "bigint" ? item.toString() : item));
async function guarded<T>(name: string, work: Promise<T>): Promise<T> {
    mark(name);
    const timer = setTimeout(() => console.log(`LOOP ${name} has not returned after 3 s`), 3000);
    try {
        return await work;
    } finally {
        clearTimeout(timer);
        mark(`${name}-done`);
    }
}
async function dump(engine: Engine, handle: number, peer: Remote, label: string): Promise<void> {
    const ask = async (work: Promise<unknown>) => {
        try {
            return plain(await work).slice(0, 1200);
        } catch (cause) {
            return String(cause).slice(0, 200);
        }
    };
    console.log(`LOOP ${label} snapshot ${await ask(engine.snapshot(handle))}`);
    console.log(`LOOP ${label} peers ${await ask(engine.peer_info(handle))}`);
    console.log(`LOOP ${label} queue ${await ask(engine.download_queue(handle))}`);
    console.log(`LOOP ${label} remote ${await ask(readFile(join(peer.directory, "peer.now"), "utf8"))} exit ${peer.child.exitCode} stderr ${peer.stderr().slice(0, 600)}`);
}
async function finished(engine: Engine, handle: number, peer: Remote): Promise<TransferSnapshot> {
    const begin = performance.now();
    const marks = [2000, 5000, 9000, 15_000, 30_000, 45_000, 60_000];
    while (true) {
        const value = unwrap(await engine.snapshot(handle));
        const elapsed_ms = performance.now() - begin;
        if (value.state === "failed" || value.state === "complete") {
            mark(`end-${value.state}`);
            if (value.state === "failed" || elapsed_ms > 2000) await dump(engine, handle, peer, "end");
            return value;
        }
        if (marks.length > 0 && elapsed_ms > (marks[0] ?? 0)) {
            await dump(engine, handle, peer, `t+${marks.shift()}ms`);
            if (marks.length === 0) return value;
        }
        await delay(5);
    }
}
type Options = {''')
swap('assert.equal(unwrap(await engine.pause(handle)).state, "paused");',
     'assert.equal(unwrap(await guarded("pause", engine.pause(handle))).state, "paused");')
swap('    await disconnected(peer);\n    peer.child', '    await guarded("disconnected", disconnected(peer));\n    peer.child')
swap('    unwrap(await engine.resume(handle));', '    unwrap(await guarded("resume", engine.resume(handle)));')
swap('const result = await observe(engine, handle, peer, (value) => value.state === "complete");',
     'const result = options.mode === "pause" ? await finished(engine, handle, peer) : await observe(engine, handle, peer, (value) => value.state === "complete");')
swap('timeout_ms: 8000,', 'timeout_ms: options.mode === "pause" ? 70_000 : 8000,')
open(p, "w", encoding="utf-8", newline="\n").write(s)

p = root + "/sdk/tests/large_piece_peer.ts"
s = open(p, encoding="utf-8").read()
swap("}, 15_000);", "}, 90_000);")
swap("assert(records.length < 4);", "assert(records.length < 40);")
swap("const server = createServer(accept);", '''const server = createServer(accept);
setInterval(() => {
    writeFileSync("peer.now", JSON.stringify({
        gated,
        failure: failure === null ? null : String(failure),
        requests,
        payload_bytes,
        records: records.map((record) => ({
            open: [...sockets.values()].includes(record),
            hello: record.hello,
            metadata: record.metadata,
            pending: record.pending.length,
            queue: record.queue.length,
            timer: record.timer !== undefined,
            blocked: record.blocked,
            counts: record.counts,
        })),
    }));
}, 200).unref();''')
open(p, "w", encoding="utf-8", newline="\n").write(s)
