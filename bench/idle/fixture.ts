import { mkdirSync, existsSync, writeFileSync, readFileSync } from "node:fs";
import { join } from "node:path";

export type SeedFixture = Readonly<{ directory: string; name: string; torrent: Uint8Array; magnet: string }>;

const piece_bytes = 256 * 1024;
const encoder = new TextEncoder();

function encode(value: unknown): Uint8Array[] {
    if (typeof value === "number") {
        return [encoder.encode(`i${value}e`)];
    }
    if (typeof value === "string") {
        const bytes = encoder.encode(value);
        return [encoder.encode(`${bytes.length}:`), bytes];
    }
    if (value instanceof Uint8Array) {
        return [encoder.encode(`${value.length}:`), value];
    }
    if (Array.isArray(value)) {
        return [encoder.encode("l"), ...value.flatMap(encode), encoder.encode("e")];
    }
    const entries = Object.entries(value as Record<string, unknown>).sort(([a], [b]) =>
        a < b ? -1 : 1
    );
    return [
        encoder.encode("d"),
        ...entries.flatMap(([key, item]) => [...encode(key), ...encode(item)]),
        encoder.encode("e"),
    ];
}

function concat(parts: Uint8Array[]): Uint8Array {
    const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
    let offset = 0;
    for (const part of parts) {
        out.set(part, offset);
        offset += part.length;
    }
    return out;
}

function payload(index: number, bytes_len: number): Uint8Array {
    const data = new Uint8Array(bytes_len);
    let state = (index + 1) * 2654435761;
    for (let offset = 0; offset < bytes_len; offset += 4) {
        state = (state * 1103515245 + 12345) >>> 0;
        data[offset] = state & 0xff;
        data[offset + 1] = (state >>> 8) & 0xff;
        data[offset + 2] = (state >>> 16) & 0xff;
        data[offset + 3] = (state >>> 24) & 0xff;
    }
    return data;
}

export function seed_fixture(root: string, index: number, bytes_len: number): SeedFixture {
    const name = `idle-seed-${index}.bin`;
    const directory = join(root, `seed-${bytes_len}-${index}`);
    const torrent_path = join(directory, "seed.torrent");
    if (existsSync(torrent_path)) {
        const torrent = new Uint8Array(readFileSync(torrent_path));
        return { directory, magnet: magnet_of(torrent, name), name, torrent };
    }
    mkdirSync(directory, { recursive: true });
    const data = payload(index, bytes_len);
    writeFileSync(join(directory, name), data);
    const hashes: Uint8Array[] = [];
    for (let offset = 0; offset < data.length; offset += piece_bytes) {
        const hasher = new Bun.CryptoHasher("sha1");
        hasher.update(data.subarray(offset, Math.min(offset + piece_bytes, data.length)));
        hashes.push(new Uint8Array(hasher.digest()));
    }
    const info = { length: data.length, name, "piece length": piece_bytes, pieces: concat(hashes) };
    const torrent = concat(encode({ "created by": "idle-bench", info }));
    writeFileSync(torrent_path, torrent);
    return { directory, magnet: magnet_of(torrent, name), name, torrent };
}

export function fixture_bytes(): number {
    return Number(process.env.IDLE_BYTES ?? 4 * 1024 * 1024);
}

function magnet_of(torrent: Uint8Array, name: string): string {
    const marker = new TextEncoder().encode("4:info");
    let start = -1;
    for (let index = 0; index + marker.length <= torrent.length; index += 1) {
        if (marker.every((byte, offset) => torrent[index + offset] === byte)) {
            start = index + marker.length;
        }
    }
    const info = torrent.subarray(start, torrent.length - 1);
    const hasher = new Bun.CryptoHasher("sha1");
    hasher.update(info);
    return `magnet:?xt=urn:btih:${hasher.digest("hex")}&dn=${encodeURIComponent(name)}`;
}
