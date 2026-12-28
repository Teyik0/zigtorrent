import assert from "node:assert/strict";

type Send = (bytes: Buffer) => void;

const handshake_bytes = 68;
const frame_header_bytes = 13;
const sequences_max = 65_536;

function payload_of(bytes: Buffer): Buffer {
    let [, extension] = bytes;
    let offset = 20;
    for (let depth = 0; extension !== 0; depth += 1) {
        assert(depth < 8 && offset + 2 <= bytes.length);
        extension = bytes[offset];
        offset += 2 + bytes.readUInt8(offset + 1);
    }
    assert(offset <= bytes.length);
    return bytes.subarray(offset);
}

class PieceStream {
    private header = Buffer.alloc(0);
    private skipped = handshake_bytes;
    private piece: number | undefined;

    pieces(payload: Buffer): readonly number[] {
        const found: number[] = [];
        let offset = 0;
        while (offset < payload.length) {
            if (this.skipped === 0) {
                offset += this.read_header(payload.subarray(offset));
                continue;
            }
            const taken = Math.min(this.skipped, payload.length - offset);
            if (this.piece !== undefined) {
                found.push(this.piece);
            }
            this.skipped -= taken;
            offset += taken;
            if (this.skipped === 0) {
                this.piece = undefined;
            }
        }
        return found;
    }

    private read_header(bytes: Buffer): number {
        const wanted = this.header.length < 5 ? 5 : frame_header_bytes;
        const taken = bytes.subarray(0, wanted - this.header.length);
        this.header = Buffer.concat([this.header, taken]);
        if (this.header.length < 4) {
            return taken.length;
        }
        const length = this.header.readUInt32BE(0);
        if (length === 0) {
            const extra = this.header.length - 4;
            this.header = Buffer.alloc(0);
            return taken.length - extra;
        }
        if (this.header.length < 5) {
            return taken.length;
        }
        const block = this.header[4] === 7;
        if (block && this.header.length < frame_header_bytes) {
            return taken.length;
        }
        this.piece = block ? this.header.readUInt32BE(5) : undefined;
        this.skipped = 4 + length - this.header.length;
        this.header = Buffer.alloc(0);
        return taken.length;
    }
}

export class AnswerGate {
    private readonly allowed: ReadonlySet<number>;
    private readonly early = new Map<number, Buffer>();
    private readonly pieces = new Map<number, readonly number[]>();
    private readonly waiting: Buffer[] = [];
    private connection_id: number | undefined;
    private next_sequence: number | undefined;
    private stream = new PieceStream();

    constructor(allowed: ReadonlySet<number>) {
        this.allowed = allowed;
    }

    reset(connection_id: number): void {
        this.connection_id = connection_id;
        this.early.clear();
        this.pieces.clear();
        this.waiting.length = 0;
        this.next_sequence = undefined;
        this.stream = new PieceStream();
    }

    discard(): void {
        this.waiting.length = 0;
    }

    offer(bytes: Buffer, active: boolean, send: Send): void {
        if (bytes.readUInt16BE(2) !== this.connection_id) {
            send(bytes);
            return;
        }
        const sequence = bytes.readUInt16BE(16);
        if (bytes[0] === 1) {
            if (!this.pieces.has(sequence)) {
                this.early.set(sequence, Buffer.from(payload_of(bytes)));
            }
            assert(this.waiting.length < 512, "AnswerGateCapacity");
            this.waiting.push(Buffer.from(bytes));
        } else {
            if (bytes[0] === 0x21) {
                this.next_sequence ??= sequence;
            }
            send(bytes);
        }
        this.read_in_order();
        this.release(send);
        if (!active) {
            this.discard();
        }
    }

    release(send: Send): void {
        for (const bytes of this.waiting.splice(0)) {
            if (this.permitted(bytes.readUInt16BE(16))) {
                send(bytes);
            } else {
                this.waiting.push(bytes);
            }
        }
    }

    private read_in_order(): void {
        while (this.next_sequence !== undefined) {
            const payload = this.early.get(this.next_sequence);
            if (!payload) {
                return;
            }
            this.early.delete(this.next_sequence);
            this.pieces.set(this.next_sequence, this.stream.pieces(payload));
            this.next_sequence = (this.next_sequence + 1) % sequences_max;
        }
    }

    private permitted(sequence: number): boolean {
        const pieces = this.pieces.get(sequence);
        if (!pieces) {
            return false;
        }
        const [first] = pieces;
        return first === undefined || this.allowed.has(first);
    }
}
