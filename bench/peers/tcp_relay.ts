type Chunk = { bytes: Uint8Array; due_ms: number };
type Sink = { end: () => unknown; write: (bytes: Uint8Array) => number };

const [listen_port, target_port, round_trip_ms, rate_mib_s] = process.argv.slice(2).map(Number);
const half_trip_ms = round_trip_ms / 2;
const bytes_per_ms = rate_mib_s * 1048.576;

class Lane {
    private readonly chunks: Chunk[] = [];
    private ended = false;
    private head = 0;
    private last_ms = 0;
    private sent_bytes = 0;
    private timer: Timer | null = null;
    sink: Sink | null = null;

    pump(): void {
        this.timer = null;
        while (this.sink && this.head < this.chunks.length) {
            const chunk = this.chunks[this.head];
            const wait_ms = chunk.due_ms - performance.now();
            if (wait_ms > 0.5) {
                this.timer = setTimeout(() => this.pump(), wait_ms);
                break;
            }
            const count = this.sink.write(chunk.bytes.subarray(this.sent_bytes));
            if (count < 0) return;
            this.sent_bytes += count;
            if (this.sent_bytes < chunk.bytes.length) return;
            this.sent_bytes = 0;
            this.head += 1;
            if (this.head > 256) {
                this.chunks.splice(0, this.head);
                this.head = 0;
            }
        }
        if (this.ended && this.head >= this.chunks.length) this.sink?.end();
    }

    push(bytes: Uint8Array, limited: boolean): void {
        const now_ms = performance.now();
        const paced = limited && bytes_per_ms !== 0;
        const step = paced ? 16_384 : bytes.length;
        for (let offset = 0; offset < bytes.length; offset += step) {
            const part = bytes.slice(offset, offset + step);
            const sending_ms = paced ? part.length / bytes_per_ms : 0;
            this.last_ms = Math.max(now_ms, this.last_ms) + sending_ms;
            this.chunks.push({ bytes: part, due_ms: this.last_ms + half_trip_ms });
        }
        if (!this.timer) this.pump();
    }

    finish(): void {
        this.ended = true;
        if (!this.timer) this.pump();
    }

    abandon(): void {
        if (this.timer) clearTimeout(this.timer);
        this.sink = null;
    }
}

type Session = { down: Lane; target: Sink | null; up: Lane };

Bun.listen<Session>({
    hostname: "127.0.0.1",
    port: listen_port,
    socket: {
        close(client) {
            client.data.down.abandon();
            client.data.target?.end();
        },
        data(client, bytes) {
            client.data.up.push(bytes, false);
        },
        drain(client) {
            client.data.down.pump();
        },
        open(client) {
            const session: Session = { down: new Lane(), target: null, up: new Lane() };
            session.down.sink = client;
            client.data = session;
            Bun.connect({
                hostname: "127.0.0.1",
                port: target_port,
                socket: {
                    close: () => session.down.finish(),
                    data: (_, bytes) => session.down.push(bytes, true),
                    drain: () => session.up.pump(),
                    open(target) {
                        session.target = target;
                        session.up.sink = target;
                        session.up.pump();
                    },
                },
            });
        },
    },
});
console.log("ready");
