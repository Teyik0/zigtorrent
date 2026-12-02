import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import { error_code_names } from "../src/error_codes.ts";
import { decode_natpmp_snapshot, encode_natpmp_command } from "../src/natpmp_codec.ts";
import type { NatPmpOptions, NatPmpSnapshot } from "../src/types.ts";

function packet(
    options: {
        phase?: NatPmpSnapshot["phase"];
        error?: "NatPmpGatewayRefused";
        cleanup_error?: "NatPmpNoResponse";
    } = {}
): Uint8Array {
    const phase = options.phase ?? "mapped";
    const failures = [options.error, options.cleanup_error];
    const texts = failures.map((name) => new TextEncoder().encode(name ?? ""));
    const bytes = new Uint8Array(128 + texts.reduce((total, text) => total + text.length, 0));
    bytes.set(new TextEncoder().encode("ZTNP"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, ["stopped", "mapping", "mapped", "failed"].indexOf(phase), true);
    view.setUint32(20, options.error ? 2 : 65_536, true);
    view.setUint32(24, options.cleanup_error ? 4 : 65_536, true);
    view.setBigUint64(32, 9_007_199_254_740_993n, true);
    view.setBigUint64(40, 0xff_ff_ff_ff_ff_ff_ff_ffn, true);
    view.setBigUint64(56, 9_007_199_254_740_995n, true);
    if (phase === "mapped") {
        view.setUint32(12, 1, true);
        bytes.set([203, 0, 113, 9], 16);
        view.setUint32(80, 1, true);
        view.setUint32(84, 6881, true);
        view.setUint32(88, 16_881, true);
        view.setBigInt64(96, 9_007_199_254_740_993n, true);
    }
    let cursor = 128;
    for (const [index, name] of failures.entries()) {
        const text = texts[index];
        if (name !== undefined && text !== undefined) {
            view.setUint32(64 + index * 8, error_code_names().indexOf(name) + 1, true);
            view.setUint32(68 + index * 8, text.length, true);
            bytes.set(text, cursor);
            cursor += text.length;
        }
    }
    return bytes;
}

test("NAT-PMP codec snapshots option getters once and encodes exact controls", () => {
    let reads = 0;
    const bytes = encode_natpmp_command(52, 17, {
        get gateway() {
            reads += 1;
            return reads === 1 ? "127.0.0.1:5351" : "unsafe.invalid:5351";
        },
        tcp_port: 6881,
    });
    expect(reads).toBe(1);
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(52);
    expect(view.getUint32(20, true)).toBe(6881);
    expect(view.getUint32(28, true)).toBe(7200);
    expect(view.getUint32(36, true)).toBe(17);
    expect(new TextDecoder().decode(bytes.subarray(40))).toBe("127.0.0.1:53510.0.0.0:0");
    for (const operation of [53, 54] as const) {
        const control = encode_natpmp_command(operation, 17);
        expect(control.byteLength).toBe(40);
        expect(control.subarray(8, 36).every((value) => value === 0)).toBe(true);
        expect(() => encode_natpmp_command(operation, 17, { gateway: "127.0.0.1:5351" })).toThrow();
    }
});

test("NAT-PMP codec rejects hostnames unsafe endpoints and invalid lease bounds", () => {
    const invalid: unknown[] = [
        undefined,
        null,
        [],
        {},
        { gateway: "router.invalid:5351", tcp_port: 6881 },
        { gateway: "[::1]:5351", tcp_port: 6881 },
        { gateway: "0.0.0.0:5351", tcp_port: 6881 },
        { gateway: "224.0.0.1:5351", tcp_port: 6881 },
        { gateway: "127.0.0.1:0", tcp_port: 6881 },
        { gateway: "127.0.0.1:5351", tcp_port: 65_536 },
        { gateway: "127.0.0.1:5351", udp_port: -1 },
        { gateway: "127.0.0.1:5351" },
        { gateway: "127.0.0.1:5351", lifetime_seconds: 0, tcp_port: 6881 },
        { gateway: "127.0.0.1:5351", local_address: "0.0.0.1:0", tcp_port: 6881 },
        { gateway: "127.0.0.1:5351", local_address: "::", tcp_port: 6881 },
    ];
    for (const options of invalid) {
        expect(() => encode_natpmp_command(52, 17, options as NatPmpOptions)).toThrow();
    }
    for (const session of [0, -1, 0x1_00_00_00_00, 1.5, Number.NaN]) {
        expect(() => encode_natpmp_command(53, session)).toThrow("InvalidEngineSession");
    }
});

test("NAT-PMP codec preserves counters boot expiry and independent cleanup diagnostics", () => {
    const { snapshot } = decode_natpmp_snapshot(packet());
    expect(snapshot.external_address).toBe("203.0.113.9");
    expect(snapshot.requests_sent).toBe(9_007_199_254_740_993n);
    expect(snapshot.packets_received).toBe(0xff_ff_ff_ff_ff_ff_ff_ffn);
    expect(snapshot.restarts).toBe(9_007_199_254_740_995n);
    expect(snapshot.mappings).toEqual([
        {
            expires_at_boot_ms: 9_007_199_254_740_993n,
            external_port: 16_881,
            internal_port: 6881,
            protocol: "udp",
        },
    ]);
    expect(Object.isFrozen(snapshot.mappings)).toBe(true);
    const stopped = decode_natpmp_snapshot(
        packet({
            cleanup_error: "NatPmpNoResponse",
            error: "NatPmpGatewayRefused",
            phase: "stopped",
        })
    ).snapshot;
    expect(stopped.error?.code).toBe("NatPmpGatewayRefused");
    expect(stopped.cleanup_error?.code).toBe("NatPmpNoResponse");
    expect(stopped.gateway_result).toBe(2);
    expect(stopped.cleanup_gateway_result).toBe(4);
    expect(stopped.mappings).toHaveLength(0);
});

test("NAT-PMP codec rejects malformed snapshots hidden leases and aliased backing memory", () => {
    const bytes = packet();
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_natpmp_snapshot(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [4, 0],
        [8, 4],
        [12, 2],
        [20, 65_537],
        [24, 65_537],
        [28, 1],
        [64, 1],
        [68, 1],
        [80, 2],
        [84, 0],
        [88, 65_536],
        [92, 1],
        [104, 2],
        [108, 1],
        [116, 1],
    ] as const) {
        const modified = bytes.slice();
        new DataView(modified.buffer).setUint32(offset, value, true);
        expect(() => decode_natpmp_snapshot(modified)).toThrow();
    }
    const negative = bytes.slice();
    new DataView(negative.buffer).setBigInt64(96, -1n, true);
    expect(() => decode_natpmp_snapshot(negative)).toThrow();
    const stopped = bytes.slice();
    new DataView(stopped.buffer).setUint32(8, 0, true);
    expect(() => decode_natpmp_snapshot(stopped)).toThrow();
    expect(() => decode_natpmp_snapshot(new Uint8Array(new SharedArrayBuffer(128)))).toThrow();
    const detached = packet();
    structuredClone(detached, { transfer: [detached.buffer] });
    expect(() => decode_natpmp_snapshot(detached)).toThrow();
});

test("NAT-PMP facade checks session lifecycle and refuses false stop acknowledgements", async () => {
    const state: { active: boolean; invalid_stop: boolean; wrong_session: boolean } = {
        active: false,
        invalid_stop: false,
        wrong_session: false,
    };
    const operations: number[] = [];
    const engine = wrap_engine(
        await create_engine_with((request, decode) => {
            const operation = new DataView(request.buffer).getUint32(4, true);
            operations.push(operation);
            if (operation === 0 || operation === 6) {
                const reply = new Uint8Array(56);
                reply.set(new TextEncoder().encode("ZTS1"));
                new DataView(reply.buffer).setUint32(4, 17, true);
                return decode(reply);
            }
            if (operation === 52) {
                state.active = true;
            }
            if (operation === 54 && !state.invalid_stop) {
                state.active = false;
            }
            const response = packet({ phase: state.active ? "mapped" : "stopped" });
            if (state.wrong_session) {
                new DataView(response.buffer).setUint32(4, 18, true);
            }
            return decode(response);
        })
    );
    expect((await engine.natpmp_snapshot()).data?.phase).toBe("stopped");
    expect(
        (await engine.natpmp_start({ gateway: "127.0.0.1:5351", udp_port: 6881 })).data?.phase
    ).toBe("mapped");
    state.wrong_session = true;
    expect((await engine.natpmp_snapshot()).error?.code).toBe("InvalidEngineSession");
    state.wrong_session = false;
    state.invalid_stop = true;
    expect((await engine.natpmp_stop()).error?.code).toBe("InvalidNatPmpSnapshot");
    state.invalid_stop = false;
    expect((await engine.natpmp_stop()).data?.phase).toBe("stopped");
    expect((await engine.close()).error).toBeNull();
    const count = operations.length;
    expect((await engine.natpmp_snapshot()).error?.code).toBe("EngineClosed");
    expect((await engine.natpmp_stop()).error?.code).toBe("EngineClosed");
    expect(operations).toHaveLength(count);
});
