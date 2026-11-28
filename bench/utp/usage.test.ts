import { expect, test } from "bun:test";
import { parse_usage } from "./usage";

const report = `download completed
        0.20 real         0.12 user         0.03 sys
                4096 maximum resident set size
                  11 page reclaims
                   0 page faults
                   0 swaps
                   5 voluntary context switches
                   7 involuntary context switches
                9000 instructions retired
                7000 cycles elapsed
                2048 peak memory footprint
`;

test("native counters distinguish resident memory from physical footprint", () => {
    const usage = parse_usage(report);
    expect(usage.rss_bytes).toBe(4096);
    expect(usage.peak_footprint_bytes).toBe(2048);
    expect(usage.user_s + usage.system_s).toBe(0.15);
    expect(usage.instructions_retired).toBe(9000);
    expect(usage.cycles_elapsed).toBe(7000);
    expect(usage.voluntary_context_switches).toBe(5);
    expect(usage.involuntary_context_switches).toBe(7);
});

test("unavailable native counters are null while measured zero remains zero", () => {
    const usage = parse_usage(report);
    expect(usage.page_faults).toBe(0);
    expect(usage.block_input_operations).toBeNull();
    expect(
        parse_usage("0.2 real 0.1 user 0.0 sys\n4096 maximum resident set size\n")
            .peak_footprint_bytes,
    ).toBeNull();
});

test("missing required metrics and imprecise native counters fail collection", () => {
    expect(() => parse_usage("0.2 real 0.1 user 0.0 sys")).toThrow();
    expect(() => parse_usage(report.replace("0.12", "0..12"))).toThrow();
    expect(() => parse_usage(report.replace("9000", "9007199254740993"))).toThrow();
});
