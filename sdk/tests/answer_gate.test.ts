import { expect, test } from "bun:test";
import { AnswerGate } from "./answer_gate.ts";

const connection_id = 7;

function packet(kind: number, sequence: number, payload: Buffer = Buffer.alloc(0)): Buffer {
    const header = Buffer.alloc(20);
    header[0] = kind;
    header.writeUInt16BE(connection_id, 2);
    header.writeUInt16BE(sequence, 16);
    return Buffer.concat([header, payload]);
}

function answer(piece: number, length: number): Buffer {
    const bytes = Buffer.alloc(13 + length);
    bytes.writeUInt32BE(9 + length, 0);
    bytes[4] = 7;
    bytes.writeUInt32BE(piece, 5);
    return bytes;
}

test("answer gate holds the right piece when its datagrams arrive out of order", () => {
    const allowed = new Set([3]);
    const gate = new AnswerGate(allowed);
    gate.reset(connection_id);
    const sent: number[] = [];
    const send = (bytes: Buffer): void => {
        sent.push(bytes.readUInt16BE(16));
    };
    const stream = Buffer.concat([
        Buffer.alloc(68),
        Buffer.from([0, 0, 0, 0, 0, 0, 0, 1, 1]),
        answer(2, 1),
        answer(3, 2000),
    ]);
    const first = 65_534;
    gate.offer(packet(0x21, first), true, send);
    const cuts = [0, 70, 79, 91, 700, 1400, stream.length];
    const packets = cuts
        .slice(1)
        .map((end, index) =>
            packet(1, (first + index) % 65_536, stream.subarray(cuts[index], end))
        );
    const [hello, control, blocked, tail, middle, end] = packets;
    for (const bytes of [hello, control, end, middle, tail, blocked]) {
        if (bytes) {
            gate.offer(bytes, true, send);
        }
    }
    const sequence = (index: number): number => (first + index) % 65_536;
    expect(sent.slice(0, 3)).toEqual([first, first, sequence(1)]);
    expect(sent.slice(3).sort()).toEqual([sequence(3), sequence(4), sequence(5)].sort());
    allowed.add(2);
    gate.release(send);
    expect(sent.at(-1)).toBe(sequence(2));
});

test("answer gate reads a retransmitted datagram once", () => {
    const gate = new AnswerGate(new Set([1]));
    gate.reset(connection_id);
    const sent: number[] = [];
    const send = (bytes: Buffer): void => {
        sent.push(bytes.readUInt16BE(16));
    };
    gate.offer(packet(0x21, 10), true, send);
    gate.offer(packet(1, 10, Buffer.concat([Buffer.alloc(68), answer(0, 4)])), true, send);
    gate.offer(packet(1, 10, Buffer.concat([Buffer.alloc(68), answer(0, 4)])), true, send);
    gate.offer(packet(1, 11, answer(1, 4)), true, send);
    expect(sent).toEqual([10, 11]);
});

test("answer gate ignores a late acknowledgement from the previous connection", () => {
    const gate = new AnswerGate(new Set([1]));
    gate.reset(connection_id);
    const sent: number[] = [];
    const send = (bytes: Buffer): void => {
        sent.push(bytes.readUInt16BE(16));
    };
    const late = packet(0x21, 900);
    late.writeUInt16BE(connection_id + 2, 2);
    gate.offer(late, true, send);
    gate.offer(packet(0x21, 10), true, send);
    gate.offer(packet(1, 10, Buffer.concat([Buffer.alloc(68), answer(1, 1)])), true, send);
    expect(sent).toEqual([900, 10, 10]);
});
