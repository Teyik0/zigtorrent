import { expect, test } from "bun:test";
import { statistics } from "./summary";

test("summary keeps spread and rejects missing/nonfinite measurements", () => {
    expect(statistics([3, 1, 2])).toMatchObject({
        samples: 3,
        median: 2,
        min: 1,
        max: 3,
        standard_deviation: 1,
    });
    expect(statistics([1, 9]).median).toBe(5);
    expect(() => statistics([])).toThrow();
    expect(() => statistics([Number.NaN])).toThrow();
});
