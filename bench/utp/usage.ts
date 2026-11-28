export function parse_usage(text: string) {
    const time = text.match(/([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys/);
    const rss_bytes = read_counter(text, "maximum resident set size");
    if (!time || rss_bytes === null) throw new Error("Incomplete native time report");
    const user_s = Number(time[2]);
    const system_s = Number(time[3]);
    if (!Number.isFinite(user_s) || !Number.isFinite(system_s)) {
        throw new Error("Invalid native CPU time");
    }
    return {
        user_s,
        system_s,
        rss_bytes,
        peak_footprint_bytes: read_counter(text, "peak memory footprint"),
        instructions_retired: read_counter(text, "instructions retired"),
        cycles_elapsed: read_counter(text, "cycles elapsed"),
        voluntary_context_switches: read_counter(text, "voluntary context switches"),
        involuntary_context_switches: read_counter(text, "involuntary context switches"),
        page_reclaims: read_counter(text, "page reclaims"),
        page_faults: read_counter(text, "page faults"),
        swaps: read_counter(text, "swaps"),
        block_input_operations: read_counter(text, "block input operations"),
        block_output_operations: read_counter(text, "block output operations"),
    };
}

function read_counter(text: string, label: string): number | null {
    const match = text.match(new RegExp(`^\\s*(\\d+)\\s+${label}\\s*$`, "m"));
    if (!match) return null;
    const value = Number(match[1]);
    if (!Number.isSafeInteger(value)) throw new Error(`Imprecise native counter: ${label}`);
    return value;
}
