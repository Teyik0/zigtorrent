import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { fixture } from "./hybrid_fixture.ts";
import { DownloadControls } from "./v2_upload_controls.ts";

const mode = process.argv[2] ?? "valid";
const data = fixture(mode);
if (mode === "fixture" || mode === "bad_pad" || mode === "bad_length") {
    process.exit(0);
}
const btih = mode.startsWith("btih_");
const tracker_gate = mode === "btih_tracker" || mode === "btih_tracker_pause";
const magnet = mode.startsWith("magnet_") || btih;
const v1_only = mode === "v1_only" || mode === "wrong_sha1_v1";
const connections_max = maximum_connections();
const sockets = new Set<Socket>();
let connections = 0;
let layer_queries = 0;
let requests = 0;
let metadata_requests = 0;
let failure: unknown = null;
const identities: string[] = [];
const layer_pending: { socket: Socket; response: Buffer }[] = [];
let layers_released = false;
let data_released = false;
const data_pending: { socket: Socket; response: Buffer }[] = [];

function maximum_connections(): number {
    if (v1_only || mode === "btih_hash_peer" || mode === "btih_no_layers") {
        return 2;
    }
    if (mode === "btih_gate" || mode === "btih_tracker_pause") {
        return 4;
    }
    if (
        ["btih_wrong_hash", "btih_metadata_only", "btih_private", "btih_bad_upgrade"].includes(mode)
    ) {
        return 1;
    }
    return magnet && mode !== "magnet_wrong_btih" ? 3 : 1;
}

function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

function hello(socket: Socket, input: Buffer, phase: number): boolean {
    assert.equal(input.subarray(0, 20).toString(), "\x13BitTorrent protocol");
    identities.push(input.subarray(48, 68).toString("hex"));
    if (v1_only && connections === 1) {
        assert.deepEqual(input.subarray(28, 48), data.hash_v2.subarray(0, 20));
        socket.end();
        return false;
    }
    const expected_hash = Buffer.from(
        v1_only || (btih && phase === 1) ? data.hash_v1 : data.hash_v2.subarray(0, 20)
    );
    if (mode === "btih_wrong_hash") {
        expected_hash[19] = (expected_hash.readUInt8(19) + 1) % 256;
    }
    assert.deepEqual(input.subarray(28, 48), expected_hash);
    const response = Buffer.from(input);
    response.fill(0, 20, 28);
    response.fill(0x77, 48, 68);
    if (phase === 1) {
        response[25] = 0x10;
        if (!btih) {
            assert.equal(Math.floor(input.readUInt8(27) / 16) % 2, 1);
        }
        if (mode === "btih_upgrade" || mode === "btih_bad_upgrade") {
            assert.equal(Math.floor(input.readUInt8(27) / 16) % 2, 0);
            response[27] = 0x10;
            data.hash_v2.subarray(0, 20).copy(response, 28);
            if (mode === "btih_bad_upgrade") {
                response[47] = (response.readUInt8(47) + 1) % 256;
            }
        }
    }
    socket.write(response);
    if (phase === 1) {
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, 0]),
                    Buffer.from(`d1:md11:ut_metadatai7ee13:metadata_sizei${data.info.length}ee`),
                ])
            )
        );
    } else if (phase === 3) {
        socket.write(frame(Buffer.from([5, 0xf0])));
        socket.write(frame(Buffer.from([1])));
    }
    return true;
}

function metadata(socket: Socket, payload: Buffer): void {
    assert.equal(payload[0], 20);
    if (payload[1] === 0) {
        assert(payload.subarray(2).includes(Buffer.from("ut_metadatai1e")));
        return;
    }
    assert.equal(payload[1], 7);
    assert(++metadata_requests <= 1);
    assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
    if (mode === "btih_metadata_only") {
        server.close();
    }
    socket.write(
        frame(
            Buffer.concat([
                Buffer.from([20, 1]),
                Buffer.from(`d8:msg_typei1e5:piecei0e10:total_sizei${data.info.length}ee`),
                data.info,
            ])
        )
    );
}

function layers(socket: Socket, payload: Buffer): void {
    assert.equal(payload[0], 21);
    assert.equal(payload.length, 49);
    assert(++layer_queries <= 2);
    const entry = data.layers.find((value) => value.root.equals(payload.subarray(1, 33)));
    assert(entry);
    assert.deepEqual(payload.subarray(33), Buffer.from("00000001000000000000000200000000", "hex"));
    if (mode === "btih_no_layers") {
        socket.write(frame(Buffer.concat([Buffer.from([23]), payload.subarray(1)])));
        return;
    }
    const response = frame(Buffer.concat([Buffer.from([22]), payload.subarray(1), entry.layer]));
    if (mode === "btih_gate" && !layers_released) {
        assert(layer_pending.length < 2);
        layer_pending.push({ response, socket });
        writeFileSync("peer.layers_pending", "ready");
    } else {
        socket.write(response);
    }
}

function block(socket: Socket, payload: Buffer): void {
    assert.equal(payload[0], 6);
    assert.equal(payload.length, 13);
    assert(++requests <= 16);
    if (mode === "btih_gate" && connections === 3) {
        writeFileSync("peer.data_pending", "ready");
        return;
    }
    const piece = data.pieces[payload.readUInt32BE(1)];
    assert(piece);
    const begin = payload.readUInt32BE(5);
    const length = payload.readUInt32BE(9);
    assert(length > 0 && length <= 16_384 && begin + length <= piece.length);
    const response = frame(
        Buffer.concat([
            Buffer.from([7]),
            payload.subarray(1, 9),
            piece.subarray(begin, begin + length),
        ])
    );
    if (tracker_gate && !data_released) {
        assert(data_pending.length < 8);
        data_pending.push({ response, socket });
        writeFileSync(connections === 4 ? "peer.data_resumed" : "peer.data_pending", "ready");
    } else {
        socket.write(response);
    }
}

function consume(socket: Socket, input: Buffer, phase: number, controls: DownloadControls): Buffer {
    let pending = input;
    for (let count = 0; count < 64 && pending.length >= 4; count++) {
        const length = pending.readUInt32BE(0);
        assert(length <= 65_536);
        if (pending.length < 4 + length) {
            break;
        }
        const payload = pending.subarray(4, 4 + length);
        pending = pending.subarray(4 + length);
        if (phase === 3 && controls.receive(payload)) {
            continue;
        }
        if (length === 0 || payload[0] === 2 || payload[0] === 3 || payload[0] === 8) {
            continue;
        }
        if (phase === 1) {
            metadata(socket, payload);
        } else if (phase === 2) {
            layers(socket, payload);
        } else {
            block(socket, payload);
        }
    }
    return pending;
}

function connect(socket: Socket): void {
    assert(++connections <= connections_max);
    let phase = magnet ? Math.min(connections, 3) : 3;
    if (mode === "btih_hash_peer") {
        phase = connections + 1;
    }
    let pending: Buffer = Buffer.alloc(0);
    let received_hello = false;
    const controls = new DownloadControls(data.pieces.length);
    let callbacks = 0;
    sockets.add(socket);
    socket.setTimeout(5000, () => socket.destroy());
    socket.on("error", () => socket.destroy());
    socket.on("data", (bytes: Buffer) => {
        try {
            assert(++callbacks <= 64);
            assert(pending.length + bytes.length <= 65_536);
            pending = Buffer.concat([pending, bytes]);
            if (!received_hello) {
                if (pending.length < 68) {
                    return;
                }
                const accepted = hello(socket, pending.subarray(0, 68), phase);
                if (!accepted) {
                    return;
                }
                pending = pending.subarray(68);
                received_hello = true;
            }
            pending = consume(socket, pending, phase, controls);
        } catch (error) {
            failure ??= error;
            socket.destroy();
        }
    });
    socket.on("close", () => {
        sockets.delete(socket);
        for (let index = data_pending.length - 1; index >= 0; index--) {
            if (data_pending[index]?.socket === socket) {
                data_pending.splice(index, 1);
            }
        }
        writeFileSync("peer.connections", String(connections));
        writeFileSync("peer.ids", JSON.stringify(identities));
        writeFileSync("peer.layer_queries", String(layer_queries));
        writeFileSync("peer.requests", String(requests));
        writeFileSync("peer.metadata_requests", String(metadata_requests));
        if (connections < connections_max && !failure) {
            return;
        }
        if (server.listening) {
            server.close(finish_server);
        } else {
            finish_server();
        }
    });
}

function finish_server(): void {
    if (mode === "btih_gate" || tracker_gate) {
        process.stdin.destroy();
    }
    if (failure) {
        console.error(failure);
        process.exitCode = 1;
    }
}

if (mode === "btih_gate") {
    let command = "";
    process.stdin.on("data", (bytes: Buffer) => {
        command += bytes.toString();
        assert(command.length <= 16);
        if (!command.endsWith("\n")) {
            return;
        }
        assert.equal(command, "layers\n");
        layers_released = true;
        for (const pending of layer_pending) {
            pending.socket.write(pending.response);
        }
        layer_pending.length = 0;
    });
}

if (tracker_gate) {
    let command = "";
    process.stdin.on("data", (bytes: Buffer) => {
        command += bytes.toString();
        assert(command.length <= 16);
        if (!command.endsWith("\n")) {
            return;
        }
        assert.equal(command, "data\n");
        data_released = true;
        for (const pending of data_pending) {
            pending.socket.write(pending.response);
        }
        data_pending.length = 0;
    });
}

const server = createServer(connect);
server.maxConnections = 3;
server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    console.log(`listening: 127.0.0.1:${address.port}`);
});
setTimeout(() => {
    console.error("HybridPeerDeadline");
    for (const socket of sockets) {
        socket.destroy();
    }
    server.close();
    process.exitCode = 1;
}, 8000).unref();
