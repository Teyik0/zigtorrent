import { spawn } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath, pathToFileURL } from "node:url";

const env = process.env;
const SDK = env.SDK ?? "";
const ADDON = env.ADDON ?? "";
const PROTOCOL = option("protocol", "http");
const LAYOUT = option("layout", "tiers");
const MODE = option("mode", "default");
const SILENT = Number(option("silent", "10"));
const LIVE_POSITION = option("live-position", "last");
const LABEL = option("label", "ours");
const WAIT_MS = 120_000;
const INFLIGHT_WINDOW_MS = 1000;
const TRACKERS_SCRIPT = fileURLToPath(new URL("./dead_trackers.py", import.meta.url));

if (SDK === "" || ADDON === "") throw new Error("SDK and ADDON are required");
if (!["http", "udp"].includes(PROTOCOL)) throw new Error(`InvalidProtocol:${PROTOCOL}`);
if (!["tiers", "one_tier"].includes(LAYOUT)) throw new Error(`InvalidLayout:${LAYOUT}`);
if (!["default", "all"].includes(MODE)) throw new Error(`InvalidMode:${MODE}`);
if (!["first", "last"].includes(LIVE_POSITION)) throw new Error(`InvalidLivePosition:${LIVE_POSITION}`);
if (!Number.isInteger(SILENT) || SILENT < 0) throw new Error(`InvalidSilent:${SILENT}`);

function option(name: string, fallback: string): string {
    const index = process.argv.indexOf(`--${name}`);
    if (index < 0 || index + 1 >= process.argv.length) return fallback;
    return process.argv[index + 1]!;
}

function round1(value: number): number {
    return Math.round(value * 10) / 10;
}

function find_byte(bytes: Uint8Array, target: number, from: number): number {
    for (let index = from; index < bytes.length; index += 1) {
        if (bytes[index] === target) return index;
    }
    return -1;
}

function skip_value(bytes: Uint8Array, offset: number): number {
    if (offset >= bytes.length) throw new Error("BencodeTruncated");
    const tag = bytes[offset]!;
    if (tag === 0x69) {
        const end = find_byte(bytes, 0x65, offset + 1);
        if (end < 0) throw new Error("BencodeInteger");
        return end + 1;
    }
    if (tag === 0x6c) {
        let cursor = offset + 1;
        for (;;) {
            if (cursor >= bytes.length) throw new Error("BencodeList");
            if (bytes[cursor] === 0x65) return cursor + 1;
            cursor = skip_value(bytes, cursor);
        }
    }
    if (tag === 0x64) {
        let cursor = offset + 1;
        for (;;) {
            if (cursor >= bytes.length) throw new Error("BencodeDict");
            if (bytes[cursor] === 0x65) return cursor + 1;
            cursor = skip_value(bytes, cursor);
            cursor = skip_value(bytes, cursor);
        }
    }
    if (tag < 0x30 || tag > 0x39) throw new Error("BencodeTag");
    const colon = find_byte(bytes, 0x3a, offset);
    if (colon < 0) throw new Error("BencodeString");
    const length = Number(Buffer.from(bytes.subarray(offset, colon)).toString("ascii"));
    if (!Number.isInteger(length) || length < 0 || colon + 1 + length > bytes.length) {
        throw new Error("BencodeStringLength");
    }
    return colon + 1 + length;
}

function parse_string(bytes: Uint8Array, offset: number): { value: Buffer; next: number } {
    const tag = bytes[offset];
    if (tag === undefined || tag < 0x30 || tag > 0x39) throw new Error("BencodeKey");
    const colon = find_byte(bytes, 0x3a, offset);
    if (colon < 0) throw new Error("BencodeKey");
    const length = Number(Buffer.from(bytes.subarray(offset, colon)).toString("ascii"));
    if (!Number.isInteger(length) || length < 0 || colon + 1 + length > bytes.length) {
        throw new Error("BencodeKeyLength");
    }
    return { value: Buffer.from(bytes.subarray(colon + 1, colon + 1 + length)), next: colon + 1 + length };
}

function bencode_string(text: string): Buffer {
    const body = Buffer.from(text, "utf8");
    return Buffer.concat([Buffer.from(`${body.length}:`, "ascii"), body]);
}

function bencode_list(items: readonly Buffer[]): Buffer {
    return Buffer.concat([Buffer.from("l", "ascii"), ...items, Buffer.from("e", "ascii")]);
}

function with_trackers(torrent: Uint8Array, urls: readonly string[]): Uint8Array {
    if (urls.length === 0) throw new Error("NoTrackers");
    if (torrent.length === 0 || torrent[0] !== 0x64) throw new Error("InvalidTorrent");
    const entries: Array<{ name: Buffer; key: Buffer; value: Buffer }> = [];
    let cursor = 1;
    for (;;) {
        if (cursor >= torrent.length) throw new Error("InvalidTorrentDictionary");
        if (torrent[cursor] === 0x65) break;
        const key_start = cursor;
        const key = parse_string(torrent, cursor);
        const key_raw = Buffer.from(torrent.subarray(key_start, key.next));
        const value_start = key.next;
        const value_end = skip_value(torrent, value_start);
        const value_raw = Buffer.from(torrent.subarray(value_start, value_end));
        const name = key.value.toString("latin1");
        if (name !== "announce" && name !== "announce-list") {
            entries.push({ name: key.value, key: key_raw, value: value_raw });
        }
        cursor = value_end;
    }
    const tiers = LAYOUT === "tiers"
        ? urls.map((url) => bencode_list([bencode_string(url)]))
        : [bencode_list(urls.map((url) => bencode_string(url)))];
    entries.push({ name: Buffer.from("announce", "ascii"), key: bencode_string("announce"), value: bencode_string(urls[0]!) });
    entries.push({
        name: Buffer.from("announce-list", "ascii"),
        key: bencode_string("announce-list"),
        value: bencode_list(tiers),
    });
    entries.sort((left, right) => Buffer.compare(left.name, right.name));
    return Buffer.concat([
        Buffer.from("d", "ascii"),
        ...entries.flatMap((entry) => [entry.key, entry.value]),
        Buffer.from("e", "ascii"),
    ]);
}

async function ok(label: string, promise: Promise<{ data: any; error: any }>): Promise<any> {
    const { data, error } = await promise;
    if (error !== null) throw new Error(`${label}: ${error.code ?? error.message}`);
    return data;
}

type TrackerStartup = Readonly<{ urls: string[]; live: number }>;
type TrackerEvent = Readonly<{ tracker: number; kind: string; event: string; ms: number }>;
type RecordedEvent = TrackerEvent & Readonly<{ received: number; seq: number }>;

async function main(): Promise<void> {
    const sdk = await import(pathToFileURL(SDK).href);
    const directory = mkdtempSync(join(tmpdir(), "dead-ours-"));
    const seed_path = join(directory, "seed.bin");
    writeFileSync(seed_path, Buffer.alloc(16_384, 7));
    let child: ReturnType<typeof spawn> | null = null;
    let engine: any = null;
    let closing = false;
    let child_exit: { code: number | null; signal: string | null } | null = null;
    let startup: TrackerStartup | null = null;
    let parse_error: Error | null = null;
    let buffer = "";
    let seq = 0;
    let measuring = false;
    let started_at = 0;
    let live_started_at: number | null = null;
    const events: RecordedEvent[] = [];
    try {
        child = spawn(
            env.PYTHON ?? "python3",
            [
                TRACKERS_SCRIPT,
                "--protocol", PROTOCOL,
                "--silent", String(SILENT),
                "--live-position", LIVE_POSITION,
            ],
            { stdio: ["pipe", "pipe", "inherit"] },
        );
        child.on("error", (error) => {
            parse_error = error instanceof Error ? error : new Error(String(error));
        });
        child.on("exit", (code, signal) => {
            child_exit = { code, signal };
        });
        const stdout = child.stdout;
        if (stdout === null) throw new Error("tracker_stdout_missing");
        stdout.setEncoding("utf8");
        stdout.on("data", (chunk: string) => {
            buffer += chunk;
            for (;;) {
                const newline = buffer.indexOf("\n");
                if (newline < 0) break;
                const line = buffer.slice(0, newline).trim();
                buffer = buffer.slice(newline + 1);
                if (line === "") continue;
                const received = performance.now();
                let parsed: any;
                try {
                    parsed = JSON.parse(line);
                } catch (error) {
                    parse_error = new Error(`InvalidTrackerLine:${line}`);
                    continue;
                }
                if (startup === null) {
                    if (
                        typeof parsed?.urls === "undefined" ||
                        !Array.isArray(parsed.urls) ||
                        parsed.urls.length !== SILENT + 1 ||
                        parsed.urls.some((url: unknown) => typeof url !== "string") ||
                        !Number.isInteger(parsed.live)
                    ) {
                        parse_error = new Error("InvalidTrackerStartup");
                        continue;
                    }
                    startup = { urls: parsed.urls as string[], live: parsed.live as number };
                    continue;
                }
                if (
                    typeof parsed?.tracker !== "number" ||
                    typeof parsed?.kind !== "string" ||
                    typeof parsed?.event !== "string" ||
                    typeof parsed?.ms !== "number"
                ) {
                    parse_error = new Error("InvalidTrackerEvent");
                    continue;
                }
                const event: RecordedEvent = {
                    tracker: parsed.tracker,
                    kind: parsed.kind,
                    event: parsed.event,
                    ms: parsed.ms,
                    received,
                    seq: seq++,
                };
                events.push(event);
                const active_startup = startup;
                if (
                    active_startup !== null &&
                    measuring &&
                    event.tracker === active_startup.live &&
                    event.kind === "announce" &&
                    event.event === "started" &&
                    live_started_at === null
                ) {
                    live_started_at = received;
                }
            }
        });

        const startup_deadline = performance.now() + 10_000;
        while (startup === null && parse_error === null && performance.now() < startup_deadline) {
            if (child_exit !== null) {
                throw new Error(`tracker_exit_before_startup:${JSON.stringify(child_exit)}`);
            }
            await sleep(10);
        }
        if (parse_error !== null) throw parse_error;
        if (startup === null) throw new Error("tracker_startup_timeout");
        const tracker_startup: TrackerStartup = startup;
        if (tracker_startup.live !== (LIVE_POSITION === "first" ? 0 : SILENT)) {
            throw new Error(`tracker_live_index:${tracker_startup.live}`);
        }

        engine = await ok(
            "create",
            sdk.create_engine({
                native_path: ADDON,
                network_autostart: false,
                capacity: { active_transfers_max: 32, transfers_max: 512 },
            }),
        );
        await ok(
            "settings",
            engine.apply_settings({
                announce_to_all_tiers: MODE === "all",
                announce_to_all_trackers: MODE === "all",
                enable_dht: false,
                enable_lsd: false,
                enable_natpmp: false,
                enable_upnp: false,
                zt_enable_pcp: false,
            }),
        );
        await ok("listen", engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
        const torrent = await ok(
            "create_torrent",
            engine.create_torrent({
                path: seed_path,
                piece_length_bytes: 16_384,
                version: "v1",
            }),
        );
        const prepared = with_trackers(torrent, tracker_startup.urls);
        const inspector = await ok("inspector", sdk.create_inspector({ native_path: ADDON }));
        const inspected = inspector.inspect(prepared);
        if (inspected.error !== null) {
            throw new Error(`inspect:${inspected.error.code ?? inspected.error.message}`);
        }

        measuring = true;
        started_at = performance.now();
        await ok(
            "start_seed",
            engine.start_seed({ seed_mode: true, source_path: seed_path, torrent: prepared }),
        );
        const deadline = started_at + WAIT_MS;
        while (live_started_at === null && performance.now() < deadline) {
            if (parse_error !== null) throw parse_error;
            if (!closing && child_exit !== null) {
                throw new Error(`tracker_exit:${JSON.stringify(child_exit)}`);
            }
            await sleep(20);
        }
        if (parse_error !== null) throw parse_error;

        const first_ms = new Map<number, number>();
        const first_seq = new Map<number, number>();
        for (const event of events) {
            const previous = first_ms.get(event.tracker);
            if (previous === undefined || event.ms < previous) {
                first_ms.set(event.tracker, event.ms);
                first_seq.set(event.tracker, event.seq);
            }
        }
        const contact_order = [...first_ms.keys()].sort((left, right) => {
            const delta = first_ms.get(left)! - first_ms.get(right)!;
            if (delta !== 0) return delta;
            const order = first_seq.get(left)! - first_seq.get(right)!;
            if (order !== 0) return order;
            return left - right;
        });
        const live_index = tracker_startup.live;
        const silent_times: number[] = [];
        for (let index = 0; index < tracker_startup.urls.length; index += 1) {
            if (index === live_index) continue;
            const time = first_ms.get(index);
            if (time !== undefined) silent_times.push(time);
        }
        silent_times.sort((left, right) => left - right);
        let silent_inflight_max = 0;
        let left = 0;
        for (let right = 0; right < silent_times.length; right += 1) {
            while (silent_times[right]! - silent_times[left]! > INFLIGHT_WINDOW_MS) left += 1;
            silent_inflight_max = Math.max(silent_inflight_max, right - left + 1);
        }
        const result = {
            label: LABEL,
            protocol: PROTOCOL,
            layout: LAYOUT,
            mode: MODE,
            silent: SILENT,
            live_position: LIVE_POSITION,
            live_index,
            ms: live_started_at === null ? null : round1(live_started_at - started_at),
            silent_inflight_max,
            inflight_window_ms: INFLIGHT_WINDOW_MS,
            contact_order,
            silent_contacted: silent_times.length,
            events_total: events.length,
        };
        console.log(`RESULT ${JSON.stringify(result)}`);
    } finally {
        if (engine !== null) {
            try {
                await engine.close();
            } catch {}
        }
        closing = true;
        if (child !== null) {
            try {
                child.stdin?.end();
            } catch {}
            await Promise.race([
                new Promise<void>((resolve) => {
                    if (child_exit !== null) return resolve();
                    child!.once("exit", () => resolve());
                }),
                sleep(2000),
            ]);
            if (child_exit === null) {
                try {
                    child.kill("SIGKILL");
                } catch {}
            }
        }
        try {
            rmSync(directory, { force: true, recursive: true });
        } catch {}
    }
}

try {
    await main();
    process.exit(0);
} catch (error) {
    const message = error instanceof Error ? error.stack ?? error.message : String(error);
    process.stderr.write(`ERROR ${message}\n`);
    process.exit(1);
}
