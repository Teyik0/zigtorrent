import type { BrowserIceServer } from "./tracker_types";

type TrackerOptions = Readonly<{
    tracker_url: string;
    ice_transport_policy?: "all" | "relay";
    ice_servers: readonly BrowserIceServer[];
}>;

function bounded_text(value: unknown, length_max: number): string {
    if (typeof value !== "string" || value.length > length_max) {
        throw new TypeError("InvalidTrackerOptions");
    }
    return value;
}

function reject_url_controls(text: string): void {
    for (let index = 0; index < text.length; index += 1) {
        const code = text.charCodeAt(index);
        if (code <= 32 || code === 127) {
            throw new TypeError("InvalidTrackerOptions");
        }
    }
}

function ice_url(value: unknown): string {
    const text = bounded_text(value, 2048);
    reject_url_controls(text);
    const scheme = text.slice(0, text.indexOf(":"));
    if (!["stun", "stuns", "turn", "turns"].includes(scheme.toLowerCase())) {
        throw new TypeError("InvalidIceServer");
    }
    const parsed = new URL(text);
    if (parsed.pathname.length === 0) {
        throw new TypeError("InvalidIceServer");
    }
    return text;
}

function ice_server(value: unknown): BrowserIceServer {
    if (typeof value !== "object" || value === null) {
        throw new TypeError("InvalidIceServer");
    }
    const urls: unknown = Reflect.get(value, "urls");
    const username: unknown = Reflect.get(value, "username");
    const credential: unknown = Reflect.get(value, "credential");
    if (!Array.isArray(urls)) {
        throw new TypeError("InvalidIceServer");
    }
    const urls_count = urls.length;
    if (urls_count < 1 || urls_count > 4) {
        throw new TypeError("InvalidIceServer");
    }
    const owned_urls: string[] = [];
    for (let index = 0; index < urls_count; index += 1) {
        owned_urls.push(ice_url(urls[index]));
    }
    return Object.freeze({
        credential: credential === undefined ? undefined : bounded_text(credential, 256),
        urls: Object.freeze(owned_urls),
        username: username === undefined ? undefined : bounded_text(username, 256),
    });
}

export function checked_tracker_options(options: unknown): TrackerOptions {
    if (typeof options !== "object" || options === null) {
        throw new TypeError("InvalidTrackerOptions");
    }
    const tracker_url = bounded_text(Reflect.get(options, "tracker_url"), 2048);
    reject_url_controls(tracker_url);
    const policy: unknown = Reflect.get(options, "ice_transport_policy");
    const ice_transport_policy = policy === undefined ? "all" : policy;
    if (ice_transport_policy !== "all" && ice_transport_policy !== "relay") {
        throw new TypeError("InvalidIceTransportPolicy");
    }
    const servers: unknown = Reflect.get(options, "ice_servers");
    const url = new URL(tracker_url);
    if (
        !["ws:", "wss:"].includes(url.protocol) ||
        url.username !== "" ||
        url.password !== "" ||
        url.hash !== ""
    ) {
        throw new TypeError("InvalidTrackerUrl");
    }
    if (servers !== undefined && !Array.isArray(servers)) {
        throw new TypeError("InvalidIceServer");
    }
    const ice_servers: BrowserIceServer[] = [];
    if (Array.isArray(servers)) {
        const servers_count = servers.length;
        if (servers_count > 4) {
            throw new TypeError("InvalidIceServer");
        }
        for (let index = 0; index < servers_count; index += 1) {
            ice_servers.push(ice_server(servers[index]));
        }
    }
    return Object.freeze({
        ice_servers: Object.freeze(ice_servers),
        ice_transport_policy,
        tracker_url,
    });
}
