import { rm } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { generate_error_codes } from "./generate_errors.ts";

await generate_error_codes(true);

const bun_backend = /^\.\/bun\/index$/u;
const package_root = new URL("../", import.meta.url);
await rm(new URL("dist/", package_root), { force: true, recursive: true });
await Promise.all(
    ["index", "node", "bun", "wasm", "browser"].map(async (name) => {
        const source =
            name === "index"
                ? "src/index.ts"
                : `src/${name === "browser" ? "wasm" : name}/index.ts`;
        const target = name === "browser" || name === "bun" ? name : "node";
        const result = await Bun.build({
            entrypoints: [fileURLToPath(new URL(source, package_root))],
            minify: false,
            plugins: [
                {
                    name: "bun-backend",
                    setup(build) {
                        build.onResolve({ filter: bun_backend }, () => ({
                            external: true,
                            path: "./bun.js",
                        }));
                    },
                },
            ],
            target,
        });
        if (!result.success) {
            throw new AggregateError(result.logs, "SdkBuildFailed");
        }
        const [artifact] = result.outputs;
        if (!artifact) {
            throw new Error("MissingSdkBundle");
        }
        const output = await artifact.text();
        const javascript = output
            .replaceAll("../../native/", "../native/")
            .replace(/^\/\/.*\n/gmu, "");
        await Bun.write(new URL(`dist/${name}.js`, package_root), javascript);
    })
);
