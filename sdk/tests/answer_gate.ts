import assert from "node:assert/strict";

type Answer = { piece: number; bytes: number };
type Held = { bytes: Buffer; pieces: readonly number[] };

const answer_header_bytes = 13;

function payload_bytes(bytes: Buffer): number {
    let [, extension] = bytes;
    let offset = 20;
    for (let depth = 0; extension !== 0; depth += 1) {
        assert(depth < 8 && offset + 2 <= bytes.length);
        extension = bytes[offset];
        offset += 2 + bytes.readUInt8(offset + 1);
    }
    assert(offset <= bytes.length);
    return bytes.length - offset;
}

export class AnswerGate {
    private readonly allowed: ReadonlySet<number>;
    private readonly answers: Answer[] = [];
    private readonly sequences = new Map<number, readonly number[]>();
    private readonly waiting: Held[] = [];

    constructor(allowed: ReadonlySet<number>) {
        this.allowed = allowed;
    }

    reset(): void {
        this.answers.length = 0;
        this.sequences.clear();
        this.waiting.length = 0;
    }

    discard(): void {
        this.waiting.length = 0;
    }

    requested(piece: number, length_bytes: number): void {
        this.answers.push({ bytes: answer_header_bytes + length_bytes, piece });
    }

    passes(bytes: Buffer, active: boolean): boolean {
        const pieces = this.take(bytes);
        if (this.permitted(pieces)) {
            return true;
        }
        if (active) {
            assert(this.waiting.length < 512, "AnswerGateCapacity");
            this.waiting.push({ bytes: Buffer.from(bytes), pieces });
        }
        return false;
    }

    release(send: (bytes: Buffer) => void): void {
        for (const held of this.waiting.splice(0)) {
            if (this.permitted(held.pieces)) {
                send(held.bytes);
            } else {
                this.waiting.push(held);
            }
        }
    }

    private permitted(pieces: readonly number[]): boolean {
        const [first] = pieces;
        return first === undefined || this.allowed.has(first);
    }

    private take(bytes: Buffer): readonly number[] {
        const sequence = bytes.readUInt16BE(16);
        const known = this.sequences.get(sequence);
        if (known) {
            return known;
        }
        const pieces: number[] = [];
        let remaining = payload_bytes(bytes);
        while (remaining > 0 && this.answers[0]) {
            const [answer] = this.answers;
            const taken = Math.min(remaining, answer.bytes);
            pieces.push(answer.piece);
            answer.bytes -= taken;
            remaining -= taken;
            if (answer.bytes === 0) {
                this.answers.shift();
            }
        }
        this.sequences.set(sequence, pieces);
        return pieces;
    }
}
