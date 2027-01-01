import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { fixture } from "./large_v2_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { shared_port } from "./shared_port.ts";
import { unwrap } from "./unwrap.ts";
import { complete, exact, materialize } from "./v2_transport_fixture.ts";
import { observe } from "./v2_utp_fixture.ts";

function tcp_trap(after_handshake: boolean) {
    const sockets = new Set<Socket>();
    const handshakes: Buffer[] = [];
    const stats = { accepted: 0 };
    const server = createServer((socket) => {
        stats.accepted += 1;
        sockets.add(socket);
        let bytes = Buffer.alloc(0);
        socket.on("data", (part: Buffer) => {
            if (bytes.length === 68) {
                return;
            }
            bytes = Buffer.concat([bytes, part]);
            assert(bytes.length <= 68);
            if (bytes.length === 68) {
                handshakes.push(bytes);
                if (after_handshake) {
                    const response = Buffer.from(bytes);
                    response.fill(0, 20, 28);
                    response.fill(0x51, 48);
                    socket.write(response);
                }
            }
        });
        socket.on("close", () => sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            assert.equal(error.code, "ECONNRESET");
        });
    });
    return { handshakes, server, sockets, stats };
}

async function verify_trap(trap: ReturnType<typeof tcp_trap>, expected: number): Promise<void> {
    assert.equal(trap.stats.accepted, expected);
    assert.equal(trap.handshakes.length, trap.stats.accepted);
    for (const finish = Date.now() + 1000; trap.sockets.size > 0; ) {
        assert(Date.now() < finish, "TrapConnectionStaysOpen");
        await delay(5);
    }
    const [initial] = trap.handshakes;
    assert(initial);
    for (const handshake of trap.handshakes) {
        assert.equal(handshake[0], 19);
        assert.equal(handshake.subarray(1, 20).toString(), "BitTorrent protocol");
        assert.deepEqual(handshake.subarray(48), initial.subarray(48));
    }
}

async function run(
    engine: Engine,
    options: { hybrid: boolean; ipv6: boolean; after_handshake: boolean }
): Promise<void> {
    const { hybrid, ipv6, after_handshake } = options;
    const value = fixture(4, hybrid);
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-transport-fallback-"));
    const trap = tcp_trap(after_handshake);
    let source: number | undefined;
    let receiver: number | undefined;
    try {
        const port = await shared_port();
        await new Promise<void>((done, reject) => {
            trap.server.once("error", reject);
            trap.server.listen({ host: ipv6 ? "::1" : "127.0.0.1", ipv6Only: ipv6, port }, done);
        });
        const address = trap.server.address();
        assert(address && typeof address === "object");
        const endpoint = ipv6 ? `[::1]:${address.port}` : `127.0.0.1:${address.port}`;
        const origin = join(directory, "source");
        const expected = await materialize(origin, value);
        source = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                listen_address: endpoint,
                source_path: origin,
                torrent: value.torrent,
                transport: "utp",
            })
        );
        await observe(engine, source, (snapshot) => snapshot.listening);
        receiver = unwrap(
            await engine.start_v2({
                output_path: join(directory, "output"),
                peer_address: endpoint,
                timeout_ms: 20_000,
                torrent: value.torrent,
                transport: "auto",
            })
        );
        await complete(engine, receiver, value.total_bytes);
        await exact(join(directory, "output"), expected);
        await verify_trap(trap, hybrid && !after_handshake ? 2 : 1);
        const state = unwrap(await engine.snapshot(source));
        assert.equal(state.connections_accepted, 1);
        console.log(
            "SdkAutoTransport",
            JSON.stringify({ after_handshake, bytes: value.total_bytes, hybrid, ipv6 })
        );
    } finally {
        if (receiver !== undefined) {
            unwrap(await engine.remove(receiver));
        }
        if (source !== undefined) {
            unwrap(await engine.remove(source));
        }
        for (const socket of trap.sockets) {
            socket.destroy();
        }
        await new Promise<void>((done) => trap.server.close(() => done()));
        await rm(directory, { force: true, recursive: true });
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    try {
        for (const hybrid of [false, true]) {
            for (const ipv6 of [false, true]) {
                for (const after_handshake of [true, false]) {
                    await run(engine, { after_handshake, hybrid, ipv6 });
                }
            }
        }
    } finally {
        unwrap(await engine.close());
    }
}
await main();
