import { base64, bounded, check, type Fixture, gate, same } from "./browser_peer.ts";
import { Seeder } from "./browser_webtorrent_peer.ts";
import type { Announce } from "./browser_webtorrent_reference.ts";

type Failure = { code: string; message: string; cause: unknown };
type Result<T> = { data: T; error: null } | { data: null; error: Failure };
type Snapshot = {
    phase: string;
    total_bytes: bigint;
    verified_bytes: bigint;
    written_bytes: bigint;
    received_bytes: bigint;
    piece_count: number;
    tracker_error: Failure | null;
};
type Download = {
    completion: Promise<Result<Snapshot>>;
    snapshot(): Result<Snapshot>;
    close(): Promise<Result<void>>;
};
type Sdk = {
    create_webtorrent_download(
        binary: ArrayBuffer,
        options: {
            torrent: Uint8Array<ArrayBuffer>;
            tracker_url: string;
            storage: Store;
            timeout_ms: number;
            peer_id: Uint8Array<ArrayBuffer>;
            ice_servers: [];
        }
    ): Promise<Result<Download>>;
};
const resource_counts = { connections: 0, sockets: 0 };
const NativeConnection = RTCPeerConnection;
const NativeSocket = WebSocket;
globalThis.RTCPeerConnection = class extends NativeConnection {
    constructor(configuration?: RTCConfiguration) {
        super(configuration);
        resource_counts.connections++;
    }
};
globalThis.WebSocket = class extends NativeSocket {
    constructor(url: string | URL, protocols?: string | string[]) {
        super(url, protocols);
        resource_counts.sockets++;
    }
};
const run = crypto.randomUUID();
function path(name: string, query = ""): string {
    return `/${name}?run=${run}${query}`;
}
function unwrap<T>(result: Result<T>): T {
    if (result.error) {
        throw new Error(`${result.error.code}:${result.error.message}`);
    }
    return result.data;
}
async function delay(milliseconds: number): Promise<void> {
    await new Promise<void>((resolve) => setTimeout(resolve, milliseconds));
}
class Store {
    readonly expected: Uint8Array<ArrayBuffer>;
    readonly bytes: Uint8Array<ArrayBuffer>;
    readonly mode: string;
    readonly entered = gate();
    readonly release = gate();
    readonly returned = gate();
    readonly injected = new Error("WebTorrentInjectedWriteFailure");
    writes = 0;
    flushed = 0;
    borrowed: Uint8Array | undefined;
    copy: Uint8Array | undefined;

    constructor(fixture: Fixture, mode: string) {
        this.expected = base64(fixture.source);
        this.bytes = new Uint8Array(this.expected.length);
        this.mode = mode;
    }

    async write(offset: bigint, bytes: Uint8Array): Promise<void> {
        const start = Number(offset);
        check(Number.isSafeInteger(start) && start >= 0, "StorageOffset");
        same(bytes, this.expected.subarray(start, start + bytes.length), "StorageVerified");
        this.writes++;
        if (this.mode === "write_fail") {
            throw this.injected;
        }
        if (["cancel_write", "tracker_closed_after"].includes(this.mode) && this.writes === 1) {
            this.borrowed = bytes;
            this.copy = Uint8Array.from(bytes);
            this.entered.release();
            await this.release.promise;
            same(bytes, this.copy, "BorrowChangedDuringCancel");
        }
        this.bytes.set(bytes, start);
        if (this.borrowed === bytes) {
            this.returned.release();
        }
    }

    async flush(): Promise<void> {
        check(this.writes === 4, "FlushBeforeWrites");
        same(this.bytes, this.expected, "FlushPayload");
        this.flushed++;
        if (this.mode === "flush_gate") {
            this.entered.release();
            await this.release.promise;
        }
    }
}

type Context = {
    name: string;
    sdk: Sdk;
    binary: ArrayBuffer;
    fixture: Fixture;
    records: () => Promise<Announce[]>;
    tracker_url: string;
    tracker_id: string;
    peer_id: Uint8Array<ArrayBuffer>;
};
async function wait_records(context: Context, event: string): Promise<Announce[]> {
    return await bounded(
        (async () => {
            for (;;) {
                const records = await context.records();
                if (records.some((record) => record.event === event)) {
                    return records;
                }
                await delay(10);
            }
        })()
    );
}
async function gates(context: Context, handle: Download, stored: Store): Promise<void> {
    if (context.name === "flush_gate") {
        await bounded(stored.entered.promise);
        await wait_records(context, "update");
        check(
            !(await context.records()).some((record) => record.event === "completed"),
            "TrackerCompletedBeforeFlush"
        );
        check(
            unwrap(handle.snapshot()).written_bytes === BigInt(context.fixture.total),
            "FlushWrittenCounter"
        );
        stored.release.release();
    }
    if (context.name === "cancel_write") {
        await bounded(stored.entered.promise);
        check(stored.borrowed && stored.copy, "BorrowMissing");
        unwrap(await handle.close());
        same(stored.borrowed, stored.copy, "BorrowChangedAfterClose");
        stored.release.release();
        await bounded(stored.returned.promise);
    }
}
function verify_records(
    context: Context,
    records: Announce[],
    complete: boolean,
    snapshot: Snapshot
): void {
    check(records[0]?.event === "started", "MissingStarted");
    check(records[0]?.offers === 1, "OfferCount");
    check(records[0]?.left === context.fixture.total, "StartedLeft");
    for (const record of records) {
        check(record.info_hash === context.fixture.info_hash, "TrackerInfoHash");
        check(record.uploaded === 0, "UnexpectedUploaded");
        check(record.offers <= 1 && !record.answer, "UnexpectedTrackerRole");
    }
    const completed = records.findIndex((record) => record.event === "completed");
    const stopped = records.findIndex((record) => record.event === "stopped");
    check(stopped !== -1, "MissingExplicitStopped");
    if (complete) {
        check(completed > 0 && completed < stopped, "TrackerLifecycleOrder");
        for (const record of [records[completed], records[stopped]]) {
            check(
                record?.downloaded === context.fixture.total && record.left === 0,
                "TrackerCompleteCounters"
            );
        }
    } else {
        check(completed === -1, "TrackerCompletedFailure");
        const stopped_record = records[stopped];
        check(
            stopped_record?.left === Number(snapshot.total_bytes - snapshot.verified_bytes),
            "StoppedLeftCounter"
        );
        check(
            stopped_record?.downloaded === Number(snapshot.received_bytes),
            "StoppedReceivedCounter"
        );
    }
}
async function scenario(context: Context): Promise<void> {
    const { name, fixture, sdk, binary } = context;
    const seed =
        name === "timeout" || name === "tracker_closed_before"
            ? undefined
            : new Seeder(context.tracker_url, fixture, name, "Q".repeat(20));
    const stored = new Store(fixture, name);
    const owned: { handle?: Download } = {};
    try {
        if (seed) {
            await bounded(seed.ready.promise);
        }
        const handle = unwrap(
            await sdk.create_webtorrent_download(binary, {
                ice_servers: [],
                peer_id: context.peer_id,
                storage: stored,
                timeout_ms: name === "timeout" ? 2000 : 5000,
                torrent: base64(fixture.torrent),
                tracker_url: context.tracker_url,
            })
        );
        owned.handle = handle;
        if (name === "tracker_closed_before") {
            await wait_records(context, "started");
            await fetch(path("tracker-close", `&id=${context.tracker_id}`), { method: "POST" });
        }
        if (name === "tracker_closed_after") {
            check(seed, "MissingSeeder");
            await bounded(seed.connected.promise);
            await bounded(stored.entered.promise);
            check(unwrap(handle.snapshot()).written_bytes === 0n, "TrackerCloseGateLost");
            await fetch(path("tracker-close", `&id=${context.tracker_id}`), { method: "POST" });
            stored.release.release();
        }
        await gates(context, handle, stored);
        const result = await bounded(handle.completion);
        const complete = ["normal", "flush_gate", "tracker_closed_after", "hostiles"].includes(
            name
        );
        await verify_result(context, result, stored, complete);
        unwrap(await handle.close());
        unwrap(await handle.close());
        if (!name.startsWith("tracker_closed")) {
            verify_records(
                context,
                await wait_records(context, "stopped"),
                complete,
                unwrap(handle.snapshot())
            );
        }
        if (seed) {
            check(seed.failure === null, `SeederFailure:${String(seed.failure)}`);
            check(seed.peer?.failure === null, `PeerFailure:${String(seed.peer?.failure)}`);
            check(seed.offers === 1, "SingleOfferRequired");
        }
    } finally {
        stored.release.release();
        if (owned.handle) {
            unwrap(await owned.handle.close());
        }
        seed?.close();
    }
}
async function verify_result(
    context: Context,
    result: Result<Snapshot>,
    stored: Store,
    complete: boolean
): Promise<void> {
    if (complete) {
        const snapshot = unwrap(result);
        check(snapshot.phase === "complete", "DownloadNotComplete");
        check(snapshot.total_bytes === BigInt(context.fixture.total), "TotalBytes");
        check(snapshot.written_bytes === snapshot.total_bytes, "WrittenBytes");
        check(snapshot.received_bytes === snapshot.total_bytes, "ReceivedBytes");
        check(snapshot.verified_bytes === snapshot.total_bytes, "VerifiedBytes");
        check(snapshot.piece_count === 4 && stored.flushed === 1, "CommitState");
        if (context.name === "tracker_closed_after") {
            check(snapshot.tracker_error !== null, "TrackerFailureDiagnosticLost");
        } else {
            check(snapshot.tracker_error === null, "UnexpectedTrackerFailure");
        }
        same(stored.bytes, stored.expected, "CompletePayload");
    } else {
        check(result.error, "ExpectedFailure");
        if (context.name === "write_fail") {
            check(result.error.code === "NativeFailure", "StorageFailureCode");
            check(result.error.cause === stored.injected, "StorageFailureCause");
        }
        if (context.name === "timeout") {
            check(result.error.code === "Timeout", "TimeoutCode");
        }
        if (context.name === "cancel_write") {
            check(result.error.code === "Canceled", "CancelCode");
        }
        check(stored.flushed === 0, "FlushedFailure");
        if (context.name === "timeout" || context.name === "tracker_closed_before") {
            check(stored.writes === 0, "DataBeforePeerReady");
        }
    }
    await delay(20);
}
async function suite(): Promise<object> {
    check(isSecureContext && typeof RTCPeerConnection === "function", "BrowserCapabilities");
    const failures: unknown[] = [];
    addEventListener("unhandledrejection", (event) => {
        check(failures.length < 16, "UnhandledFailureCount");
        failures.push((event as PromiseRejectionEvent).reason);
        event.preventDefault();
    });
    await fetch(path("begin"), { method: "POST" });
    const sdk_url = "/sdk.js";
    const sdk = (await import(sdk_url)) as Sdk;
    const fixture = (await (await fetch("/fixture.json")).json()) as Fixture;
    const binary = await (await fetch("/core.wasm")).arrayBuffer();
    const cases: string[] = [];
    for (const name of [
        "normal",
        "flush_gate",
        "cancel_write",
        "write_fail",
        "timeout",
        "tracker_closed_before",
        "tracker_closed_after",
        "hostiles",
    ]) {
        const before = { ...resource_counts };
        const response = await fetch(path("tracker", name === "hostiles" ? "&hostile=1" : ""), {
            method: "POST",
        });
        const tracker = (await response.json()) as { id: string; url: string };
        const peer_id = new Uint8Array(20).fill(0x35);
        const peer_hex = Array.from(peer_id, (byte) => byte.toString(16).padStart(2, "0")).join("");
        try {
            await scenario({
                binary,
                fixture,
                name,
                peer_id,
                records: async () =>
                    (await (
                        await fetch(path("records", `&id=${tracker.id}&peer=${peer_hex}`))
                    ).json()) as Announce[],
                sdk,
                tracker_id: tracker.id,
                tracker_url: tracker.url,
            });
            check(failures.length === 0, `UnhandledFailure:${failures.join(";")}`);
            const expected = name === "timeout" || name === "tracker_closed_before" ? 1 : 2;
            check(
                resource_counts.connections - before.connections === expected,
                "PeerConnectionBudget"
            );
            check(resource_counts.sockets - before.sockets === expected, "WebSocketBudget");
            cases.push(name);
            await fetch(path("event"), { body: name, method: "POST" });
        } finally {
            await fetch(path("tracker-end", `&id=${tracker.id}`), { method: "POST" });
        }
    }
    return { browser: navigator.userAgent, cases, resource_counts, total_bytes: fixture.total };
}
suite()
    .then((report) =>
        fetch(path("result"), { body: JSON.stringify({ ok: true, report }), method: "POST" })
    )
    .catch((error: unknown) =>
        fetch(path("result"), {
            body: JSON.stringify({
                error:
                    error instanceof Error
                        ? { message: error.message, stack: error.stack }
                        : { message: String(error) },
                ok: false,
            }),
            method: "POST",
        })
    );
