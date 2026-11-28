import type { ResponderCodec } from "./responder_codec";
import type { BrowserIceServer } from "./tracker_types";

export type ResponderOptions = Readonly<{
    tracker_url: string;
    timeout_ms: number;
    ice_transport_policy?: "all" | "relay";
    ice_servers: readonly BrowserIceServer[];
    codec: ResponderCodec;
    on_channel(channel: RTCDataChannel): void;
    on_failure(cause: unknown): void;
    stats(): Readonly<{ uploaded_bytes: bigint }>;
}>;
