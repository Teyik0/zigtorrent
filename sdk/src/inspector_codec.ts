import { decode_metadata, validate_bytes } from "./codec";
import type { InspectedTorrentMetadata } from "./types";
import { decode_v2_metadata, v2_records_bytes_max } from "./v2_metadata_codec";

export function decode_inspected_metadata(
    source: Uint8Array,
    encoded: Uint8Array
): InspectedTorrentMetadata {
    validate_bytes(source, 1_048_576);
    validate_bytes(encoded, Math.max(229_444, 8 + v2_records_bytes_max));
    if (
        encoded.byteLength < 8 ||
        encoded[0] !== 0x5a ||
        encoded[1] !== 0x54 ||
        encoded[2] !== 0x49 ||
        encoded[3] !== 0x32
    ) {
        return decode_metadata(source, encoded);
    }
    const flags = new DataView(encoded.buffer, encoded.byteOffset, encoded.byteLength).getUint32(
        4,
        true
    );
    if (flags > 1) {
        throw new Error("InvalidAbiHeader");
    }
    return decode_v2_metadata(source, encoded.subarray(8), flags === 1);
}
