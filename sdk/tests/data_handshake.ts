export function is_data_handshake(payload: Buffer): boolean {
    return (
        payload[0] === 20 &&
        payload[1] === 0 &&
        payload.subarray(2).toString("latin1").includes("11:ut_metadatai0e")
    );
}
