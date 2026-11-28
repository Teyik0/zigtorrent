import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import type { Inspector } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import { fixture, names } from "./v2_utp_fixture.ts";

export async function assert_inspector(inspector: Inspector, hybrid: boolean): Promise<void> {
    const value = await fixture(hybrid);
    console.log(JSON.stringify({ fixture: value.directory, hybrid, scope: "native-inspection" }));
    const info = await readFile(join(value.directory, "expected.info"));
    const roots = (await readFile(join(value.directory, "v2.roots"), "utf8")).split(",");
    for (const private_torrent of [false, true]) {
        const info_bytes = private_torrent
            ? Buffer.concat([info.subarray(0, -1), Buffer.from("7:privatei1ee")])
            : info;
        const source = Buffer.concat([
            Buffer.from("d4:info"),
            info_bytes,
            value.torrent.subarray(7 + info.length),
        ]);
        if (private_torrent) {
            await writeFile(join(value.directory, "private.torrent"), source);
        }
        const result = unwrap(inspector.inspect(source));
        assert("meta_version" in result && result.meta_version === 2);
        assert.equal(result.info_hash, createHash("sha256").update(info_bytes).digest("hex"));
        assert.equal(result.info_hash_algorithm, "sha256");
        assert.equal(result.private_torrent, private_torrent);
        assert.equal(result.hybrid === true, hybrid);
        if (result.hybrid) {
            assert.equal(result.info_hash_v1, createHash("sha1").update(info_bytes).digest("hex"));
        }
        assert.deepEqual(
            result.files.map((file) => file.path.join("/")),
            names
        );
        assert.equal(result.files[0]?.pieces_root, roots[0]);
        assert.equal(result.files[1]?.pieces_root, roots[1]);
        assert.equal(result.files[2]?.pieces_root, null);
        let offset = 0n;
        for (const file of result.files) {
            assert.equal(file.offset_bytes, offset);
            offset += file.length_bytes;
        }
        assert.equal(offset, result.length_bytes);
        const saved = structuredClone(result);
        for (let end = 0; end < source.length; end += 1) {
            assert.notEqual(inspector.inspect(source.subarray(0, end)).error, null);
        }
        source.fill(0);
        assert.deepEqual(result, saved);
    }
}
