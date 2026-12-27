import assert from "node:assert/strict";
import { createHash } from "node:crypto";

export const chunk_bytes_max = 16_384;
export const request_batch = 8;
export const request_queue_max = 512;
export const piece_sizes_mib = [4, 16, 64] as const;

export function fill_chunk(destination: Uint8Array, offset_bytes: number): void {
    assert(destination.byteLength <= chunk_bytes_max);
    assert(Number.isSafeInteger(offset_bytes) && offset_bytes >= 0);
    for (let index = 0; index < destination.byteLength; index += 1) {
        destination[index] = (offset_bytes + index) % 251;
    }
}

export type File = Readonly<{ path: string; length: number; offset: number }>;

export function fixture(
    piece_mib: number,
    multi = false
): {
    files: readonly File[];
    info: Buffer;
    torrent: Buffer;
    info_hash: Buffer;
    piece_bytes: number;
    total_bytes: number;
} {
    assert(piece_sizes_mib.some((size) => size === piece_mib));
    const piece_bytes = piece_mib * 1024 * 1024;
    const total_bytes = piece_bytes + 32_769;
    const chunk = Buffer.alloc(chunk_bytes_max);
    const hashes: Buffer[] = [];
    for (let start = 0; start < total_bytes; start += piece_bytes) {
        const hash = createHash("sha1");
        const end = Math.min(start + piece_bytes, total_bytes);
        for (let offset = start; offset < end; offset += chunk_bytes_max) {
            const view = chunk.subarray(0, Math.min(chunk_bytes_max, end - offset));
            fill_chunk(view, offset);
            hash.update(view);
        }
        hashes.push(hash.digest());
    }
    assert.equal(hashes.length, 2);
    const files = multi
        ? [
              { length: 32_769, offset: 0, path: "a" },
              { length: piece_bytes - 16_384, offset: 32_769, path: "nested/b" },
              { length: 0, offset: piece_bytes + 16_385, path: "empty" },
              { length: 16_384, offset: piece_bytes + 16_385, path: "nested/c" },
          ]
        : [{ length: total_bytes, offset: 0, path: "payload.bin" }];
    const layout = multi
        ? Buffer.concat([
              Buffer.from("d5:filesl"),
              ...files.map((entry) =>
                  Buffer.from(
                      `d6:lengthi${entry.length}e4:pathl${entry.path
                          .split("/")
                          .map((part) => `${part.length}:${part}`)
                          .join("")}ee`
                  )
              ),
              Buffer.from("e4:name6:bundle"),
          ])
        : Buffer.from(`d6:lengthi${total_bytes}e4:name11:payload.bin`);
    const info = Buffer.concat([
        layout,
        Buffer.from(`12:piece lengthi${piece_bytes}e6:pieces40:`),
        ...hashes,
        Buffer.from("e"),
    ]);
    return {
        files,
        info,
        info_hash: createHash("sha1").update(info).digest(),
        piece_bytes,
        torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]),
        total_bytes,
    };
}
