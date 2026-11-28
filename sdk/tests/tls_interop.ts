import assert from "node:assert/strict";
import { constants } from "node:crypto";
import { readFileSync } from "node:fs";
import { createServer as create_tcp_server, type Socket } from "node:net";
import { createServer, type TLSSocket } from "node:tls";

const mode = process.argv[2] ?? "fixed";
const body = Buffer.from("tls payload verified\n");
const connections = new Set<Socket>();
let connection_count = 0;
let handshake_errors = 0;
let failure: unknown = null;

function pem(label: string, bytes: Buffer): string {
    const encoded =
        bytes
            .toString("base64")
            .match(/.{1,64}/gu)
            ?.join("\n") ?? "";
    return `-----BEGIN ${label}-----\n${encoded}\n-----END ${label}-----\n`;
}

function certificate(path: string | undefined): string {
    assert(path);
    return pem("CERTIFICATE", readFileSync(path));
}

function response(): Buffer {
    if (mode === "chunked") {
        const first = body.subarray(0, 5);
        const second = body.subarray(5);
        return Buffer.concat([
            Buffer.from("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"),
            Buffer.from(`${first.length.toString(16)}\r\n`),
            first,
            Buffer.from("\r\n"),
            Buffer.from(`${second.length.toString(16)};unit=test\r\n`),
            second,
            Buffer.from("\r\n0\r\nX-Test: complete\r\n\r\n"),
        ]);
    }
    if (mode === "eof" || mode === "truncated") {
        return Buffer.concat([Buffer.from("HTTP/1.1 200 OK\r\n\r\n"), body]);
    }
    return Buffer.concat([
        Buffer.from(`HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\n\r\n`),
        body,
    ]);
}

function track(socket: Socket): void {
    assert(++connection_count <= 1);
    connections.add(socket);
    socket.on("close", () => connections.delete(socket));
    socket.on("error", () => socket.destroy());
    socket.setTimeout(4000, () => socket.destroy());
}

function serve(socket: TLSSocket): void {
    assert.equal(socket.getProtocol(), mode === "tls12" ? "TLSv1.2" : "TLSv1.3");
    if (mode !== "tls12") {
        assert.equal(
            socket.getCipher().standardName,
            mode === "cipher256" ? "TLS_AES_256_GCM_SHA384" : "TLS_AES_128_GCM_SHA256"
        );
    }
    assert.equal(socket.alpnProtocol, "http/1.1");
    assert(socket.setMaxSendFragment(512));
    let received = Buffer.alloc(0);
    let answered = false;
    socket.on("data", (bytes: Buffer) => {
        try {
            assert(!answered);
            received = Buffer.concat([received, bytes]);
            assert(received.length <= 4096);
            if (!received.includes("\r\n\r\n")) {
                return;
            }
            assert(received.toString().startsWith("GET /probe?value=a%2Bb HTTP/1.1\r\n"));
            assert(received.toString().includes("\r\nConnection: close\r\n"));
            answered = true;
            const output = response();
            if (mode === "truncated") {
                socket.write(output, () => socket.destroy());
            } else if (mode === "fragmented") {
                for (const byte of output) {
                    socket.write(Buffer.from([byte]));
                }
                socket.end();
            } else {
                socket.end(output);
            }
        } catch (cause) {
            failure ??= cause;
            socket.destroy();
        }
    });
}

function tls_server() {
    const seed = Buffer.alloc(32, 3);
    const private_key = pem(
        "PRIVATE KEY",
        Buffer.concat([Buffer.from("302e020100300506032b657004220420", "hex"), seed])
    );
    const server = createServer(
        {
            ALPNProtocols: ["http/1.1"],
            cert: certificate(process.argv[3]) + certificate(process.argv[4]),
            ciphers: mode === "cipher256" ? "TLS_AES_256_GCM_SHA384" : "TLS_AES_128_GCM_SHA256",
            ecdhCurve: "X25519",
            handshakeTimeout: 3000,
            key: private_key,
            maxVersion: mode === "tls12" ? "TLSv1.2" : "TLSv1.3",
            minVersion: mode === "tls12" ? "TLSv1.2" : "TLSv1.3",
            secureOptions: constants.SSL_OP_NO_TICKET,
            sigalgs: "ed25519",
        },
        serve
    );
    server.on("tlsClientError", () => {
        assert(++handshake_errors <= 1);
    });
    return server;
}

const server =
    mode === "abrupt" || mode === "plaintext"
        ? create_tcp_server((socket) => {
              if (mode === "plaintext") {
                  socket.end("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n");
              } else {
                  socket.destroy();
              }
          })
        : tls_server();
server.on("connection", track);
server.on("error", (cause) => {
    process.stderr.write(`${String(cause)}\n`);
    process.exitCode = 1;
});
server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    process.stdout.write(`listening: 127.0.0.1:${address.port}\n`);
});
setTimeout(() => {
    for (const socket of connections) {
        socket.destroy();
    }
    server.close();
    if (failure !== null) {
        process.stderr.write(`${String(failure)}\n`);
        process.exitCode = 1;
    }
}, 7000).unref();
