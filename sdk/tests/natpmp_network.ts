import assert from "node:assert/strict";
import { createSocket, type RemoteInfo } from "node:dgram";
import { once } from "node:events";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { create_engine } from "@zigtorrent/sdk";
import type { Engine, NatPmpOptions, NatPmpSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

class Gateway {
    readonly socket = createSocket("udp4");
    readonly mappings = [0, 0];
    readonly deletions = [0, 0];
    readonly active = [false, false];
    readonly started = performance.now();
    failure: Error | undefined;
    readonly refuse_tcp: boolean;
    readonly deletion_result: number;
    grant_seconds = 120;
    withhold_renewals: boolean;

    constructor(options = { deletion_result: 0, refuse_tcp: false, withhold_renewals: false }) {
        this.refuse_tcp = options.refuse_tcp;
        this.deletion_result = options.deletion_result;
        this.withhold_renewals = options.withhold_renewals;
    }

    async open() {
        this.socket.on("error", (error) => {
            this.failure = error;
        });
        this.socket.on("message", (bytes, remote) => {
            try {
                this.reply(bytes, remote);
            } catch (cause) {
                this.failure = cause instanceof Error ? cause : new Error(String(cause));
            }
        });
        this.socket.bind(0, "127.0.0.1");
        await once(this.socket, "listening");
    }

    options(): NatPmpOptions {
        const bound = this.socket.address();
        assert(typeof bound !== "string");
        return {
            gateway: `127.0.0.1:${bound.port}`,
            lifetime_seconds: 120,
            local_address: "127.0.0.1:0",
            tcp_port: 6882,
            udp_port: 6881,
        };
    }

    check() {
        if (this.failure) {
            throw this.failure;
        }
    }

    reply(bytes: Buffer, remote: RemoteInfo) {
        assert.equal(bytes[0], 0);
        const [, opcode] = bytes;
        assert(opcode === 0 || opcode === 1 || opcode === 2);
        assert.equal(bytes.length, opcode === 0 ? 2 : 12);
        const reply = Buffer.alloc(opcode === 0 ? 12 : 16);
        reply[1] = opcode + 128;
        reply.writeUInt32BE(500 + Math.floor((performance.now() - this.started) / 1000), 4);
        if (opcode === 0) {
            reply.set([203, 0, 113, 9], 8);
        } else {
            this.mapping(bytes, reply, opcode - 1);
            if (this.withhold_renewals && bytes.readUInt32BE(8) !== 0) {
                return;
            }
        }
        this.socket.send(reply, remote.port, remote.address, (error) => {
            if (error) {
                this.failure = error;
            }
        });
    }

    mapping(request: Buffer, reply: Buffer, index: number) {
        assert.equal(request.readUInt16BE(2), 0);
        const port = request.readUInt16BE(4);
        assert.equal(port, 6881 + index);
        reply.writeUInt16BE(port, 8);
        if (request.readUInt32BE(8) === 0) {
            assert.equal(request.readUInt16BE(6), 0);
            this.deletions[index] = (this.deletions[index] ?? 0) + 1;
            this.active[index] = false;
            reply.writeUInt16BE(this.deletion_result, 2);
            return;
        }
        assert.equal(request.readUInt32BE(8), 120);
        assert.equal(request.readUInt16BE(6), this.active[index] ? port + 10_000 : port);
        this.mappings[index] = (this.mappings[index] ?? 0) + 1;
        if (this.refuse_tcp && index === 1) {
            reply.writeUInt16BE(2, 2);
        } else {
            this.active[index] = true;
            reply.writeUInt16BE(port + 10_000, 10);
            reply.writeUInt32BE(this.grant_seconds, 12);
        }
    }

    async close() {
        await new Promise<void>((done) => this.socket.close(done));
    }
}

async function until(
    api: Engine,
    gateway: Gateway,
    ready: (snapshot: NatPmpSnapshot) => boolean
): Promise<NatPmpSnapshot> {
    const deadline = performance.now() + 5000;
    while (performance.now() < deadline) {
        gateway.check();
        const snapshot = unwrap(await api.natpmp_snapshot());
        if (ready(snapshot)) {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("NatPmpFixtureDeadline");
}

function validate_mapped(snapshot: NatPmpSnapshot) {
    assert.equal(snapshot.phase, "mapped");
    assert.equal(snapshot.error, null);
    assert.equal(snapshot.cleanup_error, null);
    assert.equal(snapshot.external_address, "203.0.113.9");
    assert.deepEqual(
        snapshot.mappings.map((value) => [
            value.protocol,
            value.internal_port,
            value.external_port,
        ]),
        [
            ["udp", 6881, 16_881],
            ["tcp", 6882, 16_882],
        ]
    );
    for (const mapping of snapshot.mappings) {
        assert(mapping.expires_at_boot_ms > 0n);
    }
    assert(snapshot.requests_sent >= 3n);
    assert(snapshot.packets_received >= 3n);
}

async function lifecycle(addon: string) {
    const gateway = new Gateway();
    await gateway.open();
    let api: Engine | undefined;
    try {
        api = unwrap(await create_engine({ native_path: addon, network_autostart: false }));
        assert.equal(unwrap(await api.natpmp_snapshot()).phase, "stopped");
        const options = { ...gateway.options() };
        unwrap(await api.natpmp_start(options));
        options.gateway = "untrusted.invalid:5351";
        options.tcp_port = 9999;
        validate_mapped(await until(api, gateway, (snapshot) => snapshot.phase === "mapped"));
        assert.equal(
            (await api.natpmp_start(gateway.options())).error?.code,
            "NatPmpAlreadyRunning"
        );
        const stopped = unwrap(await api.natpmp_stop());
        assert.equal(stopped.phase, "stopped");
        assert.equal(stopped.external_address, null);
        assert.equal(stopped.mappings.length, 0);
        assert.equal(stopped.cleanup_error, null);
        assert.deepEqual(gateway.deletions, [1, 1]);
        unwrap(await api.natpmp_stop());
        assert.deepEqual(gateway.deletions, [1, 1]);
        unwrap(await api.natpmp_start(gateway.options()));
        validate_mapped(await until(api, gateway, (snapshot) => snapshot.phase === "mapped"));
        unwrap(await api.close());
        assert.deepEqual(gateway.deletions, [2, 2]);
        assert.equal((await api.natpmp_snapshot()).error?.code, "EngineClosed");
        gateway.check();
    } finally {
        await api?.close();
        await gateway.close();
    }
}

async function refusal(addon: string) {
    const gateway = new Gateway({
        deletion_result: 4,
        refuse_tcp: true,
        withhold_renewals: false,
    });
    await gateway.open();
    let api: Engine | undefined;
    try {
        api = unwrap(await create_engine({ native_path: addon, network_autostart: false }));
        unwrap(await api.natpmp_start(gateway.options()));
        const failed = await until(
            api,
            gateway,
            (snapshot) => snapshot.phase === "failed" && snapshot.cleanup_gateway_result === 4
        );
        assert.equal(failed.error?.code, "NatPmpGatewayRefused");
        assert.equal(failed.gateway_result, 2);
        assert.equal(failed.cleanup_error?.code, "NatPmpGatewayRefused");
        const stopped = unwrap(await api.natpmp_stop());
        assert.equal(stopped.phase, "stopped");
        assert.equal(stopped.external_address, null);
        assert.equal(stopped.mappings.length, 0);
        assert.equal(stopped.gateway_result, 2);
        assert.equal(stopped.cleanup_gateway_result, 4);
        assert.equal(stopped.error?.code, "NatPmpGatewayRefused");
        assert.equal(stopped.cleanup_error?.code, "NatPmpGatewayRefused");
        assert.equal((await api.close()).error?.code, "NatPmpGatewayRefused");
        gateway.check();
    } finally {
        await api?.close();
        await gateway.close();
    }
}

async function renewal_expiry(addon: string) {
    const gateway = new Gateway();
    gateway.grant_seconds = 2;
    await gateway.open();
    let api: Engine | undefined;
    try {
        api = unwrap(await create_engine({ native_path: addon, network_autostart: false }));
        unwrap(await api.natpmp_start(gateway.options()));
        const initial = await until(api, gateway, (value) => value.phase === "mapped");
        validate_mapped(initial);
        const renewed = await until(
            api,
            gateway,
            (value) =>
                value.mappings.length === 2 &&
                value.mappings.every(
                    (mapping, index) =>
                        mapping.expires_at_boot_ms >
                        (initial.mappings[index]?.expires_at_boot_ms ?? 0n)
                )
        );
        validate_mapped(renewed);
        assert(gateway.mappings.every((count) => count >= 2));
        gateway.withhold_renewals = true;
        const expired = await until(
            api,
            gateway,
            (value) => value.phase === "mapping" && value.mappings.length === 0
        );
        assert.equal(expired.error, null);
        assert.equal(expired.cleanup_error, null);
        assert(expired.requests_sent > renewed.requests_sent);
        const stopped = unwrap(await api.natpmp_stop());
        assert.equal(stopped.phase, "stopped");
        assert.equal(stopped.external_address, null);
        assert.equal(stopped.mappings.length, 0);
        assert.equal(stopped.cleanup_error, null);
        assert.deepEqual(gateway.deletions, [1, 1]);
        unwrap(await api.close());
        gateway.check();
    } finally {
        await api?.close();
        await gateway.close();
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
await lifecycle(addon);
console.log(JSON.stringify({ case: "mapping-stop-restart-close", result: "passed", runtime }));
await refusal(addon);
console.log(JSON.stringify({ case: "refusal-cleanup-diagnostics", result: "passed", runtime }));
await renewal_expiry(addon);
console.log(JSON.stringify({ case: "renewal-expiry-withdrawal", result: "passed", runtime }));
