import assert from "node:assert/strict";
import type { RemoteInfo } from "node:dgram";
import type { Pair } from "./file_policy_fixture.ts";

type Proxy = Pair["udp"][number];
type Flow = Proxy["flows"][number];
type Gate = { proxy: Proxy; flow: Flow; piece?: number; waiting: Buffer[] };

export class PieceGate {
    readonly pair: Pair;
    readonly entries: Gate[] = [];
    readonly allowed = new Set<number>();

    private constructor(pair: Pair) {
        this.pair = pair;
    }

    static async attach(pair: Pair): Promise<PieceGate> {
        assert.equal(pair.transport, "utp");
        assert.equal(pair.udp.length, 2);
        const result = new PieceGate(pair);
        for (const [index, proxy] of pair.udp.entries()) {
            const child = pair.children[index];
            assert(child);
            const endpoint = await child.address();
            const port = Number(endpoint.split(":").at(-1));
            proxy.gate = false;
            for (const flow of proxy.flows) {
                assert(result.entries.length < 16);
                const entry: Gate = { flow, proxy, waiting: [] };
                result.entries.push(entry);
                PieceGate.observe(entry);
                flow.socket.removeAllListeners("message");
                flow.socket.on("message", (bytes: Buffer, remote: RemoteInfo) => {
                    try {
                        result.receive(entry, bytes, remote, port);
                    } catch (error) {
                        pair.model.failure ??= error;
                    }
                });
            }
        }
        return result;
    }

    private static observe(entry: Gate): void {
        const { callbacks } = entry.flow.decoder;
        const { hello, message } = callbacks;
        callbacks.hello = (bytes, metadata) => {
            entry.piece = undefined;
            entry.waiting.length = 0;
            hello(bytes, metadata);
        };
        callbacks.message = (bytes) => {
            message(bytes);
            if (bytes[0] === 6) {
                assert.equal(bytes.length, 13);
                entry.piece = bytes.readUInt32BE(1);
                assert(entry.piece < 5);
            }
        };
    }

    private receive(entry: Gate, bytes: Buffer, remote: RemoteInfo, port: number): void {
        assert.equal(remote.address, "127.0.0.1");
        assert.equal(remote.port, port);
        assert(bytes.length >= 20 && bytes.length <= 1500);
        assert(++entry.proxy.packets <= 65_536);
        if (bytes[0] === 1 && entry.piece !== undefined && !this.allowed.has(entry.piece)) {
            if (entry.flow.active) {
                assert(entry.waiting.length < 512, "PieceGateCapacity");
                entry.waiting.push(Buffer.from(bytes));
            }
            return;
        }
        entry.proxy.socket.send(bytes, entry.flow.client_port, "127.0.0.1");
    }

    allow(pieces: readonly number[]): void {
        assert(pieces.length <= 5);
        this.allowed.clear();
        for (const piece of pieces) {
            assert(Number.isInteger(piece) && piece >= 0 && piece < 5);
            this.allowed.add(piece);
        }
        for (const entry of this.entries) {
            if (!entry.flow.active) {
                entry.waiting.length = 0;
            }
            if (entry.piece === undefined || !this.allowed.has(entry.piece)) {
                continue;
            }
            for (const bytes of entry.waiting.splice(0)) {
                entry.proxy.socket.send(bytes, entry.flow.client_port, "127.0.0.1");
            }
        }
    }
}
