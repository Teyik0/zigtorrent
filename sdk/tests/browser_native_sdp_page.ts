import { bounded, check } from "./browser_peer";

async function gathered(connection: RTCPeerConnection): Promise<void> {
    const ready = Promise.withResolvers<void>();
    const changed = () => {
        if (connection.iceGatheringState === "complete") {
            ready.resolve();
        }
    };
    connection.addEventListener("icegatheringstatechange", changed);
    changed();
    try {
        await bounded(ready.promise, 5000);
    } finally {
        connection.removeEventListener("icegatheringstatechange", changed);
    }
}

async function suite(): Promise<object> {
    const response = await fetch(`/offer${location.search}`);
    check(response.ok, "MissingNativeOffer");
    const offer = await response.text();
    const connection = new RTCPeerConnection({ iceServers: [] });
    try {
        await connection.setRemoteDescription({ sdp: offer, type: "offer" });
        await connection.setLocalDescription(await connection.createAnswer());
        await gathered(connection);
        const answer = connection.localDescription;
        check(answer?.type === "answer", "MissingBrowserAnswer");
        return {
            browser: navigator.userAgent,
            dtls: connection.sctp?.transport.state,
            gathering: connection.iceGatheringState,
            sdp: answer.sdp,
            signaling: connection.signalingState,
        };
    } finally {
        connection.close();
    }
}

try {
    const report = await suite();
    await fetch(`/result${location.search}`, {
        body: JSON.stringify({ ok: true, report }),
        method: "POST",
    });
} catch (cause) {
    await fetch(`/result${location.search}`, {
        body: JSON.stringify({ error: String(cause), ok: false }),
        method: "POST",
    });
}
