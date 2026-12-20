import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { access, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { until } from "./auto_seed_fixture.ts";
import { bytes_field, field } from "./dht_listener_fixture.ts";
import { engine, type Runtime } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { fixture } from "./v2_file_policy_fixture.ts";
import { DataPeer, Discovery } from "./v2_metadata_persistence_peer.ts";
import { private_fixture } from "./v2_pex_peer.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");

async function scenario(runtime: Runtime, hybrid: boolean) {
    const directory = await mkdtemp(join(tmpdir(), "zt-private-tracker-"));
    const output_path = join(directory, "download");
    const value = fixture(hybrid);
    const original = private_fixture(hybrid);
    const info = field(original, "info");
    assert(info);
    const hash = createHash("sha256").update(info).digest();
    const hash_v1 = createHash("sha1").update(info).digest();
    const provider = new DataPeer({
        ...value,
        hash,
        hash_v1,
        info: Buffer.from(info),
        torrent: original,
    });
    const api = await engine(runtime, addon);
    let tracker: Discovery | undefined;
    try {
        await provider.listen();
        tracker = new Discovery("tracker", hash.subarray(0, 20), provider.address);
        await tracker.listen();
        const uri = `magnet:?xt=urn:btmh:1220${hash.toString("hex")}&so=0`;
        const url = Buffer.from(tracker.url);
        const torrent = Buffer.concat([
            Buffer.from(`d8:announce${url.length}:`),
            url,
            original.subarray(1),
        ]);
        const options = { magnet: uri, output_path, timeout_ms: 6000, torrent };
        const missing = await api.start({ ...options, torrent: original });
        assert.equal(missing.error?.code, "PrivateTorrentUnsupported");
        const injected = await api.start({ ...options, magnet: `${uri}&x.pe=${provider.address}` });
        assert.equal(injected.error?.code, "PrivateTorrentUnsupported");
        const foreign = await api.start({
            ...options,
            magnet: `${uri}&tr=${encodeURIComponent(`${tracker.url}/foreign`)}`,
        });
        assert.equal(foreign.error?.code, "PrivateTorrentUnsupported");
        const dht = await api.start({ ...options, dht_bootstrap: tracker.address });
        assert.equal(dht.error?.code, "PrivateTorrentDhtForbidden");
        assert.equal(tracker.queries, 0);
        assert.equal(provider.connections, 0);
        await assert.rejects(access(output_path), { code: "ENOENT" });
        const handle = unwrap(await api.start(options));
        const final = await until(
            async () => unwrap(await api.snapshot(handle)),
            (state) => {
                assert.notEqual(state.state, "failed", state.error?.message ?? "PrivateFailed");
                return state.state === "complete";
            }
        );
        assert.deepEqual(await readFile(join(output_path, "a")), value.data[0]);
        assert.equal(final.written_bytes, BigInt(value.data[0].length));
        assert.equal(final.dht.enabled, false);
        assert(tracker.queries > 0);
        assert.equal(provider.connections, 1);
        assert.equal(provider.extensions, 0);
        const exported = Buffer.from(unwrap(await api.export_torrent(handle)));
        assert.deepEqual(bytes_field(exported, "announce"), url);
        const exported_info = field(exported, "info");
        assert(exported_info);
        assert.deepEqual(exported_info, info);
        assert.deepEqual(field(exported_info, "private"), Buffer.from("i1e"));
        unwrap(await api.remove(handle));
        process.stdout.write(
            `SDK private tracker ${runtime} ${hybrid ? "hybrid" : "v2"}: ${JSON.stringify({
                bytes: final.written_bytes.toString(),
                data_connections: provider.connections,
                private_discovery_rejections: 4,
                tracker_announces: tracker.queries,
            })}\n`
        );
    } finally {
        unwrap(await api.close());
        await tracker?.close();
        await provider.close();
        await rm(directory, { force: true, recursive: true });
    }
}

for (const hybrid of [false, true]) {
    await scenario(runtime, hybrid);
}
