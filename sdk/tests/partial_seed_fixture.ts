import assert from "node:assert/strict";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { Client, frame, until } from "./auto_seed_fixture.ts";
import { unwrap } from "./unwrap.ts";

const expected_closure = /UnexpectedEndOfStream|ECONNRESET/u;

export function listening(api: Engine, handle: number): Promise<TransferSnapshot> {
    return until(
        async () => unwrap(await api.snapshot(handle)),
        (value) => {
            assert.notEqual(value.state, "failed", value.error?.message ?? "PartialSeedFailed");
            return value.listening;
        }
    );
}

export function endpoint(value: TransferSnapshot): string {
    assert.equal(value.state, "complete");
    assert.equal(value.mode, "seed");
    assert.equal(value.phase, "seeding");
    assert(value.bound_address);
    return value.bound_address;
}

export class Probe {
    readonly client: Client;

    constructor(client: Client) {
        this.client = client;
    }

    static async connect(address: string, hash: Buffer, mask: number): Promise<Probe> {
        const client = await Client.connect(address);
        const probe = new Probe(client);
        try {
            client.socket.write(
                Buffer.concat([
                    Buffer.from("\x13BitTorrent protocol"),
                    Buffer.alloc(8),
                    hash,
                    Buffer.alloc(20, 0x62),
                ])
            );
            const hello = await client.read(68);
            assert.deepEqual(hello.subarray(0, 20), Buffer.from("\x13BitTorrent protocol"));
            assert.deepEqual(hello.subarray(28, 48), hash);
            assert.deepEqual(await client.message(), Buffer.from([5, mask]));
            client.socket.write(frame(Buffer.from([2])));
            assert.deepEqual(await client.message(), Buffer.from([1]));
            return probe;
        } catch (error) {
            client.socket.destroy();
            await client.closed();
            throw error;
        }
    }

    request(piece: number): Buffer {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(piece, 1);
        request.writeUInt32BE(257, 9);
        this.client.socket.write(frame(request));
        return request;
    }

    async block(piece: number, expected: Buffer): Promise<void> {
        const request = this.request(piece);
        const response = await this.client.message();
        assert.equal(response[0], 7);
        assert.deepEqual(response.subarray(1, 9), request.subarray(1, 9));
        assert.deepEqual(response.subarray(9), expected.subarray(0, 257));
    }

    async unavailable(piece: number): Promise<void> {
        this.request(piece);
        await assert.rejects(this.client.message(), expected_closure);
        await this.client.closed();
    }

    async close(): Promise<void> {
        this.client.socket.destroy();
        await this.client.closed();
    }
}

export async function probe(
    api: Engine,
    handle: number,
    hash: Buffer,
    mask: number,
    expected: Buffer,
    missing_piece: number
): Promise<void> {
    const address = endpoint(await listening(api, handle));
    const healthy = await Probe.connect(address, hash, mask);
    try {
        if (mask !== 0) {
            await healthy.block(0, expected);
        }
        const hostile = await Probe.connect(address, hash, mask);
        try {
            await hostile.unavailable(missing_piece);
        } finally {
            await hostile.close();
        }
        if (mask !== 0) {
            await healthy.block(0, expected);
        }
    } finally {
        await healthy.close();
    }
}
