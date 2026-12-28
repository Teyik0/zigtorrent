import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { fixture } from "./v2_upload_fixture.ts";

const [, , mode] = process.argv;
assert(["keepalive", "trickle", "older_pending", "progress"].includes(mode ?? ""));
const data = fixture(false, false);
const hash = Buffer.from(readFileSync("v2.hash", "utf8"), "hex").subarray(0, 20);
const timers = new Set<ReturnType<typeof setTimeout>>();
let failure: unknown = null;
let connections = 0;
let requests = 0;
let useful_bytes = 0;
let controls = 0;
let next_due = 0;
let trickle: Buffer | undefined;
let trickle_offset = 0;
let delayed = Boolean(false);

function frame(payload: Buffer): Buffer {
    const size = Buffer.alloc(4);
    size.writeUInt32BE(payload.length);
    return Buffer.concat([size, payload]);
}
function schedule(operation: () => void, timeout_ms: number): void {
    assert(timers.size < 16);
    const timer = setTimeout(() => {
        timers.delete(timer);
        operation();
    }, timeout_ms);
    timers.add(timer);
}
function pulse(socket: Socket): void {
    schedule(() => {
        if (socket.destroyed) {
            return;
        }
        if (mode === "trickle" && trickle) {
            assert(trickle_offset < trickle.length);
            socket.write(trickle.subarray(trickle_offset, ++trickle_offset));
        } else if (mode === "keepalive" || mode === "older_pending") {
            socket.write(Buffer.concat([Buffer.alloc(4), frame(Buffer.from([4, 0, 0, 0, 0]))]));
        }
        controls += 1;
        pulse(socket);
    }, 100);
}
function answer(socket: Socket, request: Buffer): void {
    assert.equal(request.length, 13);
    assert(++requests <= 8);
    const piece = data.pieces[request.readUInt32BE(1)];
    assert(piece);
    const begin = request.readUInt32BE(5);
    const length = request.readUInt32BE(9);
    assert(length > 0 && length <= 16_384 && begin + length <= piece.length);
    const response = frame(
        Buffer.concat([
            Buffer.from([7]),
            request.subarray(1, 9),
            piece.subarray(begin, begin + length),
        ])
    );
    if (mode === "trickle" && !trickle) {
        trickle = response;
        trickle_offset = 5;
        socket.write(response.subarray(0, trickle_offset));
    } else if (mode === "older_pending" && begin === 16_384 && !delayed) {
        delayed = true;
        schedule(() => {
            useful_bytes += length;
            socket.write(response);
        }, 2000);
    } else if (mode === "progress") {
        next_due = Math.max(next_due, performance.now()) + 800;
        schedule(
            () => {
                useful_bytes += length;
                socket.write(response);
            },
            Math.max(0, next_due - performance.now())
        );
    }
}
function consume(socket: Socket, input: Buffer): Buffer {
    let pending = input;
    for (let count = 0; count < 128 && pending.length >= 4; count += 1) {
        const length = pending.readUInt32BE();
        assert(length <= 65_536);
        if (pending.length < length + 4) {
            return pending;
        }
        const payload = pending.subarray(4, length + 4);
        pending = pending.subarray(length + 4);
        if (length === 0) {
            continue;
        }
        if (payload[0] === 6) {
            answer(socket, payload);
        } else {
            assert([2, 3, 4, 5, 8].includes(payload.readUInt8(0)));
        }
    }
    assert(pending.length < 4);
    return pending;
}
function accept(socket: Socket): void {
    assert.equal(++connections, 1);
    socket.setNoDelay(true);
    let pending: Buffer = Buffer.alloc(0);
    let hello = false;
    socket.on("error", (error: NodeJS.ErrnoException) => {
        if (error.code !== "ECONNRESET") {
            failure ??= error;
        }
    });
    socket.on("data", (bytes: Buffer) => {
        try {
            pending = Buffer.concat([pending, bytes]);
            assert(pending.length <= 65_536);
            if (!hello) {
                if (pending.length < 68) {
                    return;
                }
                assert.equal(pending.subarray(0, 20).toString(), "\x13BitTorrent protocol");
                assert.deepEqual(pending.subarray(28, 48), hash);
                const response = Buffer.from(pending.subarray(0, 68));
                response.fill(0, 20, 28);
                response.fill(71, 48);
                socket.write(
                    Buffer.concat([
                        response,
                        frame(Buffer.from([5, 0xf8])),
                        frame(Buffer.from([1])),
                    ])
                );
                pending = pending.subarray(68);
                hello = true;
                if (mode !== "progress") {
                    pulse(socket);
                }
            }
            pending = consume(socket, pending);
        } catch (cause) {
            failure ??= cause;
            socket.destroy();
        }
    });
    socket.on("close", () => {
        for (const timer of timers) {
            clearTimeout(timer);
        }
        timers.clear();
        writeFileSync(
            "peer.stats",
            JSON.stringify({ connections, controls, requests, useful_bytes })
        );
        server.close(() => {
            if (failure) {
                console.error(failure);
                process.exitCode = 1;
            }
        });
    });
    schedule(() => {
        failure ??= new Error("ProgressPeerDeadline");
        socket.destroy();
    }, 11_000);
}
const server = createServer(accept);
server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    process.stdout.write(`listening: 127.0.0.1:${address.port}\n`);
});
