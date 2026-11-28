import {
    bounded_text,
    discovery_flag,
    download_transport_flag,
    global_timeout,
    storage_admission_flag,
    timeout,
} from "./engine_codec";
import { tls_root_bytes } from "./tls_codec";
import type { DownloadOptions } from "./types";

export function encode_auto_seed_command(
    session_id: number,
    options: DownloadOptions,
    seed: NonNullable<DownloadOptions["seed_after_download"]>,
    transport_bits = download_transport_flag(options.transport) +
        storage_admission_flag(options.defer_storage) +
        discovery_flag(options.keep_discovering),
    default_roots?: Uint8Array
): Uint8Array {
    if (typeof seed !== "object" || seed === null || Array.isArray(seed)) {
        throw new TypeError("InvalidSeedOptions");
    }
    const magnet_value = options.magnet;
    const path_value = options.output_path;
    const bootstrap_value = options.dht_bootstrap;
    const root_value = options.tls_root_der;
    const resume_value = options.resume_existing;
    const timeout_value = options.timeout_ms;
    const peer_timeout_value = options.peer_timeout_ms;
    const source_timeout_value = options.source_timeout_ms;
    const listen_value = seed.listen_address;
    const seed_peer_timeout_value = seed.peer_timeout_ms;
    const tracker_timeout_value = seed.tracker_timeout_ms;
    if (resume_value !== undefined && typeof resume_value !== "boolean") {
        throw new TypeError("InvalidResumeFlag");
    }
    const uri = bounded_text(magnet_value, 65_536);
    const path = bounded_text(path_value, 4096);
    const bootstrap =
        bootstrap_value === undefined ? new Uint8Array(0) : bounded_text(bootstrap_value, 128);
    const listen = bounded_text(listen_value ?? "127.0.0.1:0", 128);
    const root = new Uint8Array(tls_root_bytes(root_value, default_roots));
    const bytes = new Uint8Array(
        64 +
            uri.byteLength +
            path.byteLength +
            bootstrap.byteLength +
            root.byteLength +
            listen.byteLength
    );
    const view = new DataView(bytes.buffer);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const fields = [
        16,
        0,
        global_timeout(timeout_value, 30_000),
        timeout(peer_timeout_value, 3000),
        timeout(source_timeout_value, 3000),
        (resume_value ? 1 : 0) + transport_bits,
        uri.byteLength,
        path.byteLength,
        session_id,
        bootstrap.byteLength,
        root.byteLength,
        listen.byteLength,
        timeout(seed_peer_timeout_value, 30_000),
        timeout(tracker_timeout_value, 3000),
        0,
    ];
    fields.forEach((value, index) => {
        view.setUint32(4 + index * 4, value, true);
    });
    let offset = 64;
    for (const part of [uri, path, bootstrap, root, listen]) {
        bytes.set(part, offset);
        offset += part.byteLength;
    }
    return bytes;
}
