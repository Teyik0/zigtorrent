import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket } from "node:dgram";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 16_384;
const deadline_ms = 15_000;

type Mode = "plain" | "dynamic";

class UdpTracker {
    readonly socket = createSocket("udp4");
    announces = 0;

    async listen(): Promise<string> {
        report_socket_errors(this.socket, (error) => {
            throw error;
        });
        this.socket.on("message", (bytes, remote) => {
            if (bytes.length < 16) {
                return;
            }
            const action = bytes.readUInt32BE(8);
            const reply = Buffer.alloc(action === 0 ? 16 : 20);
            reply.writeUInt32BE(action, 0);
            bytes.copy(reply, 4, 12, 16);
            if (action === 0) {
                reply.writeBigUInt64BE(0x41_72_7a_74n, 8);
            } else if (action === 1) {
                this.announces += 1;
                reply.writeUInt32BE(1800, 8);
            } else {
                return;
            }
            this.socket.send(reply, remote.port, remote.address);
        });
        await new Promise<void>((done) => this.socket.bind(0, "127.0.0.1", done));
        return `udp://127.0.0.1:${this.socket.address().port}/announce`;
    }
}

function fixture(): { data: Buffer; torrent: Buffer; info_hash: string } {
    const data = Buffer.from(Array.from({ length: 3 * piece_bytes + 77 }, (_, i) => (i * 7) % 253));
    const hashes: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += piece_bytes) {
        hashes.push(
            createHash("sha1")
                .update(data.subarray(offset, offset + piece_bytes))
                .digest()
        );
    }
    const pieces = Buffer.concat(hashes);
    const info = Buffer.concat([
        Buffer.from(`d6:lengthi${data.length}e4:name6:tr.bin12:piece lengthi${piece_bytes}e`),
        Buffer.from(`6:pieces${pieces.length}:`),
        pieces,
        Buffer.from("e"),
    ]);
    return {
        data,
        info_hash: createHash("sha1").update(info).digest("hex"),
        torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]),
    };
}

async function until(
    read: () => Promise<TransferSnapshot>,
    accepts: (value: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const finish = Date.now() + deadline_ms;
    for (;;) {
        const value = await read();
        assert.notEqual(value.state, "failed", value.error?.message ?? "TransferFailed");
        if (accepts(value)) {
            return value;
        }
        assert(Date.now() < finish, `SeedTrackerDeadline phase=${value.phase}`);
        await delay(10);
    }
}

async function announced(tracker: UdpTracker, count: number): Promise<void> {
    const finish = Date.now() + deadline_ms;
    while (tracker.announces < count) {
        assert(Date.now() < finish, `AnnounceDeadline announces=${tracker.announces}`);
        await delay(10);
    }
}

async function scenario(api: Engine, base: string, mode: Mode): Promise<void> {
    const directory = join(base, mode);
    await mkdir(directory);
    const value = fixture();
    const source_path = join(directory, "source");
    const output_path = join(directory, "output");
    await writeFile(source_path, value.data);
    const tracker = new UdpTracker();
    const url = await tracker.listen();
    const seed = unwrap(
        await api.start_seed({ announce_trackers: false, source_path, torrent: value.torrent })
    );
    try {
        const ready = await until(
            async () => unwrap(await api.snapshot(seed)),
            (snapshot) => snapshot.listening && snapshot.bound_address !== null
        );
        const port = ready.bound_address?.split(":").at(-1);
        const handle = unwrap(
            await api.start({
                dynamic_selection: mode === "dynamic",
                magnet: `magnet:?xt=urn:btih:${value.info_hash}&x.pe=127.0.0.1:${port}`,
                output_path,
                seed_after_download: {},
                torrent: value.torrent,
            })
        );
        await until(
            async () => unwrap(await api.snapshot(handle)),
            (snapshot) =>
                snapshot.listening &&
                snapshot.verified_bytes === BigInt(value.data.length) &&
                (snapshot.phase === "seeding" || snapshot.state === "complete")
        );
        assert.deepEqual(await readFile(output_path), value.data);
        assert.equal(tracker.announces, 0);
        unwrap(await api.replace_trackers(handle, [{ tier: 0, url }]));
        unwrap(await api.reannounce(handle));
        await announced(tracker, 1);
        const first = tracker.announces;
        unwrap(await api.reannounce(handle));
        await announced(tracker, first + 1);
        unwrap(await api.remove(handle));
        console.log(`SDK seed tracker replace ${mode}: ${tracker.announces} announces passed`);
    } finally {
        unwrap(await api.remove(seed));
        tracker.socket.close();
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
const api: Engine = unwrap(
    await (runtime === "bun"
        ? binding.create_bun_engine(addon, { network_autostart: false })
        : binding.create_native_engine(addon, { network_autostart: false }))
);
const directory = await mkdtemp(join(tmpdir(), "zt-seed-tracker-replace-"));
try {
    for (const mode of ["plain", "dynamic"] as const) {
        await scenario(api, directory, mode);
    }
} finally {
    unwrap(await api.close());
    await rm(directory, { force: true, recursive: true });
}
