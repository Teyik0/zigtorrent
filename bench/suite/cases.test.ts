import { expect, test } from "bun:test";
import { cases } from "./cases";

test("the matrix has unique cases and both native source directions for every format", () => {
    expect(new Set(cases.map((value) => value.id)).size).toBe(cases.length);
    for (const variant of ["v2", "hybrid"]) {
        for (const seeder of ["zig", "libtorrent"]) {
            expect(
                cases.some(
                    (value) =>
                        value.variant === variant &&
                        value.seeder === seeder &&
                        value.mode === "fresh",
                ),
            ).toBe(true);
        }
    }
    expect(cases.every((value) => value.size_mib <= 2048 && value.piece_kib <= 1024)).toBe(true);
});

test("native Engine comparisons retain fresh resume revalidation and sustained cases", () => {
    const engine = cases.filter((value) => value.runner === "phases" && value.variant === "engine");
    expect(engine.map((value) => value.id)).toEqual([
        "engine-v1-fresh",
        "engine-v1-half",
        "engine-v1-complete",
        "engine-steady-verified",
    ]);
    expect(engine.every((value) => value.seeder === "libtorrent" && !value.utp)).toBe(true);
});
