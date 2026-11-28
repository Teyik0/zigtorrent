import { createHash } from "node:crypto";

export function fixture(): object {
    const sizes = [17_003, 37_009, 0, 45_007];
    const names = [["a"], ["nested", "b"], ["nested", "empty"], ["c"]];
    const data = Buffer.from(
        Array.from(
            { length: sizes.reduce((sum, size) => sum + size, 0) },
            (_, index) => (index * 13 + 17) % 251
        )
    );
    const hashes: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += 32_768) {
        hashes.push(
            createHash("sha1")
                .update(data.subarray(offset, offset + 32_768))
                .digest()
        );
    }
    const files = sizes
        .map((size, index) => {
            const path = names[index] ?? [];
            const encoded_path = path.map((part) => `${part.length}:${part}`).join("");
            return `d6:lengthi${size}e4:pathl${encoded_path}ee`;
        })
        .join("");
    const info = Buffer.concat([
        Buffer.from(`d5:filesl${files}e4:name7:browser12:piece lengthi32768e6:pieces80:`),
        Buffer.concat(hashes),
        Buffer.from("e"),
    ]);
    const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);
    let offset = 0;
    return {
        files: names.map((path, index) => {
            const length = sizes[index] ?? 0;
            const value = { length, offset, path };
            offset += length;
            return value;
        }),
        info_hash: createHash("sha1").update(info).digest("hex"),
        piece_bytes: 32_768,
        source: data.toString("base64"),
        torrent: torrent.toString("base64"),
        total: data.length,
    };
}
