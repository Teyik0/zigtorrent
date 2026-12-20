import assert from "node:assert/strict";
import { createSocket } from "node:dgram";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
const api: Engine = unwrap(
    await (runtime === "bun"
        ? binding.create_bun_engine(addon, { network_autostart: false })
        : binding.create_native_engine(addon, { network_autostart: false }))
);
const router = createSocket("udp4");
try {
    const query = new Promise<Buffer>((done) => router.once("message", (bytes) => done(bytes)));
    await new Promise<void>((done) => router.bind(0, "127.0.0.1", done));
    const { port } = router.address();
    for (const bootstrap of ["bad_host:1", "localhost", "localhost:0"]) {
        const refused = await api.dht_start({ bootstrap, listen_address: "127.0.0.1:0" });
        assert.equal(refused.error?.code, "InvalidDhtBootstrap", bootstrap);
    }
    const started = unwrap(
        await api.dht_start({ bootstrap: `localhost:${port}`, listen_address: "127.0.0.1:0" })
    );
    assert.equal(started.phase, "listening");
    let timer: ReturnType<typeof setTimeout> | undefined;
    const bytes = await Promise.race([
        query,
        new Promise<never>((_, reject) => {
            timer = setTimeout(() => reject(new Error("DhtHostnameBootstrapDeadline")), 5000);
        }),
    ]).finally(() => clearTimeout(timer));
    assert.equal(bytes[0], "d".charCodeAt(0));
    unwrap(await api.dht_stop());
    console.log(`SDK DHT hostname bootstrap ${runtime}: localhost:${port} queried passed`);
} finally {
    router.close();
    unwrap(await api.close());
}
