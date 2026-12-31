import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { is_data_handshake } from "./data_handshake.ts";
import {
    chunk_bytes_max,
    fill_chunk,
    fixture,
    request_batch,
    request_queue_max,
} from "./large_piece_fixture.ts";
import { replace_file } from "./replace_file.ts";

const [, , size, mode = "exact", layout = "single"] = process.argv;
assert(["exact", "corrupt", "pause", "streaming", "selected"].includes(mode));
const data = fixture(Number(size), layout === "multi");
writeFileSync("data.torrent", data.torrent);
writeFileSync("expected.info", data.info);
writeFileSync("info.hash", data.info_hash.toString("hex"));
const metadata_pattern = /11:ut_metadatai(?<id>\d+)e/u;
type Request = { piece: number; begin: number; length: number };
type Connection = {
    pending: Buffer;
    hello: boolean;
    metadata: boolean;
    metadata_id: number;
    queue: Request[];
    timer: ReturnType<typeof setTimeout> | undefined;
    blocked: boolean;
    counts: [number, number];
    last: Request | undefined;
};
let failure: unknown = null;
let gated = ["streaming", "pause", "selected"].includes(mode);
let requests = 0;
let reversed = 0;
let queue_max = 0;
let payload_bytes = 0;
let corruptions = 0;
let metadata_count = 0;
const records: Connection[] = [];
const closed_codes = new Set(["ECONNABORTED", "ECONNRESET", "EPIPE"]);
const sockets = new Map<Socket, Connection>();

function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.byteLength);
    return Buffer.concat([header, payload]);
}
function stats(): void {
    writeFileSync(
        "peer.stats.tmp",
        JSON.stringify({
            active_connections: sockets.size,
            connections: records.map((record) => record.counts),
            corruptions,
            metadata_count,
            payload_bytes,
            queue_max,
            requests,
            reversed,
        })
    );
    replace_file("peer.stats.tmp", "peer.stats");
}
function fail(cause: unknown, socket?: Socket): void {
    failure ??= cause;
    socket?.destroy();
}
function answer(request: Request): Buffer {
    const payload = Buffer.alloc(13 + request.length);
    payload.writeUInt32BE(9 + request.length);
    payload[4] = 7;
    payload.writeUInt32BE(request.piece, 5);
    payload.writeUInt32BE(request.begin, 9);
    fill_chunk(payload.subarray(13), request.piece * data.piece_bytes + request.begin);
    if (
        mode === "corrupt" &&
        request.piece === 0 &&
        request.begin + request.length === data.piece_bytes
    ) {
        payload[13] = (payload.readUInt8(13) + 1) % 256;
        corruptions += 1;
    }
    payload_bytes += request.length;
    return payload;
}
function next_index(connection: Connection): number {
    if (!gated) {
        return connection.queue.length - 1;
    }
    if (mode !== "pause") {
        return -1;
    }
    for (let index = connection.queue.length - 1; index >= 0; index -= 1) {
        if (connection.queue[index]?.piece === 0) {
            return index;
        }
    }
    return -1;
}
function flush(socket: Socket, connection: Connection): void {
    clearTimeout(connection.timer);
    connection.timer = undefined;
    if (socket.destroyed || socket.readableEnded || socket.writableEnded || connection.blocked) {
        return;
    }
    while (connection.queue.length > 0) {
        const index = next_index(connection);
        if (index < 0) {
            writeFileSync("peer.gated", "ready");
            return;
        }
        const [request] = connection.queue.splice(index, 1);
        assert(request);
        if (connection.last?.piece === request.piece && connection.last.begin > request.begin) {
            reversed += 1;
        }
        connection.last = request;
        if (!socket.write(answer(request))) {
            connection.blocked = true;
            socket.once("drain", () => {
                connection.blocked = false;
                try {
                    flush(socket, connection);
                } catch (cause) {
                    fail(cause, socket);
                }
            });
            return;
        }
    }
}
function request(socket: Socket, connection: Connection, payload: Buffer): void {
    assert.equal(payload.length, 13);
    const piece = payload.readUInt32BE(1);
    const begin = payload.readUInt32BE(5);
    const length = payload.readUInt32BE(9);
    assert(piece < 2 && length > 0 && length <= chunk_bytes_max);
    const end = Math.min(data.total_bytes, (piece + 1) * data.piece_bytes);
    assert(piece * data.piece_bytes + begin + length <= end);
    assert(connection.queue.length < request_queue_max);
    assert(++requests <= 5000);
    connection.counts[piece === 0 ? 0 : 1] += 1;
    connection.queue.push({ begin, length, piece });
    queue_max = Math.max(queue_max, connection.queue.length);
    if (connection.queue.length >= request_batch) {
        flush(socket, connection);
    } else if (!connection.timer) {
        connection.timer = setTimeout(() => {
            try {
                flush(socket, connection);
            } catch (cause) {
                fail(cause, socket);
            }
        }, 5);
    }
}
function data_ready(socket: Socket, connection: Connection): void {
    connection.metadata = false;
    socket.write(Buffer.concat([frame(Buffer.from([5, 0xc0])), frame(Buffer.from([1]))]));
}
function message(socket: Socket, connection: Connection, payload: Buffer): void {
    if (is_data_handshake(payload)) {
        data_ready(socket, connection);
    } else if (!connection.metadata) {
        if (payload[0] === 6) {
            request(socket, connection, payload);
        } else if (payload.length !== 0) {
            assert([2, 3, 4, 5, 8].includes(payload.readUInt8(0)));
        }
    } else if (payload[0] === 20 && payload[1] === 0) {
        const id = metadata_pattern.exec(payload.subarray(2).toString())?.groups?.id;
        assert(id && Number(id) > 0 && Number(id) < 256);
        connection.metadata_id = Number(id);
        socket.write(
            frame(
                Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${data.info.length}ee`)
            )
        );
    } else if (payload[0] === 20 && payload[1] === 7) {
        assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
        metadata_count += 1;
        const prefix = Buffer.from(`d8:msg_typei1e5:piecei0e10:total_sizei${data.info.length}ee`);
        socket.write(
            frame(Buffer.concat([Buffer.from([20, connection.metadata_id]), prefix, data.info]))
        );
    }
}
function receive(socket: Socket, connection: Connection, bytes: Buffer): void {
    assert(connection.pending.length + bytes.length <= 65_536);
    connection.pending = Buffer.concat([connection.pending, bytes]);
    if (!connection.hello) {
        if (connection.pending.length < 68) {
            return;
        }
        const hello = connection.pending.subarray(0, 68);
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), data.info_hash);
        connection.metadata = hello.readUInt8(25) % 32 >= 16;
        const response = Buffer.from(hello);
        response.fill(0, 20, 28);
        response[25] = connection.metadata ? 16 : 0;
        response.fill(83, 48);
        socket.write(response);
        connection.pending = connection.pending.subarray(68);
        connection.hello = true;
        if (!connection.metadata) {
            data_ready(socket, connection);
        }
    }
    for (let index = 0; index < 4096 && connection.pending.length >= 4; index += 1) {
        const length = connection.pending.readUInt32BE();
        assert(length <= 16_390);
        if (connection.pending.length < length + 4) {
            return;
        }
        message(socket, connection, connection.pending.subarray(4, length + 4));
        connection.pending = connection.pending.subarray(length + 4);
    }
    assert(connection.pending.length < 4);
}
function accept(socket: Socket): void {
    assert(records.length < 4);
    const connection: Connection = {
        blocked: false,
        counts: [0, 0],
        hello: false,
        last: undefined,
        metadata: true,
        metadata_id: 1,
        pending: Buffer.alloc(0),
        queue: [],
        timer: undefined,
    };
    records.push(connection);
    sockets.set(socket, connection);
    socket.setNoDelay(true);
    socket.on("data", (bytes: Buffer) => {
        try {
            receive(socket, connection, bytes);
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
        clearTimeout(connection.timer);
        sockets.delete(socket);
        stats();
    });
}
const server = createServer(accept);
const deadline = setTimeout(() => {
    failure ??= new Error("LargePeerDeadline");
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
            for (const [socket, connection] of sockets) {
                try {
                    flush(socket, connection);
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
