import { check } from "./browser_peer";

export async function verify_turn_pairs(
    connections: ReadonlySet<RTCPeerConnection>
): Promise<readonly object[]> {
    check(connections.size === 2, "TurnPeerPairBudget");
    const evidence: object[] = [];
    for (const connection of connections) {
        const stats = await connection.getStats();
        const transport = [...stats.values()].find(
            (item) => item.type === "transport" && typeof item.selectedCandidatePairId === "string"
        );
        check(transport?.dtlsState === "connected", "TurnDtlsNotConnected");
        const pair = stats.get(transport.selectedCandidatePairId);
        check(pair?.state === "succeeded" && pair.nominated, "TurnPairNotNominated");
        const local = stats.get(pair.localCandidateId);
        const remote = stats.get(pair.remoteCandidateId);
        check(local?.candidateType === "relay", "TurnLocalFallback");
        check(remote?.candidateType === "relay", "TurnRemoteFallback");
        evidence.push({
            dtls: transport.dtlsState,
            local: local.candidateType,
            nominated: pair.nominated,
            remote: remote.candidateType,
            state: pair.state,
        });
    }
    return evidence;
}
