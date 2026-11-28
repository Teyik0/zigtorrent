import assert from "node:assert/strict";
import { connect } from "node:tls";
import { fixture, names, options } from "./tls_profile_fixture.ts";
import { finish, tracker } from "./tls_profile_remote.ts";
import { bounded, stop } from "./v2_peer_fixture.ts";

async function rejected(profile: string): Promise<void> {
    const remote = await tracker(profile, "bad_cv");
    const separator = remote.address.lastIndexOf(":");
    const client = connect({
        ALPNProtocols: ["http/1.1"],
        ca: fixture(profile, "root.pem"),
        ciphers: "TLS_AES_128_GCM_SHA256",
        ecdhCurve: "X25519",
        host: "127.0.0.1",
        maxVersion: "TLSv1.3",
        minVersion: "TLSv1.3",
        port: Number(remote.address.slice(separator + 1)),
        rejectUnauthorized: true,
        servername: "localhost",
        sigalgs: options(profile).sigalgs,
    });
    const closed = new Promise<void>((resolve) => client.once("close", resolve));
    try {
        const error = await bounded(
            new Promise<Error>((resolve, reject) => {
                client.once("error", resolve);
                client.once("secureConnect", () =>
                    reject(new Error("InvalidCertificateVerifyAccepted"))
                );
            }),
            3000
        );
        const details = error as Error & { code?: string; library?: string };
        const rsa_invalid =
            details.library === "rsa routines" &&
            error.message.includes("RSA_verify_PKCS1_PSS_mgf1");
        assert(
            error.message.toLowerCase().includes("bad signature") || rsa_invalid,
            JSON.stringify({ code: details.code, library: details.library, message: error.message })
        );
        client.destroy();
        await bounded(closed, 1500);
        const stats = await finish(remote);
        assert.equal(stats.requests, 0);
        assert.equal(stats.secure, 0);
        assert.equal(stats.mutations, 1);
        process.stdout.write(`TLS Node/OpenSSL ${profile}: CertificateVerify mutation rejected\n`);
    } finally {
        client.destroy();
        await bounded(closed, 1500);
        await stop(remote);
    }
}
const selected = process.argv.find((value) => value.startsWith("--profile="))?.slice(10);
assert(!selected || names.includes(selected));
for (const profile of names.filter((value) => !selected || value === selected)) {
    await rejected(profile);
}
