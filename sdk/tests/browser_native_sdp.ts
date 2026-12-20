import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { mkdir, mkdtemp, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { Browser } from "./browser_cdp";
import { sdp_command } from "./native_sdp_reference";
import { bounded } from "./v2_peer_fixture";

const option = (name: string, fallback: string) =>
    process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3) ??
    fallback;
const probe = resolve(option("probe", "zig-out/bin/sdp-probe"));
const requested_output = option("evidence", "");
const output = requested_output
    ? resolve(requested_output)
    : await mkdtemp("/tmp/zigtorrent-native-sdp-");
const external = process.argv.includes("--external-browser");
const browser_path = option("browser", "/Applications/Helium.app/Contents/MacOS/Helium");
const fingerprint = `sha-256 ${Array.from({ length: 32 }, () => "01").join(":")}`;
const candidates = [
    { address: "127.0.0.1:9", kind: "host", related: "-" },
    { address: "[::1]:9", kind: "host", related: "-" },
    { address: "127.0.0.1:9", kind: "server_reflexive", related: "127.0.0.1:8" },
    { address: "[::1]:9", kind: "relay", related: "127.0.0.1:8" },
];
type Result = { ok: boolean; error?: string; report?: Record<string, unknown> };
let completion = Promise.withResolvers<Result>();
let run = "";
let offer = "";
const bundle = await Bun.build({
    entrypoints: [fileURLToPath(new URL("./browser_native_sdp_page.ts", import.meta.url))],
    target: "browser",
});
assert(bundle.success && bundle.outputs.length === 1);
const page = await bundle.outputs[0]?.text();
assert(page);
if (requested_output) {
    await mkdir(output, { recursive: false });
}
process.stdout.write(`${JSON.stringify({ event: "evidence", output })}\n`);
const server = Bun.serve({
    async fetch(request) {
        try {
            const url = new URL(request.url);
            if (url.pathname === "/page.js") {
                return new Response(page, { headers: { "content-type": "text/javascript" } });
            }
            if (!["/", "/offer", "/result"].includes(url.pathname)) {
                return new Response("missing", { status: 404 });
            }
            assert(url.searchParams.get("run") === run && run.length === 32);
            if (url.pathname === "/offer") {
                return new Response(offer);
            }
            if (url.pathname === "/result" && request.method === "POST") {
                const text = await request.text();
                assert(text.length <= 65_536);
                completion.resolve(JSON.parse(text) as Result);
                return new Response("ok");
            }
            assert(url.pathname === "/");
            return new Response('<script type="module" src="/page.js"></script>', {
                headers: { "content-type": "text/html" },
            });
        } catch (cause) {
            completion.reject(cause);
            return new Response(String(cause), { status: 400 });
        }
    },
    hostname: "127.0.0.1",
    port: 0,
});
let browser: Browser | undefined;
try {
    for (const [index, candidate] of candidates.entries()) {
        run = randomBytes(16).toString("hex");
        completion = Promise.withResolvers<Result>();
        const prefix = `${output}/${index}`;
        const mid = `data${index}`;
        offer = await sdp_command(probe, [
            "offer",
            mid,
            "abcd",
            "abcdefghijklmnopqrstuv",
            fingerprint,
            "actpass",
            candidate.address,
            candidate.kind,
            candidate.related,
        ]);
        await writeFile(`${prefix}.offer.sdp`, offer);
        const url = `${server.url.href}?run=${run}`;
        if (external) {
            process.stdout.write(`${JSON.stringify({ event: "awaiting-browser", url })}\n`);
        } else {
            browser = await Browser.start(browser_path);
            await browser.visit(url);
        }
        const result = await bounded(completion.promise, external ? 120_000 : 15_000);
        await writeFile(`${prefix}.report.json`, JSON.stringify(result));
        assert(result.ok, result.error ?? "NativeSdpBrowserFailure");
        const { report } = result;
        assert(report && typeof report.sdp === "string");
        assert.equal(report.signaling, "stable");
        assert.equal(report.gathering, "complete");
        await writeFile(`${prefix}.answer.sdp`, report.sdp);
        const parsed = await sdp_command(probe, ["parse", "answer", report.sdp]);
        await writeFile(`${prefix}.answer.json`, parsed);
        const answer = JSON.parse(parsed) as Record<string, unknown>;
        assert.equal(answer.mid, mid);
        assert(["active", "passive"].includes(String(answer.setup)));
        assert.equal(answer.sctp_port, 5000);
        const checked = await sdp_command(probe, ["check", offer, report.sdp]);
        await writeFile(`${prefix}.negotiation.json`, checked);
        assert.equal(JSON.parse(checked).validated, true);
        process.stdout.write(
            `${JSON.stringify({ index, ...candidate, ...report, parsed: answer })}\n`
        );
        await browser?.close();
        browser = undefined;
    }
} finally {
    await browser?.close();
    server.stop(true);
}
