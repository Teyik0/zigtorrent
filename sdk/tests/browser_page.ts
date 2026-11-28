import {
    type Bytes,
    base64,
    bounded,
    check,
    type Fixture,
    gate,
    type Peer,
    pair,
    same,
} from "./browser_peer.ts";
import { browser_resume_cases, run_browser_resume } from "./browser_resume_page";

type Failure = { code: string; message: string; cause: unknown };
type Result<T> = { data: T; error: null } | { data: null; error: Failure };
type Snapshot = {
    phase: string;
    total_bytes: bigint;
    verified_bytes: bigint;
    written_bytes: bigint;
    resumed_bytes: bigint;
    received_bytes: bigint;
    piece_count: number;
};
type Download = {
    completion: Promise<Result<Snapshot>>;
    snapshot(): Result<Snapshot>;
    close(): Promise<Result<void>>;
};
type Storage = {
    write(offset: bigint, bytes: Bytes): Promise<void>;
    flush(): Promise<void>;
    read_existing?(offset: bigint, destination: Bytes): Promise<boolean>;
};
export type Sdk = {
    create_wasm_verified_reader: typeof import("../src/wasm/browser_reader").create_wasm_verified_reader;
    create_wasm_download(
        binary: ArrayBuffer,
        options: {
            torrent: Bytes;
            channel: RTCDataChannel;
            storage: Storage;
            timeout_ms: number;
            peer_id: Bytes;
            resume_existing?: boolean;
        }
    ): Promise<Result<Download>>;
};
type Report = { browser: string; secure: boolean; cases: { name: string; status: string }[] };

function unwrap<T>(result: Result<T>): T {
    if (result.error) {
        throw new Error(`${result.error.code}:${result.error.message}`);
    }
    return result.data;
}
async function delay(milliseconds: number): Promise<void> {
    await new Promise<void>((resolve) => setTimeout(resolve, milliseconds));
}

class Stored {
    readonly expected: Bytes;
    readonly bytes: Bytes;
    readonly mode: string;
    readonly entered = gate();
    readonly release_write = gate();
    readonly returned = gate();
    readonly flush_entered = gate();
    readonly write_failure = new Error("InjectedWriteFailure");
    readonly flush_failure = new Error("InjectedFlushFailure");
    readonly release_flush = gate();
    readonly writes: { offset: number; length: number }[] = [];
    active = 0;
    write_calls = 0;
    flush_calls = 0;
    borrowed: Uint8Array | undefined;
    borrowed_copy: Bytes | undefined;

    constructor(expected: Bytes, mode: string) {
        this.expected = expected;
        this.mode = mode;
        this.bytes = new Uint8Array(expected.length);
    }

    async write(offset: bigint, bytes: Uint8Array): Promise<void> {
        check(offset >= 0n && offset <= BigInt(this.expected.length), "StorageOffset");
        const start = Number(offset);
        check(start + bytes.length <= this.bytes.length, "StorageRange");
        check(++this.active === 1, "ConcurrentStorageWrites");
        this.write_calls++;
        same(bytes, this.expected.subarray(start, start + bytes.length), "VerifiedStorageWrite");
        if (this.mode === "write_fail") {
            throw this.write_failure;
        }
        if (
            (["write_gate", "cancel_write"].includes(this.mode) && this.write_calls === 1) ||
            (this.mode === "cancel_committed" && this.write_calls === 2) ||
            (this.mode === "eof_last_write" && this.write_calls === 4)
        ) {
            this.borrowed = bytes;
            this.borrowed_copy = Uint8Array.from(bytes);
            this.entered.release();
            await this.release_write.promise;
            same(bytes, this.borrowed_copy, "BorrowMutatedBeforeWriteAck");
        }
        this.bytes.set(bytes, start);
        this.writes.push({ length: bytes.length, offset: start });
        this.active--;
        if (this.borrowed === bytes) {
            this.returned.release();
        }
    }

    async flush(): Promise<void> {
        check(this.active === 0, "FlushBeforeWriteAck");
        this.flush_calls++;
        check(
            this.writes.reduce((sum, value) => sum + value.length, 0) === this.bytes.length,
            "FlushBeforeAllWrites"
        );
        this.flush_entered.release();
        if (this.mode === "flush_gate") {
            await this.release_flush.promise;
        }
        if (this.mode === "flush_fail") {
            throw this.flush_failure;
        }
    }
}

async function closed(channel: RTCDataChannel): Promise<void> {
    if (channel.readyState === "closed") {
        return;
    }
    await bounded(
        new Promise<void>((resolve) =>
            channel.addEventListener("close", () => resolve(), { once: true })
        )
    );
}

async function successful(
    result: Result<Snapshot>,
    handle: Download,
    stored: Stored,
    fixture: Fixture
): Promise<void> {
    const snapshot = unwrap(result);
    check(snapshot.phase === "complete", `Phase:${snapshot.phase}`);
    check(snapshot.total_bytes === BigInt(fixture.total), "TotalBytes");
    check(snapshot.verified_bytes === BigInt(fixture.total), "VerifiedBytes");
    check(snapshot.written_bytes === BigInt(fixture.total), "WrittenBytes");
    check(snapshot.received_bytes === BigInt(fixture.total), "ReceivedBytes");
    check(snapshot.piece_count === 4, "PieceCount");
    check(stored.flush_calls === 1 && stored.write_calls === 4, "StorageCommitCount");
    same(stored.bytes, stored.expected, "CompletePayload");
    for (const file of fixture.files) {
        same(
            stored.bytes.subarray(file.offset, file.offset + file.length),
            stored.expected.subarray(file.offset, file.offset + file.length),
            file.path.join("/")
        );
    }
    check(unwrap(handle.snapshot()).phase === "complete", "FinalSnapshotLost");
    unwrap(await handle.close());
    unwrap(await handle.close());
}

function rejected(result: Result<Snapshot>, code: string): Failure {
    check(result.error, `ExpectedFailure:${code}`);
    check(
        result.error.code === code,
        `ErrorCode:${result.error.code}:${code}:${result.error.message}`
    );
    return result.error;
}

type Active = {
    name: string;
    handle: Download;
    result: Promise<Result<Snapshot>>;
    stored: Stored;
    peer: Peer;
    settled: () => boolean;
};
async function storage_gates(active: Active): Promise<void> {
    const { name, handle, result, stored, peer, settled } = active;
    if (["write_gate", "cancel_write", "cancel_committed", "eof_last_write"].includes(name)) {
        await bounded(stored.entered.promise);
        const written =
            ({ cancel_committed: 32_768n, eof_last_write: 98_304n } as Record<string, bigint>)[
                name
            ] ?? 0n;
        check(unwrap(handle.snapshot()).written_bytes === written, "WritePublishedBeforeAck");
        const requests = peer.requests.length;
        peer.send(new Uint8Array(8), false);
        await delay(40);
        check(stored.active === 1 && !settled(), "WriteBackpressureLost");
        check(peer.requests.length === requests, "RequestsBeforeWriteAck");
        check(stored.borrowed && stored.borrowed_copy, "MissingBorrow");
        same(stored.borrowed, stored.borrowed_copy, "PendingBorrow");
        if (name === "cancel_write" || name === "cancel_committed") {
            unwrap(await handle.close());
            rejected(await bounded(result), "Canceled");
            same(stored.borrowed, stored.borrowed_copy, "CanceledBorrow");
            const snapshot = unwrap(handle.snapshot());
            check(snapshot.total_bytes === BigInt(stored.expected.length), "CanceledTotalLost");
            check(snapshot.piece_count === 4, "CanceledPieceCountLost");
            check(snapshot.written_bytes === written, "CanceledWrittenLost");
        }
        if (name === "eof_last_write") {
            peer.channel.close();
            await closed(peer.channel);
            await delay(40);
            check(!settled(), "EofBeforeLastWriteAck");
        }
        stored.release_write.release();
        await bounded(stored.returned.promise);
    }
    if (name === "flush_gate") {
        await bounded(stored.flush_entered.promise);
        await delay(40);
        check(!settled(), "CompleteBeforeFlushAck");
        check(
            unwrap(handle.snapshot()).written_bytes === BigInt(stored.expected.length),
            "FlushWrittenBytes"
        );
        stored.release_flush.release();
    }
}

async function scenario(
    name: string,
    sdk: Sdk,
    binary: ArrayBuffer,
    fixture: Fixture
): Promise<void> {
    const peer_mode =
        name === "timeout" || name === "cancel" || name === "transport_close" ? "silent" : name;
    const connection = await pair(fixture, peer_mode);
    const stored = new Stored(base64(fixture.source), name);
    let handle: Download | undefined;
    let settled = false;
    try {
        handle = unwrap(
            await sdk.create_wasm_download(binary, {
                channel: connection.channel,
                peer_id: new Uint8Array(20).fill(0x34),
                storage: stored,
                timeout_ms: name === "timeout" ? 100 : 5000,
                torrent: base64(fixture.torrent),
            })
        );
        const result = handle.completion.then((value) => {
            settled = true;
            return value;
        });
        await storage_gates({
            handle,
            name,
            peer: connection.peer,
            result,
            settled: () => settled,
            stored,
        });
        if (name === "cancel") {
            unwrap(await handle.close());
        }
        if (name === "transport_close") {
            connection.peer.channel.close();
        }
        const complete = await bounded(result);
        await verify_case(name, complete, handle, stored, fixture);
        await closed(connection.channel);
        check(
            connection.peer.failure === null,
            `IndependentPeerFailed:${String(connection.peer.failure)}`
        );
    } finally {
        stored.release_write.release();
        stored.release_flush.release();
        if (handle) {
            unwrap(await handle.close());
        }
        connection.close();
    }
}

async function verify_case(
    name: string,
    result: Result<Snapshot>,
    handle: Download,
    stored: Stored,
    fixture: Fixture
): Promise<void> {
    if (["normal", "write_gate", "flush_gate", "eof_last_write"].includes(name)) {
        await successful(result, handle, stored, fixture);
        return;
    }
    const codes: Record<string, string> = {
        cancel: "Canceled",
        cancel_committed: "Canceled",
        cancel_write: "Canceled",
        corrupt: "HashMismatch",
        flush_fail: "NativeFailure",
        oversized: "MessageTooLarge",
        timeout: "Timeout",
        transport_close: "EndOfStream",
        write_fail: "NativeFailure",
    };
    const failure = rejected(result, codes[name] ?? "UnknownScenario");
    if (name === "write_fail") {
        check(failure.message === "InjectedWriteFailure", "LostWriteFailure");
        check(failure.cause === stored.write_failure, "LostWriteCause");
    }
    if (name === "flush_fail") {
        check(failure.message === "InjectedFlushFailure", "LostFlushFailure");
        check(failure.cause === stored.flush_failure, "LostFlushCause");
    }
    if (name === "corrupt") {
        check(stored.writes.length === 1, "CorruptPieceWritten");
        same(
            stored.bytes.subarray(0, 32_768),
            stored.expected.subarray(0, 32_768),
            "CommittedPrefix"
        );
        check(
            stored.bytes.subarray(32_768).every((value) => value === 0),
            "CorruptionPersisted"
        );
    }
    if (name !== "flush_fail") {
        check(stored.flush_calls === 0, "FlushAfterFailure");
    }
    await delay(30);
}

const run_id = crypto.randomUUID();
const report_path = (path: string) => `${path}?run=${run_id}`;

const scope = globalThis as typeof globalThis & {
    run_browser_suite?: () => Promise<Report>;
    run_transport_probe?: () => Promise<object>;
};
async function wasm_memory_probe(): Promise<number> {
    const module = await WebAssembly.compile(await (await fetch("/core.wasm")).arrayBuffer());
    check(WebAssembly.Module.imports(module).length === 0, "UnexpectedWasmHostImports");
    const instance = await WebAssembly.instantiate(module, {});
    check(instance.exports.memory instanceof WebAssembly.Memory, "MissingWasmMemory");
    const { memory } = instance.exports;
    const { buffer } = memory;
    check(buffer.byteLength === 16 * 1024 * 1024, "WasmMemoryBudget");
    let growth_failed = false;
    try {
        memory.grow(1);
    } catch (error) {
        growth_failed = error instanceof RangeError;
    }
    check(growth_failed && memory.buffer === buffer, "WasmMemoryGrowthAllowed");
    return buffer.byteLength;
}
scope.run_transport_probe = async () => {
    check(isSecureContext, "LocalhostIsNotSecureContext");
    const fixture = (await (await fetch("/fixture.json")).json()) as Fixture;
    const connection = await pair(fixture, "silent");
    try {
        connection.channel.binaryType = "arraybuffer";
        const received = new Promise<ArrayBuffer>((resolve) =>
            connection.channel.addEventListener(
                "message",
                (event: MessageEvent<ArrayBuffer>) => resolve(event.data),
                { once: true }
            )
        );
        connection.peer.channel.send(new Uint8Array([1, 3, 3, 7]));
        same(
            new Uint8Array(await bounded(received)),
            new Uint8Array([1, 3, 3, 7]),
            "RealRtcPayload"
        );
        const hello = new Uint8Array(68);
        hello.set(new TextEncoder().encode("\x13BitTorrent protocol"));
        for (let index = 0; index < 20; index++) {
            hello[28 + index] = Number.parseInt(
                fixture.info_hash.slice(index * 2, index * 2 + 2),
                16
            );
        }
        hello.fill(0x66, 48);
        connection.channel.send(hello.slice(0, 7));
        connection.channel.send(hello.slice(7));
        await bounded(
            (async () => {
                while (!connection.peer.state.has("hello")) {
                    check(connection.peer.failure === null, "ProbePeerFailed");
                    await delay(0);
                }
            })()
        );
        const memory_bytes = await wasm_memory_probe();
        return {
            memory_bytes,
            ordered: connection.channel.ordered,
            rtc_bytes: 4,
            secure: isSecureContext,
            wasm: true,
        };
    } finally {
        connection.close();
    }
};
async function verified_reader(sdk: Sdk, binary: ArrayBuffer, fixture: Fixture): Promise<void> {
    const source = base64(fixture.source);
    const calls: bigint[] = [];
    const corrupt = new Set<string>();
    const created = await sdk.create_wasm_verified_reader(binary, {
        storage: {
            read(offset, destination) {
                calls.push(offset);
                destination.set(
                    source.subarray(Number(offset), Number(offset) + destination.length)
                );
                if (corrupt.has("enabled")) {
                    destination[0] = ((destination[0] ?? 0) + 1) % 256;
                }
                return Promise.resolve();
            },
        },
        torrent: base64(fixture.torrent),
    });
    if (created.error) {
        throw new Error(created.error.message);
    }
    const reader = created.data;
    try {
        check([...calls].length === 0, "ReaderStartupStorageAccess");
        const destination = new Uint8Array(40_000);
        unwrap(await reader.read(30_000n, destination));
        same(destination, source.subarray(30_000, 70_000), "ReaderExactRange");
        check(calls.length === 3, "ReaderPieceBound");
        corrupt.add("enabled");
        destination.fill(0x5a);
        const result = await reader.read(30_000n, destination);
        check(result.error?.code === "HashMismatch", "ReaderCorruptionAccepted");
        check(
            destination.every((byte) => byte === 0x5a),
            "ReaderUnverifiedBytesExposed"
        );
    } finally {
        unwrap(await reader.close());
        unwrap(await reader.close());
    }
}

scope.run_browser_suite = async () => {
    check(
        typeof RTCPeerConnection === "function" && typeof WebAssembly === "object",
        "BrowserCapabilities"
    );
    check(isSecureContext, "LocalhostIsNotSecureContext");
    const failures: string[] = [];
    addEventListener("unhandledrejection", (event) => {
        failures.push(String((event as PromiseRejectionEvent).reason));
        event.preventDefault();
    });
    const sdk_url = "/sdk.js";
    const sdk = (await import(sdk_url)) as Sdk;
    const binary = await (await fetch("/core.wasm")).arrayBuffer();
    const fixture = (await (await fetch("/fixture.json")).json()) as Fixture;
    const report: Report = { browser: navigator.userAgent, cases: [], secure: isSecureContext };
    for (const name of [
        "normal",
        "corrupt",
        "oversized",
        "write_gate",
        "flush_gate",
        "write_fail",
        "flush_fail",
        "timeout",
        "cancel",
        "cancel_write",
        "cancel_committed",
        "eof_last_write",
        "transport_close",
    ]) {
        await scenario(name, sdk, binary, fixture);
        check(failures.length === 0, `UnhandledRejection:${failures.join(";")}`);
        report.cases.push({ name, status: "passed" });
        await fetch(report_path("/event"), { body: name, method: "POST" });
    }
    await verified_reader(sdk, binary, fixture);
    check(failures.length === 0, `UnhandledRejection:${failures.join(";")}`);
    report.cases.push({ name: "verified_reader", status: "passed" });
    await fetch(report_path("/event"), { body: "verified_reader", method: "POST" });
    for (const name of browser_resume_cases) {
        await run_browser_resume(name, sdk, binary, fixture);
        check(failures.length === 0, `UnhandledRejection:${failures.join(";")}`);
        report.cases.push({ name, status: "passed" });
        await fetch(report_path("/event"), { body: name, method: "POST" });
    }
    return report;
};

const mode = new URL(location.href).searchParams.get("mode");
if (mode === "suite" || mode === "probe") {
    const action = mode === "suite" ? scope.run_browser_suite : scope.run_transport_probe;
    fetch(report_path("/begin"), { method: "POST" })
        .then(() => action())
        .then((report) =>
            fetch(report_path("/result"), {
                body: JSON.stringify({ ok: true, report }),
                method: "POST",
            })
        )
        .catch((error: unknown) =>
            fetch(report_path("/result"), {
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
}
