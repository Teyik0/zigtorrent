import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { getServers } from "node:dns";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { engine } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const flag = (name: string) =>
    process.argv.find((arg) => arg.startsWith(`--${name}=`))?.slice(name.length + 3);
const addon = resolve(
    flag("addon") ?? fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const routing_nodes_min = 4;
const bootstrap_ms_max = 90_000;
const request_timeout_ms = 30_000;

if (flag("public-network") !== "true") {
    console.log(
        JSON.stringify({ reason: "public-network", step: "test-public-dht", verdict: "skipped" })
    );
    process.exit(0);
}

const ipv4_pattern = /^\d+\.\d+\.\d+\.\d+$/u;

function system_resolver(): string {
    const server = getServers().find((address) => ipv4_pattern.test(address));
    assert(server, "No IPv4 system DNS resolver");
    return `${server}:53`;
}

const report: Record<string, unknown> = { resolver: system_resolver(), runtime };
const api = await engine(runtime, addon);
try {
    const started = unwrap(
        await api.dht_start({
            listen_address: "0.0.0.0:0",
            public_bootstrap: { resolver: system_resolver(), timeout_ms: 1000 },
        })
    );
    report.bound_address = started.bound_address;
    const begin = Date.now();
    let status = unwrap(await api.dht_snapshot());
    while (status.routing_nodes < routing_nodes_min && Date.now() - begin < bootstrap_ms_max) {
        assert.notEqual(status.phase, "failed", status.error?.message ?? "DhtFailed");
        await delay(250);
        status = unwrap(await api.dht_snapshot());
    }
    report.bootstrap_ms = Date.now() - begin;
    report.routing_nodes = status.routing_nodes;
    report.received = String(status.received);
    assert(status.routing_nodes >= routing_nodes_min, JSON.stringify(report));
    const samples = unwrap(
        await api.dht_sample_infohashes({
            target: randomBytes(20).toString("hex"),
            timeout_ms: request_timeout_ms,
        })
    );
    report.samples = {
        infohashes: samples.infohashes.length,
        queried: samples.queried,
        responded: samples.responded,
    };
    const [info_hash] = samples.infohashes;
    assert(info_hash, `No BEP 51 sample: ${JSON.stringify(report)}`);
    const scrape = unwrap(await api.dht_scrape({ info_hash, timeout_ms: request_timeout_ms }));
    report.get_peers = { info_hash, ...scrape };
    assert(scrape.responders > 0, JSON.stringify(report));
    unwrap(await api.dht_stop());
    console.log(JSON.stringify({ step: "test-public-dht", verdict: "passed", ...report }));
} finally {
    unwrap(await api.close());
}
