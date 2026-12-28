import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { DownloadControls } from "./v2_upload_controls.ts";
import { digest, fixture } from "./v2_upload_fixture.ts";

const [, , mode = "serve", format = "pure", selection = "1", route = "direct"] = process.argv;
const data = fixture(format === "hybrid", false);
const raw = readFileSync("expected.info");
const hash1 = createHash("sha1").update(raw).digest();
const hash2 = digest(raw);
writeFileSync("v1.hash", hash1.toString("hex"));
const selected = selection === "none" ? [] : selection.split(",").map(Number);
assert(selected.length <= 3 && selected.every((index) => Number.isInteger(index) && index >= 0));
const desired = [0, 1, 2, 3, 4].filter((piece) => selected.includes(piece < 3 ? 0 : 1));
const wanted = desired.filter((index) => mode !== "resume" || index !== 3);
const levels = [file_tree(data.a), file_tree(readFileSync("expected/nested/c"))];
const stats = {
    connections: 0,
    hash_queries: 0,
    haves: [] as number[],
    identities: [] as string[],
    initial: [] as string[],
    requests: [] as number[],
    upload_rejects: 0,
};
const held: { socket: Socket; response: Buffer }[] = [];
let released = false;
let failure: unknown = null;
let upload_probe = false;
let upload_probed = mode !== "gate";
const sockets = new Set<Socket>();
const received_requests = new Map<Socket, Set<string>>();

function file_tree(bytes: Buffer): Buffer[][] {
    const leaves: Buffer[] = [];
    for (let offset = 0; offset < bytes.length; offset += 16_384) {
        leaves.push(digest(bytes.subarray(offset, offset + 16_384)));
    }
    let width = 1;
    while (width < leaves.length) {
        width *= 2;
    }
    while (leaves.length < width) {
        leaves.push(Buffer.alloc(32));
    }
    const result: Buffer[][] = [leaves];
    while (result.at(-1)?.length !== 1) {
        const previous = result.at(-1);
        assert(previous);
        const next: Buffer[] = [];
        for (let index = 0; index < previous.length; index += 2) {
            const left: Buffer | undefined = previous[index];
            const right: Buffer | undefined = previous[index + 1];
            assert(left && right);
            next.push(digest(Buffer.concat([left, right])));
        }
        result.push(next);
    }
    return result;
}

function record(): void {
    writeFileSync("peer.stats", JSON.stringify(stats));
}
record();
if (mode === "fixture") {
    process.exit(0);
}

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

function phase(): number {
    return route === "direct" ? 3 : Math.min(stats.connections, 3);
}

function hello(socket: Socket, bytes: Buffer, topic: number): void {
    assert.equal(bytes.subarray(0, 20).toString(), "\x13BitTorrent protocol");
    assert.deepEqual(
        bytes.subarray(28, 48),
        topic === 1 && route === "btih" ? hash1 : hash2.subarray(0, 20)
    );
    stats.identities.push(bytes.subarray(48, 68).toString("hex"));
    const response = Buffer.from(bytes);
    response.fill(0, 20, 28);
    response.fill(0x59, 48, 68);
    if (topic === 1) {
        response[25] = 0x10;
    }
    socket.write(response);
    if (topic === 1) {
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, 0]),
                    Buffer.from(`d1:md11:ut_metadatai7ee13:metadata_sizei${raw.length}ee`),
                ])
            )
        );
    } else if (topic === 3) {
        socket.write(frame(Buffer.from([5, 0xf8])));
        socket.write(frame(Buffer.from([1])));
    }
}

function metadata(socket: Socket, payload: Buffer): void {
    assert.equal(payload[0], 20);
    if (payload[1] === 0) {
        return;
    }
    assert.equal(payload[1], 7);
    assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
    socket.write(
        frame(
            Buffer.concat([
                Buffer.from([20, 1]),
                Buffer.from(`d8:msg_typei1e5:piecei0e10:total_sizei${raw.length}ee`),
                raw,
            ])
        )
    );
}

function hashes(socket: Socket, payload: Buffer): void {
    assert.equal(payload[0], 21);
    assert.equal(payload.length, 49);
    assert(++stats.hash_queries <= 2);
    const tree = levels.find((value) => value.at(-1)?.[0]?.equals(payload.subarray(1, 33)));
    assert(tree);
    const base = payload.readUInt32BE(33);
    const index = payload.readUInt32BE(37);
    const length = payload.readUInt32BE(41);
    const proof = payload.readUInt32BE(45);
    assert(base < tree.length && length >= 2 && length <= 8);
    const level = tree[base];
    assert(level && index + length <= level.length);
    const values = level.slice(index, index + length);
    for (let layer = Math.log2(length); layer <= proof; layer++) {
        const position = Math.floor(index / 2 ** layer);
        const sibling: Buffer | undefined =
            tree[base + layer]?.[position % 2 === 0 ? position + 1 : position - 1];
        assert(sibling);
        values.push(sibling);
    }
    socket.write(frame(Buffer.concat([Buffer.from([22]), payload.subarray(1), ...values])));
}

function block(socket: Socket, payload: Buffer, connection: number): void {
    assert.equal(payload[0], 6);
    assert.equal(payload.length, 13);
    assert(stats.requests.length < 16);
    const index = payload.readUInt32BE(1);
    assert(wanted.includes(index), `UnselectedPiece:${index}`);
    stats.requests.push(index);
    const bytes = data.pieces[index];
    assert(bytes);
    const begin = payload.readUInt32BE(5);
    const length = payload.readUInt32BE(9);
    assert(length > 0 && length <= 16_384 && begin + length <= bytes.length);
    const requests = received_requests.get(socket);
    assert(requests && requests.size < 16);
    requests.add(payload.subarray(1).toString("hex"));
    const response = frame(
        Buffer.concat([
            Buffer.from([7]),
            payload.subarray(1, 9),
            bytes.subarray(begin, begin + length),
        ])
    );
    const gated = ["gate", "resume", "pause"].includes(mode) && !released;
    if (gated || upload_probe || (index === 4 && !upload_probed)) {
        assert(held.length < 8);
        held.push({ response, socket });
        writeFileSync(connection === 4 ? "peer.resumed" : "peer.pending", "ready");
    } else {
        socket.write(response);
    }
}

function download(
    socket: Socket,
    payload: Buffer,
    controls: DownloadControls,
    connection: number
): void {
    if (controls.receive(payload)) {
        if (payload[0] === 5) {
            assert.deepEqual(payload, Buffer.from([5, mode === "resume" ? 0x10 : 0]));
            stats.initial.push(payload.subarray(1).toString("hex"));
        } else {
            const index = payload.readUInt32BE(1);
            assert(wanted.includes(index));
            stats.haves.push(index);
            if (mode === "gate" && index === 3) {
                upload_probe = true;
                socket.write(frame(Buffer.from([2])));
            }
        }
    } else if (payload[0] === 1) {
        assert(upload_probe);
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(1, 9);
        socket.write(frame(request));
    } else if (payload[0] === 16) {
        assert(upload_probe);
        assert.deepEqual(payload, Buffer.from([16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]));
        upload_probe = false;
        upload_probed = true;
        stats.upload_rejects++;
        for (const item of held) {
            item.socket.write(item.response);
        }
        held.length = 0;
    } else if (payload[0] === 8) {
        assert.equal(payload.length, 13);
        assert(received_requests.get(socket)?.delete(payload.subarray(1).toString("hex")));
        const index = held.findIndex(
            (item) =>
                item.socket === socket &&
                item.response.subarray(5, 13).equals(payload.subarray(1, 9)) &&
                item.response.length - 13 === payload.readUInt32BE(9)
        );
        if (index >= 0) {
            held.splice(index, 1);
        }
    } else if (payload[0] !== 2) {
        block(socket, payload, connection);
    }
}

function consume(
    socket: Socket,
    bytes: Buffer,
    topic: number,
    controls: DownloadControls,
    connection: number
): Buffer {
    let pending = bytes;
    for (let count = 0; count < 64 && pending.length >= 4; count++) {
        const length = pending.readUInt32BE(0);
        assert(length > 0 && length <= 18_033);
        if (pending.length < length + 4) {
            break;
        }
        const payload = pending.subarray(4, length + 4);
        pending = pending.subarray(length + 4);
        if (topic === 1) {
            metadata(socket, payload);
        } else if (topic === 2) {
            hashes(socket, payload);
        } else {
            download(socket, payload, controls, connection);
        }
    }
    return pending;
}

const server = createServer((socket) => {
    const connections_max = mode === "pause" ? 4 : 3;
    assert(++stats.connections <= (route === "direct" ? 1 : connections_max));
    const topic = phase();
    assert(topic !== 3 || desired.length > 0, "EmptySelectionDataConnection");
    const connection = stats.connections;
    const controls = new DownloadControls(5);
    let pending: Buffer = Buffer.alloc(0);
    let received_hello = false;
    sockets.add(socket);
    received_requests.set(socket, new Set());
    socket.setTimeout(7000, () => socket.destroy());
    socket.on("error", () => socket.destroy());
    socket.on("data", (bytes: Buffer) => {
        try {
            assert(pending.length + bytes.length <= 65_536);
            pending = Buffer.concat([pending, bytes]);
            if (!received_hello) {
                if (pending.length < 68) {
                    return;
                }
                hello(socket, pending.subarray(0, 68), topic);
                pending = pending.subarray(68);
                received_hello = true;
            }
            pending = consume(socket, pending, topic, controls, connection);
        } catch (error) {
            failure ??= error;
            socket.destroy();
        }
    });
    socket.on("close", () => {
        sockets.delete(socket);
        received_requests.delete(socket);
        for (let index = held.length - 1; index >= 0; index--) {
            if (held[index]?.socket === socket) {
                held.splice(index, 1);
            }
        }
        record();
        if (topic !== 3 && !failure) {
            return;
        }
        if (mode === "pause" && connection === 3 && !failure) {
            return;
        }
        server.close(() => {
            process.stdin.destroy();
            if (failure) {
                console.error(failure);
                process.exitCode = 1;
            }
        });
    });
});

let command = "";
process.stdin.on("data", (bytes: Buffer) => {
    command += bytes.toString();
    assert(command.length <= 16);
    if (!command.endsWith("\n")) {
        return;
    }
    if (command === "stop\n") {
        server.close(() => process.stdin.destroy());
        return;
    }
    assert.equal(command, "data\n");
    assert(["gate", "resume", "pause"].includes(mode));
    released = true;
    for (const item of held.splice(0)) {
        if (item.response.readUInt32BE(5) === 4 && !upload_probed) {
            held.push(item);
        } else {
            item.socket.write(item.response);
        }
    }
});

server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    console.log(`listening: 127.0.0.1:${address.port}`);
});
setTimeout(() => {
    console.error("SelectionPeerDeadline");
    for (const socket of sockets) {
        socket.destroy();
    }
    server.close();
    process.stdin.destroy();
    process.exitCode = 1;
}, 10_000).unref();
