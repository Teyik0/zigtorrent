import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import type { RequestListener, Server } from "node:http";
import { createServer } from "node:https";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

function fixture(name: string): Buffer {
    return readFileSync(new URL(`./fixtures/${name}.der`, import.meta.url));
}

function pem(label: string, bytes: Uint8Array): string {
    const encoded =
        Buffer.from(bytes)
            .toString("base64")
            .match(/.{1,64}/gu)
            ?.join("\n") ?? "";
    return `-----BEGIN ${label}-----\n${encoded}\n-----END ${label}-----\n`;
}

export const tls_root_der = fixture("root");

export function create_https_tracker(handler: RequestListener, wrong_host = false): Server {
    const key = Buffer.concat([
        Buffer.from("302e020100300506032b657004220420", "hex"),
        Buffer.alloc(32, 3),
    ]);
    const server = createServer(
        {
            ALPNProtocols: ["http/1.1"],
            cert:
                pem("CERTIFICATE", fixture(wrong_host ? "wrong_host" : "leaf")) +
                pem("CERTIFICATE", fixture("issuer")),
            ciphers: "TLS_AES_128_GCM_SHA256",
            ecdhCurve: "X25519",
            handshakeTimeout: 1500,
            key: pem("PRIVATE KEY", key),
            maxVersion: "TLSv1.3",
            minVersion: "TLSv1.3",
            sigalgs: "ed25519",
        },
        handler
    );
    server.maxConnections = 16;
    server.headersTimeout = 1500;
    server.requestTimeout = 1500;
    server.on("tlsClientError", (_error, socket) => socket.destroy());
    if (process.versions.bun === undefined) {
        server.on("secureConnection", (socket) => {
            assert.equal(socket.getProtocol(), "TLSv1.3");
            assert.equal(socket.getCipher().standardName, "TLS_AES_128_GCM_SHA256");
            assert.equal(socket.alpnProtocol, "http/1.1");
        });
    }
    return server;
}

async function rejected(
    engine: Engine,
    uri: string,
    path: string,
    root: Uint8Array | undefined,
    expected_error: string
): Promise<void> {
    const handle = unwrap(
        await engine.start({
            magnet: uri,
            output_path: path,
            source_timeout_ms: 1000,
            timeout_ms: 2000,
            tls_root_der: root,
        })
    );
    try {
        for (const deadline = Date.now() + 4000; Date.now() < deadline; ) {
            const snapshot = unwrap(await engine.snapshot(handle));
            if (snapshot.tracker.error?.message === expected_error) {
                assert.equal(snapshot.tracker.error.code, expected_error);
                assert(snapshot.tracker.failures >= 1);
                assert.notEqual(snapshot.state, "complete");
                assert.equal(snapshot.verified_bytes, 0n);
                assert.equal(snapshot.tracker.announces, 0);
                await assert.rejects(readFile(path), { code: "ENOENT" });
                return;
            }
            assert.notEqual(snapshot.state, "complete");
            await delay(5);
        }
        throw new Error("HttpsRejectionDeadline");
    } finally {
        unwrap(await engine.remove(handle));
    }
}

export async function check_https_rejections(
    engine: Engine,
    directory: string,
    hash: Uint8Array
): Promise<void> {
    for (const mode of ["absent", "wrong_root", "wrong_host"] as const) {
        let requests = 0;
        const server = create_https_tracker((_request, response) => {
            requests += 1;
            response.destroy();
        }, mode === "wrong_host");
        try {
            await new Promise<void>((resolve, reject) => {
                server.once("error", reject);
                server.listen(0, "127.0.0.1", resolve);
            });
            const address = server.address();
            assert(address && typeof address === "object");
            const tracker = `https://127.0.0.1:${address.port}/announce`;
            const magnet = `magnet:?xt=urn:btih:${Buffer.from(hash).toString("hex")}`;
            const uri = `${magnet}&tr=${encodeURIComponent(tracker)}`;
            const root =
                mode === "absent" ? undefined : fixture(mode === "wrong_root" ? mode : "root");
            const expected = {
                absent: "CertificateUntrusted",
                wrong_host: "CertificateHostMismatch",
                wrong_root: "CertificateSignatureInvalid",
            }[mode];
            await rejected(engine, uri, join(directory, `https-${mode}`), root, expected);
            assert.equal(requests, 0);
        } finally {
            server.closeAllConnections();
            if (server.listening) {
                await new Promise<void>((resolve) => server.close(() => resolve()));
            }
        }
    }
    await check_https_fallback(engine, directory, hash);
}

async function tracker_url(server: Server): Promise<string> {
    await new Promise<void>((resolve, reject) => {
        server.once("error", reject);
        server.listen(0, "127.0.0.1", resolve);
    });
    const address = server.address();
    assert(address && typeof address === "object");
    return `https://127.0.0.1:${address.port}/announce`;
}

async function check_https_fallback(
    engine: Engine,
    directory: string,
    hash: Uint8Array
): Promise<void> {
    let rejected_requests = 0;
    let accepted_requests = 0;
    const wrong_host = create_https_tracker((_request, response) => {
        rejected_requests += 1;
        response.destroy();
    }, true);
    const valid = create_https_tracker((request, response) => {
        accepted_requests += 1;
        assert.equal(request.method, "GET");
        assert(request.url?.startsWith("/announce?info_hash="));
        const body = Buffer.from("d14:failure reason15:fallback-markere");
        response.writeHead(200, { "Content-Length": body.length });
        response.end(body);
    });
    try {
        const first = await tracker_url(wrong_host);
        const second = await tracker_url(valid);
        const magnet = `magnet:?xt=urn:btih:${Buffer.from(hash).toString("hex")}`;
        const uri = `${magnet}&tr=${encodeURIComponent(first)}&tr=${encodeURIComponent(second)}`;
        await rejected(
            engine,
            uri,
            join(directory, "https-fallback"),
            tls_root_der,
            "TrackerFailure"
        );
        assert.equal(rejected_requests, 0);
        assert.equal(accepted_requests, 1);
    } finally {
        for (const server of [wrong_host, valid]) {
            server.closeAllConnections();
            if (server.listening) {
                await new Promise<void>((resolve) => server.close(() => resolve()));
            }
        }
    }
}
