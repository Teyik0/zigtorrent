import { unwrap } from "../unwrap.ts";
import {
    type AvailabilitySnapshot,
    create_engine,
    create_inspector,
    type Engine,
    type Inspector,
    type PriorityRange,
    type ReadRange,
    type ResolvedTorrentMetadata,
    type SeedError,
    type SeedOptions,
    type TransferSnapshot,
    type TcpListenerOptions,
    type TcpListenerSnapshot,
} from "@zigtorrent/sdk";
import {
    type AvailabilitySnapshot as BunAvailability,
    create_bun_engine,
    create_bun_inspector,
} from "@zigtorrent/sdk/bun";
import {
    type AvailabilitySnapshot as NodeAvailability,
    create_native_engine,
    create_native_inspector,
} from "@zigtorrent/sdk/node";
import {
    type BrowserDownload,
    type BrowserDownloadSnapshot,
    type BrowserSeed,
    type BrowserSeedOptions,
    type BrowserSeedStorage,
    type BrowserStorage,
    create_wasm_download,
    create_webtorrent_download,
    create_webtorrent_magnet_download,
    create_webtorrent_seed,
    create_wasm_inspector,
    type WebTorrentDownloadOptions,
    type WebTorrentMagnetDownloadOptions,
} from "@zigtorrent/sdk/wasm";

const automatic: Inspector = unwrap(await create_inspector());
const bun: Inspector = unwrap(create_bun_inspector());
const node: Inspector = unwrap(create_native_inspector("/example/zigtorrent.node"));
const wasm: Inspector = unwrap(await create_wasm_inspector(new ArrayBuffer(0)));
const length_bytes: bigint = unwrap(automatic.inspect(new Uint8Array())).length_bytes;

export { bun, node, wasm, length_bytes };

const automatic_engine: Engine = unwrap(await create_engine({ network_autostart: false }));
const bun_engine: Engine = unwrap((await create_bun_engine(undefined, { network_autostart: false })));
const node_engine: Engine = unwrap((await create_native_engine()));
const available: AvailabilitySnapshot = unwrap(await automatic_engine.availability(1));
const available_bits: Uint8Array<ArrayBuffer> = available.piece_bits;
const available_bytes: bigint = available.verified_bytes;
const bun_available: BunAvailability = unwrap(await bun_engine.availability(1));
const node_available: NodeAvailability = unwrap(await node_engine.availability(1));
export { available, available_bits, available_bytes, bun_available, node_available };
const exported_torrent: Uint8Array<ArrayBuffer> = unwrap(await automatic_engine.export_torrent(1));
const imported_handle: number = unwrap(await bun_engine.start({
    magnet: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
    output_path: "/tmp/imported", resume_existing: true, torrent: exported_torrent,
}));
const node_torrent: Uint8Array<ArrayBuffer> = unwrap(
    await node_engine.export_torrent(imported_handle)
);
export { exported_torrent, imported_handle, node_torrent };
const { data: transfer, error: snapshot_error } = (await automatic_engine.snapshot(1));
if (snapshot_error !== null) {
    throw new Error(snapshot_error.code);
}
const checked_transfer: TransferSnapshot = transfer;
export { checked_transfer };
const written_bytes: bigint = transfer.written_bytes;

export { automatic_engine, bun_engine, node_engine, written_bytes };
const dispose_engine: AsyncDisposable = node_engine;
export { dispose_engine };

const { data: resolved, error: metadata_error } = (await automatic_engine.metadata(1));
if (metadata_error !== null) {
    throw new Error(metadata_error.code);
}
const checked_metadata: ResolvedTorrentMetadata = resolved;
export { checked_metadata };
const priority: PriorityRange = { file_index: 0, offset_bytes: 0n, length_bytes: 1n };
const read: ReadRange = { file_index: 0, offset_bytes: 0n, length_bytes: 1 };
unwrap((await automatic_engine.prioritize(1, priority)));
const { data: bytes, error: read_error } = (await automatic_engine.read(1, read));
if (read_error !== null) {
    throw new Error(read_error.code);
}
const checked_bytes: Uint8Array = bytes;
export { checked_bytes };
export { resolved, bytes };

const seed_options: SeedOptions = {
    torrent: new Uint8Array(),
    source_path: "/example/source",
    transport: "utp",
};
const seed_result = (await automatic_engine.start_seed(seed_options));
const seed_error: SeedError | null = seed_result.error;
export { seed_result, seed_error };

const automatic_seed_result = await automatic_engine.start({
    magnet: "magnet:?xt=urn:btih:0000000000000000000000000000000000000000",
    output_path: "/example/download",
    seed_after_download: {
        listen_address: "127.0.0.1:0",
        peer_timeout_ms: 30000,
        tracker_timeout_ms: 3000,
    },
});
export { automatic_seed_result };

const v2_automatic_seed_result = await automatic_engine.start_v2({
    dht_bootstrap: "127.0.0.1:4000",
    output_path: "/example/v2-download",
    peer_address: "127.0.0.1:5000",
    seed_after_download: { listen_address: "127.0.0.1:0" },
    tls_root_der: new Uint8Array([0x30]),
    torrent: new Uint8Array(),
});
export { v2_automatic_seed_result };

type Equal<A, B> =
    (<T>() => T extends A ? 1 : 2) extends <T>() => T extends B ? 1 : 2 ? true : false;
type Assert<T extends true> = T;
type StartCode = NonNullable<Awaited<ReturnType<Engine["start"]>>["error"]>["code"];
type ReadCode = NonNullable<Awaited<ReturnType<Engine["read"]>>["error"]>["code"];
export type StartIncludesBackpressure = Assert<Equal<Extract<StartCode, "QueueFull">, "QueueFull">>;
export type ReadIncludesReadiness = Assert<Equal<Extract<ReadCode, "RangeNotReady">, "RangeNotReady">>;
export type FiniteErrorCodes = Assert<Equal<string extends ReadCode ? true : false, false>>;

export type FailedTransferHasError = Assert<Equal<
    null extends Extract<TransferSnapshot, { state: "failed" }>["error"] ? true : false,
    false
>>;
export type OtherTransferHasNoError = Assert<Equal<
    Exclude<TransferSnapshot, { state: "failed" }>["error"], null
>>;

if (resolved.meta_version === 2) {
    const algorithm: "sha256" = resolved.info_hash_algorithm;
    const root: string | null | undefined = resolved.files[0]?.pieces_root;
    const private_torrent: boolean = resolved.private_torrent;
    const first_piece: number | undefined = resolved.files[0]?.piece_start;
    void [algorithm, root, private_torrent, first_piece];
}

declare const browser_channel: RTCDataChannel;
declare const browser_storage: BrowserStorage;
const browser_download: BrowserDownload = unwrap(await create_wasm_download(new ArrayBuffer(0), {
    channel: browser_channel,
    storage: browser_storage,
    timeout_ms: 30_000,
    torrent: new Uint8Array(),
}));
const browser_snapshot: BrowserDownloadSnapshot = unwrap(browser_download.snapshot());
const browser_written: bigint = browser_snapshot.written_bytes;
export { browser_download, browser_snapshot, browser_written };
export type BrowserWriteOffset = Assert<Equal<Parameters<BrowserStorage["write"]>[0], bigint>>;
export type BrowserWriteMemory = Assert<Equal<
    Parameters<BrowserStorage["write"]>[1], Uint8Array<ArrayBuffer>
>>;

const tracked_options: WebTorrentDownloadOptions = {
    ice_servers: [{ urls: ["stun:example.invalid:3478"] }],
    storage: browser_storage,
    torrent: new Uint8Array(),
    tracker_url: "wss://tracker.example.invalid",
};
const tracked_download: BrowserDownload = unwrap(await create_webtorrent_download(
    new ArrayBuffer(0), tracked_options
));
export { tracked_download };

const magnet_options: WebTorrentMagnetDownloadOptions = {
    create_storage: (catalogue) => {
        const size: bigint = catalogue.length_bytes;
        void size;
        return Promise.resolve(browser_storage);
    },
    magnet: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
    signal: new AbortController().signal,
    tracker_url: "wss://tracker.example.invalid",
};
const magnet_download: BrowserDownload = unwrap(await create_webtorrent_magnet_download(
    new ArrayBuffer(0), magnet_options
));
export { magnet_download };

const seed_storage: BrowserSeedStorage = {
    read: (offset, destination) => {
        const location: bigint = offset;
        const memory: ArrayBuffer = destination.buffer;
        void [location, memory];
        return Promise.resolve();
    },
};
const browser_seed_options: BrowserSeedOptions = {
    torrent: new Uint8Array(),
    tracker_url: "wss://tracker.example.invalid",
    storage: seed_storage,
};
const browser_seed: BrowserSeed = unwrap(await create_webtorrent_seed(
    new ArrayBuffer(0), browser_seed_options
));
export { browser_seed };

export type DownloadTransport = Assert<Equal<
    Parameters<Engine["start"]>[0]["transport"], "auto" | "tcp" | "utp" | undefined
>>;

export type V2DownloadTransport = Assert<Equal<
    Parameters<Engine["start_v2"]>[0]["transport"], "auto" | "tcp" | "utp" | undefined
>>;

export type SharedTcpListenerOptions = Assert<Equal<
    Parameters<Engine["listen_tcp"]>[0], TcpListenerOptions
>>;
export type SharedTcpListenerCounter = Assert<Equal<
    TcpListenerSnapshot["connections_routed"], bigint
>>;
