import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { DownloadControls } from "./v2_upload_controls.ts";

const mode = process.argv[2] ?? "valid";
const is_magnet = mode.startsWith("magnet_");
const is_pause = mode === "magnet_pause" || mode === "magnet_pause_tracker";
const is_streaming =
    mode === "streaming" || mode === "magnet_streaming" || mode === "magnet_pause_tracker";
const failed_layers = [
    "magnet_bad_proof",
    "magnet_wrong_fields",
    "magnet_reject",
    "magnet_timeout",
    "magnet_shared_deadline",
].includes(mode);
const connections_max = maximum_connections();
type Phase = "metadata" | "layers" | "data";
const proof_large = mode === "proof_large_fixture";
const proof_fixture = mode === "proof_fixture" || proof_large;
const piece_bytes = fixture_piece_bytes();

function fixture_piece_bytes(): number {
    if (proof_large) {
        return 262_144;
    }
    return mode === "pipeline" || proof_fixture ? 131_072 : 32_768;
}
const a_piece_count = proof_large ? 32 : 1;
const a = Buffer.from(
    Array.from(
        { length: piece_bytes * (mode === "hash_proof" ? 4 : a_piece_count) + 1 },
        (_, index) => index % 251
    )
);
const c = Buffer.from(Array.from({ length: 40_001 }, (_, index) => (index * 7 + 3) % 251));
const zero = Buffer.alloc(32);
const digest = (bytes: Uint8Array): Buffer => createHash("sha256").update(bytes).digest();
const text = (value: string): Buffer => Buffer.from(value);
const string = (value: Uint8Array): Buffer => Buffer.concat([text(`${value.length}:`), value]);

function tree(hashes: readonly Buffer[]): Buffer {
    assert(hashes.length > 0 && hashes.length <= 1024);
    let count = 1;
    while (count < hashes.length) {
        count *= 2;
    }
    let layer = [...hashes, ...Array.from({ length: count - hashes.length }, () => zero)];
    while (layer.length > 1) {
        const next: Buffer[] = [];
        for (let index = 0; index < layer.length; index += 2) {
            const left = layer.at(index);
            const right = layer.at(index + 1);
            assert(left && right);
            next.push(digest(Buffer.concat([left, right])));
        }
        layer = next;
    }
    const [root] = layer;
    assert(root);
    return root;
}

function hashes(data: Buffer): { root: Buffer; layer: Buffer } {
    const leaves: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += 16_384) {
        leaves.push(digest(data.subarray(offset, offset + 16_384)));
    }
    const pieces: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += piece_bytes) {
        const blocks: Buffer[] = [];
        for (
            let begin = offset;
            begin < Math.min(offset + piece_bytes, data.length);
            begin += 16_384
        ) {
            blocks.push(digest(data.subarray(begin, Math.min(begin + 16_384, data.length))));
        }
        if (data.length > piece_bytes) {
            while (blocks.length < piece_bytes / 16_384) {
                blocks.push(zero);
            }
        }
        pieces.push(tree(blocks));
    }
    return { layer: Buffer.concat(pieces), root: tree(leaves) };
}

function file(data: Buffer, root: Buffer): Buffer {
    return Buffer.concat([text(`d0:d6:lengthi${data.length}e11:pieces root32:`), root, text("ee")]);
}

const ah = hashes(a);
const ch = hashes(c);
const info = Buffer.concat([
    text("d9:file treed1:a"),
    file(a, ah.root),
    text("6:nestedd1:c"),
    file(c, ch.root),
    text(`5:emptyd0:d6:lengthi0eeeee12:meta versioni2e4:name2:v212:piece lengthi${piece_bytes}e`),
    text(mode === "private" || mode === "magnet_private" ? "7:privatei1ee" : "e"),
]);
const layers = [
    { layer: ah.layer, root: ah.root },
    ...(c.length > piece_bytes ? [{ layer: ch.layer, root: ch.root }] : []),
].sort((first, second) => Buffer.compare(first.root, second.root));
const encoded_layers = layers.flatMap(({ root, layer }) => [string(root), string(layer)]);
if (mode === "bad_layers") {
    const [, layer] = encoded_layers;
    assert(layer);
    layer[layer.length - 1] = (layer.readUInt8(layer.length - 1) + 1) % 256;
}
const torrent = Buffer.concat([
    text("d4:info"),
    info,
    text("12:piece layersd"),
    ...encoded_layers,
    text("ee"),
]);
writeFileSync("v2.torrent", torrent);
const metadata_bytes = mode === "metadata_invalid_info" ? Buffer.from("de") : info;
writeFileSync("expected.info", metadata_bytes);
writeFileSync("v2.hash", digest(metadata_bytes).toString("hex"));
writeFileSync("v2.roots", `${ah.root.toString("hex")},${ch.root.toString("hex")}`);
mkdirSync("expected/nested", { recursive: true });
writeFileSync("expected/a", a);
writeFileSync("expected/nested/c", c);
writeFileSync("expected/nested/empty", Buffer.alloc(0));
if (mode === "fixture" || proof_fixture) {
    process.exit(0);
}

const pieces: Buffer[] = [];
for (const data of [a, c]) {
    for (let offset = 0; offset < data.length; offset += piece_bytes) {
        pieces.push(data.subarray(offset, offset + piece_bytes));
    }
}
const hash = digest(mode.startsWith("metadata_") ? metadata_bytes : info).subarray(0, 20);
let connections = 0;
const peer_ids: string[] = [];
let requests = 0;
let layer_queries = 0;
let hash_rejects = 0;
let hash_responses = 0;
let expected_hashes: Buffer | null = null;
let expected_hash_request: Buffer | null = null;
let upload_rejects = 0;
let expected_upload_request: Buffer | null = null;
const requested: number[] = [];
let failure: unknown = null;

let streaming_socket: Socket | undefined;
let streaming_released = false;
const streaming_pending: Buffer[] = [];

if (is_streaming) {
    let control = "";
    process.stdin.setEncoding("utf8");
    process.stdin.on("data", (input: string) => {
        control += input;
        assert(control.length <= 64);
        while (control.includes("\n")) {
            const end = control.indexOf("\n");
            const command = control.slice(0, end);
            control = control.slice(end + 1);
            assert(streaming_socket);
            if (command === "first") {
                for (const answer of streaming_pending) {
                    streaming_socket.write(answer);
                }
                streaming_pending.length = 0;
            } else {
                assert.equal(command, "release");
                assert(!streaming_released);
                streaming_released = true;
                for (const answer of streaming_pending) {
                    streaming_socket.write(answer);
                }
                streaming_pending.length = 0;
            }
        }
    });
}

function frame(payload: Buffer): Buffer {
    const prefix = Buffer.alloc(4);
    prefix.writeUInt32BE(payload.length);
    return Buffer.concat([prefix, payload]);
}

function response(payload: Buffer): Buffer {
    const index = payload.readUInt32BE(1);
    const begin = payload.readUInt32BE(5);
    const length = payload.readUInt32BE(9);
    const data = pieces[index];
    assert(data && length > 0 && length <= 16_384 && begin + length <= data.length);
    const body = Buffer.concat([
        Buffer.from([7]),
        payload.subarray(1, 9),
        data.subarray(begin, begin + length),
    ]);
    if (mode === "corrupt") {
        body[9] = (body.readUInt8(9) + 1) % 256;
    }
    return frame(body);
}

function connect(socket: Socket): void {
    assert(++connections <= connections_max);
    const phase = connection_phase();
    const first_pause =
        (mode === "pause_resume" && connections === 1) || (is_pause && connections === 3);
    socket.setTimeout(5000, () => socket.destroy());
    socket.on("error", () => socket.destroy());
    let pending: Buffer = Buffer.alloc(0);
    let hello = false;
    let encrypted = false;
    const deferred: Buffer[] = [];
    const controls = new DownloadControls(pieces.length);
    socket.on("data", (bytes: Buffer) => {
        try {
            pending = Buffer.concat([pending, bytes]);
            assert(pending.length <= 65_536);
            if (!(hello || encrypted) && pending.length >= 20 && !is_plaintext_hello(pending)) {
                encrypted = true;
                connections -= 1;
                socket.destroy();
                return;
            }
            if (!hello) {
                if (encrypted || pending.length < 68) {
                    return;
                }
                const handshake = pending.subarray(0, 68);
                pending = pending.subarray(68);
                hello = true;
                if (!hello_reply(socket, handshake, phase)) {
                    return;
                }
            }
            if (first_pause) {
                if (pending.length >= 17) {
                    writeFileSync("peer.paused", "ready");
                }
                return;
            }
            consume(
                socket,
                pending,
                deferred,
                (remaining) => {
                    pending = remaining;
                },
                phase,
                controls
            );
        } catch (cause) {
            failure ??= cause;
            socket.destroy();
        }
    });
    socket.on("close", () => {
        if (encrypted) {
            return;
        }
        writeFileSync("peer.requests", requested.join(","));
        writeFileSync("peer.connections", `${connections}`);
        writeFileSync("peer.ids", JSON.stringify(peer_ids));
        writeFileSync("peer.layer_queries", `${layer_queries}`);
        writeFileSync("peer.hash_rejects", `${hash_rejects}`);
        writeFileSync("peer.hash_responses", `${hash_responses}`);
        writeFileSync("peer.upload_rejects", `${upload_rejects}`);
        if ((first_pause || (is_magnet && connections < connections_max)) && !failure) {
            return;
        }
        server.close(() => {
            if (is_streaming) {
                process.stdin.destroy();
            }
            if (failure) {
                console.error(failure);
                process.exitCode = 1;
            }
        });
    });
}

function is_plaintext_hello(input: Buffer): boolean {
    return input[0] === 19 && input.subarray(1, 20).toString() === "BitTorrent protocol";
}

function download_control(phase: Phase, controls: DownloadControls, payload: Buffer): boolean {
    return phase === "data" && controls.receive(payload);
}

function consume(
    socket: Socket,
    input: Buffer,
    deferred: Buffer[],
    update: (rest: Buffer) => void,
    phase: Phase,
    controls: DownloadControls
): void {
    let pending = input;
    for (let count = 0; count < 128 && pending.length >= 4; count += 1) {
        const length = pending.readUInt32BE();
        assert(length <= 65_536);
        if (pending.length < length + 4) {
            break;
        }
        const payload = pending.subarray(4, length + 4);
        pending = pending.subarray(length + 4);
        if (
            download_control(phase, controls, payload) ||
            length === 0 ||
            payload[0] === 2 ||
            payload[0] === 3 ||
            payload[0] === 8
        ) {
            continue;
        }
        if (payload[0] === 20 && phase === "metadata") {
            metadata_response(socket, payload);
            continue;
        }
        if (payload[0] === 21 && phase === "layers") {
            layer_response(socket, payload);
            continue;
        }
        if (payload[0] === 22) {
            assert(expected_hash_request && expected_hashes);
            assert.deepEqual(payload.subarray(1, 49), expected_hash_request);
            assert.deepEqual(payload.subarray(49), expected_hashes);
            hash_responses += 1;
            continue;
        }
        if (payload[0] === 16) {
            assert(expected_upload_request);
            assert.deepEqual(payload.subarray(1), expected_upload_request);
            upload_rejects += 1;
            continue;
        }
        if (payload[0] === 23) {
            assert.equal(length, 49);
            assert(expected_hash_request);
            assert.deepEqual(payload.subarray(1), expected_hash_request);
            hash_rejects += 1;
            continue;
        }
        assert.equal(payload[0], 6);
        assert.equal(length, 13);
        assert(++requests <= 64);
        requested.push(payload.readUInt32BE(1));
        send_response(socket, payload, deferred);
    }
    update(pending);
}

const server = createServer(connect);
server.maxConnections = connections_max;
server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    console.log(`listening: 127.0.0.1:${address.port}`);
});
setTimeout(() => {
    console.error("V2PeerDeadline");
    process.exit(1);
}, 8000).unref();

function send_response(socket: Socket, payload: Buffer, deferred: Buffer[]): void {
    if (mode === "hash_flood") {
        return;
    }
    const answer = response(payload);
    if (mode === "magnet_stall") {
        return;
    }
    if (mode === "magnet_drip") {
        drip_response(socket, answer);
        return;
    }
    if (is_streaming && !streaming_released && payload.readUInt32BE(1) !== 3) {
        defer_streaming(payload, answer);
    } else if (mode === "choke_reject") {
        socket.write(frame(Buffer.from([0])));
        socket.write(frame(Buffer.concat([Buffer.from([16]), payload.subarray(1)])));
    } else if (mode === "reject") {
        socket.write(frame(Buffer.concat([Buffer.from([16]), payload.subarray(1)])));
    } else if (mode === "oversized") {
        socket.write(Buffer.from([0x7f, 0xff, 0xff, 0xff]));
    } else if (mode === "truncated") {
        socket.end(answer.subarray(0, 12));
    } else if (mode === "unsolicited") {
        answer.writeUInt32BE(999, 9);
        socket.write(answer);
    } else if (mode === "pipeline" && payload.readUInt32BE(1) === 0) {
        deferred.push(answer);
        if (deferred.length === 8) {
            for (const item of deferred) {
                socket.write(item);
            }
        }
    } else {
        socket.write(answer);
    }
}

function defer_streaming(payload: Buffer, answer: Buffer): void {
    streaming_pending.push(answer);
    assert(streaming_pending.length <= 8);
    if (payload.readUInt32BE(1) === 0) {
        if (streaming_pending.length === 2) {
            writeFileSync("peer.first_pending", "ready");
        }
    } else {
        writeFileSync("peer.streaming", "ready");
    }
}

function hello_reply(socket: Socket, input: Buffer, phase: Phase): boolean {
    assert.equal(input[0], 19);
    peer_ids.push(input.subarray(48, 68).toString("hex"));
    assert.equal(input.subarray(1, 20).toString(), "BitTorrent protocol");
    assert.deepEqual(input.subarray(28, 48), hash);
    const reply = Buffer.from(input);
    reply.fill(0, 20, 28);
    reply.fill(0x76, 48, 68);
    if (mode === "wrong_hash") {
        reply[28] = (reply.readUInt8(28) + 1) % 256;
    }
    if (mode === "silent") {
        return false;
    }
    if (phase === "metadata") {
        reply[25] = 0x10;
        socket.write(reply);
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, 0]),
                    text(`d1:md11:ut_metadatai7ee13:metadata_sizei${metadata_bytes.length}ee`),
                ])
            )
        );
        return true;
    }
    socket.write(reply);
    if (phase === "layers") {
        return true;
    }
    if (mode === "wrong_hash") {
        return false;
    }
    const bits = Buffer.alloc(Math.ceil(pieces.length / 8));
    for (let index = 0; index < pieces.length; index += 1) {
        const offset = Math.floor(index / 8);
        bits[offset] = bits.readUInt8(offset) + 2 ** (7 - (index % 8));
    }
    socket.write(frame(Buffer.concat([Buffer.from([5]), bits])));
    if (is_streaming) {
        streaming_socket = socket;
    }
    socket.write(frame(Buffer.from([1])));
    if (mode === "upload_request") {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(16, 9);
        expected_upload_request = Buffer.from(request.subarray(1));
        socket.write(frame(request));
    }
    if (mode.startsWith("hash_")) {
        send_hash_request(socket);
    }

    return true;
}

function proof_hashes(proof: boolean): Buffer {
    const base: Buffer[] = [];
    for (let offset = 0; offset < ah.layer.length; offset += 32) {
        base.push(ah.layer.subarray(offset, offset + 32));
    }
    if (!proof) {
        return Buffer.concat(base);
    }
    const padding = digest(Buffer.concat([zero, zero]));
    while (base.length < 8) {
        base.push(padding);
    }
    const pair = (first: Buffer, second: Buffer): Buffer => digest(Buffer.concat([first, second]));
    const [b0, b1, b2, b3, b4, b5, b6, b7] = base;
    assert(b0 && b1 && b2 && b3 && b4 && b5 && b6 && b7);
    return Buffer.concat([b2, b3, pair(b0, b1), pair(pair(b4, b5), pair(b6, b7))]);
}

function metadata_response(socket: Socket, payload: Buffer): void {
    if (payload[1] === 0) {
        assert(payload.subarray(2).includes(Buffer.from("ut_metadatai1e")));
        return;
    }
    assert.equal(payload[1], 7);
    assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
    if (mode === "metadata_silent") {
        return;
    }
    if (mode === "metadata_reject") {
        socket.write(
            frame(Buffer.concat([Buffer.from([20, 1]), text("d8:msg_typei2e5:piecei0ee")]))
        );
        return;
    }
    const bytes = Buffer.from(metadata_bytes);
    if (mode === "metadata_corrupt") {
        bytes[bytes.length - 1] = 0;
    }
    const send = (): void => {
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, 1]),
                    text(`d8:msg_typei1e5:piecei0e10:total_sizei${bytes.length}ee`),
                    bytes,
                ])
            )
        );
    };
    if (mode === "magnet_shared_deadline") {
        setTimeout(send, 600);
    } else {
        send();
    }
}

function send_hash_request(socket: Socket): void {
    const request = Buffer.alloc(49);
    request[0] = 21;
    ah.root.copy(request, 1);
    request.writeUInt32BE(2, 41);
    request.writeUInt32BE(1, 45);
    if (mode === "hash_piece_layer" || mode === "hash_proof") {
        request.writeUInt32BE(1, 33);
        request.writeUInt32BE(mode === "hash_proof" ? 2 : 0, 37);
        request.writeUInt32BE(mode === "hash_proof" ? 2 : 0, 45);
        expected_hashes = proof_hashes(mode === "hash_proof");
    }
    if (mode === "hash_oversize") {
        request.writeUInt32BE(0, 37);
        request.writeUInt32BE(1024, 41);
    }
    if (mode === "hash_unknown" || mode === "hash_flood") {
        request.fill(0xee, 1, 33);
    }
    expected_hash_request = Buffer.from(request.subarray(1));
    for (let count = 0; count < (mode === "hash_flood" ? 65 : 1); count += 1) {
        socket.write(frame(request));
    }
}

function layer_response(socket: Socket, payload: Buffer): void {
    assert.equal(payload.length, 49);
    assert(++layer_queries <= 16);
    const root = payload.subarray(1, 33);
    const entry = [ah, ch].find((value) => value.root.equals(root));
    assert(entry);
    assert.equal(payload.readUInt32BE(33), 1);
    assert.equal(payload.readUInt32BE(37), 0);
    assert.equal(payload.readUInt32BE(41), 2);
    assert.equal(payload.readUInt32BE(45), 0);
    if (mode === "magnet_timeout") {
        return;
    }
    if (mode === "magnet_reject") {
        socket.write(frame(Buffer.concat([Buffer.from([23]), payload.subarray(1)])));
        return;
    }
    const answer = Buffer.concat([Buffer.from([22]), payload.subarray(1), entry.layer]);
    if (mode === "magnet_bad_proof") {
        answer[49] = (answer.readUInt8(49) + 1) % 256;
    }
    if (mode === "magnet_wrong_fields") {
        answer.writeUInt32BE(2, 37);
    }
    if (mode === "magnet_shared_deadline") {
        setTimeout(() => socket.write(frame(answer)), 600);
    } else {
        socket.write(frame(answer));
    }
}

function maximum_connections(): number {
    if (!is_magnet) {
        return mode === "pause_resume" ? 2 : 1;
    }
    if (mode === "magnet_private") {
        return 1;
    }
    if (failed_layers) {
        return 2;
    }
    return is_pause ? 4 : 3;
}

function connection_phase(): Phase {
    if (mode.startsWith("metadata_") || (is_magnet && connections === 1)) {
        return "metadata";
    }
    if (is_magnet && connections === 2) {
        return "layers";
    }
    return "data";
}

const drip_queue: Buffer[] = [];
let drip_timer: ReturnType<typeof setInterval> | undefined;
let drip_current: Buffer | undefined;
let drip_offset = 0;

function drip_response(socket: Socket, bytes: Buffer): void {
    drip_queue.push(bytes);
    assert(drip_queue.length <= 8);
    if (drip_timer !== undefined) {
        return;
    }
    socket.once("close", () => {
        clearInterval(drip_timer);
        drip_timer = undefined;
    });
    drip_timer = setInterval(() => {
        drip_current ??= drip_queue.shift();
        if (!drip_current) {
            clearInterval(drip_timer);
            drip_timer = undefined;
            return;
        }
        const end = Math.min(drip_offset + 2048, drip_current.length);
        socket.write(drip_current.subarray(drip_offset, end));
        drip_offset = end;
        if (drip_offset === drip_current.length) {
            drip_current = undefined;
            drip_offset = 0;
        }
    }, 20);
}
