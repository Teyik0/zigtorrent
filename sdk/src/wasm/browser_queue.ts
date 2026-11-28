export const ingress_bytes_max = 262_144;
export const ingress_chunks_max = 32;

export class BrowserQueue {
    private readonly slots = new Array<Uint8Array<ArrayBuffer> | undefined>(ingress_chunks_max);
    private head = 0;
    private count = 0;
    private offset = 0;
    private bytes = 0;

    push(data: unknown): void {
        if (!(data instanceof ArrayBuffer)) {
            throw new TypeError("ExpectedUnsharedUint8Array");
        }
        const chunk = new Uint8Array(data);
        if (chunk.byteLength === 0) {
            return;
        }
        if (
            this.count === ingress_chunks_max ||
            chunk.byteLength > ingress_bytes_max - this.bytes
        ) {
            throw new RangeError("InputTooLarge");
        }
        this.slots[(this.head + this.count) % ingress_chunks_max] = chunk;
        this.count += 1;
        this.bytes += chunk.byteLength;
    }

    peek(bytes_max: number): Uint8Array<ArrayBuffer> | undefined {
        const chunk = this.slots[this.head];
        return chunk?.subarray(this.offset, this.offset + bytes_max);
    }

    consume(count: number): void {
        const chunk = this.slots[this.head];
        if (
            !(chunk && Number.isInteger(count)) ||
            count < 1 ||
            count > chunk.byteLength - this.offset
        ) {
            throw new RangeError("InvalidEngineRequest");
        }
        this.offset += count;
        this.bytes -= count;
        if (this.offset === chunk.byteLength) {
            this.slots[this.head] = undefined;
            this.head = (this.head + 1) % ingress_chunks_max;
            this.offset = 0;
            this.count -= 1;
        }
    }

    clear(): void {
        this.slots.fill(undefined);
        this.head = 0;
        this.offset = 0;
        this.count = 0;
        this.bytes = 0;
    }
}
