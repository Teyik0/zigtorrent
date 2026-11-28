import type { ResponderOptions } from "./responder_types";
import { checked_tracker_options } from "./tracker_options";

const socket_bytes_max = 65_536;
const sdp_bytes_max = 32_768;
const messages_max = 256;
const encoder = new TextEncoder();

export class BrowserResponderTransport {
    private readonly options: ResponderOptions;
    private readonly output = new Uint8Array(socket_bytes_max);
    private socket: WebSocket | null = null;
    private connection: RTCPeerConnection | null = null;
    private channel: RTCDataChannel | null = null;
    private deadline_timer: ReturnType<typeof setTimeout> | null = null;
    private interval_timer: ReturnType<typeof setTimeout> | null = null;
    private start_promise: Promise<void> | null = null;
    private resolve_start: (() => void) | null = null;
    private reject_start: ((cause: unknown) => void) | null = null;
    private closed: boolean;
    private announced: boolean;
    private offered: boolean;
    private local_ready: boolean;
    private answered: boolean;
    private ready: boolean;
    private stopped: boolean;
    private messages = 0;
    private failure: unknown = null;

    constructor(options: ResponderOptions) {
        this.closed = false;
        this.announced = false;
        this.offered = false;
        this.local_ready = false;
        this.answered = false;
        this.ready = false;
        this.stopped = false;
        const captured = checked_tracker_options(options);
        const { timeout_ms, codec, on_channel, on_failure, stats } = options;
        if (!Number.isInteger(timeout_ms) || timeout_ms < 1 || timeout_ms > 60_000) {
            throw new RangeError("InvalidTimeout");
        }
        this.options = Object.freeze({
            ...captured,
            codec,
            on_channel,
            on_failure,
            stats,
            timeout_ms,
        });
        this.deadline_timer = setTimeout(() => this.fail(new Error("Timeout")), timeout_ms);
    }

    get diagnostic(): unknown {
        return this.failure;
    }

    start(): Promise<void> {
        if (this.start_promise !== null) {
            return this.start_promise;
        }
        const promise = new Promise<void>((resolve, reject) => {
            this.resolve_start = resolve;
            this.reject_start = reject;
        });
        this.start_promise = promise;
        promise.catch(() => undefined);
        if (this.closed) {
            this.settle_start(this.failure ?? new Error("Canceled"));
            return promise;
        }
        try {
            this.socket = new WebSocket(this.options.tracker_url);
            this.socket.addEventListener("open", this.socket_open);
            this.socket.addEventListener("message", this.message);
            this.socket.addEventListener("error", this.socket_error);
            this.socket.addEventListener("close", this.socket_closed);
        } catch (cause) {
            this.fail(cause);
        }
        return promise;
    }

    private settle_start(cause: unknown | null): void {
        const { resolve_start, reject_start } = this;
        this.resolve_start = null;
        this.reject_start = null;
        if (cause === null) {
            resolve_start?.();
        } else {
            reject_start?.(cause);
        }
    }

    private readonly socket_open = (): void => {
        if (this.closed) {
            return;
        }
        try {
            this.send_status("started");
            this.announced = true;
        } catch (cause) {
            this.fail(cause);
        }
    };

    private readonly message = (event: MessageEvent<unknown>): void => {
        if (this.closed) {
            return;
        }
        try {
            this.messages += 1;
            if (
                this.messages > messages_max ||
                typeof event.data !== "string" ||
                event.data.length > socket_bytes_max
            ) {
                throw new Error("InvalidTrackerMessage");
            }
            const reply = this.options.codec.reply(event.data);
            if (reply.kind === "update") {
                if (!this.announced) {
                    throw new Error("UnexpectedTrackerReply");
                }
                this.schedule_update(reply.interval_ms);
                this.settle_start(null);
            } else if (reply.kind === "offer" && !this.offered) {
                if (!this.announced) {
                    throw new Error("UnexpectedTrackerOffer");
                }
                this.offered = true;
                this.accept_offer(reply.sdp);
            } else if (reply.kind === "failure") {
                throw new Error(reply.reason);
            }
        } catch (cause) {
            this.tracker_failure(cause);
        }
    };

    private accept_offer(sdp: string): void {
        if (sdp.length === 0 || sdp.length > sdp_bytes_max) {
            throw new Error("InvalidSessionDescription");
        }
        const connection = new RTCPeerConnection({
            iceCandidatePoolSize: 0,
            iceServers: this.options.ice_servers.map((server) => ({
                credential: server.credential,
                urls: [...server.urls],
                username: server.username,
            })),
            iceTransportPolicy: this.options.ice_transport_policy,
        });
        this.connection = connection;
        connection.addEventListener("datachannel", this.data_channel);
        connection.addEventListener("icegatheringstatechange", this.gathered);
        connection.addEventListener("connectionstatechange", this.connection_changed);
        this.answer(connection, sdp).catch((cause: unknown) => this.fail(cause));
    }

    private async answer(connection: RTCPeerConnection, sdp: string): Promise<void> {
        await connection.setRemoteDescription({ sdp, type: "offer" });
        if (this.closed) {
            return;
        }
        const answer = await connection.createAnswer();
        if (this.closed) {
            return;
        }
        await connection.setLocalDescription(answer);
        if (this.closed) {
            return;
        }
        this.local_ready = true;
        this.gathered();
    }

    private readonly gathered = (): void => {
        try {
            if (
                this.closed ||
                this.answered ||
                !this.local_ready ||
                this.connection?.iceGatheringState !== "complete"
            ) {
                return;
            }
            const sdp = this.connection.localDescription?.sdp;
            if (typeof sdp !== "string") {
                throw new Error("InvalidSessionDescription");
            }
            this.send(this.options.codec.answer(sdp, this.options.stats()));
            this.answered = true;
        } catch (cause) {
            this.fail(cause);
        }
    };

    private readonly data_channel = (event: RTCDataChannelEvent): void => {
        const { channel } = event;
        if (this.closed || this.channel !== null) {
            channel.close();
            if (!this.closed) {
                this.fail(new Error("UnexpectedDataChannel"));
            }
            return;
        }
        this.channel = channel;
        try {
            if (
                !channel.ordered ||
                channel.maxRetransmits !== null ||
                channel.maxPacketLifeTime !== null
            ) {
                throw new Error("ReliableOrderedChannelRequired");
            }
            channel.addEventListener("open", this.channel_open);
            this.ready = channel.readyState === "open";
            this.options.on_channel(channel);
        } catch (cause) {
            this.fail(cause);
        }
    };

    private readonly channel_open = (): void => {
        this.ready = true;
    };

    private readonly connection_changed = (): void => {
        if (this.connection?.connectionState === "failed") {
            this.fail(new Error("PeerConnectionFailed"));
        }
    };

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

    private send_status(event: "started" | "update" | "stopped"): void {
        this.send(this.options.codec.status(event, this.options.stats()));
    }

    private schedule_update(interval_ms: number | null): void {
        this.clear_interval();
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
        this.settle_start(cause);
        this.close_socket();
    }

    private fail(cause: unknown): void {
        if (this.closed) {
            return;
        }
        this.failure ??= cause;
        this.settle_start(cause);
        try {
            this.close();
        } catch (cleanup_cause) {
            this.failure ??= cleanup_cause;
        }
        this.options.on_failure(cause);
    }

    close(): void {
        if (this.closed) {
            return;
        }
        this.closed = true;
        this.settle_start(this.failure ?? new Error("Canceled"));
        let failure: unknown = null;
        try {
            if (this.announced && !this.stopped && this.socket?.readyState === WebSocket.OPEN) {
                this.stopped = true;
                this.send_status("stopped");
            }
        } catch (cause) {
            failure = cause;
        } finally {
            this.cleanup();
        }
        if (failure !== null) {
            this.failure ??= failure;
            throw failure;
        }
    }

    private clear_interval(): void {
        if (this.interval_timer !== null) {
            clearTimeout(this.interval_timer);
            this.interval_timer = null;
        }
    }

    private close_socket(): void {
        this.clear_interval();
        const { socket } = this;
        this.socket = null;
        if (socket === null) {
            return;
        }
        socket.removeEventListener("open", this.socket_open);
        socket.removeEventListener("message", this.message);
        socket.removeEventListener("error", this.socket_error);
        socket.removeEventListener("close", this.socket_closed);
        socket.close();
    }

    private cleanup(): void {
        if (this.deadline_timer !== null) {
            clearTimeout(this.deadline_timer);
            this.deadline_timer = null;
        }
        try {
            this.close_socket();
        } finally {
            this.channel?.removeEventListener("open", this.channel_open);
            this.channel?.close();
            this.connection?.removeEventListener("datachannel", this.data_channel);
            this.connection?.removeEventListener("icegatheringstatechange", this.gathered);
            this.connection?.removeEventListener("connectionstatechange", this.connection_changed);
            this.connection?.close();
        }
    }
}
