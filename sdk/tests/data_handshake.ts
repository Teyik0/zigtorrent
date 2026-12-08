export function is_data_handshake(payload: Buffer): boolean {
    if (payload[0] !== 20 || payload[1] !== 0) {
        return false;
    }
    const dictionary = payload.subarray(2).toString("latin1");
    return dictionary.includes("11:ut_metadatai0e") || dictionary.includes("13:metadata_sizei");
}
