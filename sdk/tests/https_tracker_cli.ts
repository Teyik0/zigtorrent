import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import { create_https_tracker } from "./https_tracker.ts";
import { replace_file } from "./replace_file.ts";

const [, , hash, peer_port_text, mode = "download"] = process.argv;
const peer_port = Number(peer_port_text);
assert(hash && /^[a-f0-9]{40}$/u.test(hash));
assert(Number.isInteger(peer_port) && peer_port > 0 && peer_port <= 65_535);
const expected_hash = [...Buffer.from(hash, "hex")]
    .map((byte) => `%${byte.toString(16).padStart(2, "0").toUpperCase()}`)
    .join("");
const events: string[] = [];
let previous_key: string | null = null;
let previous_port: string | null = null;
const server = create_https_tracker((request, response) => {
    const source = request.url;
    assert(source !== undefined);
    assert(source.startsWith("/announce?token=cli&"));
    assert(source.includes(`info_hash=${expected_hash}&`));
    const url = new URL(source, "https://localhost");
    const key = url.searchParams.get("key");
    const port = url.searchParams.get("port");
    assert(port && Number(port) > 0);
    if (previous_key !== null) {
        assert.equal(key, previous_key);
        assert.equal(port, previous_port);
    }
    previous_key = key;
    previous_port = port;
    const event = url.searchParams.get("event") ?? "periodic";
    events.push(event);
    assert(events.length <= 8);
    if (event === "completed") {
        assert.equal(url.searchParams.get("left"), "0");
        assert.equal(url.searchParams.get("downloaded"), mode === "resume" ? "0" : "40001");
    }
    if (mode === "seed") {
        assert.equal(url.searchParams.get("left"), "0");
        assert.equal(url.searchParams.get("downloaded"), "0");
        if (event === "stopped") {
            assert.equal(url.searchParams.get("uploaded"), "40001");
        }
    }
    const peers = Buffer.from([127, 0, 0, 1, 0, 0]);
    peers.writeUInt16BE(peer_port, 4);
    const body = Buffer.concat([
        Buffer.from("d8:intervali1800e5:peers6:"),
        peers,
        Buffer.from("e"),
    ]);
    writeFileSync("tracker.events.pending", events.join("\n"));
    replace_file("tracker.events.pending", "tracker.events");
    response.writeHead(200, { Connection: "close", "Content-Length": body.length });
    response.end(body);
    if (event === "stopped") {
        server.close();
    }
});
server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    process.stdout.write(`listening: 127.0.0.1:${address.port}\n`);
});
