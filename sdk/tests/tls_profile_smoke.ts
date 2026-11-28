import assert from "node:assert/strict";
import { X509Certificate } from "node:crypto";
import { connect, createServer } from "node:tls";
import { fixture, names, options, scheme, verify_manifest } from "./tls_profile_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";

function certificates(profile: string): void {
    const root = new X509Certificate(fixture(profile, "root.der"));
    const issuer = new X509Certificate(fixture(profile, "issuer.der"));
    const leaf = new X509Certificate(fixture(profile, "leaf.der"));
    assert(root.ca && issuer.ca && !leaf.ca);
    assert(root.verify(root.publicKey));
    assert(issuer.verify(root.publicKey));
    assert(leaf.verify(issuer.publicKey));
    assert.equal(leaf.checkHost("localhost"), "localhost");
    assert.equal(leaf.checkIP("127.0.0.1"), "127.0.0.1");
    const bad = new X509Certificate(fixture(profile, "leaf_bad_signature.der"));
    assert.equal(bad.verify(issuer.publicKey), false);
    const wrong = new X509Certificate(fixture(profile, "leaf_wrong_host.der"));
    assert.equal(wrong.checkHost("localhost"), undefined);
    assert(wrong.verify(issuer.publicKey));
    assert.throws(
        () => createServer(options(profile, "wrong_key")),
        (cause: unknown) => cause instanceof Error && cause.message.includes("key values mismatch")
    );
}
async function handshake(profile: string): Promise<void> {
    const server = createServer(options(profile), (socket) => socket.end("tls profile verified\n"));
    server.maxConnections = 1;
    let server_errors = 0;
    server.on("tlsClientError", (_error, socket) => {
        server_errors += 1;
        socket.destroy();
    });
    await bounded(
        new Promise<void>((resolve, reject) => {
            server.once("error", reject);
            server.listen(0, "127.0.0.1", resolve);
        }),
        3000
    );
    const address = server.address();
    assert(address && typeof address === "object");
    const client = connect({
        ALPNProtocols: ["http/1.1"],
        ca: fixture(profile, "root.pem"),
        ciphers: "TLS_AES_128_GCM_SHA256",
        ecdhCurve: "X25519",
        host: "127.0.0.1",
        maxVersion: "TLSv1.3",
        minVersion: "TLSv1.3",
        port: address.port,
        rejectUnauthorized: true,
        servername: "localhost",
        sigalgs: options(profile).sigalgs,
    });
    const closed = new Promise<void>((resolve) => client.once("close", resolve));
    try {
        const body = await bounded(
            new Promise<string>((resolve, reject) => {
                let output = "";
                client.once("error", reject);
                client.on("data", (bytes: Buffer) => {
                    output += bytes.toString();
                    assert(output.length <= 128);
                });
                client.once("end", () => resolve(output));
                client.once("secureConnect", () => {
                    assert(client.authorized);
                    assert.equal(client.getProtocol(), "TLSv1.3");
                    assert.equal(client.getCipher().standardName, "TLS_AES_128_GCM_SHA256");
                    assert.equal(client.alpnProtocol, "http/1.1");
                });
            }),
            3000
        );
        assert.equal(body, "tls profile verified\n");
        assert.equal(server_errors, 0);
        process.stdout.write(`TLS Node/OpenSSL ${profile}: ${scheme(profile)} passed\n`);
    } finally {
        client.destroy();
        await bounded(closed, 1500);
        await bounded(new Promise<void>((resolve) => server.close(() => resolve())), 1500);
    }
}
verify_manifest();
const selected = process.argv.find((value) => value.startsWith("--profile="))?.slice(10);
assert(!selected || names.includes(selected));
for (const profile of names.filter((name) => !selected || selected === name)) {
    certificates(profile);
    await handshake(profile);
}
