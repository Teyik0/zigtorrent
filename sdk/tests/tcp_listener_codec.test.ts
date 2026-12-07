import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import { error_code_names } from "../src/error_codes.ts";
import {
    decode_tcp_listener_snapshot,
    encode_tcp_listener_command,
} from "../src/tcp_listener_codec.ts";
import type { TcpListenerOptions } from "../src/types.ts";

function packet(present = true, failure?: "NetworkDown"): Uint8Array {
    const text = new TextEncoder().encode(failure ?? "");
    const bytes = new Uint8Array(80 + text.length);
    bytes.set(new TextEncoder().encode("ZTLC"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    if (present) {
        view.setUint32(8, 1, true);
        view.setUint32(16, 6881, true);
        view.setUint32(20, 4, true);
        bytes.set([127, 0, 0, 1], 24);
    }
    view.setBigUint64(40, 0xff_ff_ff_ff_ff_ff_ff_ffn, true);
    view.setBigUint64(48, 0xff_ff_ff_ff_ff_ff_ff_fen, true);
    view.setBigUint64(56, 1n, true);
    if (failure !== undefined) {
        view.setUint32(12, error_code_names().indexOf(failure) + 1, true);
        view.setUint32(64, text.length, true);
        bytes.set(text, 80);
    }
    return bytes;
}

test("TCP listener codec owns the address once and encodes exact controls", () => {
    let reads = 0;
    const bytes = encode_tcp_listener_command(48, 17, {
        get listen_address() {
            reads++;
            return "[::1]:0";
        },
    });
    expect(reads).toBe(1);
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(48);
    expect(view.getUint32(12, true)).toBe(7);
    expect(view.getUint32(36, true)).toBe(17);
    expect(new TextDecoder().decode(bytes.subarray(40))).toBe("[::1]:0");
    for (const operation of [49, 50] as const) {
        const control = encode_tcp_listener_command(operation, 17);
        expect(control.length).toBe(40);
        expect(control.subarray(8, 36).every((value) => value === 0)).toBe(true);
        expect(() => encode_tcp_listener_command(operation, 17, { listen_address: "x" })).toThrow();
    }
});

test("TCP listener codec rejects malformed options sessions and unbounded text", () => {
    for (const value of [
        undefined,
        null,
        false,
        1,
        "x",
        {},
        { listen_address: "" },
        { listen_address: "\0" },
        { listen_address: "x".repeat(129) },
    ]) {
        expect(() => encode_tcp_listener_command(48, 17, value as TcpListenerOptions)).toThrow();
    }
    for (const session of [0, -1, 1.5, 0x1_00_00_00_00, Number.NaN]) {
        expect(() => encode_tcp_listener_command(49, session)).toThrow("InvalidEngineSession");
    }
    expect(() => encode_tcp_listener_command(47 as 48, 17)).toThrow("InvalidEngineOperation");
});

test("TCP listener snapshots own counters addresses and errors across native buffer reuse", () => {
    const original = packet(true, "NetworkDown");
    const shifted = new Uint8Array(original.length + 2);
    shifted.set(original, 1);
    const result = decode_tcp_listener_snapshot(shifted.subarray(1, -1));
    original.fill(0);
    shifted.fill(0);
    expect(result.snapshot.bound_address).toBe("127.0.0.1:6881");
    expect(result.snapshot.connections_accepted).toBe(0xff_ff_ff_ff_ff_ff_ff_ffn);
    expect(result.snapshot.connections_routed).toBe(0xff_ff_ff_ff_ff_ff_ff_fen);
    expect(result.snapshot.connections_rejected).toBe(1n);
    expect(result.snapshot.phase).toBe("failed");
    expect(result.snapshot.error?.code).toBe("NetworkDown");
    expect(Object.isFrozen(result.snapshot)).toBe(true);
    expect(Object.isFrozen(result.snapshot.error)).toBe(true);
    expect(decode_tcp_listener_snapshot(packet(false)).snapshot.phase).toBe("stopped");
    expect(result.snapshot.utp_relay).toEqual({
        proxy_association: "none",
        proxy_last_error: null,
        proxy_retries: 0,
    });
});

test("TCP listener snapshots report the shared uTP relay association state", () => {
    const bytes = packet(false);
    const view = new DataView(bytes.buffer);
    view.setUint32(68, 2, true);
    view.setUint32(72, 726, true);
    view.setUint32(76, 4, true);
    const { snapshot } = decode_tcp_listener_snapshot(bytes);
    expect(snapshot.phase).toBe("stopped");
    expect(snapshot.utp_relay).toEqual({
        proxy_association: "retrying",
        proxy_last_error: "AssociationClosed",
        proxy_retries: 4,
    });
    expect(Object.isFrozen(snapshot.utp_relay)).toBe(true);
});

test("TCP listener snapshots reject truncation reserved bytes hostile geometry and counters", () => {
    const bytes = packet();
    for (let length = 0; length < bytes.length; length++) {
        expect(() => decode_tcp_listener_snapshot(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [4, 0],
        [8, 2],
        [16, 0],
        [16, 65_536],
        [20, 7],
        [28, 1],
        [64, 1],
        [68, 3],
        [72, 0xff_ff],
    ] as const) {
        const copy = bytes.slice();
        new DataView(copy.buffer).setUint32(offset, value, true);
        expect(() => decode_tcp_listener_snapshot(copy)).toThrow();
    }
    const counters = bytes.slice();
    new DataView(counters.buffer).setBigUint64(56, 2n, true);
    expect(() => decode_tcp_listener_snapshot(counters)).toThrow("InvalidTcpListenerSnapshot");
    const failed = packet(true, "NetworkDown");
    failed[80] = 0xff;
    expect(() => decode_tcp_listener_snapshot(failed)).toThrow();
    const shared = new Uint8Array(new SharedArrayBuffer(80));
    expect(() => decode_tcp_listener_snapshot(shared)).toThrow();
    const detached = packet();
    structuredClone(detached, { transfer: [detached.buffer] });
    expect(() => decode_tcp_listener_snapshot(detached)).toThrow();
    const ipv6 = packet();
    ipv6.fill(0, 24, 40);
    ipv6[39] = 1;
    new DataView(ipv6.buffer).setUint32(20, 6, true);
    expect(decode_tcp_listener_snapshot(ipv6).snapshot.bound_address).toBe("[::1]:6881");
});

test("TCP listener facade checks session identity lifecycle and returned readiness", async () => {
    const operations: number[] = [];
    const state: Record<"active" | "invalid_start" | "invalid_stop" | "wrong_session", boolean> = {
        active: false,
        invalid_start: false,
        invalid_stop: false,
        wrong_session: false,
    };
    const engine = wrap_engine(
        await create_engine_with((request, decode) => {
            const operation = new DataView(request.buffer).getUint32(4, true);
            operations.push(operation);
            if (operation === 0 || operation === 6) {
                const open = new Uint8Array(56);
                open.set(new TextEncoder().encode("ZTS1"));
                new DataView(open.buffer).setUint32(4, 17, true);
                return decode(open);
            }
            if (operation === 48 && !state.invalid_start) {
                state.active = true;
            } else if (operation === 50 && !state.invalid_stop) {
                state.active = false;
            }
            const response = packet(state.active);
            if (state.wrong_session) {
                new DataView(response.buffer).setUint32(4, 18, true);
            }
            return decode(response);
        })
    );
    expect((await engine.listen_tcp_snapshot()).data?.phase).toBe("stopped");
    state.invalid_start = true;
    expect((await engine.listen_tcp({ listen_address: "127.0.0.1:0" })).error?.code).toBe(
        "InvalidTcpListenerSnapshot"
    );
    state.invalid_start = false;
    expect((await engine.listen_tcp({ listen_address: "127.0.0.1:0" })).data?.phase).toBe(
        "running"
    );
    state.wrong_session = true;
    expect((await engine.listen_tcp_snapshot()).error?.code).toBe("InvalidEngineSession");
    state.wrong_session = false;
    state.invalid_stop = true;
    expect((await engine.listen_tcp_stop()).error?.code).toBe("InvalidTcpListenerSnapshot");
    state.invalid_stop = false;
    expect((await engine.listen_tcp_stop()).data?.phase).toBe("stopped");
    await engine.close();
    const count = operations.length;
    expect((await engine.listen_tcp_snapshot()).error?.code).toBe("EngineClosed");
    expect(operations.length).toBe(count);
});
