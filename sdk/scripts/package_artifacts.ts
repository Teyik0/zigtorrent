import { mkdir, rename } from "node:fs/promises";

const [, , addon, wasm, platform] = process.argv;
if (!(addon && wasm)) {
    throw new Error("MissingSdkArtifacts");
}
const artifacts = [
    ["zigtorrent.node", addon],
    ["zigtorrent.wasm", wasm],
];
if (platform) {
    await mkdir(new URL(`../native/${platform}/`, import.meta.url), { recursive: true });
    artifacts.push([`${platform}/zigtorrent.node`, addon]);
}
await Promise.all(
    artifacts.map(async ([name, source]) => {
        if (!(name && source)) {
            throw new Error("MissingSdkArtifacts");
        }
        const destination = new URL(`../native/${name}`, import.meta.url);
        const temporary = new URL(`../native/${name}.${process.pid}.tmp`, import.meta.url);
        await Bun.write(temporary, Bun.file(source));
        await rename(temporary, destination);
    })
);
