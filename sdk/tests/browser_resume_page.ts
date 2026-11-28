import type { Sdk } from "./browser_page";
import { type Bytes, base64, bounded, check, type Fixture, gate, pair, same } from "./browser_peer";

export const browser_resume_cases = [
    "resume_all",
    "resume_mixed",
    "resume_cancel_read",
    "resume_timeout_read",
    "resume_read_failure",
    "resume_invalid_read",
    "resume_persistent_restart",
] as const;

type Download = NonNullable<Awaited<ReturnType<Sdk["create_wasm_download"]>>["data"]>;

class ResumeStore {
    readonly bytes: Bytes;
    readonly mode: string;
    readonly reads: bigint[] = [];
    readonly writes: bigint[] = [];
    readonly entered = gate();
    readonly release = gate();
    readonly returned = gate();
    readonly flush_entered = gate();
    readonly flush_release = gate();
    readonly failure = new Error("InjectedResumeRead");
    flush_calls = 0;
    borrowed: Bytes | undefined;
    borrowed_copy: Bytes | undefined;

    constructor(source: Bytes, mode: string) {
        this.bytes = new Uint8Array(source);
        this.mode = mode;
        if (mode === "resume_mixed") {
            this.bytes[32_768] = ((this.bytes[32_768] ?? 0) + 1) % 256;
        }
    }

    async read_existing(offset: bigint, destination: Bytes): Promise<boolean> {
        this.reads.push(offset);
        if (this.mode === "resume_read_failure") {
            throw this.failure;
        }
        if (this.mode === "resume_invalid_read") {
            return 1 as unknown as boolean;
        }
        if (this.mode === "resume_mixed" && offset === 65_536n) {
            return false;
        }
        destination.set(this.bytes.subarray(Number(offset), Number(offset) + destination.length));
        if (this.mode === "resume_cancel_read" || this.mode === "resume_timeout_read") {
            this.borrowed = destination;
            this.borrowed_copy = new Uint8Array(destination);
            this.entered.release();
            await this.release.promise;
            same(destination, this.borrowed_copy, "ResumeBorrowChangedAfterCancel");
            this.returned.release();
        }
        return true;
    }

    write(offset: bigint, bytes: Uint8Array): Promise<void> {
        this.writes.push(offset);
        this.bytes.set(bytes, Number(offset));
        return Promise.resolve();
    }

    async flush(): Promise<void> {
        this.flush_calls += 1;
        this.flush_entered.release();
        await this.flush_release.promise;
    }
}

function snapshot(handle: Download) {
    const result = handle.snapshot();
    if (result.error) {
        throw new Error(result.error.message);
    }
    return result.data;
}

async function successful(
    name: string,
    handle: Download,
    stored: ResumeStore,
    fixture: Fixture,
    requests: readonly { piece: number }[]
): Promise<void> {
    await bounded(stored.flush_entered.promise);
    const before = snapshot(handle);
    check(before.phase === "flushing", "ResumeBeforeFlushState");
    check(before.written_bytes === BigInt(fixture.total), "ResumeWrittenCounter");
    const resumed_bytes = name === "resume_all" ? fixture.total : fixture.total - 65_536;
    check(before.resumed_bytes === BigInt(resumed_bytes), "ResumeCreditedUnverifiedBytes");
    check(before.received_bytes === BigInt(fixture.total - resumed_bytes), "ResumeNetworkBytes");
    check(stored.reads.length === 4, "ResumeReadPieceCount");
    check(stored.writes.length === (name === "resume_all" ? 0 : 2), "ResumeWriteCount");
    check(
        requests.every((request) => name === "resume_mixed" && [1, 2].includes(request.piece)),
        "ResumeRequestedVerifiedPiece"
    );
    check(requests.length === (name === "resume_all" ? 0 : 4), "ResumeRequestCount");
    same(stored.bytes, base64(fixture.source), "ResumeExactOutput");
    stored.flush_release.release();
    const result = await bounded(handle.completion);
    check(result.error === null, `ResumeCompletion:${result.error?.message}`);
    check(snapshot(handle).phase === "complete", "ResumeNotComplete");
}

async function failing(name: string, handle: Download, stored: ResumeStore): Promise<void> {
    if (name === "resume_cancel_read" || name === "resume_timeout_read") {
        await bounded(stored.entered.promise);
        if (name === "resume_cancel_read") {
            await handle.close();
        }
    }
    const result = await bounded(handle.completion);
    const expected = new Map([
        ["resume_cancel_read", "Canceled"],
        ["resume_timeout_read", "Timeout"],
        ["resume_read_failure", "InjectedResumeRead"],
        ["resume_invalid_read", "InvalidResumeRead"],
    ]).get(name);
    check(result.error?.message === expected, `ResumeFailure:${result.error?.message}:${expected}`);
    check(stored.writes.length === 0 && stored.flush_calls === 0, "ResumeFailureWroteData");
    check(snapshot(handle).resumed_bytes === 0n, "ResumeFailureCreditedData");
    if (name === "resume_read_failure") {
        check(result.error?.cause === stored.failure, "ResumeStorageCauseLost");
    }
    if (stored.borrowed && stored.borrowed_copy) {
        same(stored.borrowed, stored.borrowed_copy, "ResumeBorrowOverwritten");
        stored.release.release();
        await bounded(stored.returned.promise);
    }
}

export async function run_browser_resume(
    name: string,
    sdk: Sdk,
    binary: ArrayBuffer,
    fixture: Fixture
): Promise<void> {
    if (name === "resume_persistent_restart") {
        await persistent_restart(sdk, binary, fixture);
        return;
    }
    const connection = await pair(fixture, "normal");
    const stored = new ResumeStore(base64(fixture.source), name);
    let handle: Download | undefined;
    try {
        const result = await sdk.create_wasm_download(binary, {
            channel: connection.channel,
            peer_id: new Uint8Array(20).fill(0x34),
            resume_existing: true,
            storage: stored,
            timeout_ms: name === "resume_timeout_read" ? 500 : 5000,
            torrent: base64(fixture.torrent),
        });
        if (result.error) {
            throw new Error(result.error.message);
        }
        handle = result.data;
        if (name === "resume_all" || name === "resume_mixed") {
            await successful(name, handle, stored, fixture, connection.peer.requests);
        } else {
            await failing(name, handle, stored);
        }
        check(
            connection.peer.failure === null,
            `ResumePeerFailure:${String(connection.peer.failure)}`
        );
    } finally {
        stored.release.release();
        stored.flush_release.release();
        await handle?.close();
        connection.close();
    }
}

class PersistentStore {
    readonly file: FileSystemFileHandle;
    readonly entered = gate();
    readonly release = gate();
    readonly returned = gate();
    readonly writes: bigint[] = [];
    interrupt: boolean;
    flush_calls = 0;

    constructor(file: FileSystemFileHandle) {
        this.file = file;
        this.interrupt = true;
    }

    async read_existing(offset: bigint, destination: Bytes): Promise<boolean> {
        const file = await this.file.getFile();
        const end = Number(offset) + destination.length;
        if (end > file.size) {
            return false;
        }
        const data = await file.slice(Number(offset), end).arrayBuffer();
        destination.set(new Uint8Array(data));
        return true;
    }

    async write(offset: bigint, bytes: Bytes): Promise<void> {
        const writer = await this.file.createWritable({ keepExistingData: true });
        try {
            await writer.write({ data: bytes, position: Number(offset), type: "write" });
            await writer.close();
        } catch (cause) {
            await writer.abort();
            throw cause;
        }
        this.writes.push(offset);
        if (this.interrupt) {
            this.entered.release();
            await this.release.promise;
            this.returned.release();
        }
    }

    flush(): Promise<void> {
        this.flush_calls += 1;
        return Promise.resolve();
    }
}

async function persistent_restart(sdk: Sdk, binary: ArrayBuffer, fixture: Fixture): Promise<void> {
    const directory = await navigator.storage.getDirectory();
    const filename = `zigtorrent-resume-${crypto.randomUUID()}`;
    const file = await directory.getFileHandle(filename, { create: true });
    const stored = new PersistentStore(file);
    try {
        await interrupted_download(sdk, binary, fixture, stored);
        stored.interrupt = false;
        const connection = await pair(fixture, "normal");
        let handle: Download | undefined;
        try {
            const result = await sdk.create_wasm_download(binary, {
                channel: connection.channel,
                peer_id: new Uint8Array(20).fill(0x35),
                resume_existing: true,
                storage: stored,
                timeout_ms: 5000,
                torrent: base64(fixture.torrent),
            });
            if (result.error) {
                throw new Error(result.error.message);
            }
            handle = result.data;
            const complete = await bounded(handle.completion);
            check(complete.error === null, `PersistentResumeFailed:${complete.error?.message}`);
            const state = snapshot(handle);
            check(state.resumed_bytes === 32_768n, "PersistentResumeLostExistingPiece");
            check(state.received_bytes === BigInt(fixture.total - 32_768), "PersistentRedownload");
            check(
                connection.peer.requests.every((request) => request.piece > 0),
                "PersistentRequest"
            );
            same(
                new Uint8Array(await (await file.getFile()).arrayBuffer()),
                base64(fixture.source),
                "PersistentResumeExactOutput"
            );
            check(stored.flush_calls === 1 && stored.writes.length === 4, "PersistentFlushOrder");
        } finally {
            await handle?.close();
            connection.close();
        }
    } finally {
        stored.release.release();
        await directory.removeEntry(filename);
    }
}

async function interrupted_download(
    sdk: Sdk,
    binary: ArrayBuffer,
    fixture: Fixture,
    stored: PersistentStore
): Promise<void> {
    const connection = await pair(fixture, "normal");
    let handle: Download | undefined;
    try {
        const result = await sdk.create_wasm_download(binary, {
            channel: connection.channel,
            peer_id: new Uint8Array(20).fill(0x34),
            storage: stored,
            timeout_ms: 5000,
            torrent: base64(fixture.torrent),
        });
        if (result.error) {
            throw new Error(result.error.message);
        }
        handle = result.data;
        await bounded(stored.entered.promise);
        await handle.close();
        check((await bounded(handle.completion)).error?.code === "Canceled", "PersistentStop");
        stored.release.release();
        await bounded(stored.returned.promise);
        check((await stored.file.getFile()).size === 32_768, "PersistentPieceNotCommitted");
        check(stored.flush_calls === 0, "PersistentPrematureFlush");
    } finally {
        stored.release.release();
        await handle?.close();
        connection.close();
    }
}
