import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { digest, fixture } from "./v2_upload_fixture.ts";

const mode = process.argv[2] ?? "roundtrip";
const hybrid = process.argv[3] === "hybrid";
const data = fixture(hybrid, mode === "bad_sha1");
if (mode === "fixture") {
    process.exit(0);
}
const info_hash = Buffer.from(readFileSync("v2.hash", "utf8"), "hex").subarray(0, 20);
let failure: unknown = null;
let connections = 0;
let socket: Socket | undefined;
let pending: Buffer = Buffer.alloc(0);
let hello = false;
let initial = false;
let wanted = false;
let unchoked = false;
let stage = "choked";
let uploaded = 0;
let quota_success = 0;
let rejects = 0;
let proof_rejects = 0;
let proofs = 0;
const haves: number[] = [];
let waiting: Buffer[] = [];
const received_requests = new Set<string>();
let expected_request: Buffer | undefined;
let expected_proof: Buffer | undefined;
let frames = 0;

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

function send(payload: Buffer): void {
    assert(socket);
    socket.write(frame(payload));
}

function upload(piece: number, begin: number, length: number): Buffer {
    const request = Buffer.alloc(13);
    request[0] = 6;
    request.writeUInt32BE(piece, 1);
    request.writeUInt32BE(begin, 5);
    request.writeUInt32BE(length, 9);
    expected_request = request.subarray(1);
    return request;
}

function proof(index: number): void {
    const request = Buffer.alloc(49);
    request[0] = 21;
    data.root.copy(request, 1);
    request.writeUInt32BE(index, 37);
    request.writeUInt32BE(2, 41);
    request.writeUInt32BE(2, 45);
    expected_proof = request.subarray(1);
    send(request);
}

function answer(request: Buffer): Buffer {
    const bytes = data.pieces[request.readUInt32BE(1)];
    assert(bytes);
    const begin = request.readUInt32BE(5);
    const length = request.readUInt32BE(9);
    assert(length > 0 && length <= 16_384 && begin + length <= bytes.length);
    return Buffer.concat([
        Buffer.from([7]),
        request.subarray(1, 9),
        bytes.subarray(begin, begin + length),
    ]);
}

function released(request: Buffer): boolean {
    const index = request.readUInt32BE(1);
    if (stage === "initial") {
        return index === 0;
    }
    return stage !== "flow" || index <= 2;
}

function flush(): void {
    const answered = waiting.filter(released);
    waiting = waiting.filter((request) => !released(request));
    for (const request of answered) {
        send(answer(request));
    }
}

function overlap(): void {
    if (!unchoked || stage !== "ready" || waiting.length < 2) {
        return;
    }
    const index = waiting.findIndex(
        (request) => request.readUInt32BE(1) === 1 && request.readUInt32BE(5) === 0
    );
    if (index < 0) {
        return;
    }
    const [first] = waiting.splice(index, 1);
    assert(first && socket);
    stage = "upload";
    socket.write(Buffer.concat([frame(answer(first)), frame(upload(0, 0, 16_384))]));
}

function have(payload: Buffer): void {
    assert.equal(payload.length, 5);
    const index = payload.readUInt32BE(1);
    assert(index < 5 && !haves.includes(index));
    haves.push(index);
    if (index === 0) {
        if (mode === "quota") {
            stage = "quota_upload";
            send(upload(0, 0, 1));
        } else if (mode === "corrupt") {
            stage = "corrupt_wait";
            writeFileSync("peer.mutate", "ready");
        } else {
            stage = "ready";
        }
        overlap();
    }
    if (index === 2 && mode !== "quota") {
        stage = "not_interested";
        send(Buffer.from([3]));
        send(upload(0, 0, 1));
    }
}

function quota_rejected(): boolean {
    if (stage === "quota_reject") {
        assert.equal(quota_success, 64);
        stage = "quota_after_interest";
        send(Buffer.from([3]));
        send(Buffer.from([2]));
        send(upload(0, 0, 1));
        return true;
    }
    if (stage === "quota_after_interest") {
        assert.equal(quota_success, 64);
        assert.equal(uploaded, 64);
        stage = "quota_done";
        flush();
        return true;
    }
    return false;
}

function rejected(payload: Buffer): void {
    assert.equal(payload.length, 13);
    assert(expected_request);
    assert.deepEqual(payload.subarray(1), expected_request);
    rejects++;
    if (quota_rejected()) {
        return;
    }
    if (stage === "choked") {
        stage = "unverified";
        send(Buffer.from([2]));
        send(upload(1, 0, 16_384));
    } else if (stage === "unverified") {
        stage = mode === "resume" ? "ready" : "initial";
        if (mode === "resume") {
            overlap();
        } else {
            flush();
        }
    } else if (stage === "overflow") {
        stage = "flow";
        flush();
    } else if (stage === "not_interested") {
        stage = "reinterested";
        send(Buffer.from([2]));
    } else if (stage === "gap" && !hybrid) {
        stage = "done";
        flush();
    } else {
        assert.fail(`UnexpectedReject:${stage}`);
    }
}

function uploaded_piece(payload: Buffer): void {
    assert(expected_request);
    assert.deepEqual(payload.subarray(1, 9), expected_request.subarray(0, 8));
    const bytes = payload.subarray(9);
    if (stage === "quota_upload") {
        assert.deepEqual(bytes, data.a.subarray(0, 1));
        uploaded += bytes.length;
        assert(++quota_success <= 64);
        if (quota_success === 64) {
            stage = "quota_reject";
        }
        send(upload(0, 0, 1));
        return;
    }
    if (stage === "upload") {
        assert.deepEqual(bytes, data.a.subarray(0, 16_384));
        uploaded += bytes.length;
        stage = "hash_verified";
        proof(0);
    } else if (stage === "gap" && hybrid) {
        assert.equal(bytes.length, 16_384);
        assert.equal(bytes[0], data.a[65_536]);
        assert(bytes.subarray(1).every((value) => value === 0));
        uploaded += bytes.length;
        stage = "done";
        flush();
    } else {
        assert.fail(`UnexpectedUpload:${stage}`);
    }
}

function hashes(payload: Buffer): void {
    assert(expected_proof);
    assert.deepEqual(payload.subarray(1, 49), expected_proof);
    if (stage === "hash_unverified") {
        assert.equal(payload[0], 23);
        assert.equal(payload.length, 49);
        proof_rejects++;
        stage = "overflow";
        send(upload(0, 32_768, 1));
    } else {
        assert.equal(stage, "hash_verified");
        assert.equal(payload[0], 22);
        assert.deepEqual(payload.subarray(49), data.proof);
        const hash = (offset: number): Buffer =>
            payload.subarray(49 + offset * 32, 81 + offset * 32);
        const pair = digest(Buffer.concat([hash(0), hash(1)]));
        assert.deepEqual(
            digest(Buffer.concat([digest(Buffer.concat([pair, hash(2)])), hash(3)])),
            data.root
        );
        proofs++;
        stage = "hash_unverified";
        proof(2);
    }
}

function interest_control(payload: Buffer): boolean {
    if (payload[0] === 2) {
        assert(!wanted);
        wanted = true;
        const cancel = upload(0, 0, 1);
        cancel[0] = 8;
        send(cancel);
        send(upload(1, 0, 16_384));
    } else if (payload[0] === 1) {
        unchoked = true;
        if (stage === "reinterested") {
            stage = "gap";
            send(upload(2, hybrid ? 0 : 1, hybrid ? 16_384 : 1));
        }
        overlap();
    } else if (payload[0] === 0) {
        assert(stage === "not_interested" || stage === "quota_after_interest");
        unchoked = false;
    } else {
        return false;
    }
    return true;
}

function control(payload: Buffer): void {
    if (!initial) {
        assert.deepEqual(payload, Buffer.from([5, mode === "resume" ? 0x80 : 0]));
        initial = true;
        return;
    }
    if (interest_control(payload)) {
        return;
    }
    if (payload[0] === 4) {
        have(payload);
    } else if (payload[0] === 16) {
        rejected(payload);
    } else if (payload[0] === 7) {
        uploaded_piece(payload);
    } else if (payload[0] === 22 || payload[0] === 23) {
        hashes(payload);
    } else if (payload[0] === 8) {
        assert.equal(payload.length, 13);
        assert(received_requests.delete(payload.subarray(1).toString("hex")));
        const index = waiting.findIndex((request) =>
            request.subarray(1).equals(payload.subarray(1))
        );
        if (index >= 0) {
            waiting.splice(index, 1);
        }
    } else {
        assert.equal(payload[0], 6);
        assert.equal(payload.length, 13);
        assert(waiting.length < 8);
        assert(received_requests.size < 64);
        received_requests.add(payload.subarray(1).toString("hex"));
        waiting.push(Buffer.from(payload));
        if (stage === "initial" || stage === "flow" || stage === "done" || stage === "quota_done") {
            flush();
        }
        overlap();
    }
}

function receive(bytes: Buffer): void {
    assert(pending.length + bytes.length <= 65_536);
    pending = Buffer.concat([pending, bytes]);
    if (!hello) {
        if (pending.length < 68) {
            return;
        }
        assert.equal(pending.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(pending.subarray(28, 48), info_hash);
        const response = Buffer.from(pending.subarray(0, 68));
        response.fill(0, 20, 28);
        response.fill(0x58, 48, 68);
        assert(socket);
        socket.write(response);
        send(Buffer.from([5, 0xf8]));
        send(Buffer.from([1]));
        pending = pending.subarray(68);
        hello = true;
    }
    while (pending.length >= 4) {
        const length = pending.readUInt32BE(0);
        assert(length > 0 && length <= 18_033);
        if (pending.length < length + 4) {
            break;
        }
        assert(++frames <= 128);
        const payload = pending.subarray(4, length + 4);
        pending = pending.subarray(length + 4);
        control(payload);
    }
}

function validate_close(): void {
    if (failure) {
        return;
    }
    try {
        if (mode === "corrupt") {
            assert.equal(uploaded, 0);
        } else if (mode === "bad_sha1") {
            assert.deepEqual(haves, []);
        } else if (mode === "quota") {
            assert.equal(stage, "quota_done");
            assert.deepEqual([...haves].sort(), [0, 1, 2, 3, 4]);
            assert.equal(quota_success, 64);
            assert.equal(uploaded, 64);
            assert.equal(rejects, 4);
            assert.equal(proofs, 0);
            assert.equal(proof_rejects, 0);
        } else {
            assert.equal(stage, "done");
            assert.deepEqual([...haves].sort(), mode === "resume" ? [1, 2, 3, 4] : [0, 1, 2, 3, 4]);
            assert.equal(uploaded, hybrid ? 32_768 : 16_384);
            assert.equal(proofs, 1);
            assert.equal(proof_rejects, 1);
            assert.equal(rejects, hybrid ? 4 : 5);
        }
    } catch (error) {
        failure ??= error;
    }
}

const server = createServer((stream) => {
    assert(++connections === 1);
    socket = stream;
    stream.setTimeout(6000, () => stream.destroy());
    stream.on("error", () => stream.destroy());
    stream.on("data", (bytes) => {
        try {
            receive(Buffer.from(bytes));
        } catch (error) {
            failure ??= error;
            stream.destroy();
        }
    });
    stream.on("close", () => {
        validate_close();
        writeFileSync("peer.uploaded", String(uploaded));
        writeFileSync("peer.haves", JSON.stringify(haves));
        server.close(() => {
            process.stdin.destroy();
            if (failure) {
                console.error(failure);
                process.exitCode = 1;
            }
        });
    });
});
if (mode === "corrupt") {
    process.stdin.on("data", (bytes: Buffer) => {
        assert.equal(bytes.toString(), "mutated\n");
        assert.equal(stage, "corrupt_wait");
        stage = "corrupt_upload";
        send(upload(0, 0, 16_384));
    });
}
server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    console.log(`listening: 127.0.0.1:${address.port}`);
});
setTimeout(() => {
    console.error("UploadPeerDeadline");
    socket?.destroy();
    server.close();
    process.exitCode = 1;
}, 10_000).unref();
