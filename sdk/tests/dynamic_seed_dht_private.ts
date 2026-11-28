import assert from "node:assert/strict";
import { join } from "node:path";
import type { Engine } from "../src/types.ts";
import { info, Origin, until } from "./auto_seed_fixture.ts";
import { PublicationNode } from "./dynamic_seed_dht_fixture.ts";
import type { Factory } from "./dynamic_seed_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { fixture } from "./v2_file_policy_fixture.ts";
import { dispose } from "./v2_selection_announce_fixture.ts";

function private_info(value: Buffer): Buffer {
    assert.equal(value.at(-1), 101);
    return Buffer.concat([value.subarray(0, -1), Buffer.from("7:privatei1ee")]);
}

async function start(api: Engine, node: PublicationNode, directory: string, format: string) {
    const options = {
        dht_bootstrap: node.address,
        dynamic_selection: true,
        output_path: join(directory, "download"),
        seed_after_download: { listen_address: "127.0.0.1:0" },
        timeout_ms: 3000,
    };
    if (format === "v1") {
        const origin = new Origin(private_info(info));
        await origin.listen();
        return { origin, result: await api.start({ ...options, magnet: origin.uri }) };
    }
    const value = fixture(format === "hybrid");
    const metadata = Buffer.concat([
        value.torrent.subarray(0, 7),
        private_info(value.info),
        value.torrent.subarray(7 + value.info.length),
    ]);
    return {
        origin: undefined,
        result: await api.start_v2({
            ...options,
            peer_address: "127.0.0.1:9",
            selected_files: [],
            torrent: metadata,
        }),
    };
}

export async function private_case(factory: Factory, directory: string, format: string) {
    const api = await factory();
    const node = new PublicationNode(Buffer.alloc(20, 9));
    let origin: Origin | undefined;
    let handle: number | undefined;
    try {
        await node.listen();
        const value = await start(api, node, directory, format);
        ({ origin } = value);
        if (value.result.error === null) {
            handle = value.result.data;
            const active_handle = handle;
            const failed = await until(
                async () => unwrap(await api.snapshot(active_handle)),
                (snapshot) => snapshot.state === "failed"
            );
            assert.equal(failed.error?.code, "PrivateTorrentDhtForbidden");
        } else {
            assert.equal(value.result.error.code, "PrivateTorrentDhtForbidden");
        }
        await node.quiet();
        assert.equal(node.packets, 0, "PrivateTorrentPublishedToDht");
    } finally {
        await dispose([
            async () => {
                if (handle !== undefined) {
                    unwrap(await api.remove(handle));
                }
            },
            async () => {
                await origin?.close();
            },
            async () => {
                unwrap(await api.close());
            },
            () => node.close(),
        ]);
    }
}
