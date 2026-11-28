import { expect, test } from "bun:test";
import { createSocket } from "node:dgram";
import { DataTiming, Relay, data_payload_bytes, parse_relay_delay } from "./relay";

test("relay propagation delay has explicit bounded configuration", () => {
    expect(parse_relay_delay(undefined, undefined)).toBe(2);
    expect(parse_relay_delay(undefined, "delay")).toBe(2);
    for (const value of ["1", "20", "100", "1000"])
        expect(parse_relay_delay(value, "delay")).toBe(Number(value));
    for (const value of ["", "0", "-1", "1.5", "1001", "1e2", "0x10", " 20", "002"])
        expect(() => parse_relay_delay(value, "delay")).toThrow();
    for (const mode of [undefined, "control", "loss", "reorder"])
        expect(() => parse_relay_delay("20", mode)).toThrow();
});

test("relay configured propagation delays every packet kind in both directions", async () => {
    const source = createSocket("udp4"), client = createSocket("udp4");
    await new Promise<void>((resolve) => source.bind(0, "127.0.0.1", resolve));
    await new Promise<void>((resolve) => client.bind(0, "127.0.0.1", resolve));
    const relay = new Relay(source.address().port, "delay", { delay_ms: 20 });
    await relay.start();
    const kinds = [4, 0, 2, 1];
    let deadline: ReturnType<typeof setTimeout> | undefined;
    try {
        source.on("message", (bytes, remote) => source.send(bytes, remote.port, "127.0.0.1"));
        const delivered = new Promise<number[]>((resolve, reject) => {
            const received: number[] = [];
            deadline = setTimeout(() => reject(new Error("Delayed relay timeout")), 2000);
            client.on("message", (bytes) => {
                received.push(bytes[0] >> 4);
                if (received.length === kinds.length) resolve(received);
            });
        });
        const started_ms = performance.now();
        for (const kind of kinds) {
            const bytes = Buffer.alloc(21);
            bytes[0] = kind << 4 | 1;
            client.send(bytes, relay.port, "127.0.0.1");
        }
        expect((await delivered).sort()).toEqual([...kinds].sort());
        expect(performance.now() - started_ms).toBeGreaterThanOrEqual(36);
        expect(relay.statistics).toMatchObject({
            propagation_delay_ms: 20, delayed_deliveries: 8,
            received: 8, forwarded: 8, dropped: 0,
            source_data: 1, receiver_data: 1, source_state: 1, receiver_state: 1,
            source_fin: 1, receiver_fin: 1,
        });
        expect(relay.pending.size).toBe(0);
    } finally {
        clearTimeout(deadline);
        try {
            await relay.close();
        } finally {
            source.close();
            client.close();
        }
    }
});

test("closing a delayed relay cancels its admitted timer queue", async () => {
    const relay = new Relay(1, "delay", { delay_ms: 1000 });
    await relay.start();
    relay.schedule(Buffer.alloc(20), { target_port: 1, from_server: false });
    expect(relay.pending.size).toBe(1);
    await relay.close();
    expect(relay.pending.size).toBe(0);
    expect(relay.statistics.delayed_deliveries).toBe(0);
    expect(relay.statistics.forwarded).toBe(0);
});

test("relay DATA timing keeps zero origin and the largest interarrival gap", () => {
    const timing = new DataTiming();
    expect(timing.first_ms).toBeNull();
    expect(timing.last_ms).toBeNull();
    timing.observe(0, 65534);
    expect(timing.first_ms).toBe(0);
    expect(timing.gap_start_ms).toBeNull();
    for (const [now_ms, seq] of [[0, 65535], [1, 0], [6, 1], [7, 2], [10, 3]])
        timing.observe(now_ms, seq);
    expect(timing).toMatchObject({
        first_ms: 0, last_ms: 10, largest_gap_ms: 5, gap_start_ms: 1, gap_end_ms: 6,
        last_seq: 3, gap_start_seq: 0, gap_end_seq: 1,
    });
});

test("relay payload sizes exclude bounded extension chains", () => {
    const bytes = Buffer.alloc(1430);
    bytes[0] = 1;
    expect(data_payload_bytes(bytes)).toBe(1410);
    bytes[1] = 1;
    bytes[20] = 2;
    bytes[21] = 4;
    bytes[26] = 0;
    bytes[27] = 2;
    expect(data_payload_bytes(bytes)).toBe(1400);
    expect(() => data_payload_bytes(bytes.subarray(0, 29))).toThrow();
    bytes[0] = 2;
    expect(() => data_payload_bytes(bytes)).toThrow();
    const chain = Buffer.alloc(86);
    chain[0] = 1;
    chain[1] = 1;
    for (let offset = 20; offset < 84; offset += 2) chain[offset] = 1;
    expect(() => data_payload_bytes(chain)).toThrow();
    chain[82] = 0;
    expect(data_payload_bytes(chain)).toBe(2);
});

test("relay loses exactly one source DATA datagram and forwards the retransmission", async () => {
    const source = createSocket("udp4"),
        client = createSocket("udp4");
    await new Promise<void>((resolve) => source.bind(0, "127.0.0.1", resolve));
    await new Promise<void>((resolve) => client.bind(0, "127.0.0.1", resolve));
    const relay = new Relay(source.address().port, "loss");
    await relay.start();
    try {
        source.once("message", (bytes, remote) => {
            bytes[0] = 1;
            source.send(bytes, remote.port, "127.0.0.1");
            source.send(bytes, remote.port, "127.0.0.1");
        });
        const received = new Promise<Buffer>((resolve, reject) => {
            const deadline = setTimeout(() => reject(new Error("Relay timeout")), 2000);
            client.once("message", (bytes) => {
                clearTimeout(deadline);
                resolve(bytes);
            });
        });
        const syn = Buffer.alloc(20);
        syn[0] = 65;
        client.send(syn, relay.port, "127.0.0.1");
        expect((await received)[0]).toBe(1);
        expect(relay.statistics).toMatchObject({ received: 3, forwarded: 2, dropped: 1 });
        expect(relay.statistics.source_payload_sizes[0]).toBe(2);
        expect(relay.statistics.source_payload_sizes.reduce((a, b) => a + b, 0)).toBe(2);
        const timing = relay.statistics.source_data_timing;
        expect(timing.first_ms).not.toBeNull();
        expect(timing.last_ms).toBeGreaterThanOrEqual(timing.first_ms!);
        expect(relay.statistics.receiver_data_timing.first_ms).toBeNull();
    } finally {
        await relay.close();
        source.close();
        client.close();
    }
});

for (const mode of ["loss-periodic", "reorder"] as const) {
    test(`relay ${mode} injects repeated faults and preserves admitted datagrams`, async () => {
        const source = createSocket("udp4"), client = createSocket("udp4");
        await new Promise<void>((resolve) => source.bind(0, "127.0.0.1", resolve));
        await new Promise<void>((resolve) => client.bind(0, "127.0.0.1", resolve));
        const relay = new Relay(source.address().port, mode);
        await relay.start();
        const count = mode === "loss-periodic" ? 256 : 32;
        const expected_count = mode === "loss-periodic" ? 254 : count;
        const received: number[] = [];
        let deadline: ReturnType<typeof setTimeout> | undefined;
        try {
            source.once("message", (_bytes, remote) => {
                for (let index = 1; index <= count; index++) {
                    const packet = Buffer.alloc(21);
                    packet[0] = 1;
                    packet.writeUInt16BE(index, 16);
                    packet[20] = index & 255;
                    source.send(packet, remote.port, "127.0.0.1");
                }
            });
            const completed = new Promise<void>((resolve, reject) => {
                deadline = setTimeout(() => reject(new Error("Relay timeout")), 2000);
                client.on("message", (packet) => {
                    received.push(packet.readUInt16BE(16));
                    if (received.length === expected_count) resolve();
                });
            });
            const syn = Buffer.alloc(20);
            syn[0] = 65;
            client.send(syn, relay.port, "127.0.0.1");
            await completed;
            expect(new Set(received).size).toBe(expected_count);
            expect(relay.statistics.source_data).toBe(count);
            expect(relay.statistics.source_payload_sizes[1]).toBe(count);
            const first_fault = mode === "loss-periodic" ? 100 : 16;
            expect(relay.statistics.fault_events[0]).toMatchObject({
                from: "source", kind: 0, seq: first_fault, source_data_ordinal: first_fault,
            });
            expect(relay.statistics.fault_events.length).toBeLessThanOrEqual(128);
            expect(relay.statistics.last_source_seq).toBe(count);
            expect(relay.statistics.last_receiver_ack).toBeNull();
            expect(relay.statistics.fault_events_truncated).toBe(mode === "loss-periodic");
            if (mode === "loss-periodic") {
                expect(received).not.toContain(100);
                expect(received).not.toContain(200);
                expect(received).toContain(101);
                expect(received).toContain(201);
                expect(relay.statistics.dropped).toBe(2);
            } else {
                expect(relay.statistics.delayed_reorders).toBe(2);
                expect(received.indexOf(16)).toBeGreaterThan(received.indexOf(17));
                expect(relay.statistics.pending_max).toBeLessThanOrEqual(1024);
            }
        } finally {
            clearTimeout(deadline);
            try {
                await relay.close();
            } finally {
                source.close();
                client.close();
            }
        }
    });
}
