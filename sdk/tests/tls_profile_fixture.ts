import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import type { ServerOptions } from "node:https";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

export const directory = fileURLToPath(
    new URL("../../src/crypto/testing/tls_profiles/", import.meta.url)
);
export const manifest = JSON.parse(readFileSync(join(directory, "manifest.json"), "utf8")) as {
    public_test_keys: boolean;
    profiles: { name: string; kinds: [string, string, string]; digest?: string }[];
    files: Record<string, { bytes: number; sha256: string }>;
};
assert(manifest.public_test_keys && manifest.profiles.length === 12);
export const names = manifest.profiles.map((profile) => profile.name);
export function fixture(profile: string, name: string): Buffer {
    assert(names.includes(profile));
    assert(
        [
            "root.der",
            "root.pem",
            "issuer.der",
            "issuer.pem",
            "leaf.der",
            "leaf.pem",
            "leaf_wrong_host.der",
            "leaf_wrong_host.pem",
            "leaf_bad_signature.der",
            "leaf_key.pem",
            "wrong_key.pem",
        ].includes(name)
    );
    const bytes = readFileSync(join(directory, profile, name));
    assert(bytes.length > 0 && bytes.length <= 8192);
    return bytes;
}
export function pem(bytes: Buffer): string {
    const body = bytes
        .toString("base64")
        .match(/.{1,64}/gu)
        ?.join("\n");
    assert(body);
    return `-----BEGIN CERTIFICATE-----\n${body}\n-----END CERTIFICATE-----\n`;
}
export function scheme(profile: string): string {
    const value = manifest.profiles.find((value) => value.name === profile);
    assert(value);
    const [, , kind] = value.kinds;
    const schemes: Record<string, string> = {
        ed25519: "ed25519",
        p256: "ecdsa_secp256r1_sha256",
        p384: "ecdsa_secp384r1_sha384",
        rsa2048: "rsa_pss_rsae_sha256",
        rsa3072: "rsa_pss_rsae_sha384",
        rsa4096: "rsa_pss_rsae_sha512",
    };
    const selected = schemes[kind];
    assert(selected);
    return selected;
}
export function options(profile: string, mode = "valid"): ServerOptions {
    const certificates = [
        scheme(profile),
        "ed25519",
        "ecdsa_secp256r1_sha256",
        "ecdsa_secp384r1_sha384",
        "rsa_pkcs1_sha256",
        "rsa_pkcs1_sha384",
        "rsa_pkcs1_sha512",
    ];
    const variants: Record<string, string> = {
        bad_certificate: "leaf_bad_signature.der",
        wrong_host: "leaf_wrong_host.der",
    };
    const leaf = variants[mode] ?? "leaf.der";
    return {
        ALPNProtocols: ["http/1.1"],
        cert: pem(fixture(profile, leaf)) + fixture(profile, "issuer.pem").toString(),
        ciphers: "TLS_AES_128_GCM_SHA256",
        ecdhCurve: "X25519",
        handshakeTimeout: 3000,
        key: fixture(profile, mode === "wrong_key" ? "wrong_key.pem" : "leaf_key.pem"),
        maxVersion: "TLSv1.3",
        minVersion: "TLSv1.3",
        sigalgs: [...new Set(certificates)].join(":"),
    };
}
export function verify_manifest(): void {
    const files = Object.entries(manifest.files);
    assert(files.length > 100 && files.length <= 256);
    for (const [path, entry] of files) {
        assert(!path.includes("..") && path.split("/").length === 2);
        const bytes = readFileSync(join(directory, path));
        assert.equal(bytes.length, entry.bytes);
        assert.equal(createHash("sha256").update(bytes).digest("hex"), entry.sha256);
    }
}
