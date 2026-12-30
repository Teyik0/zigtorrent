import assert from "node:assert/strict";
import { createSocket } from "node:dgram";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { bind, bytes_field, Queries } from "./dht_listener_fixture.ts";
import { engine } from "./metadata_persistence_fixture.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const api = await engine(runtime, addon);
const resolver = createSocket("udp4");
const queries = new Queries();
let dns_queries = 0;
let failure: unknown = null;
report_socket_errors(resolver, (error) => {
    failure ??= error;
});
resolver.on("message", (packet, remote) => {
    try {
        assert(packet.length >= 17 && packet.length <= 512);
        assert(dns_queries++ < 16);
        assert.equal(packet.readUInt16BE(4), 1);
        assert.equal(packet.readUInt16BE(packet.length - 2), 1);
        const labels: string[] = [];
        let offset = 12;
        for (let count = 0; count < 8; count += 1) {
            const length = packet[offset++];
            assert(length !== undefined && length <= 63);
            if (length === 0) {
                break;
            }
            assert(offset + length < packet.length);
            labels.push(packet.subarray(offset, offset + length).toString("ascii"));
            offset += length;
        }
        assert.equal(offset + 4, packet.length);
        assert(
            [
                "dht.libtorrent.org",
                "router.bittorrent.com",
                "router.utorrent.com",
                "dht.transmissionbt.com",
            ].includes(labels.join("."))
        );
        assert([1, 28].includes(packet.readUInt16BE(offset)));
        const reply = Buffer.from(packet);
        reply.writeUInt16BE(0x81_83, 2);
        reply.fill(0, 6, 12);
        resolver.send(reply, remote.port, remote.address);
    } catch (cause) {
        failure ??= cause;
    }
});
await bind(resolver);
await bind(queries.socket);
try {
    const normal = unwrap(await api.dht_start({ listen_address: "127.0.0.1:0" }));
    assert(normal.bound_address);
    const pong = await queries.query(normal.bound_address, "ping");
    assert.equal(bytes_field(pong, "id").toString("hex"), normal.node_id);
    assert.equal(dns_queries, 0);
    unwrap(await api.dht_stop());
    const quiet = unwrap(
        await api.dht_start({
            listen_address: "127.0.0.1:0",
            public_address: "8.8.8.8:6881",
            public_bootstrap: { resolver: `127.0.0.1:${resolver.address().port}`, timeout_ms: 250 },
            read_only: true,
        })
    );
    assert(quiet.bound_address);
    await assert.rejects(queries.query(quiet.bound_address, "ping"), /FixtureQueryTimeout/u);
    const status = unwrap(await api.dht_snapshot());
    assert(status.received > 0n);
    assert.equal(status.sent, 0n);
    assert(dns_queries >= 1);
    assert.equal(failure, null);
    unwrap(await api.dht_stop());
    const count = dns_queries;
    await delay(300);
    assert.equal(dns_queries, count);
    const invalid = await api.dht_start({
        listen_address: "127.0.0.1:0",
        public_address: "127.0.0.1:6881",
    });
    assert.equal(invalid.error?.code, "InvalidDhtBootstrap");
    const restarted = unwrap(await api.dht_start({ listen_address: "127.0.0.1:0" }));
    assert(restarted.bound_address);
    await queries.query(restarted.bound_address, "ping");
    unwrap(await api.dht_stop());
    console.log(`${runtime} DHT explicit bootstrap/read-only/public-address lifecycle: passed`);
} finally {
    unwrap(await api.close());
    await queries.close();
    await new Promise<void>((done) => resolver.close(done));
}
