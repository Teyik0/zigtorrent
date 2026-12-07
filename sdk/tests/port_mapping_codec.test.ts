import { expect, test } from "bun:test";
import { error_code_names } from "../src/error_codes.ts";
import {
    decode_port_mapping_snapshot,
    encode_port_mapping_command,
} from "../src/port_mapping_codec.ts";
import type { PortMappingOptions } from "../src/types.ts";

const extension_offset = 56 + 4 * 96;
const endpoints_offset = extension_offset + 32;
const header_bytes = endpoints_offset + 4 * 24;

function packet(options: { vote_error?: string; provider_error?: string } = {}): Uint8Array {
    const names = [options.vote_error, options.provider_error].filter(
        (name): name is string => name !== undefined
    );
    const texts = names.map((name) => new TextEncoder().encode(name));
    const bytes = new Uint8Array(
        header_bytes + texts.reduce((total, text) => total + text.length, 0)
    );
    bytes.set(new TextEncoder().encode("ZTPM"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 1, true);
    bytes.set([203, 0, 113, 9], 16);
    view.setBigUint64(24, 9_007_199_254_740_993n, true);
    view.setBigUint64(32, 3n, true);
    view.setBigUint64(40, 0xff_ff_ff_ff_ff_ff_ff_ffn, true);
    view.setUint32(56, 1, true);
    view.setUint32(60, 2, true);
    view.setUint32(64, 1, true);
    bytes.set([203, 0, 113, 9], 68);
    view.setUint32(72, 65_536, true);
    view.setUint32(96, 1, true);
    view.setUint32(100, 6881, true);
    view.setUint32(104, 16_881, true);
    view.setBigInt64(112, 9_007_199_254_740_993n, true);
    for (const index of [1, 2, 3]) {
        view.setUint32(56 + index * 96 + 16, 65_536, true);
    }
    const lane6 = 56 + 3 * 96;
    view.setUint32(lane6, 1, true);
    view.setUint32(lane6 + 4, 2, true);
    view.setUint32(lane6 + 40, 1, true);
    view.setUint32(lane6 + 44, 6881, true);
    view.setUint32(lane6 + 48, 26_881, true);
    view.setBigInt64(lane6 + 56, 5n, true);
    view.setUint32(extension_offset, 1, true);
    view.setUint32(extension_offset + 4, 1, true);
    view.setUint32(extension_offset + 8, 1, true);
    bytes.set([0x20, 1, 0x0d, 0xb8], extension_offset + 16);
    bytes[extension_offset + 31] = 7;
    view.setUint32(endpoints_offset, 4, true);
    view.setUint32(endpoints_offset + 4, 5351, true);
    bytes.set([192, 168, 1, 1], endpoints_offset + 8);
    view.setUint32(endpoints_offset + 48, 6, true);
    view.setUint32(endpoints_offset + 52, 5351, true);
    bytes[endpoints_offset + 48 + 23] = 1;
    let cursor = header_bytes;
    if (options.vote_error !== undefined) {
        view.setUint32(48, error_code_names().indexOf(options.vote_error as never) + 1, true);
        view.setUint32(52, options.vote_error.length, true);
        bytes.set(new TextEncoder().encode(options.vote_error), cursor);
        cursor += options.vote_error.length;
    }
    if (options.provider_error !== undefined) {
        const base = 56 + 2 * 96;
        view.setUint32(base, 1, true);
        view.setUint32(base + 4, 3, true);
        view.setUint32(base + 16, 718, true);
        view.setUint32(
            base + 20,
            error_code_names().indexOf(options.provider_error as never) + 1,
            true
        );
        view.setUint32(base + 24, options.provider_error.length, true);
        bytes.set(new TextEncoder().encode(options.provider_error), cursor);
    }
    return bytes;
}

test("port mapping codec snapshots option getters once and encodes exact controls", () => {
    let reads = 0;
    const url = "http://192.168.1.1:49000/description.xml";
    const bytes = encode_port_mapping_command(58, 17, {
        enable_pcp: true,
        enable_upnp: true,
        get gateway() {
            reads += 1;
            return reads === 1 ? "192.168.1.1:5351" : "unsafe.invalid:5351";
        },
        local_address: "192.168.1.20:0",
        tcp_port: 6881,
        upnp_description_url: url,
    });
    expect(reads).toBe(1);
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(58);
    expect(view.getUint32(8, true)).toBe(15);
    expect(view.getUint32(20, true)).toBe(6881);
    expect(view.getUint32(24, true)).toBe(0);
    expect(view.getUint32(28, true)).toBe(3600);
    expect(view.getUint32(32, true)).toBe(url.length);
    expect(view.getUint32(36, true)).toBe(17);
    expect(new TextDecoder().decode(bytes.subarray(64))).toBe(
        `192.168.1.1:5351192.168.1.20:0${url}`
    );
    for (const operation of [59, 60] as const) {
        const control = encode_port_mapping_command(operation, 17);
        expect(control.byteLength).toBe(40);
        expect(control.subarray(8, 36).every((value) => value === 0)).toBe(true);
        expect(() =>
            encode_port_mapping_command(operation, 17, {
                gateway: "127.0.0.1:5351",
                local_address: "127.0.0.1:0",
            })
        ).toThrow();
    }
});

test("port mapping codec rejects unsafe endpoints providers and lease bounds", () => {
    const base = { gateway: "127.0.0.1:5351", local_address: "127.0.0.1:0", tcp_port: 6881 };
    const invalid: unknown[] = [
        undefined,
        null,
        [],
        {},
        { ...base, gateway: "router.invalid:5351" },
        { ...base, gateway: "[::1]:5351" },
        { ...base, gateway: "127.0.0.1:0" },
        { ...base, gateway: "224.0.0.1:5351" },
        { ...base, tcp_port: 65_536 },
        { ...base, tcp_port: 0 },
        { ...base, lifetime_seconds: 0 },
        { ...base, enable_natpmp: false, enable_pcp: false, enable_upnp: false },
        { ...base, enable_pcp: "yes" },
        { ...base, enable_ipv6: "yes" },
        { ...base, enable_upnp: true, upnp_description_url: "https://127.0.0.1/x" },
        { ...base, enable_upnp: false, upnp_description_url: "http://127.0.0.1/x" },
        { ...base, enable_ipv6: false, gateway6: "[::1]:5351" },
        { ...base, gateway6: "127.0.0.1:5351" },
        { ...base, gateway6: "[::1]:0" },
        { ...base, gateway6: "[fe80::1]:5351" },
        { ...base, gateway6: "[ff02::1]:5351" },
        { ...base, local_address6: "[::1]" },
        { ...base, strategy: "random" },
        { ...base, probe_timeout_ms: 0 },
        { ...base, retry_interval_ms: 1.5 },
        {
            ...base,
            enable_upnp: true,
            upnp_description_url: `http://127.0.0.1/${"a".repeat(1100)}`,
        },
    ];
    for (const options of invalid) {
        expect(() => encode_port_mapping_command(58, 17, options as PortMappingOptions)).toThrow();
    }
    for (const session of [0, -1, 0x1_00_00_00_00, 1.5, Number.NaN]) {
        expect(() => encode_port_mapping_command(59, session)).toThrow("InvalidEngineSession");
    }
});

test("port mapping codec preserves providers counters expiry and failure names", () => {
    const { session_id, snapshot } = decode_port_mapping_snapshot(
        packet({ provider_error: "NatPmpGatewayRefused", vote_error: "NatPmpNoResponse" })
    );
    expect(session_id).toBe(17);
    expect(snapshot.phase).toBe("mapped");
    expect(snapshot.external_address).toBe("203.0.113.9");
    expect(snapshot.votes_published).toBe(9_007_199_254_740_993n);
    expect(snapshot.vote_failures).toBe(3n);
    expect(snapshot.renewals).toBe(0xff_ff_ff_ff_ff_ff_ff_ffn);
    expect(snapshot.vote_error?.code).toBe("NatPmpNoResponse");
    const [natpmp, pcp, upnp] = snapshot.providers;
    expect(natpmp?.mappings).toEqual([
        {
            expires_at_boot_ms: 9_007_199_254_740_993n,
            external_port: 16_881,
            internal_port: 6881,
            protocol: "udp",
        },
    ]);
    expect(natpmp?.gateway_result).toBeNull();
    expect(pcp?.enabled).toBe(false);
    expect(upnp?.phase).toBe("failed");
    expect(upnp?.gateway_result).toBe(718);
    expect(upnp?.error?.code).toBe("NatPmpGatewayRefused");
    expect(Object.isFrozen(snapshot.providers)).toBe(true);
});

test("port mapping codec rejects malformed snapshots hidden leases and aliased memory", () => {
    const bytes = packet();
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_port_mapping_snapshot(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [4, 0],
        [8, 4],
        [8, 0],
        [12, 2],
        [20, 1],
        [48, 1],
        [56, 2],
        [60, 0],
        [72, 65_537],
        [92, 1],
        [96, 2],
        [100, 0],
        [104, 65_536],
        [108, 1],
        [152, 2],
        [156, 1],
        [extension_offset, 2],
        [extension_offset + 4, 4],
        [extension_offset + 4, 3],
        [extension_offset + 8, 2],
        [extension_offset + 8, 0],
        [extension_offset + 12, 1],
        [endpoints_offset, 5],
        [endpoints_offset + 4, 65_536],
        [endpoints_offset + 36, 1],
        [56 + 3 * 96 + 8, 1],
    ] as const) {
        const modified = bytes.slice();
        new DataView(modified.buffer).setUint32(offset, value, true);
        expect(() => decode_port_mapping_snapshot(modified)).toThrow();
    }
    const negative = bytes.slice();
    new DataView(negative.buffer).setBigInt64(112, -1n, true);
    expect(() => decode_port_mapping_snapshot(negative)).toThrow();
    const trailing = new Uint8Array(bytes.length + 1);
    trailing.set(bytes);
    expect(() => decode_port_mapping_snapshot(trailing)).toThrow();
    expect(() =>
        decode_port_mapping_snapshot(new Uint8Array(new SharedArrayBuffer(header_bytes)))
    ).toThrow();
    const detached = packet();
    structuredClone(detached, { transfer: [detached.buffer] });
    expect(() => decode_port_mapping_snapshot(detached)).toThrow();
});

test("port mapping codec encodes auto mode IPv6 strategy and probe controls", () => {
    const auto = encode_port_mapping_command(58, 17, { udp_port: 6881 });
    const view = new DataView(auto.buffer);
    expect(auto.byteLength).toBe(64);
    expect(view.getUint32(8, true)).toBe(15);
    expect(view.getUint32(12, true)).toBe(0);
    expect(view.getUint32(16, true)).toBe(0);
    expect(view.getUint32(32, true)).toBe(0);
    expect(view.getUint32(40, true)).toBe(0);
    expect(view.getUint32(52, true)).toBe(12_000);
    expect(view.getUint32(56, true)).toBe(60_000);
    expect(view.getUint32(60, true)).toBe(0);
    const explicit = encode_port_mapping_command(58, 17, {
        enable_natpmp: false,
        enable_upnp: false,
        gateway: "192.168.1.1:5351",
        gateway6: "[2001:db8::1]:5351",
        local_address6: "[2001:db8::20]:0",
        probe_timeout_ms: 1000,
        retry_interval_ms: 5000,
        strategy: "parallel",
        tcp_port: 6882,
    });
    const fields = new DataView(explicit.buffer);
    expect(fields.getUint32(8, true)).toBe(10);
    expect(fields.getUint32(16, true)).toBe(0);
    expect(fields.getUint32(40, true)).toBe(1);
    expect(fields.getUint32(44, true)).toBe(18);
    expect(fields.getUint32(48, true)).toBe(16);
    expect(fields.getUint32(52, true)).toBe(1000);
    expect(fields.getUint32(56, true)).toBe(5000);
    expect(new TextDecoder().decode(explicit.subarray(64))).toBe(
        "192.168.1.1:5351[2001:db8::1]:5351[2001:db8::20]:0"
    );
    const upnp = encode_port_mapping_command(58, 17, {
        enable_natpmp: false,
        enable_pcp: false,
        tcp_port: 6881,
    });
    expect(new DataView(upnp.buffer).getUint32(8, true)).toBe(12);
    expect(new DataView(upnp.buffer).getUint32(32, true)).toBe(0);
});

test("port mapping codec decodes strategy active endpoints and the IPv6 lane", () => {
    const { snapshot } = decode_port_mapping_snapshot(packet());
    expect(snapshot.strategy).toBe("parallel");
    expect(snapshot.active).toBe("natpmp");
    expect(snapshot.gateway).toBe("192.168.1.1:5351");
    expect(snapshot.local_address).toBeNull();
    expect(snapshot.gateway6).toBe("[::1]:5351");
    expect(snapshot.upnp_gateway).toBeNull();
    expect(snapshot.external_address6).toBe("2001:db8::7");
    expect(snapshot.ipv6.provider).toBe("pcp6");
    expect(snapshot.ipv6.phase).toBe("mapped");
    expect(snapshot.ipv6.mappings[0]?.external_port).toBe(26_881);
    expect(snapshot.providers.length).toBe(3);
    expect(Object.isFrozen(snapshot)).toBe(true);
});
