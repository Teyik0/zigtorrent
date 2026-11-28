export type Fixture = {
    torrent: string;
    source: string;
    info_hash: string;
    piece_bytes: number;
    total: number;
    files: { path: string[]; offset: number; length: number }[];
};
export type Bytes = Uint8Array<ArrayBuffer>;
const pairs_pattern = /../gu;

export function check(value: unknown, message: string): asserts value {
    if (!value) {
        throw new Error(message);
    }
}
export function same(actual: Uint8Array, expected: Uint8Array, label: string): void {
    check(actual.length === expected.length, `${label}:length:${actual.length}:${expected.length}`);
    for (let index = 0; index < actual.length; index++) {
        check(actual[index] === expected[index], `${label}:byte:${index}`);
    }
}
export function base64(value: string): Bytes {
    return Uint8Array.from(atob(value), (character) => character.charCodeAt(0));
}
export function concat(values: readonly Uint8Array[]): Bytes {
    const length = values.reduce((sum, value) => sum + value.length, 0);
    check(length <= 131_072, "FixtureOutputTooLarge");
    const output = new Uint8Array(length);
    let cursor = 0;
    for (const value of values) {
        output.set(value, cursor);
        cursor += value.length;
    }
    return output;
}
function frame(payload: Bytes): Bytes {
    const header = new Uint8Array(4);
    new DataView(header.buffer).setUint32(0, payload.length);
    return concat([header, payload]);
}
export async function bounded<T>(operation: Promise<T>, timeout_ms = 6000): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
        return await Promise.race([
            operation,
            new Promise<never>((_resolve, reject) => {
                timer = setTimeout(() => reject(new Error("BrowserFixtureDeadline")), timeout_ms);
            }),
        ]);
    } finally {
        clearTimeout(timer);
    }
}
export function gate(): { promise: Promise<void>; release(): void } {
    let release: () => void = () => {
        throw new Error("UninitializedGate");
    };
    const promise = new Promise<void>((resolve) => {
        release = resolve;
    });
    return { promise, release };
}

export class Peer {
    readonly channel: RTCDataChannel;
    readonly source: Bytes;
    readonly hash: Bytes;
    readonly piece_bytes: number;
    readonly mode: string;
    readonly requests: { piece: number; begin: number; length: number }[] = [];
    readonly pending_answers: Bytes[] = [];
    pending: Bytes = new Uint8Array(0);
    readonly state = new Set<string>();
    frames = 0;
    failure: unknown = null;
    sent = 0;

    constructor(channel: RTCDataChannel, fixture: Fixture, mode: string) {
        this.channel = channel;
        this.mode = mode;
        this.source = base64(fixture.source);
        this.piece_bytes = fixture.piece_bytes;
        this.hash = Uint8Array.from(fixture.info_hash.match(pairs_pattern) ?? [], (value) =>
            Number.parseInt(value, 16)
        );
        channel.binaryType = "arraybuffer";
        channel.addEventListener("message", (event: MessageEvent<ArrayBuffer>) => {
            try {
                this.receive(new Uint8Array(event.data));
            } catch (error) {
                this.failure = error;
                channel.close();
            }
        });
    }

    send(bytes: Bytes, fragmented: boolean): void {
        check(this.channel.readyState === "open", "PeerChannelClosed");
        if (fragmented && bytes.length > 64) {
            for (const [start, end] of [
                [0, 1],
                [1, 3],
                [3, 61],
                [61, bytes.length],
            ]) {
                this.channel.send(bytes.slice(start, end));
            }
        } else {
            this.channel.send(bytes);
        }
    }

    private receive(bytes: Bytes): void {
        check(this.pending.length + bytes.length <= 65_536, "PeerInputCapacity");
        this.pending = concat([this.pending, bytes]);
        if (!this.state.has("hello")) {
            if (this.pending.length < 68) {
                return;
            }
            const input = this.pending.subarray(0, 68);
            same(
                input.subarray(0, 20),
                new TextEncoder().encode("\x13BitTorrent protocol"),
                "Handshake"
            );
            same(input.subarray(28, 48), this.hash, "InfoHash");
            this.pending = this.pending.slice(68);
            this.state.add("hello");
            if (this.mode === "silent") {
                return;
            }
            const response = input.slice();
            response.fill(0, 20, 28);
            response.fill(0x51, 48, 68);
            this.send(response, true);
            this.send(
                concat([frame(new Uint8Array([5, 0xf0])), frame(new Uint8Array([1]))]),
                false
            );
            if (this.mode === "oversized") {
                this.send(new Uint8Array([0x7f, 0xff, 0xff, 0xff]), false);
            }
        }
        while (this.pending.length >= 4) {
            const length = new DataView(this.pending.buffer, this.pending.byteOffset).getUint32(0);
            check(length <= 16_397, "PeerFrameCapacity");
            if (this.pending.length < length + 4) {
                break;
            }
            check(++this.frames <= 128, "PeerFrameQuota");
            const payload = this.pending.slice(4, length + 4);
            this.pending = this.pending.slice(length + 4);
            this.message(payload);
        }
    }

    private message(payload: Bytes): void {
        if (payload.length === 0 || payload[0] === 2 || payload[0] === 3 || payload[0] === 8) {
            return;
        }
        if (payload[0] === 5) {
            check(payload.length === 2 && (payload[1] ?? 0) % 16 === 0, "InvalidLocalBitfield");
            return;
        }
        if (payload[0] === 4) {
            check(payload.length === 5, "InvalidHave");
            return;
        }
        check(payload[0] === 6 && payload.length === 13, "UnexpectedPeerMessage");
        check(this.requests.length < 16, "PeerRequestQuota");
        const view = new DataView(payload.buffer);
        const piece = view.getUint32(1);
        const begin = view.getUint32(5);
        const length = view.getUint32(9);
        const offset = piece * this.piece_bytes + begin;
        check(
            piece < 4 &&
                length > 0 &&
                length <= 16_384 &&
                begin + length <=
                    Math.min(this.piece_bytes, this.source.length - piece * this.piece_bytes),
            "InvalidDownloadRange"
        );
        this.requests.push({ begin, length, piece });
        if (this.mode === "silent" || this.mode === "oversized") {
            return;
        }
        const block = this.source.slice(offset, offset + length);
        if (this.mode === "corrupt" && piece === 1 && begin === 0) {
            block[0] = ((block[0] ?? 0) + 1) % 256;
        }
        this.pending_answers.push(
            frame(concat([new Uint8Array([7]), payload.subarray(1, 9), block]))
        );
        check(this.pending_answers.length <= 8, "PeerAnswerCapacity");
        if (!this.state.has("scheduled")) {
            this.state.add("scheduled");
            setTimeout(() => this.flush(), 0);
        }
    }

    private flush(): void {
        this.state.delete("scheduled");
        if (this.channel.readyState !== "open") {
            this.pending_answers.length = 0;
            return;
        }
        const bytes = concat(this.pending_answers);
        this.pending_answers.length = 0;
        this.sent += bytes.length;
        this.send(bytes, true);
    }
}

async function gathered(connection: RTCPeerConnection): Promise<void> {
    if (connection.iceGatheringState === "complete") {
        return;
    }
    await bounded(
        new Promise<void>((resolve) =>
            connection.addEventListener("icegatheringstatechange", () => {
                if (connection.iceGatheringState === "complete") {
                    resolve();
                }
            })
        )
    );
}
async function opened(channel: RTCDataChannel): Promise<void> {
    if (channel.readyState === "open") {
        return;
    }
    await bounded(
        new Promise<void>((resolve, reject) => {
            channel.addEventListener("open", () => resolve(), { once: true });
            channel.addEventListener("error", () => reject(new Error("DataChannelOpenFailed")), {
                once: true,
            });
        })
    );
}
export async function pair(
    fixture: Fixture,
    mode: string
): Promise<{
    channel: RTCDataChannel;
    peer: Peer;
    close(): void;
}> {
    const first = new RTCPeerConnection({ iceServers: [] });
    const second = new RTCPeerConnection({ iceServers: [] });
    let stage = "offer";
    try {
        const accepted = new Promise<RTCDataChannel>((resolve) =>
            second.addEventListener("datachannel", (event) => resolve(event.channel), {
                once: true,
            })
        );
        const channel = first.createDataChannel("bittorrent", { ordered: true });
        await first.setLocalDescription(await first.createOffer());
        stage = "first-ice";
        await gathered(first);
        check(first.localDescription, "MissingOffer");
        await second.setRemoteDescription(first.localDescription);
        await second.setLocalDescription(await second.createAnswer());
        stage = "second-ice";
        await gathered(second);
        check(second.localDescription, "MissingAnswer");
        await first.setRemoteDescription(second.localDescription);
        stage = "remote-channel";
        const remote = await bounded(accepted);
        const peer = new Peer(remote, fixture, mode);
        stage = "channel-open";
        await Promise.all([opened(channel), opened(remote)]);
        check(
            channel.ordered &&
                channel.maxRetransmits === null &&
                channel.maxPacketLifeTime === null,
            "UnreliableDataChannel"
        );
        return {
            channel,
            close: () => {
                channel.close();
                remote.close();
                first.close();
                second.close();
            },
            peer,
        };
    } catch (error) {
        const offers = first.localDescription?.sdp ?? "";
        const answers = second.localDescription?.sdp ?? "";
        const candidates = offers.split("a=candidate:").length - 1;
        const state =
            `${first.connectionState}/${first.iceConnectionState}/${second.connectionState}` +
            `:sdp${offers.length}/${answers.length}:candidates${candidates}`;
        first.close();
        second.close();
        throw new Error(`RtcSetup:${stage}:${state}:${String(error)}`, { cause: error });
    }
}
