import { validated_bytes_length } from "./codec";
import { bounded_text, timeout, transport_flag } from "./engine_codec";
import { tls_root_bytes, tls_root_bytes_max } from "./tls_codec";
import type { SeedOptions } from "./types";

export function seed_transport_flag(value: unknown): number {
    return value === undefined || value === "auto" ? 64 : transport_flag(value);
}

export function encode_seed_command(
    session_id: number,
    options: SeedOptions,
    default_roots?: Uint8Array
): Uint8Array {
    validate_options(options);
    const transport_bits = seed_transport_flag(options.transport);
    const { torrent } = options;
    const path = bounded_text(options.source_path, 4096);
    const address = bounded_text(options.listen_address ?? "127.0.0.1:0", 128);
    const bootstrap_value = options.dht_bootstrap;
    const root_value = options.tls_root_der;
    const bootstrap =
        bootstrap_value === undefined ? new Uint8Array() : bounded_text(bootstrap_value, 128);
    const dht_timeout_ms = timeout(options.dht_timeout_ms, 3000);

    const peer_timeout_ms = timeout(options.peer_timeout_ms, 30_000);
    const connections_limit = options.connections_limit ?? 0;
    const tracker_timeout_ms = timeout(options.tracker_timeout_ms, 3000);
    const flags = seed_flags(options, transport_bits);
    if (!Number.isInteger(connections_limit) || connections_limit < 0 || connections_limit > 128) {
        throw new RangeError("InvalidConnectionLimit");
    }
    const root = tls_root_bytes(root_value, default_roots);
    const source_len = validated_bytes_length(torrent, 1024 * 1024);
    const root_length = validated_bytes_length(root, tls_root_bytes_max);
    const plain_header_bytes = bootstrap.byteLength === 0 ? 48 : 56;
    const header_bytes = root_length === 0 ? plain_header_bytes : 64;
    const bytes = new Uint8Array(
        header_bytes +
            source_len +
            path.byteLength +
            address.byteLength +
            bootstrap.byteLength +
            root_length
    );
    const view = new DataView(bytes.buffer);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const plain_opcode = header_bytes === 48 ? 10 : 12;
    view.setUint32(4, root_length === 0 ? plain_opcode : 14, true);
    view.setUint32(12, peer_timeout_ms, true);
    view.setUint32(16, connections_limit, true);
    view.setUint32(20, tracker_timeout_ms, true);
    view.setUint32(24, flags, true);
    view.setUint32(28, source_len, true);
    view.setUint32(32, path.byteLength, true);
    view.setUint32(36, session_id, true);
    view.setUint32(40, address.byteLength, true);
    if (header_bytes >= 56) {
        view.setUint32(48, bootstrap.byteLength, true);
        view.setUint32(52, dht_timeout_ms, true);
    }
    if (header_bytes === 64) {
        view.setUint32(56, root_length, true);
    }
    bytes.set(torrent, header_bytes);
    bytes.set(path, header_bytes + source_len);
    bytes.set(address, header_bytes + source_len + path.byteLength);
    bytes.set(bootstrap, header_bytes + source_len + path.byteLength + address.byteLength);
    bytes.set(
        root,
        header_bytes + source_len + path.byteLength + address.byteLength + bootstrap.byteLength
    );
    return bytes;
}

function seed_flags(options: SeedOptions, transport_bits: number): number {
    const announce_trackers = options.announce_trackers ?? true;
    const super_seeding = options.super_seeding === undefined ? false : options.super_seeding;
    if (typeof announce_trackers !== "boolean" || typeof super_seeding !== "boolean") {
        throw new TypeError("InvalidSeedOptions");
    }
    const check_mode = options.check_mode ?? "fast";
    if (check_mode !== "fast" && check_mode !== "full") {
        throw new TypeError("InvalidSeedOptions");
    }
    return (
        (announce_trackers ? 1 : 0) +
        transport_bits +
        (super_seeding ? 4 : 0) +
        (check_mode === "full" ? 8 : 0)
    );
}

function validate_options(options: unknown): void {
    if (typeof options !== "object" || options === null) {
        throw new TypeError("InvalidSeedOptions");
    }
}
