import { createHash } from "node:crypto";
import { resolve } from "node:path";

const tests: string[] = [];
const artifacts: Record<string, string> = {};
for (const argument of process.argv.slice(2)) {
    if (argument.startsWith("--wasm=")) {
        artifacts.ZIGTORRENT_WASM = resolve(argument.slice(7));
    } else if (argument.startsWith("--addon=")) {
        artifacts.ZIGTORRENT_ADDON = resolve(argument.slice(8));
    } else if (argument.endsWith(".test.ts")) {
        tests.push(argument);
    } else if (argument !== "--") {
        throw new Error(`InvalidSdkTestArgument:${argument}`);
    }
}
if (tests.length === 0) {
    throw new Error("MissingSdkTests");
}
for (const [name, path] of Object.entries(artifacts)) {
    const bytes = await Bun.file(path).arrayBuffer();
    process.stdout.write(
        `${JSON.stringify({
            bytes: bytes.byteLength,
            environment: name,
            path,
            sha256: createHash("sha256").update(new Uint8Array(bytes)).digest("hex"),
        })}\n`
    );
}
const child = Bun.spawn([process.execPath, "test", ...tests], {
    env: { ...process.env, ...artifacts },
    stderr: "inherit",
    stdin: "inherit",
    stdout: "inherit",
});
process.exit(await child.exited);
