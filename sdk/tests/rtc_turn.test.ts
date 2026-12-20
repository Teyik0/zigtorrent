import { expect, test } from "bun:test";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { create_bun_engine } from "../src/bun/index.ts";
import { decode_rtc_snapshot, encode_rtc_command } from "../src/rtc_codec.ts";
import { unwrap } from "./unwrap.ts";

const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const encoder = new TextEncoder();
const tracker = "ws://127.0.0.1:9/announce";

function view(bytes: Uint8Array): DataView {
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

test("RTC TURN codec: servers encode as url username credential lines", () => {
    const bytes = encode_rtc_command(7, {
        trackers: [tracker],
        turn_servers: [
            { credential: "secret", url: "turn:127.0.0.1:3478", username: "user" },
            { credential: "c2", url: "turn:[::1]?transport=udp", username: "u2" },
        ],
    });
    const fields = view(bytes);
    const turn = "turn:127.0.0.1:3478\nuser\nsecret\nturn:[::1]?transport=udp\nu2\nc2";
    expect(fields.getUint32(28, true)).toBe(2);
    expect(fields.getUint32(32, true)).toBe(turn.length);
    expect(fields.getUint32(36, true)).toBe(7);
    expect(new TextDecoder().decode(bytes.subarray(40))).toBe(`127.0.0.1:0${tracker}${turn}`);
    const plain = view(encode_rtc_command(7, { trackers: [tracker] }));
    expect([plain.getUint32(28, true), plain.getUint32(32, true)]).toEqual([0, 0]);
    const server = { credential: "c", url: "turn:127.0.0.1", username: "u" };
    expect(() => encode_rtc_command(7, { turn_servers: [server, server, server] })).toThrow(
        "TurnServersFull"
    );
    expect(() => encode_rtc_command(7, { turn_servers: [{ ...server, username: "" }] })).toThrow(
        "TurnCredentialBounds"
    );
    expect(() =>
        encode_rtc_command(7, { turn_servers: [{ ...server, credential: "a\nb" }] })
    ).toThrow("TurnCredentialEncodingUnsupported");
    expect(() => encode_rtc_command(7, { turn_servers: [{ ...server, url: "" }] })).toThrow(
        "InvalidTurnUrl"
    );
});

test("RTC TURN codec: extended snapshots expose relay counters and legacy replies stay valid", () => {
    const reply = new Uint8Array(88);
    reply.set(encoder.encode("ZTRT"));
    view(reply).setUint32(8, 1, true);
    view(reply).setBigUint64(64, 3n, true);
    view(reply).setBigUint64(72, 4n, true);
    view(reply).setUint32(80, 2, true);
    const extended = decode_rtc_snapshot(reply).snapshot;
    expect(extended.sessions_relayed).toBe(3n);
    expect(extended.relay_failures).toBe(4n);
    expect(extended.turn_servers).toBe(2);
    const legacy = decode_rtc_snapshot(reply.slice(0, 72)).snapshot;
    expect([legacy.sessions_relayed, legacy.relay_failures, legacy.turn_servers]).toEqual([
        0n,
        0n,
        0,
    ]);
    expect(() => decode_rtc_snapshot(reply.slice(0, 80))).toThrow("InvalidRtcSnapshot");
});

test("RTC TURN native: engine stores validated TURN servers and reports stable errors", async () => {
    const engine = unwrap(await create_bun_engine(native_path, { network_autostart: false }));
    try {
        const configured = unwrap(
            await engine.set_rtc_trackers({
                trackers: [tracker],
                turn_servers: [{ credential: "c", url: "turn:127.0.0.1:3478", username: "u" }],
            })
        );
        expect(configured.turn_servers).toBe(1);
        expect(configured.sessions_relayed).toBe(0n);
        expect(
            await engine.set_rtc_trackers({
                trackers: [tracker],
                turn_servers: [{ credential: "c", url: "turns:127.0.0.1", username: "u" }],
            })
        ).toMatchObject({ data: null, error: { code: "TurnTlsUnsupported" } });
        expect(
            await engine.set_rtc_trackers({
                trackers: [tracker],
                turn_servers: [{ credential: "c", url: "turn:turn.example", username: "u" }],
            })
        ).toMatchObject({ data: null, error: { code: "TurnServerAddressRequired" } });
        expect(unwrap(await engine.rtc_snapshot()).turn_servers).toBe(1);
        expect(unwrap(await engine.set_rtc_trackers({})).turn_servers).toBe(0);
    } finally {
        unwrap(await engine.close());
    }
});
