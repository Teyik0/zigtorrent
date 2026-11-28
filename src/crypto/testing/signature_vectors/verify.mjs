import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const cwd = fileURLToPath(new URL(".", import.meta.url));
const manifest = JSON.parse(readFileSync(new URL("manifest.json", import.meta.url)));
for (const [file, expected] of Object.entries(manifest.files)) {
    const actual = createHash("sha256").update(readFileSync(`${cwd}${file}`)).digest("hex");
    if (actual !== expected) throw new Error(`FixtureHashMismatch:${file}`);
}
function openssl(args) {
    const result = spawnSync("openssl", args, { cwd, encoding: "utf8" });
    if (result.status !== 0) throw new Error(`${args.join(" ")}: ${result.stderr}`);
    process.stdout.write(result.stdout);
}
openssl(["version"]);
openssl(["pkeyutl", "-verify", "-pubin", "-inkey", "ed25519.pem", "-rawin",
    "-in", "message.bin", "-sigfile", "ed25519.sig"]);
for (const [name, hash] of [["p256", "sha256"], ["p384", "sha384"]]) {
    openssl(["dgst", `-${hash}`, "-verify", `${name}.pem`, "-signature",
        `${name}.sig`, "message.bin"]);
}
for (const bits of [2048, 3072, 4096]) {
    for (const [hash, salt] of [["sha256", 32], ["sha384", 48], ["sha512", 64]]) {
        for (const mode of ["pkcs1", "pss"]) {
            const args = ["dgst", `-${hash}`, "-verify", `rsa${bits}.pem`, "-signature",
                `rsa${bits}.${mode}.${hash}.sig`, "-sigopt", `rsa_padding_mode:${mode}`];
            if (mode === "pss") args.push("-sigopt", `rsa_pss_saltlen:${salt}`,
                "-sigopt", `rsa_mgf1_md:${hash}`);
            openssl([...args, "message.bin"]);
        }
    }
}
