import { expect, test } from "bun:test";
import { checked_tracker_options } from "../src/wasm/tracker_options";

const tracker_url = "ws://127.0.0.1:1";

test("browser ICE policy defaults to all and preserves explicit relay with TURN credentials", () => {
    expect(checked_tracker_options({ tracker_url }).ice_transport_policy).toBe("all");
    const options = checked_tracker_options({
        ice_servers: [{ credential: "secret", urls: ["turn:127.0.0.1:3478"], username: "user" }],
        ice_transport_policy: "relay",
        tracker_url,
    });
    expect(options.ice_transport_policy).toBe("relay");
    expect(options.ice_servers[0]?.credential).toBe("secret");
    expect(Object.isFrozen(options)).toBe(true);
});

test("browser ICE policy rejects invalid runtime values with exact error", () => {
    for (const ice_transport_policy of [null, "", "host", "Relay", 1, {}, []]) {
        expect(() => checked_tracker_options({ ice_transport_policy, tracker_url })).toThrow(
            new TypeError("InvalidIceTransportPolicy")
        );
    }
});

test("relay without TURN remains relay and cannot silently fall back to host candidates", () => {
    const options = checked_tracker_options({ ice_transport_policy: "relay", tracker_url });
    expect(options.ice_transport_policy).toBe("relay");
    expect(options.ice_servers).toEqual([]);
});
