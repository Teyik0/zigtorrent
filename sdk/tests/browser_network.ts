import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { Browser } from "./browser_cdp.ts";
import { fixture } from "./browser_fixture.ts";
import { browser_resume_cases } from "./browser_resume_page";
import { bounded } from "./v2_peer_fixture.ts";

function option(name: string, fallback: string): string {
    return resolve(
        process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3) ??
            fallback
    );
}
const browser_path = option("browser", "/Applications/Helium.app/Contents/MacOS/Helium");
const sdk_path = option("sdk", "sdk/dist/browser.js");
const wasm_path = option("wasm", "zig-out/lib/zigtorrent.wasm");
const probe_only = process.argv.includes("--probe-only");
const sdk = probe_only ? new Uint8Array(0) : await readFile(sdk_path);
const wasm = await readFile(wasm_path);
const result = await Bun.build({
    entrypoints: [fileURLToPath(new URL("./browser_page.ts", import.meta.url))],
    minify: false,
    target: "browser",
});
assert(result.success, String(result.logs));
const [artifact] = result.outputs;
assert(artifact);
const page = await artifact.text();
const manifest = JSON.stringify(fixture());
const events: string[] = [];
let active_run = "";
const completion = Promise.withResolvers<{ ok: boolean; report?: unknown; error?: unknown }>();
async function report_request(request: Request, url: URL): Promise<Response | undefined> {
    if (url.pathname === "/begin") {
        active_run = url.searchParams.get("run") ?? "";
        assert(active_run.length === 36);
        events.length = 0;
        return new Response("ok");
    }
    if (
        (url.pathname === "/result" || url.pathname === "/event") &&
        url.searchParams.get("run") !== active_run
    ) {
        return new Response("superseded", { status: 409 });
    }
    if (url.pathname === "/result") {
        const text = await request.text();
        assert(text.length <= 65_536);
        const value = JSON.parse(text) as { ok: boolean; report?: unknown; error?: unknown };
        assert(typeof value.ok === "boolean");
        completion.resolve(value);
        return new Response("ok");
    }
    if (url.pathname === "/event") {
        const text = await request.text();
        assert(text.length < 128 && events.length < 32);
        events.push(text);
        process.stdout.write(`browser: ${text} passed\n`);
        return new Response("ok");
    }
    return undefined;
}
const server = Bun.serve({
    fetch: async (request) => {
        const url = new URL(request.url);
        if (url.pathname === "/") {
            return new Response(
                [
                    '<!doctype html><meta charset="utf-8"><title>zigtorrent WebRTC test</title>',
                    '<script type="module" src="/page.js"></script>',
                ].join(""),
                { headers: { "Content-Type": "text/html" } }
            );
        }
        if (url.pathname === "/page.js") {
            return new Response(page, { headers: { "Content-Type": "text/javascript" } });
        }
        if (url.pathname === "/sdk.js") {
            return new Response(sdk, { headers: { "Content-Type": "text/javascript" } });
        }
        if (url.pathname === "/core.wasm") {
            return new Response(wasm, { headers: { "Content-Type": "application/wasm" } });
        }
        if (url.pathname === "/fixture.json") {
            return new Response(manifest, { headers: { "Content-Type": "application/json" } });
        }
        const report = await report_request(request, url);
        if (report) {
            return report;
        }
        return new Response("not found", { status: 404 });
    },
    hostname: "127.0.0.1",
    port: 0,
});
let browser: Browser | undefined;
try {
    browser = await Browser.start(browser_path);
    await browser.visit(`${server.url.href}?mode=${probe_only ? "probe" : "suite"}`);
    const value = await bounded(completion.promise, 60_000);
    assert(value.ok, JSON.stringify(value.error));
    if (probe_only) {
        process.stdout.write("Transport probe only; SDK download suite not executed.\n");
    } else {
        assert.equal(events.length, 14 + browser_resume_cases.length);
    }
    process.stdout.write(`${JSON.stringify(value.report)}\n`);
} finally {
    if (browser) {
        await browser.close();
    }
    await server.stop(true);
}
