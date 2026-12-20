import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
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
const reference_path = option("webtorrent-reference");
const reference = await readFile(reference_path);
assert.equal(reference.length, 222_929);
assert.equal(
    createHash("sha256").update(reference).digest("hex"),
    "db4dca98cd135c732eeffdede3cf5f8febd0585a0eba4dc4d1effa1b901f4c3d"
);
const license = await readFile(resolve(dirname(reference_path), "../LICENSE"));
assert.equal(
    createHash("sha256").update(license).digest("hex"),
    "821ea8b64b4994190b94bd629bbd897ba39cd25f7fb9747b70eec61f73dee44a"
);
const browser_path = option("browser", "/Applications/Helium.app/Contents/MacOS/Helium");
const turn_argument = process.argv.find((value) => value.startsWith("--turn-config="));
const turn_configuration: unknown = turn_argument
    ? JSON.parse(await readFile(resolve(turn_argument.slice(14)), "utf8"))
    : null;
const sdk = await readFile(option("sdk", "sdk/dist/browser.js"));
const wasm = await readFile(option("wasm", "zig-out/lib/zigtorrent.wasm"));
const built = await Bun.build({
    entrypoints: [fileURLToPath(new URL("./browser_webtorrent_seed_page.ts", import.meta.url))],
    minify: false,
    target: "browser",
});
assert(built.success, String(built.logs));
const page = await built.outputs[0]?.text();
assert(page);
const tracker = await Reference.start(option("tracker-reference"));
let completion = Promise.withResolvers<{ ok: boolean; report?: unknown; error?: unknown }>();
let active_run = "";
async function control(request: Request, url: URL): Promise<Response> {
    if (url.pathname === "/begin") {
        active_run = url.searchParams.get("run") ?? "";
        tracker.records.length = 0;
        assert(active_run.length === 36);
        return new Response("ok");
    }
    if (url.searchParams.get("run") !== active_run) {
        return new Response("superseded", { status: 409 });
    }
    if (url.pathname === "/records") {
        return Response.json(
            tracker.records.filter((entry) => entry.peer_id === url.searchParams.get("peer"))
        );
    }
    if (url.pathname === "/result") {
        const text = await request.text();
        assert(text.length <= 65_536);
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
                    '<!doctype html><meta charset="utf-8"><title>WebTorrent seed interop</title>',
                    '<script type="module" src="/page.js"></script>',
                ].join(""),
                {
                    headers: {
                        "Content-Security-Policy":
                            "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; " +
                            "connect-src 'self' ws://127.0.0.1:*; worker-src 'self' blob:",
                        "Content-Type": "text/html",
                    },
                }
            );
        }
        if (url.pathname === "/page.js") {
            return new Response(page, { headers: { "Content-Type": "text/javascript" } });
        }
        if (url.pathname === "/sdk.js") {
            return new Response(sdk, { headers: { "Content-Type": "text/javascript" } });
        }
        if (url.pathname === "/webtorrent.js") {
            return new Response(reference, { headers: { "Content-Type": "text/javascript" } });
        }
        if (url.pathname === "/core.wasm") {
            return new Response(wasm, { headers: { "Content-Type": "application/wasm" } });
        }
        if (url.pathname === "/fixture.json") {
            return Response.json(fixture());
        }
        if (url.pathname === "/tracker.json") {
            return Response.json({ turn_configuration, url: tracker.url });
        }
        return await control(request, url);
    },
    hostname: "127.0.0.1",
    port: 0,
});
let browser: Browser | undefined;
try {
    let modes = [
        "transfer",
        "corrupt-startup",
        "corrupt-ready",
        "cancel-read",
        "relay-unavailable",
    ];
    if (turn_argument) {
        modes = ["turn", "turn-invalid"];
    }
    const selected = process.argv.find((value) => value.startsWith("--case="))?.slice(7);
    assert(!selected || modes.includes(selected), "UnknownSeedScenario");
    for (const mode of modes.filter((value) => !selected || value === selected)) {
        completion = Promise.withResolvers<{ ok: boolean; report?: unknown; error?: unknown }>();
        browser = await Browser.start(browser_path);
        await browser.visit(`${server.url.href}?mode=${mode}`);
        const result = await bounded(completion.promise, 60_000);
        assert(result.ok, JSON.stringify(result.error));
        process.stdout.write(`${JSON.stringify(result.report)}\n`);
        await browser.close();
        browser = undefined;
    }
} finally {
    if (browser) {
        await browser.close();
    }
    await tracker.close();
    await server.stop(true);
}
