import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash, createPrivateKey } from "node:crypto";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

type Kind = "ed25519" | "p256" | "p384" | "rsa2048" | "rsa3072" | "rsa4096";
type Profile = { name: string; kinds: readonly [Kind, Kind, Kind]; digest?: string };
const profiles: readonly Profile[] = [
    { kinds: ["p256", "p256", "p256"], name: "p256" },
    { kinds: ["p384", "p384", "p384"], name: "p384" },
    { kinds: ["rsa2048", "rsa2048", "rsa2048"], name: "rsa2048" },
    { kinds: ["rsa3072", "rsa3072", "rsa3072"], name: "rsa3072" },
    { kinds: ["rsa4096", "rsa4096", "rsa4096"], name: "rsa4096" },
    { digest: "sha384", kinds: ["p256", "p256", "p256"], name: "p256_sha384" },
    { digest: "sha256", kinds: ["p384", "p384", "p384"], name: "p384_sha256" },
    { kinds: ["p256", "p384", "rsa2048"], name: "ec_rsa" },
    { kinds: ["rsa3072", "rsa2048", "p256"], name: "rsa_ec" },
    { kinds: ["ed25519", "rsa3072", "p384"], name: "ed_ec" },
    { kinds: ["ed25519", "p256", "rsa4096"], name: "ed_rsa" },
    { kinds: ["rsa4096", "p384", "ed25519"], name: "rsa_ec_ed" },
];
const destination =
    process.env.ZT_TEST_TLS_OUTPUT ??
    fileURLToPath(new URL("../../src/crypto/testing/tls_profiles/", import.meta.url));
const openssl = process.env.ZT_TEST_OPENSSL ?? "/opt/homebrew/opt/openssl@3/bin/openssl";
const temporary = mkdtempSync(join(tmpdir(), "zt-tls-profiles-"));
const not_before = "20261001000000Z";
const not_after = "20301001000000Z";
const roles = ["root", "issuer", "leaf"] as const;

function command(args: string[], cwd = temporary): string {
    const result = spawnSync(openssl, args, {
        cwd,
        encoding: "utf8",
        maxBuffer: 65_536,
        timeout: 30_000,
    });
    assert.equal(result.error, undefined, String(result.error));
    assert.equal(result.status, 0, result.stderr);
    return result.stdout;
}
function key_path(kind: Kind, role: string): string {
    return join(destination, "keys", `${role}_${kind}.pem`);
}
function key_arguments(kind: Kind): string[] {
    if (kind.startsWith("rsa")) {
        return ["-algorithm", "RSA", "-pkeyopt", `rsa_keygen_bits:${kind.slice(3)}`];
    }
    if (kind === "ed25519") {
        return ["-algorithm", "ED25519"];
    }
    return [
        "-algorithm",
        "EC",
        "-pkeyopt",
        `ec_paramgen_curve:${kind === "p256" ? "P-256" : "P-384"}`,
    ];
}
function ensure_key(kind: Kind, role: string): void {
    const path = key_path(kind, role);
    try {
        createPrivateKey(readFileSync(path));
        return;
    } catch (cause) {
        assert((cause as NodeJS.ErrnoException).code === "ENOENT", String(cause));
        assert(process.argv.includes("--create-missing-keys"), `MissingFrozenTestKey:${path}`);
    }
    const args = key_arguments(kind);
    command(["genpkey", ...args, "-out", path]);
    assert(readFileSync(path).length <= 8192);
}
function digest(kind: Kind, override?: string): string | null {
    if (kind === "ed25519") {
        return null;
    }
    return (
        override ??
        (
            {
                p256: "sha256",
                p384: "sha384",
                rsa2048: "sha256",
                rsa3072: "sha384",
                rsa4096: "sha512",
            } as const
        )[kind]
    );
}
function signing(kind: Kind, override?: string): string[] {
    const hash = digest(kind, override);
    return [
        ...(hash ? ["-md", hash] : []),
        ...(kind === "p256" || kind === "p384" ? ["-sigopt", "nonce-type:1"] : []),
    ];
}
function extensions(role: string, wrong_host: boolean): string {
    if (role !== "leaf") {
        return (
            `basicConstraints=critical,CA:TRUE,pathlen:${role === "root" ? 1 : 0}\n` +
            "keyUsage=critical,keyCertSign\nsubjectKeyIdentifier=hash\n"
        );
    }
    return (
        "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n" +
        "extendedKeyUsage=serverAuth\n" +
        (wrong_host
            ? "subjectAltName=DNS:wrong.invalid,IP:127.0.0.2\n"
            : "subjectAltName=DNS:localhost,IP:127.0.0.1\n")
    );
}
function certificate(
    profile: Profile,
    role_index: number,
    serial: number,
    wrong_host = false
): void {
    const role = roles[role_index];
    assert(role);
    const kind = profile.kinds[role_index];
    assert(kind);
    const issuer_index = Math.max(0, role_index - 1);
    const issuer_kind = profile.kinds[issuer_index];
    assert(issuer_kind);
    const issuer_role = roles[issuer_index];
    assert(issuer_role);
    const name = wrong_host ? "leaf_wrong_host" : role;
    const work = join(temporary, `${profile.name}_${name}`);
    mkdirSync(work);
    mkdirSync(join(work, "certs"));
    writeFileSync(join(work, "index"), "");
    writeFileSync(join(work, "serial"), `${serial.toString(16)}\n`);
    const subject = role === "leaf" ? "localhost" : `ZT TEST ${profile.name} ${role}`;
    const request = join(work, "request.pem");
    command([
        "req",
        "-new",
        "-key",
        key_path(kind, role),
        "-subj",
        `/CN=${subject}`,
        "-out",
        request,
    ]);
    const config =
        "[ca]\ndefault_ca=ca_profile\n[ca_profile]\n" +
        `database=${work}/index\nserial=${work}/serial\nnew_certs_dir=${work}/certs\n` +
        "default_md=default\npolicy=subject_policy\nunique_subject=no\n" +
        "[subject_policy]\ncommonName=supplied\n[extensions]\n" +
        extensions(role, wrong_host);
    const configuration = join(work, "openssl.cnf");
    writeFileSync(configuration, config);
    const folder = join(destination, profile.name);
    mkdirSync(folder, { recursive: true });
    const pem_path = join(folder, `${name}.pem`);
    const issuer_cert = join(folder, `${issuer_role}.pem`);
    command([
        "ca",
        "-config",
        configuration,
        "-batch",
        "-notext",
        "-extensions",
        "extensions",
        "-in",
        request,
        "-out",
        pem_path,
        "-startdate",
        not_before,
        "-enddate",
        not_after,
        "-keyfile",
        key_path(issuer_kind, issuer_role),
        ...(role === "root" ? ["-selfsign"] : ["-cert", issuer_cert]),
        ...signing(issuer_kind, profile.digest),
    ]);
    command(["x509", "-in", pem_path, "-outform", "DER", "-out", join(folder, `${name}.der`)]);
}
function profile(value: Profile, index: number): void {
    for (const [role_index, role] of roles.entries()) {
        const kind = value.kinds[role_index];
        assert(kind);
        ensure_key(kind, role);
        certificate(value, role_index, 0x10_00_00 + index * 16 + role_index);
    }
    certificate(value, 2, 0x10_00_00 + index * 16 + 3, true);
    const folder = join(destination, value.name);
    writeFileSync(join(folder, "leaf_key.pem"), readFileSync(key_path(value.kinds[2], "leaf")));
    ensure_key(value.kinds[2], "wrong");
    writeFileSync(join(folder, "wrong_key.pem"), readFileSync(key_path(value.kinds[2], "wrong")));
    const corrupted = Buffer.from(readFileSync(join(folder, "leaf.der")));
    corrupted[corrupted.length - 1] = (corrupted.readUInt8(corrupted.length - 1) + 1) % 256;
    writeFileSync(join(folder, "leaf_bad_signature.der"), corrupted);
    command([
        "verify",
        "-CAfile",
        join(folder, "root.pem"),
        "-untrusted",
        join(folder, "issuer.pem"),
        "-purpose",
        "sslserver",
        "-verify_hostname",
        "localhost",
        join(folder, "leaf.pem"),
    ]);
}
function manifest(): void {
    const files: Record<string, { bytes: number; sha256: string }> = {};
    for (const folder of ["keys", ...profiles.map((profile) => profile.name)]) {
        for (const name of readdirSync(join(destination, folder)).sort()) {
            const bytes = readFileSync(join(destination, folder, name));
            assert(bytes.length <= 8192);
            files[`${folder}/${name}`] = {
                bytes: bytes.length,
                sha256: createHash("sha256").update(bytes).digest("hex"),
            };
        }
    }
    const definitions = profiles.map((value) =>
        Object.fromEntries([
            ["name", value.name],
            ["kinds", value.kinds],
            ...(value.digest ? [["digest", value.digest]] : []),
        ])
    );
    const output = Object.fromEntries([
        ["format", 1],
        ["public_test_keys", true],
        ["not_before", not_before],
        ["not_after", not_after],
        ["openssl", command(["version"]).trim()],
        ["profiles", definitions],
        ["files", files],
    ]);
    writeFileSync(join(destination, "manifest.json"), `${JSON.stringify(output, null, 2)}\n`);
}
try {
    mkdirSync(join(destination, "keys"), { recursive: true });
    for (const [index, value] of profiles.entries()) {
        profile(value, index);
    }
    manifest();
    process.stdout.write(`Generated ${profiles.length} offline TLS test profiles\n`);
} finally {
    rmSync(temporary, { force: true, recursive: true });
}
