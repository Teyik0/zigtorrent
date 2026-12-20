import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { Browser } from "./browser_cdp.ts";
import { fixture } from "./browser_fixture.ts";
import { Reference } from "./browser_webtorrent_reference.ts";
import { bounded } from "./v2_peer_fixture.ts";

function option(name: string, fallback?: string): string {
    const value =
        process.argv
            .find((argument) => argument.startsWith(`--${name}=`))
            ?.slice(name.length + 3) ?? fallback;
    assert(value, `MissingRequiredOption:--${name}`);
    return resolve(value);
}
const reference_path = option("tracker-reference");
const browser_path = option("browser", "/Applications/Helium.app/Contents/MacOS/Helium");
const sdk = await readFile(option("sdk", "sdk/dist/browser.js"));
const wasm = await readFile(option("wasm", "zig-out/lib/zigtorrent.wasm"));
const built = await Bun.build({
    entrypoints: [fileURLToPath(new URL("./browser_webtorrent_page.ts", import.meta.url))],
    minify: false,
    target: "browser",
});
assert(built.success, String(built.logs));
const page = await built.outputs[0]?.text();
assert(page);
const references = new Map<string, Reference>();
const manifest = JSON.stringify(fixture());
const completion = Promise.withResolvers<{ ok: boolean; report?: unknown; error?: unknown }>();
let active_run = "";
let events = 0;
async function cleanup(): Promise<void> {
    const pending = [...references.values()];
    references.clear();
    const results = await Promise.allSettled(pending.map((reference) => reference.close()));
    for (const result of results) {
        assert(result.status === "fulfilled", String(result));
    }
}
async function control(request: Request, url: URL): Promise<Response> {
    const run = url.searchParams.get("run");
    if (url.pathname === "/begin") {
        assert(run?.length === 36);
        await cleanup();
        active_run = run;
        events = 0;
        return new Response("ok");
    }
    if (run !== active_run) {
        return new Response("superseded", { status: 409 });
    }
    if (url.pathname === "/tracker") {
        assert(references.size < 2);
        const reference = await Reference.start(
            reference_path,
            url.searchParams.get("hostile") === "1"
        );
        const id = crypto.randomUUID();
        references.set(id, reference);
        return Response.json({ id, url: reference.url });
    }
    const id = url.searchParams.get("id") ?? "";
    if (url.pathname === "/records") {
        const reference = references.get(id);
        assert(reference);
        return Response.json(
            reference.records.filter((entry) => entry.peer_id === url.searchParams.get("peer"))
        );
    }
    if (url.pathname === "/tracker-close" || url.pathname === "/tracker-end") {
        const reference = references.get(id);
        if (reference) {
            await reference.close();
        }
        if (url.pathname === "/tracker-end") {
            references.delete(id);
        }
        return new Response("ok");
    }
    const text = await request.text();
    assert(text.length <= 65_536);
    if (url.pathname === "/event") {
        assert(++events <= 16 && text.length < 128);
        process.stdout.write(`webtorrent: ${text} passed\n`);
        return new Response("ok");
    }
    if (url.pathname === "/result") {
        const value = JSON.parse(text) as { ok: boolean; report?: unknown; error?: unknown };
        assert(typeof value.ok === "boolean");
        completion.resolve(value);
        return new Response("ok");
    }
    return new Response("not found", { status: 404 });
}
const server = Bun.serve({
    fetch: async (request) => {
        const url = new URL(request.url);
        if (url.pathname === "/") {
            return new Response(
                [
                    '<!doctype html><meta charset="utf-8"><title>WebTorrent interop</title>',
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
            return Response.json(JSON.parse(manifest));
        }
        return await control(request, url);
    },
    hostname: "127.0.0.1",
    port: 0,
});
let browser: Browser | undefined;
try {
    const reference_probe = await Reference.start(reference_path);
    await reference_probe.close();
    browser = await Browser.start(browser_path);
    await browser.visit(server.url.href);
    const result = await bounded(completion.promise, 60_000);
    assert(result.ok, JSON.stringify(result.error));
    assert.equal(events, 8);
    process.stdout.write(`${JSON.stringify(result.report)}\n`);
} finally {
    if (browser) {
        await browser.close();
    }
    await cleanup();
    await server.stop(true);
}
