import { expect, test } from "bun:test";
import { trial_order, parse_order_offset } from "./order";

test("outer benchmark processes can select a bounded order offset", () => {
    expect(parse_order_offset(undefined)).toBe(0);
    for (let offset = 0; offset < 6; offset++)
        expect(parse_order_offset(String(offset))).toBe(offset);
    for (const value of ["-1", "6", "0.5", "NaN", "Infinity", "invalid"])
        expect(() => parse_order_offset(value)).toThrow();
});

test("three engines occupy each position equally across six retained rounds", () => {
    const engines = ["zig", "baseline", "libtorrent"];
    const orders = Array.from({ length: 6 }, (_, round) => trial_order(engines, round));
    expect(new Set(orders.map((order) => order.join(","))).size).toBe(6);
    for (const engine of engines) {
        for (let position = 0; position < engines.length; position++)
            expect(orders.filter((order) => order[position] === engine)).toHaveLength(2);
    }
    for (const first of engines) {
        for (const second of engines) {
            if (first === second) continue;
            expect(orders.filter((order) =>
                order.indexOf(first) < order.indexOf(second))).toHaveLength(3);
        }
    }
    expect(trial_order(engines, 6)).toEqual(orders[0]);
    expect(engines).toEqual(["zig", "baseline", "libtorrent"]);
});

test("one and two engine schedules retain all engines without mutating input", () => {
    expect(trial_order(["zig"], 3)).toEqual(["zig"]);
    expect(trial_order(["zig", "libtorrent"], 0)).toEqual(["zig", "libtorrent"]);
    expect(trial_order(["zig", "libtorrent"], 1)).toEqual(["libtorrent", "zig"]);
});

test("benchmark ordering rejects invalid or unbounded schedules", () => {
    for (const engines of [[], ["a", "b", "c", "d"], ["a", "a"]])
        expect(() => trial_order(engines, 0)).toThrow();
    for (const round of [-1, 0.5, NaN, Infinity, Number.MAX_SAFE_INTEGER + 1])
        expect(() => trial_order(["zig"], round)).toThrow();
});
