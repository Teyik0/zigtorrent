import { validated_bytes_length } from "./codec";
import {
    bounded_text,
    download_transport_flag,
    global_timeout,
    storage_admission_flag,
    timeout,
} from "./engine_codec";
import { tls_root_bytes, tls_root_bytes_max } from "./tls_codec";
import type { StartV2Options } from "./types";
import { type FileSelection, file_selection, selection_flags } from "./v2_codec";

type V2AutoSeedCommand = {
    transport_bits: number;
    session: number;
    torrent: Uint8Array;
    source_length: number;
    path: Uint8Array;
    peer: Uint8Array;
    listen: Uint8Array;
    bootstrap: Uint8Array;
    root: Uint8Array;
    root_length: number;
    resume: boolean;
    selected: FileSelection | undefined;
    timeout_ms: number;
    peer_timeout_ms: number;
    tracker_timeout_ms: number;
};

export function encode_v2_auto_seed_command(
    session: number,
    options: StartV2Options,
    seed: NonNullable<StartV2Options["seed_after_download"]>,
    transport_bits = download_transport_flag(options.transport) * 2 +
        storage_admission_flag(options.defer_storage),
    default_roots?: Uint8Array
): Uint8Array {
    if (typeof seed !== "object" || seed === null || Array.isArray(seed)) {
        throw new TypeError("InvalidSeedOptions");
    }
    const { torrent } = options;
    const path_value = options.output_path;
    const peer_value = options.peer_address;
    const bootstrap_value = options.dht_bootstrap;
    const root_value = options.tls_root_der;
    const resume_value = options.resume_existing;
    const timeout_value = options.timeout_ms;
    const selected_value = options.selected_files;
    const listen_value = seed.listen_address;
    const seed_peer_timeout = seed.peer_timeout_ms;
    const seed_tracker_timeout = seed.tracker_timeout_ms;
    if (resume_value !== undefined && typeof resume_value !== "boolean") {
        throw new TypeError("InvalidResumeFlag");
    }
    const path = bounded_text(path_value, 4096);
    const peer = bounded_text(peer_value, 128);
    const listen = bounded_text(listen_value ?? "127.0.0.1:0", 128);
    const bootstrap =
        bootstrap_value === undefined ? new Uint8Array(0) : bounded_text(bootstrap_value, 128);
    const selected = file_selection(selected_value);
    const root = tls_root_bytes(root_value, default_roots);
    const root_length = validated_bytes_length(root, tls_root_bytes_max);
    const source_length = validated_bytes_length(torrent, 1024 * 1024);
    if (source_length === 0) {
        throw new Error("InvalidEngineRequest");
    }
    return serialize_command({
        bootstrap,
        listen,
        path,
        peer,
        peer_timeout_ms: timeout(seed_peer_timeout, 30_000),
        resume: resume_value ?? false,
        root,
        root_length,
        selected,
        session,
        source_length,
        timeout_ms: global_timeout(timeout_value, 30_000),
        torrent,
        tracker_timeout_ms: timeout(seed_tracker_timeout, 3000),
        transport_bits,
    });
}

function serialize_command(value: V2AutoSeedCommand): Uint8Array {
    const { session, torrent, source_length, path, peer, listen, bootstrap, root, root_length } =
        value;
    const words = value.selected?.words ?? new Uint8Array(0);
    const bytes = new Uint8Array(
        72 +
            source_length +
            path.byteLength +
            peer.byteLength +
            listen.byteLength +
            bootstrap.byteLength +
            root_length +
            words.byteLength
    );
    const view = new DataView(bytes.buffer);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const fields = [
        17,
        0,
        value.timeout_ms,
        0,
        0,
        (value.resume ? 1 : 0) + selection_flags(value.selected) + value.transport_bits,
        source_length,
        path.byteLength,
        session,
        peer.byteLength,
        words.byteLength / 8,
        listen.byteLength,
        value.peer_timeout_ms,
        value.tracker_timeout_ms,
        bootstrap.byteLength,
        root_length,
        0,
    ];
    fields.forEach((field, index) => {
        view.setUint32(4 + index * 4, field, true);
    });
    if (value.selected !== undefined) {
        view.setBigUint64(16, value.selected.mask, true);
    }
    bytes.set(torrent, 72);
    let offset = 72 + source_length;
    for (const part of [path, peer, listen, bootstrap]) {
        bytes.set(part, offset);
        offset += part.byteLength;
    }
    bytes.set(root, offset);
    bytes.set(words, offset + root_length);
    return bytes;
}
