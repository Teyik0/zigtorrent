import assert from "node:assert/strict";
import { createConnection, createServer, type Socket } from "node:net";

const [, , target = "", digest = ""] = process.argv;
assert.match(digest, /^[\da-f]{40}$/u);
const info_hash = Buffer.from(digest, "hex");
const alternate_text = process.argv[4];
if (alternate_text) assert.match(alternate_text, /^[\da-f]{40}$/u);
const alternate = alternate_text ? Buffer.from(alternate_text, "hex") : null;
type Trace = { request: string; response: string; peer_id: string };
const traces: Trace[] = [];
let accepted_v2 = 0;
const target_port = Number(target.slice(target.lastIndexOf(":") + 1));
assert(target.startsWith("127.0.0.1:") && target_port > 0 && target_port <= 65535);
const sockets = new Set<Socket>();
let accepted = 0;
let refused = 0;
let encrypted = 0;
let attempts = 0;
let finished = false;

function track(socket: Socket): void {
    sockets.add(socket);
    socket.on("error", () => socket.destroy());
    socket.on("close", () => sockets.delete(socket));
}

function relay(socket: Socket, hello: Buffer, extra: Buffer, trace?: Trace): void {
    const upstream = createConnection({ host: "127.0.0.1", port: target_port,
        highWaterMark: 16384 });
    track(upstream);
    socket.once("close", () => upstream.destroy());
    upstream.once("close", () => socket.destroy());
    upstream.once("connect", () => {
        const begin = (): void => {
            if (trace) observe(upstream, trace);
            upstream.pipe(socket);
            socket.pipe(upstream);
            socket.resume();
        };
        const prefix = Buffer.concat([hello, extra]);
        if (upstream.write(prefix)) begin();
        else upstream.once("drain", begin);
    });
}

function observe(socket: Socket, trace: Trace): void {
    const hello = Buffer.alloc(68);
    let length = 0;
    const receive = (chunk: Buffer): void => {
        const count = Math.min(68 - length, chunk.length);
        chunk.copy(hello, length, 0, count);
        length += count;
        if (length === 68) {
            trace.response = hello.subarray(28, 48).toString("hex");
            socket.removeListener("data", receive);
        }
    };
    socket.on("data", receive);
}

function admit(socket: Socket): void {
    if (++attempts > 16 || sockets.size >= 4) {
        socket.destroy();
        return;
    }
    track(socket);
    const timer = setTimeout(() => socket.destroy(), 10000);
    socket.once("close", () => clearTimeout(timer));
    const hello = Buffer.alloc(68);
    let length = 0;
    const prelude = (chunk: Buffer): void => {
        if (chunk.length > 65536) {
            socket.destroy();
            return;
        }
        const count = Math.min(68 - length, chunk.length);
        chunk.copy(hello, length, 0, count);
        length += count;
        if (length < 68) return;
        socket.pause();
        socket.removeListener("data", prelude);
        if (hello.subarray(0, 20).toString() !== "\x13BitTorrent protocol" ||
            (!hello.subarray(28, 48).equals(info_hash) &&
                !(alternate && hello.subarray(28, 48).equals(alternate)))) {
            refused += 1;
            if (hello.subarray(0, 20).toString() !== "\x13BitTorrent protocol") encrypted += 1;
            socket.destroy();
            return;
        }
        if (hello.subarray(28, 48).equals(info_hash)) accepted += 1;
        else accepted_v2 += 1;
        const trace = alternate ? { request: hello.subarray(28, 48).toString("hex"),
            response: "", peer_id: hello.subarray(48, 68).toString("hex") } : undefined;
        if (trace) traces.push(trace);
        relay(socket, hello, chunk.subarray(count), trace);
    };
    socket.on("data", prelude);
}

const server = createServer({ highWaterMark: 16384 }, admit);
server.on("error", (error) => { throw error; });
await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
const address = server.address();
assert(address && typeof address === "object");
process.stdout.write(`listening: 127.0.0.1:${address.port}\n`);
const lifetime = setTimeout(() => finish(false), 20000);

function finish(success: boolean): void {
    if (finished) return;
    finished = true;
    clearTimeout(lifetime);
    for (const socket of sockets) socket.destroy();
    server.close(() => {
        process.stdout.write(JSON.stringify({ accepted_v1: accepted, refused_other: refused,
            refused_encrypted: encrypted, attempts,
            ...(alternate ? { accepted_v2, traces } : {}) }) + "\n");
        process.exitCode = success ? 0 : 1;
        process.stdin.destroy();
    });
}

process.stdin.once("data", (bytes: Buffer) => finish(bytes.toString() === "stop\n"));
process.stdin.once("end", () => finish(false));
