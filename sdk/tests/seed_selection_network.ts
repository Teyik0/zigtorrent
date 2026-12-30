import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { link, mkdir, mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { connect, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 16_384;
const wanted_bytes = 3 * piece_bytes;
const finished_ms_max = 30_000;
const versions = ["v1", "v2", "hybrid"] as const;
type Version = (typeof versions)[number];

function argument(name: string): string | undefined {
    return process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
}

function info_hash(torrent: Uint8Array, version: Version): Buffer {
    const bytes = Buffer.from(torrent);
    const start = bytes.indexOf("4:info") + 6;
    const layers = bytes.lastIndexOf("12:piece layers");
    const info = bytes.subarray(start, version === "v1" ? bytes.length - 1 : layers);
    return createHash(version === "v2" ? "sha256" : "sha1")
        .update(info)
        .digest()
        .subarray(0, 20);
}

type Served = { bitfield: number; data: Buffer; upload_only: boolean };

function request(index: number): Buffer {
    const message = Buffer.alloc(17);
    message.writeUInt32BE(13, 0);
    message[4] = 6;
    message.writeUInt32BE(index, 5);
    message.writeUInt32BE(piece_bytes, 13);
    return message;
}

type Received = { bitfield: number; pieces: Map<number, Buffer>; upload_only: boolean };

function receive(socket: Socket, received: Received, message: Buffer): void {
    if (message[0] === 5) {
        received.bitfield = message[1] ?? 0;
    } else if (message[0] === 20 && message[1] === 0) {
        received.upload_only = message.includes("11:upload_onlyi1e");
    } else if (message[0] === 1) {
        socket.write(Buffer.concat([request(0), request(1), request(2)]));
    } else if (message[0] === 7) {
        received.pieces.set(message.readUInt32BE(1), Buffer.from(message.subarray(9)));
    }
}

async function read_served(address: string, hash: Buffer): Promise<Served> {
    const [host, port] = address.split(":");
    const socket = connect({ host, port: Number(port) });
    socket.setTimeout(finished_ms_max, () => socket.destroy(new Error("peer timeout")));
    const reserved = Buffer.from([0, 0, 0, 0, 0, 0x10, 0, 0]);
    const name = Buffer.from("\x13BitTorrent protocol", "latin1");
    socket.write(Buffer.concat([name, reserved, hash, Buffer.alloc(20, 0x41)]));
    const hello = Buffer.from("\x14\x00d1:mdee", "latin1");
    const length = Buffer.alloc(4);
    length.writeUInt32BE(hello.length);
    socket.write(Buffer.concat([length, hello, Buffer.from([0, 0, 0, 1, 2])]));
    let pending = Buffer.alloc(0);
    let greeted = false;
    const received: Received = { bitfield: 0, pieces: new Map(), upload_only: false };
    const { pieces } = received;
    for await (const chunk of socket) {
        pending = Buffer.concat([pending, chunk]);
        if (!greeted) {
            if (pending.length < 68) {
                continue;
            }
            greeted = true;
            pending = pending.subarray(68);
        }
        while (pending.length >= 4 && pending.length >= 4 + pending.readUInt32BE(0)) {
            const message = pending.subarray(4, 4 + pending.readUInt32BE(0));
            pending = pending.subarray(4 + message.length);
            receive(socket, received, message);
        }
        if (pieces.size === 3) {
            break;
        }
    }
    socket.destroy();
    const data = Buffer.concat([0, 1, 2].map((index) => pieces.get(index) ?? Buffer.alloc(0)));
    return { bitfield: received.bitfield, data, upload_only: received.upload_only };
}

async function wait_until(ready: () => Promise<boolean>, label: string): Promise<void> {
    for (const finish = performance.now() + finished_ms_max; !(await ready()); await delay(10)) {
        assert(performance.now() < finish, label);
    }
}

async function wait_seeding(engine: Engine, handle: number): Promise<string> {
    await wait_until(async () => {
        const status = unwrap(await engine.torrent_status(handle));
        return status.is_seeding && status.state === "seeding" && status.pieces_verified === 3;
    }, "not seeding");
    const status = unwrap(await engine.torrent_status(handle));
    assert.equal(status.is_finished, true);
    assert.equal(status.total_wanted_bytes, BigInt(wanted_bytes));
    assert.equal(status.total_wanted_done_bytes, BigInt(wanted_bytes));
    const { bound_address } = unwrap(await engine.snapshot(handle));
    assert(bound_address !== null);
    return bound_address;
}

async function check(seed: Engine, version: Version): Promise<void> {
    const source = join(root, version, "source");
    await mkdir(source, { recursive: true });
    const wanted = randomBytes(wanted_bytes);
    await writeFile(join(source, "a"), wanted);
    await writeFile(join(source, "b"), randomBytes(piece_bytes));
    const torrent = unwrap(
        await seed.create_torrent({ path: source, piece_length_bytes: piece_bytes, version })
    );
    await rm(join(source, "b"));
    await link(join(source, "a"), join(root, version, "library"));
    const options = { announce_trackers: false, source_path: source, torrent } as const;
    const first = unwrap(await seed.start_seed({ ...options, file_priorities: [4, 0] }));
    await wait_seeding(seed, first);
    const refused = await seed.set_file_priorities(first, [4, 4]);
    assert.equal(refused.error?.code, "FilePolicyNotEnabled");
    const resume_data = unwrap(await seed.save_resume_data(first));
    unwrap(await seed.remove(first));
    const second = unwrap(
        await seed.start_seed({ ...options, file_priorities: [4, 0], resume_data })
    );
    const address = await wait_seeding(seed, second);
    const served = await read_served(address, info_hash(torrent, version));
    assert.deepEqual(served.data, wanted);
    assert.equal(served.bitfield, 0b1110_0000);
    assert.equal(served.upload_only, true);
    unwrap(await seed.remove(second));
    assert.deepEqual(await readFile(join(root, version, "library")), wanted);
    assert.equal((await stat(join(source, "a"))).nlink, 2);
    await assert.rejects(stat(join(source, "b")), { code: "ENOENT" });
    process.stdout.write(`SDK seed selection: ${version} served the linked file\n`);
}

const runtime = process.argv[2] ?? "";
assert(runtime === "bun" || runtime === "node");
const addon = argument("addon");
const sdk = await import(runtime === "bun" ? "../src/index.ts" : "../dist/index.js");
const engine: Engine = unwrap(
    await sdk.create_engine({
        network_autostart: false,
        ...(addon ? { native_path: resolve(addon) } : {}),
    })
);
const root = await mkdtemp(join(tmpdir(), "zt-seed-selection-"));
try {
    for (const version of versions) {
        await check(engine, version);
    }
} finally {
    await engine.close();
    await rm(root, { force: true, recursive: true });
}
