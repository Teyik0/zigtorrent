import { createSocket } from "node:dgram";

export const relay_modes = ["control", "delay", "loss", "loss-periodic", "reorder"] as const;
export type RelayMode = (typeof relay_modes)[number];

export function parse_relay_delay(value: string | undefined, mode: string | undefined): number {
    if (value === undefined) return 2;
    if (mode !== "delay") throw new Error("BENCH_UDP_DELAY_MS requires the delay relay");
    if (!/^[1-9][0-9]{0,3}$/.test(value) || Number(value) > 1000)
        throw new Error("Expected BENCH_UDP_DELAY_MS from 1 to 1000");
    return Number(value);
}

type FaultEvent = {
    from: "source" | "receiver";
    kind: number;
    seq: number;
    ack: number;
    window_bytes: number;
    source_data_ordinal: number;
    ms: number;
};

export class DataTiming {
    first_ms: number | null = null;
    last_ms: number | null = null;
    largest_gap_ms = 0;
    gap_start_ms: number | null = null;
    gap_end_ms: number | null = null;
    last_seq: number | null = null;
    gap_start_seq: number | null = null;
    gap_end_seq: number | null = null;

    observe(now_ms: number, seq: number) {
        this.first_ms ??= now_ms;
        if (this.last_ms !== null && now_ms - this.last_ms > this.largest_gap_ms) {
            this.largest_gap_ms = now_ms - this.last_ms;
            this.gap_start_ms = this.last_ms;
            this.gap_end_ms = now_ms;
            this.gap_start_seq = this.last_seq;
            this.gap_end_seq = seq;
        }
        this.last_ms = now_ms;
        this.last_seq = seq;
    }
}

export function data_payload_bytes(bytes: Buffer): number {
    if (bytes.length < 20 || bytes.length > 2048 || bytes[0] !== 1)
        throw new Error("Invalid uTP DATA header");
    let extension = bytes[1];
    let offset = 20;
    for (let depth = 0; extension !== 0; depth++) {
        if (depth === 32 || offset + 2 > bytes.length)
            throw new Error("Invalid uTP extension chain");
        extension = bytes[offset];
        offset += 2 + bytes[offset + 1];
        if (offset > bytes.length) throw new Error("Truncated uTP extension");
    }
    return bytes.length - offset;
}

export class Relay {
    readonly socket = createSocket("udp4");
    readonly pending = new Set<ReturnType<typeof setTimeout>>();
    readonly delay_ms: number;
    readonly statistics = {
        propagation_delay_ms: 0,
        delayed_deliveries: 0,
        delivery_lateness_ms_max: 0,
        delivery_earliness_ms_max: 0,
        first_fin: null as "source" | "receiver" | null,
        source_fin: 0,
        receiver_fin: 0,
        close_events: [] as Array<{
            from: string;
            kind: number;
            seq: number;
            ack: number;
            ms: number;
        }>,
        close_events_truncated: false,
        received: 0,
        forwarded: 0,
        dropped: 0,
        pending_max: 0,
        delayed_reorders: 0,
        fault_events: [] as FaultEvent[],
        fault_events_truncated: false,
        last_source_seq: null as number | null,
        last_receiver_ack: null as number | null,
        source_datagrams: 0,
        receiver_datagrams: 0,
        source_bytes: 0,
        receiver_bytes: 0,
        source_data: 0,
        source_state: 0,
        receiver_data: 0,
        receiver_state: 0,
        source_data_timing: new DataTiming(),
        receiver_data_timing: new DataTiming(),
        source_payload_sizes: new Array<number>(2029).fill(0),
        receiver_payload_sizes: new Array<number>(2029).fill(0),
    };
    readonly started_ms = performance.now();
    client_port: number | null = null;
    fault: Error | null = null;
    port = 0;

    constructor(
        readonly upstream: number,
        readonly mode: RelayMode,
        options: { delay_ms?: number } = {},
    ) {
        this.delay_ms = parse_relay_delay(options.delay_ms?.toString(), mode);
        this.statistics.propagation_delay_ms = mode === "delay" ? this.delay_ms : 0;
        this.socket.on("error", (error) => {
            this.fault = error;
        });
        this.socket.on("message", (bytes, remote) => {
            try {
                this.forward(bytes, remote.port, remote.address);
            } catch (cause) {
                this.fault = cause instanceof Error ? cause : new Error(String(cause));
            }
        });
    }

    async start() {
        await new Promise<void>((resolve) => this.socket.bind(0, "127.0.0.1", resolve));
        this.port = this.socket.address().port;
        return this.port;
    }

    forward(bytes: Buffer, port: number, address: string) {
        if (this.fault) return;
        if (address !== "127.0.0.1" || bytes.length > 2048 || bytes.length < 20) {
            throw new Error("Invalid relay datagram");
        }
        this.statistics.received++;
        const from_server = port === this.upstream;
        const kind = bytes[0] >> 4;
        if (kind === 0) {
            const sizes = from_server
                ? this.statistics.source_payload_sizes : this.statistics.receiver_payload_sizes;
            sizes[data_payload_bytes(bytes)]++;
            const timing = from_server
                ? this.statistics.source_data_timing : this.statistics.receiver_data_timing;
            timing.observe(performance.now() - this.started_ms, bytes.readUInt16BE(16));
        }
        if (kind === 1) {
            this.statistics.first_fin ??= from_server ? "source" : "receiver";
            if (from_server) this.statistics.source_fin++;
            else this.statistics.receiver_fin++;
        }
        if (this.statistics.first_fin !== null && (kind === 1 || kind === 2)) {
            if (this.statistics.close_events.length < 16) {
                this.statistics.close_events.push({
                    from: from_server ? "source" : "receiver", kind,
                    seq: bytes.readUInt16BE(16), ack: bytes.readUInt16BE(18),
                    ms: performance.now() - this.started_ms,
                });
            } else this.statistics.close_events_truncated = true;
        }
        if (!from_server) {
            this.client_port ??= port;
            if (this.client_port !== port) throw new Error("Unexpected relay client");
        }
        const target = from_server ? this.client_port : this.upstream;
        if (target === null) throw new Error("Unsolicited source packet");
        if (from_server) {
            this.statistics.source_datagrams++;
            this.statistics.source_bytes += bytes.length;
            if (bytes[0] >> 4 === 0) this.statistics.source_data++;
            if (bytes[0] >> 4 === 2) this.statistics.source_state++;
        } else {
            this.statistics.receiver_datagrams++;
            this.statistics.receiver_bytes += bytes.length;
            if (bytes[0] >> 4 === 0) this.statistics.receiver_data++;
            if (bytes[0] >> 4 === 2) this.statistics.receiver_state++;
        }
        if (this.statistics.dropped > 0 || this.statistics.delayed_reorders > 0)
            this.trace_fault(bytes, from_server);
        if (
            from_server && kind === 0 && (
                (this.mode === "loss" && this.statistics.dropped === 0) ||
                (this.mode === "loss-periodic" && this.statistics.source_data % 100 === 0)
            )
        ) {
            this.statistics.dropped++;
            if (this.statistics.dropped === 1) this.trace_fault(bytes, from_server);
            return;
        }
        this.schedule(bytes, { target_port: target, from_server });
    }

    schedule(bytes: Buffer, route: { target_port: number; from_server: boolean }) {
        const reorder = this.mode === "reorder" && route.from_server && bytes[0] >> 4 === 0 &&
            this.statistics.source_data % 16 === 0;
        const delay_ms = this.mode === "delay" ? this.delay_ms : reorder ? 4 : 0;
        if (delay_ms === 0) {
            this.send(bytes, route.target_port);
            return;
        }
        if (this.pending.size === 1024) throw new Error("Relay queue exhausted");
        if (reorder) {
            this.statistics.delayed_reorders++;
            if (this.statistics.delayed_reorders === 1) this.trace_fault(bytes, route.from_server);
        }
        const expected_ms = performance.now() + delay_ms;
        const timer = setTimeout(() => {
            this.pending.delete(timer);
            const difference_ms = performance.now() - expected_ms;
            this.statistics.delayed_deliveries++;
            this.statistics.delivery_lateness_ms_max = Math.max(
                this.statistics.delivery_lateness_ms_max, difference_ms,
            );
            this.statistics.delivery_earliness_ms_max = Math.max(
                this.statistics.delivery_earliness_ms_max, -difference_ms,
            );
            this.send(bytes, route.target_port);
        }, delay_ms);
        this.pending.add(timer);
        this.statistics.pending_max = Math.max(this.statistics.pending_max, this.pending.size);
    }

    trace_fault(bytes: Buffer, from_server: boolean) {
        if (from_server) this.statistics.last_source_seq = bytes.readUInt16BE(16);
        else this.statistics.last_receiver_ack = bytes.readUInt16BE(18);
        if (this.statistics.fault_events.length === 128) {
            this.statistics.fault_events_truncated = true;
            return;
        }
        this.statistics.fault_events.push({
            from: from_server ? "source" : "receiver", kind: bytes[0] >> 4,
            seq: bytes.readUInt16BE(16), ack: bytes.readUInt16BE(18),
            window_bytes: bytes.readUInt32BE(12),
            source_data_ordinal: this.statistics.source_data,
            ms: performance.now() - this.started_ms,
        });
    }

    send(bytes: Buffer, target: number) {
        this.socket.send(bytes, target, "127.0.0.1", (error) => {
            if (error) this.fault = error;
        });
        this.statistics.forwarded++;
    }

    async close() {
        for (const timer of this.pending) clearTimeout(timer);
        this.pending.clear();
        await new Promise<void>((resolve) => this.socket.close(() => resolve()));
        if (this.fault) throw this.fault;
        if (
            (this.mode === "loss" && this.statistics.dropped !== 1) ||
            (this.mode === "loss-periodic" && this.statistics.dropped === 0) ||
            (this.mode === "reorder" && this.statistics.delayed_reorders === 0)
        ) {
            throw new Error("Fault injection did not occur");
        }
    }
}
