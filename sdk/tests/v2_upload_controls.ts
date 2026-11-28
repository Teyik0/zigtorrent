import assert from "node:assert/strict";

export class DownloadControls {
    readonly pieces: number;
    readonly known: Buffer;
    readonly initial = new Set<number>();

    constructor(pieces: number) {
        assert(pieces > 0 && pieces <= 64);
        this.pieces = pieces;
        this.known = Buffer.alloc(Math.ceil(pieces / 8));
    }

    receive(payload: Buffer): boolean {
        if (!this.initial.has(0)) {
            assert.equal(payload[0], 5);
        }
        if (payload[0] === 5) {
            assert(!this.initial.has(0));
            assert.equal(payload.length, this.known.length + 1);
            payload.copy(this.known, 0, 1);
            for (let index = this.pieces; index < this.known.length * 8; index++) {
                assert.equal(
                    Math.floor(
                        this.known.readUInt8(Math.floor(index / 8)) / 2 ** (7 - (index % 8))
                    ) % 2,
                    0
                );
            }
            this.initial.add(0);
            return true;
        }
        if (payload[0] === 4) {
            assert.equal(payload.length, 5);
            const index = payload.readUInt32BE(1);
            assert(index < this.pieces);
            const byte = Math.floor(index / 8);
            const bit = 2 ** (7 - (index % 8));
            assert.equal(Math.floor(this.known.readUInt8(byte) / bit) % 2, 0);
            this.known[byte] = this.known.readUInt8(byte) + bit;
            return true;
        }
        return false;
    }
}
