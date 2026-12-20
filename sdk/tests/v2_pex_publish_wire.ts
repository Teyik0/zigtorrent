import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { Client, frame, until } from "./auto_seed_fixture.ts";
import { bytes_field, field } from "./dht_listener_fixture.ts";
import { engine, type Runtime } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { fixture } from "./v2_file_policy_fixture.ts";
import { DataPeer } from "./v2_metadata_persistence_peer.ts";
import { contents } from "./v2_pex_fixture.ts";
import { private_fixture } from "./v2_pex_peer.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const include_drop = process.argv.includes("--drop");
const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
type Mode = "normal" | "remap" | "disabled" | "mismatch" | "private";

function mapping(client: Client, id: number, port?: number) {
    client.socket.write(
        frame(
            Buffer.from(
                `\x14\x00d1:md11:ut_metadatai7e6:ut_pexi${id}ee${port ? `1:pi${port}e` : ""}e`
            )
        )
    );
}

function request_metadata(client: Client) {
    client.socket.write(frame(Buffer.from("\x14\x01d8:msg_typei0e5:piecei0ee")));
}

async function connect(address: string, hash: Buffer, identity: number): Promise<Client> {
    const client = await Client.connect(address);
    client.socket.write(
        Buffer.concat([
            Buffer.from("\x13BitTorrent protocol"),
            Buffer.from([0, 0, 0, 0, 0, 16, 0, 0]),
            hash,
            Buffer.alloc(20, identity),
        ])
    );
    const hello = await client.read(68);
    assert.deepEqual(hello.subarray(28, 48), hash);
    const extended = await client.message();
    assert.deepEqual(extended.subarray(0, 2), Buffer.from([20, 0]));
    assert.equal((await client.message())[0], 5);
    return client;
}

async function barrier(client: Client): Promise<Buffer[]> {
    request_metadata(client);
    const updates: Buffer[] = [];
    for (let count = 0; count < 4; count += 1) {
        const message = await client.message();
        assert.equal(message[0], 20);
        if (message[1] === 7) {
            return updates;
        }
        assert.equal(message[1], 9, "IncorrectDirectionalPexId");
        updates.push(message.subarray(2));
    }
    throw new Error("PexWireMessageLimit");
}

async function close(client: Client | undefined) {
    client?.socket.destroy();
    await client?.closed();
}

async function scenario(mode: Mode) {
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-pex-wire-"));
    const api = await engine(runtime as Runtime, addon);
    const value = fixture(true);
    const torrent = mode === "private" ? private_fixture(true) : value.torrent;
    const info = field(torrent, "info");
    assert(info);
    const hash = createHash("sha256").update(info).digest().subarray(0, 20);
    const provider = new DataPeer(value);
    let first: Client | undefined;
    let second: Client | undefined;
    try {
        await contents(directory, value);
        await provider.listen();
        const handle = unwrap(
            await api.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                peer_timeout_ms: 60_000,
                source_path: directory,
                torrent,
            })
        );
        const listening = await until(
            async () => unwrap(await api.snapshot(handle)),
            (s) => s.listening
        );
        assert(listening.bound_address);
        first = await connect(listening.bound_address, hash, 0x77);
        mapping(first, 0, Number(provider.address.split(":").at(-1)));
        assert.deepEqual(await barrier(first), []);
        second = await connect(
            listening.bound_address,
            mode === "mismatch" ? value.hash_v1 : hash,
            0x62
        );
        mapping(second, mode === "remap" || mode === "disabled" ? 0 : 9);
        if (mode === "remap") {
            assert.deepEqual(await barrier(second), []);
            mapping(second, 9);
        }
        const updates = await barrier(second);
        const positive = mode === "normal" || mode === "remap";
        assert.equal(updates.length, positive ? 1 : 0);
        if (positive) {
            const [body] = updates;
            assert(body);
            const contact = bytes_field(body, "added");
            assert.equal(contact.length, 6);
            assert.deepEqual(contact.subarray(0, 4), Buffer.from([127, 0, 0, 1]));
            assert.equal(contact.readUInt16BE(4), Number(provider.address.split(":").at(-1)));
            assert.deepEqual(bytes_field(body, "added.f"), Buffer.from([0]));
            if (include_drop && mode === "normal") {
                const sent = Date.now();
                await close(first);
                first = undefined;
                second.read_timeout_ms = 65_000;
                const active = second;
                const pulse = setInterval(() => active.socket.write(frame(Buffer.alloc(0))), 1000);
                try {
                    const dropped = await second.message();
                    const elapsed_ms = Date.now() - sent;
                    assert(
                        elapsed_ms >= 59_900 && elapsed_ms < 65_000,
                        `InvalidCadence:${elapsed_ms}`
                    );
                    assert.deepEqual(dropped.subarray(0, 2), Buffer.from([20, 9]));
                    assert.deepEqual(bytes_field(dropped.subarray(2), "dropped"), contact);
                    process.stdout.write(`SDK v2 PEX idle drop ${runtime}: ${elapsed_ms} ms\n`);
                } finally {
                    clearInterval(pulse);
                }
            }
        } else {
            const waiting = second.message().then(
                () => false,
                () => false
            );
            assert(await Promise.race([waiting, delay(200).then(() => true)]));
            await close(second);
            second = undefined;
            await waiting;
        }
        process.stdout.write(`SDK v2 PEX wire ${runtime} ${mode}: passed\n`);
    } finally {
        await close(second);
        await close(first);
        unwrap(await api.close());
        await provider.close();
        await rm(directory, { force: true, recursive: true });
    }
}

for (const mode of ["normal", "remap", "disabled", "mismatch", "private"] as const) {
    await scenario(mode);
}
