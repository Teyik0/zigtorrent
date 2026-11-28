import type { TrackerEvent } from "./tracker_codec";
import { checked_tracker_options } from "./tracker_options";
import type { TransportOptions } from "./tracker_types";

const socket_bytes_max = 65_536;
const messages_max = 256;
const encoder = new TextEncoder();

export class BrowserTrackerTransport {
    readonly channel: RTCDataChannel;
    private readonly connection: RTCPeerConnection;
    private readonly options: TransportOptions;
    private readonly output = new Uint8Array(socket_bytes_max);
    private socket: WebSocket | null = null;
    private deadline_timer: ReturnType<typeof setTimeout> | null = null;
    private interval_timer: ReturnType<typeof setTimeout> | null = null;
    private started: boolean;
    private closed: boolean;
    private local_ready: boolean;
    private announced: boolean;
    private answered: boolean;
    private ready: boolean;
    private stopped: boolean;
    private messages = 0;
    private failure: unknown = null;

    constructor(options: TransportOptions) {
        this.started = false;
        this.closed = false;
        this.local_ready = false;
        this.announced = false;
        this.answered = false;
        this.ready = false;
        this.stopped = false;
        const captured = checked_tracker_options(options);
        const { timeout_ms, codec, on_failure, stats } = options;
        if (!Number.isInteger(timeout_ms) || timeout_ms < 1 || timeout_ms > 60_000) {
            throw new RangeError("InvalidTimeout");
        }
        this.options = Object.freeze({ ...captured, codec, on_failure, stats, timeout_ms });
        this.connection = new RTCPeerConnection({
            iceCandidatePoolSize: 0,
            iceServers: captured.ice_servers.map((server) => ({
                credential: server.credential,
                urls: [...server.urls],
                username: server.username,
            })),
            iceTransportPolicy: captured.ice_transport_policy,
        });
        try {
            this.channel = this.connection.createDataChannel("zigtorrent", { ordered: true });
            this.install();
            this.deadline_timer = setTimeout(() => this.fail(new Error("Timeout")), timeout_ms);
        } catch (cause) {
            this.connection.close();
            throw cause;
        }
    }

    get diagnostic(): unknown {
        return this.failure;
    }

    private install(): void {
        this.channel.addEventListener("open", this.channel_open);
        this.connection.addEventListener("icegatheringstatechange", this.gathered);
        this.connection.addEventListener("connectionstatechange", this.connection_changed);
        this.connection.addEventListener("datachannel", this.unexpected_channel);
    }

    private readonly channel_open = (): void => {
        this.ready = true;
    };

    private readonly gathered = (): void => {
        this.guarded_offer();
    };

    private readonly connection_changed = (): void => {
        if (this.connection.connectionState === "failed") {
            this.fail(new Error("PeerConnectionFailed"));
        }
    };

    private readonly unexpected_channel = (event: RTCDataChannelEvent): void => {
        event.channel.close();
        this.fail(new Error("UnexpectedDataChannel"));
    };

    start(): void {
        if (this.closed || this.started) {
            return;
        }
        this.started = true;
        try {
            this.socket = new WebSocket(this.options.tracker_url);
            this.socket.addEventListener("open", this.gathered);
            this.socket.addEventListener("message", this.message);
            this.socket.addEventListener("error", this.socket_error);
            this.socket.addEventListener("close", this.socket_closed);
            this.offer().catch((cause: unknown) => this.fail(cause));
        } catch (cause) {
            this.fail(cause);
        }
    }

    private async offer(): Promise<void> {
        const offer = await this.connection.createOffer();
        if (this.closed) {
            return;
        }
        await this.connection.setLocalDescription(offer);
        if (this.closed) {
            return;
        }
        this.local_ready = true;
        this.guarded_offer();
    }

    private guarded_offer(): void {
        try {
            if (
                this.closed ||
                this.announced ||
                !this.local_ready ||
                this.connection.iceGatheringState !== "complete" ||
                this.socket?.readyState !== WebSocket.OPEN
            ) {
                return;
            }
            const sdp = this.connection.localDescription?.sdp;
            if (typeof sdp !== "string") {
                throw new Error("InvalidSessionDescription");
            }
            this.send(this.options.codec.announce(sdp));
            this.announced = true;
        } catch (cause) {
            this.fail(cause);
        }
    }

    private send(source: string): void {
        const { socket } = this;
        if (socket?.readyState !== WebSocket.OPEN) {
            throw new Error("TrackerConnectionClosed");
        }
        const { read, written } = encoder.encodeInto(source, this.output);
        if (read !== source.length || socket.bufferedAmount + written > socket_bytes_max) {
            throw new Error("TrackerQueueFull");
        }
        socket.send(source);
    }

    private readonly message = (event: MessageEvent<unknown>): void => {
        if (this.closed) {
            return;
        }
        try {
            this.messages += 1;
            if (this.messages > messages_max || typeof event.data !== "string") {
                throw new Error("InvalidTrackerMessage");
            }
            const reply = this.options.codec.reply(event.data);
            if (reply.kind === "answer" && !this.answered) {
                if (!this.announced) {
                    throw new Error("UnexpectedTrackerAnswer");
                }
                this.answered = true;
                this.answer(reply.sdp).catch((cause: unknown) => this.fail(cause));
            } else if (reply.kind === "update") {
                this.schedule_update(reply.interval_ms);
            } else if (reply.kind === "failure") {
                throw new Error(reply.reason);
            }
        } catch (cause) {
            this.tracker_failure(cause);
        }
    };

    private async answer(sdp: string): Promise<void> {
        await this.connection.setRemoteDescription({ sdp, type: "answer" });
    }

    private schedule_update(interval_ms: number | null): void {
        if (this.interval_timer !== null) {
            clearTimeout(this.interval_timer);
            this.interval_timer = null;
        }
        if (interval_ms === null) {
            return;
        }
        if (!Number.isSafeInteger(interval_ms) || interval_ms < 1000) {
            throw new Error("InvalidTrackerInterval");
        }
        this.interval_timer = setTimeout(
            () => {
                this.interval_timer = null;
                if (this.closed) {
                    return;
                }
                try {
                    this.send_status("update");
                    this.schedule_update(interval_ms);
                } catch (cause) {
                    this.tracker_failure(cause);
                }
            },
            Math.min(interval_ms, 2_147_483_647)
        );
    }

    private readonly socket_error = (): void => {
        this.tracker_failure(new Error("TrackerConnectionFailed"));
    };

    private readonly socket_closed = (): void => {
        this.tracker_failure(new Error("TrackerConnectionClosed"));
    };

    private tracker_failure(cause: unknown): void {
        if (this.closed) {
            return;
        }
        if (!this.ready) {
            this.fail(cause);
            return;
        }
        this.failure ??= cause;
        this.close_socket();
    }

    private send_status(event: TrackerEvent): void {
        this.send(this.options.codec.status(event, this.options.stats()));
    }

    private fail(cause: unknown): void {
        if (this.closed) {
            return;
        }
        this.failure ??= cause;
        try {
            this.close();
        } catch (cleanup_cause) {
            this.failure ??= cleanup_cause;
        }
        this.options.on_failure(cause);
    }

    complete(): void {
        this.finish(true);
    }

    close(): void {
        this.finish(false);
    }

    private finish(completed: boolean): void {
        if (this.closed) {
            return;
        }
        this.closed = true;
        let failure: unknown = null;
        if (this.announced && this.socket?.readyState === WebSocket.OPEN) {
            try {
                if (completed) {
                    this.send_status("completed");
                }
            } catch (cause) {
                failure = cause;
            }
            try {
                if (!this.stopped) {
                    this.stopped = true;
                    this.send_status("stopped");
                }
            } catch (cause) {
                failure ??= cause;
            }
        }
        this.cleanup();
        if (failure !== null) {
            this.failure ??= failure;
            throw failure;
        }
    }

    private close_socket(): void {
        if (this.interval_timer !== null) {
            clearTimeout(this.interval_timer);
            this.interval_timer = null;
        }
        const { socket } = this;
        if (socket === null) {
            return;
        }
        socket.removeEventListener("open", this.gathered);
        socket.removeEventListener("message", this.message);
        socket.removeEventListener("error", this.socket_error);
        socket.removeEventListener("close", this.socket_closed);
        socket.close();
        this.socket = null;
    }

    private cleanup(): void {
        if (this.deadline_timer !== null) {
            clearTimeout(this.deadline_timer);
            this.deadline_timer = null;
        }
        this.close_socket();
        this.channel.removeEventListener("open", this.channel_open);
        this.connection.removeEventListener("icegatheringstatechange", this.gathered);
        this.connection.removeEventListener("connectionstatechange", this.connection_changed);
        this.connection.removeEventListener("datachannel", this.unexpected_channel);
        this.channel.close();
        this.connection.close();
    }
}
