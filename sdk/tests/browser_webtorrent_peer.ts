import { bounded, check, type Fixture, gate, Peer } from "./browser_peer.ts";

function binary(hex: string): string {
    const pairs = hex.match(/../gu) ?? [];
    return pairs.map((value) => String.fromCharCode(Number.parseInt(value, 16))).join("");
}
async function gathered(connection: RTCPeerConnection): Promise<void> {
    if (connection.iceGatheringState === "complete") {
        return;
    }
    await bounded(
        new Promise<void>((resolve) => {
            connection.addEventListener("icegatheringstatechange", () => {
                if (connection.iceGatheringState === "complete") {
                    resolve();
                }
            });
        })
    );
}

type Offer = {
    action: string;
    info_hash: string;
    peer_id: string;
    offer_id: string;
    offer: RTCSessionDescriptionInit;
};
export class Seeder {
    readonly socket: WebSocket;
    readonly fixture: Fixture;
    readonly mode: string;
    readonly ready = gate();
    readonly connected = gate();
    readonly identity: string;
    connection: RTCPeerConnection | undefined;
    peer: Peer | undefined;
    failure: unknown = null;
    offers = 0;
    messages = 0;
    requester: string | undefined;
    header = new Uint8Array(0);

    constructor(url: string, fixture: Fixture, mode: string, identity: string) {
        this.fixture = fixture;
        this.mode = mode;
        this.identity = identity;
        this.socket = new WebSocket(url);
        this.socket.addEventListener("open", () => this.announce("started"));
        this.socket.addEventListener("message", (event) => {
            this.receive(event.data).catch((error: unknown) => {
                this.failure = error;
                this.close();
            });
        });
        this.socket.addEventListener("error", () => {
            this.failure = new Error("SeederTrackerFailed");
        });
    }

    announce(event: string): void {
        this.socket.send(
            JSON.stringify({
                action: "announce",
                downloaded: 0,
                event,
                info_hash: binary(this.fixture.info_hash),
                left: 0,
                numwant: 0,
                offers: [],
                peer_id: this.identity,
                uploaded: 0,
            })
        );
    }

    async receive(input: unknown): Promise<void> {
        check(typeof input === "string" && input.length <= 65_536, "SeederTrackerMessageBound");
        check(++this.messages <= 64, "SeederTrackerMessageCount");
        const value = JSON.parse(input) as Offer & { complete?: number; "failure reason"?: string };
        check(!value["failure reason"], `SeederTrackerRejected:${value["failure reason"]}`);
        check(value.action === "announce", "SeederTrackerAction");
        check(value.info_hash === binary(this.fixture.info_hash), "SeederWrongHash");
        if (!value.offer) {
            this.ready.release();
            return;
        }
        check(++this.offers === 1, "SeederOfferCount");
        check(value.peer_id.length === 20 && value.peer_id !== this.identity, "SeederPeerIdentity");
        check(value.offer_id.length === 20, "SeederOfferIdentity");
        check(value.offer.type === "offer", "SeederSdpType");
        check((value.offer.sdp?.length ?? 32_769) <= 32_768, "SeederSdpBound");
        this.requester = value.peer_id;
        const connection = new RTCPeerConnection({ iceServers: [] });
        this.connection = connection;
        connection.addEventListener("datachannel", (event) => this.accept(event.channel));
        await connection.setRemoteDescription(value.offer);
        await connection.setLocalDescription(await connection.createAnswer());
        await gathered(connection);
        if (this.mode === "hostiles") {
            await new Promise<void>((resolve) => setTimeout(resolve, 100));
            check(!this.peer, "UnexpectedChannelBeforeValidAnswer");
        }
        this.socket.send(
            JSON.stringify({
                action: "announce",
                answer: connection.localDescription,
                downloaded: 0,
                info_hash: value.info_hash,
                left: 0,
                offer_id: value.offer_id,
                peer_id: this.identity,
                to_peer_id: value.peer_id,
                uploaded: 0,
            })
        );
    }

    accept(channel: RTCDataChannel): void {
        check(!this.peer, "SeederExtraChannel");
        check(
            channel.ordered &&
                channel.maxRetransmits === null &&
                channel.maxPacketLifeTime === null,
            "SeederChannel"
        );
        this.peer = new Peer(channel, this.fixture, this.mode);
        channel.addEventListener("message", (event: MessageEvent<ArrayBuffer>) => {
            if (this.header.length === 68) {
                return;
            }
            const input = new Uint8Array(event.data);
            const output = new Uint8Array(Math.min(68, this.header.length + input.length));
            output.set(this.header);
            output.set(input.subarray(0, output.length - this.header.length), this.header.length);
            this.header = output;
            if (output.length === 68) {
                const identity = Array.from(output.subarray(48), (byte) =>
                    String.fromCharCode(byte)
                ).join("");
                check(identity === this.requester, "TrackerAndWireIdentityMismatch");
            }
        });
        if (channel.readyState === "open") {
            this.connected.release();
        } else {
            channel.addEventListener("open", () => this.connected.release());
        }
    }

    close(): void {
        if (this.socket.readyState === WebSocket.OPEN) {
            this.announce("stopped");
        }
        this.socket.close();
        this.peer?.channel.close();
        this.connection?.close();
    }
}
