import { dlopen } from "bun:ffi";
import { create_bun_engine } from "../src/bun/index.ts";

const [, , native_path] = process.argv;
if (native_path === undefined) {
    process.exit(2);
}
const engine = await create_bun_engine(native_path, { network_autostart: false });
if (engine.error !== null) {
    process.exit(3);
}
const library = dlopen(native_path, { zt_async_token: { args: [], returns: "u32" } });
process.once("exit", () => {
    process.stdout.write(`token=${library.symbols.zt_async_token()}\n`);
});
process.exit(0);
