import { expect, test } from "bun:test";
import { analyze, type Sample } from "./analyze";

test("steady window excludes startup and warmup; phase sums preserve elapsed time", () => {
    const samples: Sample[] = [{ wall_s: 0, cpu_s: 0, phase: "startup", bytes: 0 }];
    for (let second = 1; second <= 6; second++) {
        samples.push({ wall_s: second, cpu_s: second / 2,
            phase: "transferring", bytes: second * 1048576 });
    }
    samples.push({ wall_s: 7, cpu_s: 3, phase: "completed", bytes: 6291456 });
    const result = analyze(samples, true);
    expect(result.window?.bytes).toBe(3145728);
    expect(result.window?.mib_s).toBe(1);
    expect(Object.values(result.phases).reduce((sum, phase) => sum + phase.wall_s, 0)).toBe(7);
});

test("short transfers and regressing clocks are rejected", () => {
    const start = { wall_s: 1, cpu_s: 1, phase: "startup", bytes: 0 };
    const end = { wall_s: 2, cpu_s: 2, phase: "completed", bytes: 0 };
    expect(() => analyze([start, end], true)).toThrow("too short");
    expect(() => analyze([end, start], false)).toThrow("regressed");
    expect(analyze([start, end], false).window).toBeNull();
});


test("separate transfer bursts cannot form one steady window", () => {
    const samples: Sample[] = [
        { wall_s: 0, cpu_s: 0, phase: "transferring", bytes: 1 },
        { wall_s: 1, cpu_s: 0.1, phase: "flushing", bytes: 2 },
        { wall_s: 5, cpu_s: 0.2, phase: "transferring", bytes: 3 },
        { wall_s: 10, cpu_s: 0.3, phase: "transferring", bytes: 4 },
    ];
    expect(() => analyze(samples, true)).toThrow("too short");
});
