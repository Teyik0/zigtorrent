import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { block_bytes, fill, fixture, proof, request_queue_max } from "./large_v2_fixture.ts";
import { replace_file } from "./replace_file.ts";

const [, , size, route, mode = "exact"] = process.argv;
assert(route === "pure" || route === "hybrid");
assert(["exact", "bad_sha1", "bad_proof", "pause", "corrupt", "capture"].includes(mode));
const data = fixture(Number(size), route === "hybrid", mode === "bad_sha1");
writeFileSync("data.torrent", data.torrent);
writeFileSync("expected.info", data.info);
writeFileSync("info.hash", data.hash.toString("hex"));
const connections: number[][] = [];
const closed_codes = new Set(["ECONNABORTED", "ECONNRESET", "EPIPE"]);
const sockets = new Map<Socket, State>();
type Request = { piece: number; begin: number; length: number };
type State = {
    input: Buffer;
    hello: boolean;
    queue: Request[];
    blocked: boolean;
    timer: ReturnType<typeof setTimeout> | undefined;
    counts: [number, number];
    last: Request | undefined;
};
let gated = mode === "pause" || mode === "capture";
let failure: unknown = null;
let requests = 0;
let hashes = 0;
let rejected = 0;
let queue_max = 0;
let reversed = 0;
let payload_bytes = 0;
function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}
function stats(): void {
    writeFileSync(
        "peer.stats.tmp",
        JSON.stringify({
            active_connections: sockets.size,
            connections,
            hashes,
            payload_bytes,
            queue_max,
            rejected,
            requests,
            reversed,
        })
    );
    replace_file("peer.stats.tmp", "peer.stats");
}
function fail(cause: unknown, socket: Socket): void {
    failure ??= cause;
    socket.destroy();
}
function answer(request: Request): Buffer {
    const source = data.trees[request.piece];
    assert(source);
    const bytes = Buffer.alloc(13 + request.length);
    bytes.writeUInt32BE(9 + request.length);
    bytes[4] = 7;
    bytes.writeUInt32BE(request.piece, 5);
    bytes.writeUInt32BE(request.begin, 9);
    fill(bytes.subarray(13), source.offset + request.begin);
    if (
        mode === "corrupt" &&
        request.piece === 0 &&
        request.begin + request.length === source.length
    ) {
        bytes[13] = (bytes.readUInt8(13) + 1) % 256;
    }
    payload_bytes += request.length;
    return bytes;
}
function answerable(request: Request): boolean {
    return !gated || (mode === "pause" && request.piece === 0);
}
function flush(socket: Socket, state: State): void {
    clearTimeout(state.timer);
    state.timer = undefined;
    if (socket.destroyed || socket.readableEnded || socket.writableEnded || state.blocked) {
        return;
    }
    while (state.queue.length > 0) {
        const next = state.queue.map(answerable).lastIndexOf(true);
        if (next < 0) {
            writeFileSync("peer.gated", "ready");
            return;
        }
        const [request] = state.queue.splice(next, 1);
        assert(request);
        if (state.last?.piece === request.piece && state.last.begin > request.begin) {
            reversed += 1;
        }
        state.last = request;
        if (!socket.write(answer(request))) {
            state.blocked = true;
            socket.once("drain", () => {
                state.blocked = false;
                try {
                    flush(socket, state);
                } catch (cause) {
                    fail(cause, socket);
                }
            });
            return;
        }
    }
}
function request(socket: Socket, state: State, payload: Buffer): void {
    assert.equal(payload.length, 13);
    const piece = payload.readUInt32BE(1);
    const begin = payload.readUInt32BE(5);
    const length = payload.readUInt32BE(9);
    const source = data.trees[piece];
    assert(source && length > 0 && length <= block_bytes && begin + length <= source.length);
    assert(state.queue.length < request_queue_max && ++requests <= 5000);
    state.counts[piece === 0 ? 0 : 1] += 1;
    state.queue.push({ begin, length, piece });
    queue_max = Math.max(queue_max, state.queue.length);
    if (state.queue.length === 8) {
        flush(socket, state);
    } else if (!state.timer) {
        state.timer = setTimeout(() => {
            try {
                flush(socket, state);
            } catch (cause) {
                fail(cause, socket);
            }
        }, 5);
    }
}
function hash_request(socket: Socket, payload: Buffer): void {
    assert(++hashes <= 64);
    const source = data.trees.find((value) => payload.subarray(1, 33).equals(value.root));
    const response = source ? proof(source, payload) : null;
    if (!response) {
        rejected += 1;
        socket.write(frame(Buffer.concat([Buffer.from([23]), payload.subarray(1)])));
        return;
    }
    if (mode === "bad_proof") {
        response[49] = (response.readUInt8(49) + 1) % 256;
    }
    socket.write(frame(response));
}
function receive(socket: Socket, state: State, bytes: Buffer): void {
    state.input = Buffer.concat([state.input, bytes]);
    assert(state.input.length <= 65_536);
    if (!state.hello) {
        if (state.input.length < 68) {
            return;
        }
        const hello = state.input.subarray(0, 68);
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), data.hash.subarray(0, 20));
        const reply = Buffer.from(hello);
        reply.fill(0, 20, 28);
        reply.fill(86, 48);
        socket.write(
            Buffer.concat([reply, frame(Buffer.from([5, 0xc0])), frame(Buffer.from([1]))])
        );
        state.input = state.input.subarray(68);
        state.hello = true;
    }
    for (let index = 0; index < 256 && state.input.length >= 4; index += 1) {
        const length = state.input.readUInt32BE();
        assert(length <= 16_390);
        if (state.input.length < length + 4) {
            return;
        }
        const payload = state.input.subarray(4, length + 4);
        state.input = state.input.subarray(length + 4);
        if (payload[0] === 6) {
            request(socket, state, payload);
        } else if (payload[0] === 21) {
            hash_request(socket, payload);
        } else if (length > 0) {
            assert([2, 3, 4, 5, 8, 16].includes(payload.readUInt8(0)));
        }
    }
    assert(state.input.length < 4);
}
function accept(socket: Socket): void {
    assert(connections.length < 2);
    const state: State = {
        blocked: false,
        counts: [0, 0],
        hello: false,
        input: Buffer.alloc(0),
        last: undefined,
        queue: [],
        timer: undefined,
    };
    connections.push(state.counts);
    sockets.set(socket, state);
    socket.setNoDelay(true);
    socket.on("data", (bytes: Buffer) => {
        try {
            receive(socket, state, bytes);
        } catch (cause) {
            fail(cause, socket);
        }
    });
    socket.on("error", (error: NodeJS.ErrnoException) => {
        if (!closed_codes.has(error.code ?? "")) {
            fail(error, socket);
        }
    });
    socket.on("close", () => {
        clearTimeout(state.timer);
        sockets.delete(socket);
        stats();
    });
}
const server = createServer(accept);
const deadline = setTimeout(() => {
    failure ??= new Error("LargeV2PeerDeadline");
    stop();
}, 15_000);
function stop(): void {
    clearTimeout(deadline);
    for (const socket of sockets.keys()) {
        socket.destroy();
    }
    server.close(() => {
        stats();
        process.stdin.destroy();
        if (failure) {
            console.error(failure);
            process.exitCode = 1;
        }
    });
}
let commands = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (input: string) => {
    commands += input;
    assert(commands.length <= 64);
    while (commands.includes("\n")) {
        const end = commands.indexOf("\n");
        const command = commands.slice(0, end);
        commands = commands.slice(end + 1);
        if (command === "stop") {
            stop();
        } else {
            assert.equal(command, "release");
            gated = false;
            for (const [socket, state] of sockets) {
                try {
                    flush(socket, state);
                } catch (cause) {
                    fail(cause, socket);
                }
            }
        }
    }
});
server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    process.stdout.write(`listening: 127.0.0.1:${address.port}\n`);
});
