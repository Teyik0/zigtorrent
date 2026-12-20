import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createSocket } from "node:dgram";
import { mkdir, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { PieceGate } from "./dynamic_seed_v1_gate.ts";
import { data, files, hash, Pair, torrent } from "./file_policy_fixture.ts";
import { PartialTracker } from "./partial_seed_tracker.ts";
import { unwrap } from "./unwrap.ts";
import { Source } from "./v2_file_policy_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";

export type Transport = "tcp" | "utp";
export type Format = "v1" | "v2" | "hybrid" | "v2-direct" | "hybrid-direct";
export type Factory = () => Promise<Engine>;

export class DynamicSource {
    readonly format: Format;
    readonly transport: Transport;
    readonly pair?: Pair;
    readonly source?: Source;
    readonly tracker: PartialTracker;
    private piece_gate?: PieceGate;
    directory: string;

    constructor(format: Format, transport: Transport, directory: string) {
        this.format = format;
        this.transport = transport;
        this.directory = directory;
        if (format === "v1") {
            this.pair = new Pair(transport);
        } else {
            this.source = new Source(format === "hybrid" || format === "hybrid-direct", transport);
        }
        const hybrid = this.source?.value.hybrid ?? false;
        this.tracker = new PartialTracker(
            this.hash(),
            hybrid ? this.source?.value.hash_v1 : undefined
        );
    }

    async listen(api: Engine, cli: string): Promise<void> {
        if (this.pair) {
            await mkdir(this.directory, { recursive: true });
            await this.pair.listen(this.directory, cli);
            if (this.transport === "utp") {
                this.piece_gate = await PieceGate.attach(this.pair);
            }
        } else {
            assert(this.source);
            await this.source.listen(api);
            this.directory = this.source.directory;
        }
        await this.tracker.listen();
    }

    hash(): Buffer {
        return this.source?.value.hash.subarray(0, 20) ?? hash;
    }

    torrent(): Buffer {
        return this.source?.value.torrent ?? torrent;
    }

    uri(): string {
        const uri = this.pair?.uri ?? this.source?.magnet("btmh");
        assert(uri);
        const selected = this.pair ? "0,3" : "0";
        const tracker = encodeURIComponent(this.tracker.url);
        return `${uri}&so=${selected}&tr=${tracker}`;
    }

    priorities(high: boolean): number[] {
        return this.pair ? [0, 0, 0, high ? 7 : 0, 0] : [0, high ? 7 : 0, 0];
    }

    range_file(): number {
        return this.pair ? 4 : 1;
    }
    selected_path(): string {
        return this.pair ? "high" : "nested/c";
    }
    selected_expected(): Buffer {
        return this.source?.value.data[1] ?? data.subarray(131_072, 393_216);
    }
    ignored_path(): string {
        return this.pair ? "b" : "nested/c";
    }
    final_mask(): number {
        return this.pair ? 0xf0 : 0x9c;
    }
    initial_left(): bigint {
        return this.pair ? 393217n : 393218n;
    }
    final_left(): bigint {
        return this.pair ? 1n : 131073n;
    }

    expected(range = false): Buffer {
        if (this.source) {
            return this.source.value.data[range ? 1 : 0];
        }
        const file = files[range ? 4 : 0];
        return data.subarray(file.offset, file.offset + file.length);
    }

    requests() {
        return this.pair?.model.requests ?? this.source?.watch.requests ?? [];
    }

    allow(pieces: readonly number[]): void {
        if (this.piece_gate) {
            this.piece_gate.allow(pieces);
        } else if (this.pair) {
            this.pair.gate();
            for (const piece of pieces) {
                this.pair.release(piece);
            }
        } else {
            this.source?.allow(pieces);
        }
    }

    healthy(): void {
        this.pair?.healthy();
        this.source?.healthy();
        this.tracker.healthy();
    }

    async offline(): Promise<void> {
        this.pair?.offline(true);
        await this.source?.offline();
    }

    async close(): Promise<void> {
        const results = await Promise.allSettled([
            this.pair?.close(),
            this.source?.close(),
            this.tracker.close(),
        ]);
        for (const result of results) {
            if (result.status === "rejected") {
                throw result.reason;
            }
        }
    }
}

export function observe(
    api: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    return until(
        async () => unwrap(await api.snapshot(handle)),
        (value) => {
            assert.notEqual(value.state, "failed", value.error?.message ?? "DynamicSeedFailed");
            return accepts(value);
        }
    );
}

export async function policy(api: Engine, handle: number, priorities: readonly number[]) {
    const request = unwrap(await api.set_file_priorities(handle, priorities));
    return until(
        async () => unwrap(await api.file_policy(handle)),
        (value) => {
            assert.equal(value.error, null);
            return value.applied_generation === request.requested_generation && !value.applying;
        }
    );
}

export async function native_upload(
    addon: string,
    source: DynamicSource,
    address: string,
    output: string,
    range: boolean
): Promise<void> {
    const torrent_path = `${output}.torrent`;
    await writeFile(torrent_path, source.torrent());
    const script = fileURLToPath(new URL("./dynamic_seed_client.ts", import.meta.url));
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const child = spawn(
        process.execPath,
        [
            script,
            runtime,
            `--addon=${addon}`,
            `--format=${source.format}`,
            `--address=${address}`,
            `--output=${output}`,
            `--hash=${source.hash().toString("hex")}`,
            `--torrent=${torrent_path}`,
            `--file=${range ? source.range_file() : 0}`,
            "--plaintext",
        ],
        { stdio: ["ignore", "pipe", "pipe"] }
    );
    let stdout = "";
    let stderr = "";
    let failure: Error | undefined;
    child.stdout.on("data", (bytes: Buffer) => {
        if (stdout.length + bytes.length > 4096) {
            failure ??= new Error("ClientStdoutCapacity");
            child.kill("SIGKILL");
        } else {
            stdout += bytes.toString();
        }
    });
    child.stderr.on("data", (bytes: Buffer) => {
        if (stderr.length + bytes.length > 65_536) {
            failure ??= new Error("ClientStderrCapacity");
            child.kill("SIGKILL");
        } else {
            stderr += bytes.toString();
        }
    });
    const closed = new Promise<number | null>((ready, reject) => {
        child.once("error", reject);
        child.once("close", ready);
    });
    try {
        assert.equal(await bounded(closed, 12_000), 0, stderr);
        assert.equal(failure, undefined);
        const result = JSON.parse(stdout);
        assert.equal(result.bytes_hex, source.expected(range).subarray(0, 257).toString("hex"));
    } finally {
        if (child.exitCode === null && child.signalCode === null) {
            child.kill("SIGKILL");
        }
        await bounded(closed, 1500);
    }
}

export async function rebind(address: string, transport: Transport): Promise<void> {
    const port = Number(address.split(":").at(-1));
    if (transport === "tcp") {
        const server = createServer();
        await bounded(
            new Promise<void>((ready, reject) => {
                server.once("error", reject);
                server.listen(port, "127.0.0.1", ready);
            })
        );
        await bounded(new Promise<void>((ready) => server.close(() => ready())));
    } else {
        const socket = createSocket("udp4");
        try {
            await bounded(
                new Promise<void>((ready, reject) => {
                    socket.once("error", reject);
                    socket.bind(port, "127.0.0.1", ready);
                })
            );
        } finally {
            await bounded(new Promise<void>((ready) => socket.close(ready)));
        }
    }
}
