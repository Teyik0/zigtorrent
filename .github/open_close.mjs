import { existsSync, readdirSync } from "node:fs";
import { pathToFileURL } from "node:url";
const threads = () => existsSync("/proc/self/task") ? readdirSync("/proc/self/task").length : 0;
let most = 0;
const before = threads();
const { create_engine } = await import(pathToFileURL(process.env.SDK).href);
const need = (label, r) => { if (r.error) throw new Error(`${label}: ${r.error.code ?? r.error.message}`); return r.data; };
const cycles = Number(process.argv[2]);
for (let i = 0; i < cycles; i++) {
  const engine = need("create", await create_engine({ native_path: process.env.ADDON, network_autostart: false }));
  need("settings", await engine.apply_settings({ enable_dht: false, enable_lsd: false, enable_natpmp: false, enable_upnp: false, zt_enable_pcp: false }));
  need("listen", await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
  most = Math.max(most, threads());
  need("close", await engine.close());
}
console.log(`cycles ${cycles} done, threads ${before} before, ${most} at most with the engine`);
